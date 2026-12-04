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

// CHANGE: Share the scripted IRRd peer between library and CLI tests without importing either client.
package struct FakeIRRdServer: Sendable {
    private let group: MultiThreadedEventLoopGroup
    private let listener: Channel
    package let port: Int
    package let commands: RecordedCommands
    package let routeReceived: EventSignal
    package let connectionClosed: EventSignal

    package static func start(behavior: FakeIRRdServerBehavior) async throws -> FakeIRRdServer {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let commands = RecordedCommands()
        let routeReceived = EventSignal()
        let connectionClosed = EventSignal()

        do {
            let listener = try await ServerBootstrap(group: group)
                .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                // TCP_NODELAY must use IPPROTO_TCP; SOL_SOCKET maps its numeric value
                // to privileged SO_DEBUG on Linux and rejects the accepted channel with EPERM.
                .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
                .childChannelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHandler(
                            FakeIRRdServerHandler(
                                behavior: behavior,
                                commands: commands,
                                routeReceived: routeReceived,
                                connectionClosed: connectionClosed
                            )
                        )
                    }
                }
                .bind(host: "127.0.0.1", port: 0)
                .get()

            guard let port = listener.localAddress?.port else {
                try await listener.close().get()
                try await group.shutdownGracefully()
                throw FakeIRRdServerError.missingBoundPort
            }

            return FakeIRRdServer(
                group: group,
                listener: listener,
                port: port,
                commands: commands,
                routeReceived: routeReceived,
                connectionClosed: connectionClosed
            )
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
    }

    package func shutdown() async throws {
        try await listener.close().get()
        try await group.shutdownGracefully()
    }

    package func shutdownAfterFailure() async {
        try? await listener.close().get()
        try? await group.shutdownGracefully()
    }
}

private enum FakeIRRdServerError: Error {
    case missingBoundPort
}

package func withServer(_ behavior: FakeIRRdServerBehavior, _ body: (FakeIRRdServer) async throws -> Void) async throws
{
    let server = try await FakeIRRdServer.start(behavior: behavior)
    do {
        try await body(server)
    } catch {
        await server.shutdownAfterFailure()
        throw error
    }
    try await server.shutdown()
}

package enum FakeIRRdServerBehavior: Sendable {
    case mixedCompactReplies
    case echoQueries
    case labOrigins
    case explicitSourcesAndThreeRoutes
    case explicitSourcesAndThreeIPv6Routes
    case discoveredSourcesAndSingleRoute
    case twoSuccessfulRoutes
    case stalledRoute
    case slowDripRoute
    case partialResultThenFailure
}

package final class EventSignal: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    fileprivate func signal() {
        continuation.yield(())
        continuation.finish()
    }

    package func wait(timeout: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var iterator = self.stream.makeAsyncIterator()
                return await iterator.next() != nil
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                    return false
                } catch {
                    return false
                }
            }

            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}

package final class RecordedCommands: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    fileprivate func append(_ command: String) {
        lock.lock()
        storage.append(command)
        lock.unlock()
    }

    package func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

