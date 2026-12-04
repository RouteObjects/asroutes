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
import IRRdClient
import Testing

@testable import ASRoutesCLI

@Suite("asroutes output over loopback IRRd")
struct ASRoutesOutputIntegrationTests {
    @Test("each family writes the exact raw bytes once", arguments: [RouteFamilyOption.ipv4, .ipv6])
    func rawSnapshot(family: RouteFamilyOption) async throws {
        let replies = [
            "!gAS64496": ScriptedCLIPeer.frame("192.0.2.128/25 192.0.2.0/25"),
            "!gAS64497": ScriptedCLIPeer.frame("192.0.2.0/25"),
            "!6AS64496": ScriptedCLIPeer.frame("2001:db8::/48"),
            "!6AS64497": ScriptedCLIPeer.frame("2001:db8:1::/48"),
            "!sLABA": "C\n",
        ]
        try await ScriptedCLIPeer.run(replies: replies) { port in
            let output = DataOutputRecorder()
            let application = Self.application(recording: output)
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1", port: port, sources: ["LABA"], queryTimeout: .seconds(2))
            let expected = family == .ipv4 ? "192.0.2.0/25\n192.0.2.128/25\n" : "2001:db8::/48\n2001:db8:1::/48\n"

            try await application.run(
                configuration: configuration, asns: [.init(64_496), .init(64_497)], addressFamily: family)

            #expect(output.snapshot() == [Data(expected.utf8)])
        }
    }

    @Test("a later server rejection leaves stdout untouched")
    func laterFailureWritesNothing() async throws {
        let replies = [
            "!gAS701": ScriptedCLIPeer.frame("10.0.0.0/8"),
            "!gAS64500": "F synthetic second-query failure\n",
        ]
        try await ScriptedCLIPeer.run(replies: replies) { port in
            let output = DataOutputRecorder()
            let application = Self.application(recording: output)
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1", port: port, queryTimeout: .seconds(2))

            await #expect(throws: IRRdOriginRouteClientError.serverFailure("synthetic second-query failure")) {
                try await application.run(configuration: configuration, asns: [.init(701), .init(64_500)])
            }
            #expect(output.snapshot().isEmpty)
        }
    }

    @Test("crossing the cumulative response limit leaves stdout untouched")
    func sessionCeilingWritesNothing() async throws {
        let replies = [
            "!gAS701": ScriptedCLIPeer.frame("10.0.0.0/8"),
            "!gAS64500": ScriptedCLIPeer.frame("192.0.2.0/24"),
        ]
        try await ScriptedCLIPeer.run(replies: replies) { port in
            let output = DataOutputRecorder()
            let application = Self.application(recording: output)
            let limit = "10.0.0.0/8\n192.0.2.0/24\n".utf8.count
            let total = "DEFAULT,ALT\n".utf8.count + limit
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1", port: port, queryTimeout: .seconds(2), maximumSessionResponseBytes: limit)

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
