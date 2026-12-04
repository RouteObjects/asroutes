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

import CIDR

/// A SwiftNIO client for retrieving IRR route-object prefixes by origin AS.
public struct IRRdOriginRouteClient: Sendable {
    /// The connection, source-selection, timeout, and response-size settings.
    public let configuration: IRRdSessionConfiguration

    /// Creates an origin-route client.
    ///
    /// - Parameter configuration: The settings used for each lookup session.
    public init(configuration: IRRdSessionConfiguration = .init()) {
        self.configuration = configuration
    }

    /// Retrieves IPv4 origin-route prefixes for each distinct autonomous system.
    ///
    /// Results preserve first-seen ASN order, exact-deduplicate prefixes, retain covered
    /// more-specifics, and become available only after the complete session succeeds.
    /// Cancellation closes the active channel and is rethrown as `CancellationError`.
    ///
    /// - Parameter asns: The autonomous systems to query; duplicate values are queried once.
    /// - Returns: One result per distinct ASN, including results with no visible prefixes.
    /// - Throws: `CancellationError`, or an ``IRRdOriginRouteClientError`` for configuration,
    ///   transport, timeout, size-limit, protocol, server, or prefix failures.
    public func ipv4Routes(for asns: [AutonomousSystemNumber]) async throws -> [ASOriginIPv4Routes] {
        try await originRoutes(
            for: asns,
            command: IRRdCommand.ipv4Origin,
            parsePrefixes: { try Self.parseIPv4Prefixes($0) }
        )
    }

    /// Retrieves IPv6 origin-route prefixes for each distinct autonomous system.
    ///
    /// Results preserve first-seen ASN order, exact-deduplicate prefixes, retain covered
    /// more-specifics, and become available only after the complete session succeeds.
    /// Cancellation closes the active channel and is rethrown as `CancellationError`.
    ///
    /// - Parameter asns: The autonomous systems to query; duplicate values are queried once.
    /// - Returns: One result per distinct ASN, including results with no visible prefixes.
    /// - Throws: `CancellationError`, or an ``IRRdOriginRouteClientError`` for configuration,
    ///   transport, timeout, size-limit, protocol, server, or prefix failures.
    public func ipv6Routes(for asns: [AutonomousSystemNumber]) async throws -> [ASOriginIPv6Routes] {
        try await originRoutes(
            for: asns,
            command: IRRdCommand.ipv6Origin,
            parsePrefixes: { try Self.parseIPv6Prefixes($0) }
        )
    }

    // CHANGE: The shared transport owns session semantics. The origin projection still
    // owns IP parsing, exact deduplication and empty-result semantics, with no raw batch copy.
    private func originRoutes<Family: IPAddressFamily>(
        for asns: [AutonomousSystemNumber],
        command: (UInt32) -> IRRdCommand,
        parsePrefixes: @escaping @Sendable (String) throws -> [IPNetwork<Family>]
    ) async throws -> [ASOriginIPRoutes<Family>] {
        let uniqueASNs = Self.uniqued(asns)
        let client = IRRdSessionClient(configuration: configuration, clientID: "asroutes")
        do {
            let batch = try await client.execute(uniqueASNs.map { command($0.rawValue) }) {
                _, response -> [IPNetwork<Family>] in
                switch response {
                case .success(let payload, _): try parsePrefixes(payload)
                case .empty, .notFound: []
                }
            }
            return zip(uniqueASNs, batch.values).map { ASOriginIPRoutes(asn: $0, prefixes: $1) }
        } catch let error as IRRdSessionError {
            throw IRRdOriginRouteClientError(error)
        }
    }
}

extension IRRdOriginRouteClient {
    static func parseIPv4Prefixes(_ payload: String) throws -> [IPv4Network] {
        try parsePrefixes(payload, as: IPv4Network.self)
    }

    static func parseIPv6Prefixes(_ payload: String) throws -> [IPv6Network] {
        try parsePrefixes(payload, as: IPv6Network.self)
    }

    private static func parsePrefixes<Family: IPAddressFamily>(
        _ payload: String,
        as _: IPNetwork<Family>.Type
    ) throws -> [IPNetwork<Family>] {
        var prefixes = Set<IPNetwork<Family>>()

        for token in payload.split(whereSeparator: { $0.isWhitespace }) {
            let text = String(token)
            guard let prefix = IPNetwork<Family>(text) else {
                throw IRRdOriginRouteClientError.invalidPrefix(text)
            }
            prefixes.insert(prefix)
        }

        // Compare address storage rather than rendered text so IPv4 and IPv6 both have
        // stable numeric network ordering, with less-specific prefixes first at one boundary.
        return prefixes.sorted { lhs, rhs in
            if lhs.prefix != rhs.prefix {
                return lhs.prefix < rhs.prefix
            }
            return lhs.prefixLength < rhs.prefixLength
        }
    }

    private static func uniqued(
        _ asns: [AutonomousSystemNumber]
    ) -> [AutonomousSystemNumber] {
        var seen = Set<AutonomousSystemNumber>()
        return asns.filter { seen.insert($0).inserted }
    }
}