// The handler is confined to one NIO event loop; unchecked Sendable documents that confinement.
private final class FakeIRRdServerHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    private let behavior: FakeIRRdServerBehavior
    private let commands: RecordedCommands
    private let routeReceived: EventSignal
    private let connectionClosed: EventSignal
    private var inbound = ByteBufferAllocator().buffer(capacity: 256)
    private var receivedRouteCommands: [String] = []
    private var dripContext: ChannelHandlerContext?

    init(
        behavior: FakeIRRdServerBehavior,
        commands: RecordedCommands,
        routeReceived: EventSignal,
        connectionClosed: EventSignal
    ) {
        self.behavior = behavior
        self.commands = commands
        self.routeReceived = routeReceived
        self.connectionClosed = connectionClosed
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var incoming = unwrapInboundIn(data)
        inbound.writeBuffer(&incoming)

        while let newlineIndex = inbound.readableBytesView.firstIndex(of: UInt8(ascii: "\n")) {
            let byteCount = newlineIndex - inbound.readerIndex
            guard var command = inbound.readString(length: byteCount) else {
                context.close(promise: nil)
                return
            }
            inbound.moveReaderIndex(forwardBy: 1)
            if command.last == "\r" {
                command.removeLast()
            }
            handle(command: command, context: context)
        }

        inbound.discardReadBytes()
    }

    func channelInactive(context: ChannelHandlerContext) {
        dripContext = nil
        connectionClosed.signal()
        context.fireChannelInactive()
    }

    private func handle(command: String, context: ChannelHandlerContext) {
        commands.append(command)

        switch command {
        case "!!":
            // IRRd's multi-command marker deliberately has no response.
            break
        case "!n asroutes", "!n irrresolve":
            write("C\n", context: context)
        case "!s-lc":
            write(Self.dataResponse("DEFAULT,ALT"), context: context)
        case let sourceCommand where sourceCommand.hasPrefix("!s"):
            write("C\n", context: context)
        // CHANGE: Origin and recursive set queries share the same framing and FIFO session.
        case let routeCommand
        where routeCommand.hasPrefix("!gAS") || routeCommand.hasPrefix("!6AS") || routeCommand == "!iAS-LAB,1":
            routeReceived.signal()
            receivedRouteCommands.append(routeCommand)
            respondToRouteQueriesIfReady(context: context)
        case "!q":
            context.close(promise: nil)
        default:
            write("F unexpected command: \(command)\n", context: context)
            context.close(promise: nil)
        }
    }

    private func respondToRouteQueriesIfReady(context: ChannelHandlerContext) {
        switch behavior {
        case .mixedCompactReplies:
            guard receivedRouteCommands.count == 3 else { return }
            write(Self.dataResponse("AS64497 AS64496") + "C\nD\n", context: context)
        case .echoQueries:
            if let command = receivedRouteCommands.last {
                write(Self.dataResponse(command), context: context)
            }
        case .labOrigins:
            switch receivedRouteCommands.last {
            case "!gAS64496": write(Self.dataResponse("192.0.2.128/25 192.0.2.0/25"), context: context)
            case "!gAS64497": write(Self.dataResponse("192.0.2.0/25"), context: context)
            case "!6AS64496": write(Self.dataResponse("2001:db8::/48"), context: context)
            case "!6AS64497": write(Self.dataResponse("2001:db8:1::/48"), context: context)
            default: write("F unknown fixture query\n", context: context)
            }
        case .explicitSourcesAndThreeRoutes:
            guard receivedRouteCommands.count == 3 else { return }

            // Withhold all route replies until every request arrives, proving the client pipelines them.
            let combinedResponses =
                Self.dataResponse("203.0.113.0/24 10.0.0.0/8")
                + "D\n"
                + Self.dataResponse("192.0.2.128/25 192.0.2.0/24 192.0.2.128/25")
            write(combinedResponses, context: context)
        case .explicitSourcesAndThreeIPv6Routes:
            guard receivedRouteCommands.count == 3 else { return }

            // Expanded and uppercase input verifies canonical IPv6 rendering in addition
            // to pipelining, FIFO association, an empty middle result, and exact deduplication.
            let combinedResponses =
                Self.dataResponse(
                    "2001:0DB8:0001:0000:0000:0000:0000:0000/48 2001:0DB8:0000:0000:0000:0000:0000:0000/32"
                )
                + "D\n"
                + Self.dataResponse(
                    "2001:db8:2:8000::/49 2001:db8:2::/48 2001:db8:2:8000::/49"
                )
            write(combinedResponses, context: context)
        case .discoveredSourcesAndSingleRoute:
            guard receivedRouteCommands.count == 1 else { return }
            write(Self.dataResponse("198.51.100.0/24"), context: context)
        case .twoSuccessfulRoutes:
            guard receivedRouteCommands.count == 2 else { return }
            write(
                Self.dataResponse("10.0.0.0/8")
                    + Self.dataResponse("192.0.2.0/24"),
                context: context
            )
        case .stalledRoute:
            break
        case .slowDripRoute:
            guard receivedRouteCommands.count == 1 else { return }
            // Raw bytes arrive more frequently than the configured timeout,
            // but never form a complete response before its absolute frame deadline.
            write("A1000\n", context: context)
            dripContext = context
            scheduleNextDrip(on: context.eventLoop)
        case .partialResultThenFailure:
            guard receivedRouteCommands.count == 2 else { return }
            let combinedResponses =
                Self.dataResponse("10.0.0.0/8")
                + "F synthetic second-query failure\n"
            write(combinedResponses, context: context)
        }
    }

    private func write(_ response: String, context: ChannelHandlerContext) {
        var buffer = context.channel.allocator.buffer(capacity: response.utf8.count)
        buffer.writeString(response)
        context.writeAndFlush(NIOAny(buffer), promise: nil)
    }

    private func scheduleNextDrip(on eventLoop: any EventLoop) {
        eventLoop.scheduleTask(in: .milliseconds(40)) {
            self.writeNextDrip()
        }
    }

    private func writeNextDrip() {
        guard let context = dripContext, context.channel.isActive else {
            dripContext = nil
            return
        }

        write("x", context: context)
        scheduleNextDrip(on: context.eventLoop)
    }

    private static func dataResponse(_ content: String) -> String {
        let payload = content + "\n"
        return "A\(payload.utf8.count)\n\(payload)C\n"
    }
}
