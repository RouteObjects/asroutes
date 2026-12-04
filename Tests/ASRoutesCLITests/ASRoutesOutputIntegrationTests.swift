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

import IRRdClient
import IRRdTestSupport
import Testing

@testable import ASRoutesCLI

@Suite("asroutes output over loopback IRRd")
struct ASRoutesOutputIntegrationTests {
    @Test("each family writes the exact AS-LAB raw bytes once", arguments: [RouteFamilyOption.ipv4, .ipv6])
    func rawLabSnapshot(family: RouteFamilyOption) async throws {
        try await withServer(.labOrigins) { server in
            let output = DataOutputRecorder()
            let application = Self.application(recording: output)
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1", port: server.port, sources: ["LABA"], queryTimeout: .seconds(2))
            let expected = try ASLabFixture.expected(family == .ipv4 ? "ipv4.txt" : "ipv6.txt")

            try await application.run(
                configuration: configuration, asns: [.init(64_496), .init(64_497)], addressFamily: family)

            #expect(output.snapshot() == [expected])
        }
    }

    @Test("a later server rejection leaves stdout untouched")
    func laterFailureWritesNothing() async throws {
        try await withServer(.partialResultThenFailure) { server in
            let output = DataOutputRecorder()
            let application = Self.application(recording: output)
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1", port: server.port, queryTimeout: .seconds(2))

            await #expect(throws: IRRdOriginRouteClientError.serverFailure("synthetic second-query failure")) {
                try await application.run(configuration: configuration, asns: [.init(701), .init(64_500)])
            }
            #expect(output.snapshot().isEmpty)
        }
    }

    @Test("crossing the cumulative response limit leaves stdout untouched")
    func sessionCeilingWritesNothing() async throws {
        try await withServer(.twoSuccessfulRoutes) { server in
            let output = DataOutputRecorder()
            let application = Self.application(recording: output)
            let limit = "10.0.0.0/8\n192.0.2.0/24\n".utf8.count
            let total = "DEFAULT,ALT\n".utf8.count + limit
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1", port: server.port, queryTimeout: .seconds(2), maximumSessionResponseBytes: limit)

            await #expect(throws: IRRdOriginRouteClientError.sessionResponseTooLarge(limit: limit, accumulated: total))
            {
                try await application.run(configuration: configuration, asns: [.init(701), .init(64_500)])
            }
            #expect(output.snapshot().isEmpty)
        }
    }

    private static func application(recording output: DataOutputRecorder) -> ASRoutesApplication {
        // CHANGE: Exercise the CLI's real IPv4/IPv6 lookup wiring; only replace stdout so writes are observable.
        ASRoutesApplication(
            routeLookup: ASRoutesApplication.live.ipv4RouteLookup,
            ipv6RouteLookup: ASRoutesApplication.live.ipv6RouteLookup,
            outputWriter: { output.record($0) }
        )
    }
}
