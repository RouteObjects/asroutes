//===----------------------------------------------------------------------===//
//
// This source file is part of the asroutes project.
//
// Copyright (c) 2026 Craig A. Munro
//
// Licensed under the Apache License, Version 2.0.
// See the LICENSE file for details.
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

import Foundation
import NIOCore
import NIOPosix

/// A stateless client for bounded, compact IRRd queries over plaintext TCP.
/// Each nonempty call uses a new connection with its own source selection.
public struct IRRdSessionClient: Sendable {
    /// Connection and response limits applied to every execution.
    public let configuration: IRRdSessionConfiguration
    /// Identifier sent to the server after entering multi-command mode.
    public let clientID: String

    /// Creates a client. Configuration is validated by execute before opening a socket.
    /// The client ID accepts 1–64 ASCII letters, digits, dots, underscores or hyphens.
    public init(configuration: IRRdSessionConfiguration = .init(), clientID: String) {
        self.configuration = configuration
        self.clientID = clientID
    }

    /// Queries in FIFO order, transforming each reply before reading the next one.
    ///
    /// The transform may reject a domain payload; its original error is rethrown and
    /// no partial batch is returned. Keep transforms pure: this client cannot roll back
    /// a caller's side effects. An empty batch validates configuration without connecting.
    public func execute<Value: Sendable>(
        _ commands: [IRRdCommand],
        transform: @Sendable (IRRdCommand, IRRdResponse) throws -> Value
    ) async throws -> IRRdBatchResult<Value> {
        let validated = try ValidatedConfiguration(configuration)
        guard isValidClientID(clientID) else {
            throw IRRdSessionError.invalidConfiguration("invalid IRRd client identifier")
        }
        guard !commands.isEmpty else { return IRRdBatchResult(selectedSources: [], values: []) }

        let connection: IRRdConnection
        do {
            connection = try await Self.connect(using: validated)
        } catch ChannelError.connectTimeout {
            throw IRRdSessionError.timeout(operation: "connection")
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as IRRdSessionError {
            throw error
        } catch {
            throw IRRdSessionError.transportFailure(String(describing: error))
        }

        do {
            return try await connection.channel.executeThenClose { inbound, outbound in
                try Task.checkCancellation()
                var responses = inbound.makeAsyncIterator()

                // CHANGE: Both consumers negotiate the same session, but identify themselves
                // separately. Validate every wire token, including discovered source names.
                try await outbound.write(ByteBuffer(string: "!!\n"))
                try await connection.responseDeadline.expectResponses(1)
                try await outbound.write(ByteBuffer(string: "!n \(clientID)\n"))
                try Self.requireEmptyControlResponse(try await Self.nextResponse(from: &responses), command: "!n")

                try await connection.responseDeadline.expectResponses(1)
                try await outbound.write(ByteBuffer(string: "!s-lc\n"))
                let serverSources = try Self.parseSources(from: try await Self.nextResponse(from: &responses))
                let selectedSources = validated.sources ?? serverSources
                try await connection.responseDeadline.expectResponses(1)
                try await outbound.write(ByteBuffer(string: "!s\(selectedSources.joined(separator: ","))\n"))
                try Self.requireEmptyControlResponse(try await Self.nextResponse(from: &responses), command: "!s")

                // CHANGE: Bound in-flight commands while keeping one session and preserving
                // FIFO. Process each complete payload before retaining its transformed value.
                var values: [Value] = []
                values.reserveCapacity(commands.count)
                var start = commands.startIndex
                while start < commands.endIndex {
                    try Task.checkCancellation()
                    let end = min(commands.endIndex - start, 256) + start
                    let window = commands[start..<end]
                    try await connection.responseDeadline.expectResponses(window.count)
                    try await outbound.write(contentsOf: window.map { ByteBuffer(string: $0.line) })
                    for command in window {
                        try Task.checkCancellation()
                        let response = try await Self.nextResponse(from: &responses)
                        do {
                            values.append(try transform(command, response))
                        } catch {
                            throw TransformFailure(cause: error)
                        }
                    }
                    start = end
                }

                try await outbound.write(ByteBuffer(string: "!q\n"))
                return IRRdBatchResult(selectedSources: selectedSources, values: values)
            }
        } catch let failure as TransformFailure {
            // CHANGE: Only NIO errors become transport failures; the caller owns domain errors.
            throw failure.cause
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as IRRdSessionError {
            throw error
        } catch {
            throw IRRdSessionError.transportFailure(String(describing: error))
        }
    }
}

private struct TransformFailure: Error {
    let cause: any Error
}

private struct IRRdConnection: Sendable {
    let channel: NIOAsyncChannel<IRRdResponse, ByteBuffer>
    let responseDeadline: IRRdResponseDeadlineHandler
}

extension IRRdSessionClient {
    fileprivate static func connect(using configuration: ValidatedConfiguration) async throws
        -> IRRdConnection
    {
        let pendingChannels = PendingChannelRegistry()
        defer { pendingChannels.releaseAll() }

        return try await awaitPromptlyCancellableValue {
            try await ClientBootstrap(group: .singletonMultiThreadedEventLoopGroup)
                .connectTimeout(configuration.connectTimeout)
                .connect(host: configuration.host, port: configuration.port) { channel in
                    channel.eventLoop.makeCompletedFuture {
                        guard pendingChannels.register(channel) else {
                            throw CancellationError()
                        }

                        let responseDeadline = IRRdResponseDeadlineHandler(
                            eventLoop: channel.eventLoop,
                            timeout: configuration.queryTimeout
                        )

                        // Install framing and complete-response deadlines before the
                        // async wrapper so no IRRd bytes can bypass protocol enforcement.
                        try channel.pipeline.syncOperations.addHandler(
                            ByteToMessageHandler(
                                IRRdFrameDecoder(
                                    maximumResponseBytes: configuration.maximumResponseBytes,
                                    maximumSessionResponseBytes: configuration.maximumSessionResponseBytes
                                )
                            )
                        )
                        try channel.pipeline.syncOperations.addHandler(responseDeadline)

                        return IRRdConnection(
                            channel: try NIOAsyncChannel<IRRdResponse, ByteBuffer>(
                                wrappingChannelSynchronously: channel
                            ),
                            responseDeadline: responseDeadline
                        )
                    }
                }
        } onCancel: {
            // Closing a raw channel interrupts a pending socket connect instead of waiting
            // for the bootstrap's cancellation-unaware future to reach its timeout.
            pendingChannels.cancelAndClose()
        } cleanup: { lateConnection in
            // DNS may still finish after cancellation created no raw channel. If that race
            // produces a connection, close it before it can become an orphaned session.
            _ = try? await lateConnection.channel.executeThenClose { _, _ in () }
        }
    }
}

extension IRRdSessionClient {
    private static func nextResponse(
        from iterator: inout NIOAsyncChannelInboundStream<IRRdResponse>.AsyncIterator
    ) async throws -> IRRdResponse {
        guard let response = try await iterator.next() else {
            throw IRRdSessionError.protocolViolation(
                "connection closed before the expected response"
            )
        }
        return response
    }

    private static func requireEmptyControlResponse(_ response: IRRdResponse, command: String) throws {
        guard case .empty = response else {
            throw IRRdSessionError.protocolViolation(
                "\(command) returned data instead of an empty success response"
            )
        }
    }

    private static func parseSources(from response: IRRdResponse) throws -> [String] {
        guard case .success(let payload, _) = response else {
            throw IRRdSessionError.protocolViolation(
                "!s-lc did not return a source list"
            )
        }

        return try IRRdSourceList.parseDiscovered(payload)
    }
}

private struct ValidatedConfiguration: Sendable {
    let host: String
    let port: Int
    let sources: [String]?
    let connectTimeout: TimeAmount
    let queryTimeout: TimeAmount
    let maximumResponseBytes: Int
    let maximumSessionResponseBytes: Int

    init(_ configuration: IRRdSessionConfiguration) throws {
        let host = configuration.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            throw IRRdSessionError.invalidConfiguration("host must not be empty")
        }
        guard (1...65_535).contains(configuration.port) else {
            throw IRRdSessionError.invalidConfiguration("port must be between 1 and 65535")
        }
        guard let connectTimeout = configuration.connectTimeout.nioTimeAmount else {
            throw IRRdSessionError.invalidConfiguration("connect timeout must be positive")
        }
        guard let queryTimeout = configuration.queryTimeout.nioTimeAmount else {
            throw IRRdSessionError.invalidConfiguration("query timeout must be positive")
        }
        guard configuration.maximumResponseBytes > 0 else {
            throw IRRdSessionError.invalidConfiguration(
                "maximum response size must be positive"
            )
        }
        guard configuration.maximumSessionResponseBytes > 0 else {
            throw IRRdSessionError.invalidConfiguration(
                "maximum session response size must be positive"
            )
        }

        self.host = host
        self.port = configuration.port
        self.sources = try IRRdSourceList.normalizeConfigured(configuration.sources)
        self.connectTimeout = connectTimeout
        self.queryTimeout = queryTimeout
        self.maximumResponseBytes = configuration.maximumResponseBytes
        self.maximumSessionResponseBytes = configuration.maximumSessionResponseBytes
    }
}
