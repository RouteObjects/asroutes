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
import Foundation
import IRRdClient
import IRRdTestSupport
import Testing

@Suite("IRRd origin-route client loopback integration")
struct IRRdOriginRouteClientIntegrationTests {
    @Test("a second consumer queries AS-set members and distinguishes empty from not found")
    func publicTransportReturnsMixedRepliesFIFO() async throws {
        try await withServer(.mixedCompactReplies) { server in
            let client = server.transport(sources: ["labb", "laba"])
            let key = try #require(IRRdSetKey("as-lab"))
            let queries: [IRRdCommand] = [.recursiveMembers(key), .ipv4Origin(64_496), .ipv6Origin(64_497)]
            let batch = try await client.execute(queries) { ObservedReply(command: $0, response: $1) }
            let members = "AS64497 AS64496"

            #expect(batch.selectedSources == ["LABB", "LABA"])
            #expect(batch.values.map(\.command) == queries)
            #expect(
                batch.values.map(\.response) == [
                    .success(payload: members, announcedByteCount: members.utf8.count + 1), .empty, .notFound,
                ])
            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(
                server.commands.snapshot() == [
                    "!!", "!n irrresolve", "!s-lc", "!sLABB,LABA", "!iAS-LAB,1", "!gAS64496", "!6AS64497", "!q",
                ])
        }
    }

    @Test("the transport propagates the caller's domain failure and closes the session")
    func transformErrorRetainsItsType() async throws {
        try await withServer(.discoveredSourcesAndSingleRoute) { server in
            let client = server.transport()
            await #expect(throws: FixtureError.rejectedPayload) {
                try await client.execute([.ipv4Origin(701)]) { _, _ -> Int in
                    throw FixtureError.rejectedPayload
                }
            }
            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(server.commands.snapshot().last == "!gAS701")
        }
    }

    @Test("a rejected last response in one window prevents transmission of the next window")
    func failureDoesNotSubmitNextWindow() async throws {
        try await withServer(.echoQueries) { server in
            let commands = (UInt32(1)...257).map(IRRdCommand.ipv4Origin)
            await #expect(throws: FixtureError.rejectedPayload) {
                try await server.transport().execute(commands) { command, _ in
                    if command == .ipv4Origin(256) { throw FixtureError.rejectedPayload }
                    return command
                }
            }
            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(server.commands.snapshot().last == "!gAS256")
            #expect(!server.commands.snapshot().contains("!gAS257"))
        }
    }

    @Test("crosses a full pipeline window without losing command association")
    func advancesToNextWindow() async throws {
        try await withServer(.echoQueries) { server in
            let client = server.transport()
            let asns = Array(UInt32(1)...257)
            let commands: [IRRdCommand] = asns.map { $0.isMultiple(of: 2) ? .ipv4Origin($0) : .ipv6Origin($0) }
            let batch = try await client.execute(commands) { command, response in
                ObservedReply(command: command, response: response)
            }
            // CHANGE: Each payload echoes the actual wire command to detect cross-window FIFO errors.
            let wire = asns.map { ($0.isMultiple(of: 2) ? "!gAS" : "!6AS") + String($0) }
            #expect(batch.selectedSources == ["DEFAULT", "ALT"])
            #expect(batch.values.map(\.command) == commands)
            #expect(
                batch.values.map(\.response)
                    == wire.map { .success(payload: $0, announcedByteCount: $0.utf8.count + 1) })
            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(server.commands.snapshot() == ["!!", "!n irrresolve", "!s-lc", "!sDEFAULT,ALT"] + wire + ["!q"])
        }
    }

    @Test("AS-LAB origin queries preserve ASN attribution and match the independent per-origin oracle")
    func labOriginsMatchFrozenExpectedResults() async throws {
        // CHANGE: Compare typed results to the independent per-origin oracle; raw stdout is a CLI contract.
        let rows = try JSONDecoder().decode([FixtureOrigin].self, from: ASLabFixture.expected("by-origin.json"))
        let asns = rows.map { AutonomousSystemNumber($0.asn) }
        try await withServer(.labOrigins) { server in
            let client = IRRdOriginRouteClient(
                configuration: IRRdSessionConfiguration(
                    host: "127.0.0.1", port: server.port, sources: ["LABA"], queryTimeout: .seconds(2)))
            let v4 = try await client.ipv4Routes(for: asns)
            let v6 = try await client.ipv6Routes(for: asns)
            #expect(v4.map(\.asn) == asns)
            #expect(v6.map(\.asn) == asns)
            #expect(v4.map { $0.prefixes.map(\.description) } == rows.map(\.ipv4))
            #expect(v6.map { $0.prefixes.map(\.description) } == rows.map(\.ipv6))
        }
    }

    @Test("pipelines direct-AS queries and associates framed responses FIFO")
    func pipelinesQueriesAndAssociatesResponsesFIFO() async throws {
        let server = try await FakeIRRdServer.start(behavior: .explicitSourcesAndThreeRoutes)

        do {
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1",
                port: server.port,
                sources: ["TEST", "ALT"],
                connectTimeout: .seconds(2),
                queryTimeout: .seconds(2)
            )
            let client = IRRdOriginRouteClient(configuration: configuration)

            let results: [ASOriginIPv4Routes] = try await client.ipv4Routes(for: [
                AutonomousSystemNumber(701),
                AutonomousSystemNumber(64_500),
                AutonomousSystemNumber(64_496),
            ])

            try #require(results.count == 3)
            #expect(
                results.map(\.asn) == [
                    AutonomousSystemNumber(701),
                    AutonomousSystemNumber(64_500),
                    AutonomousSystemNumber(64_496),
                ])
            #expect(
                results[0].prefixes.map(\.description) == [
                    "10.0.0.0/8",
                    "203.0.113.0/24",
                ])
            #expect(results[1].prefixes.isEmpty)
            // Keep both the covering route and its more-specific while removing the exact duplicate.
            #expect(
                results[2].prefixes.map(\.description) == [
                    "192.0.2.0/24",
                    "192.0.2.128/25",
                ])
            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(
                server.commands.snapshot() == [
                    "!!",
                    "!n asroutes",
                    "!s-lc",
                    "!sTEST,ALT",
                    "!gAS701",
                    "!gAS64500",
                    "!gAS64496",
                    "!q",
                ])

            try await server.shutdown()
        } catch {
            await server.shutdownAfterFailure()
            throw error
        }
    }

    @Test("pipelines IPv6 direct-AS queries and associates framed responses FIFO")
    func pipelinesIPv6QueriesAndAssociatesResponsesFIFO() async throws {
        let server = try await FakeIRRdServer.start(behavior: .explicitSourcesAndThreeIPv6Routes)

        do {
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1",
                port: server.port,
                sources: ["TEST", "ALT"],
                connectTimeout: .seconds(2),
                queryTimeout: .seconds(2)
            )
            let client = IRRdOriginRouteClient(configuration: configuration)

            let results: [ASOriginIPv6Routes] = try await client.ipv6Routes(for: [
                AutonomousSystemNumber(701),
                AutonomousSystemNumber(64_500),
                AutonomousSystemNumber(64_496),
            ])

            try #require(results.count == 3)
            #expect(
                results.map(\.asn) == [
                    AutonomousSystemNumber(701),
                    AutonomousSystemNumber(64_500),
                    AutonomousSystemNumber(64_496),
                ])
            #expect(
                results[0].prefixes.map(\.description) == [
                    "2001:db8::/32",
                    "2001:db8:1::/48",
                ])
            #expect(results[1].prefixes.isEmpty)
            // Keep the covering IPv6 route and its more-specific while removing the exact duplicate.
            #expect(
                results[2].prefixes.map(\.description) == [
                    "2001:db8:2::/48",
                    "2001:db8:2:8000::/49",
                ])
            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(
                server.commands.snapshot() == [
                    "!!",
                    "!n asroutes",
                    "!s-lc",
                    "!sTEST,ALT",
                    "!6AS701",
                    "!6AS64500",
                    "!6AS64496",
                    "!q",
                ])

            try await server.shutdown()
        } catch {
            await server.shutdownAfterFailure()
            throw error
        }
    }

    @Test("reasserts the server's discovered source order when no sources are configured")
    func reassertsDiscoveredSources() async throws {
        let server = try await FakeIRRdServer.start(behavior: .discoveredSourcesAndSingleRoute)

        do {
            let client = IRRdOriginRouteClient(
                configuration: IRRdSessionConfiguration(
                    host: "127.0.0.1",
                    port: server.port,
                    sources: nil,
                    connectTimeout: .seconds(2),
                    queryTimeout: .seconds(2)
                )
            )

            let results = try await client.ipv4Routes(for: [AutonomousSystemNumber(701)])

            try #require(results.count == 1)
            #expect(results[0].prefixes.map(\.description) == ["198.51.100.0/24"])
            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(
                server.commands.snapshot() == [
                    "!!",
                    "!n asroutes",
                    "!s-lc",
                    "!sDEFAULT,ALT",
                    "!gAS701",
                    "!q",
                ])

            try await server.shutdown()
        } catch {
            await server.shutdownAfterFailure()
            throw error
        }
    }

    @Test("a session accepts cumulative successful payloads exactly at its ceiling")
    func sessionResponseCeilingAcceptsExactTotal() async throws {
        let server = try await FakeIRRdServer.start(behavior: .twoSuccessfulRoutes)
        let sourcePayload = "DEFAULT,ALT"
        let firstRoutePayload = "10.0.0.0/8"
        let secondRoutePayload = "192.0.2.0/24"
        let exactBytes =
            sourcePayload.utf8.count + 1
            + firstRoutePayload.utf8.count + 1
            + secondRoutePayload.utf8.count + 1

        do {
            let client = IRRdOriginRouteClient(
                configuration: IRRdSessionConfiguration(
                    host: "127.0.0.1",
                    port: server.port,
                    connectTimeout: .seconds(2),
                    queryTimeout: .seconds(2),
                    maximumSessionResponseBytes: exactBytes
                )
            )

            let results = try await client.ipv4Routes(for: [
                AutonomousSystemNumber(701),
                AutonomousSystemNumber(64_500),
            ])

            #expect(
                results.map(\.prefixes).map { $0.map(\.description) } == [
                    [firstRoutePayload],
                    [secondRoutePayload],
                ])
            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(server.commands.snapshot().last == "!q")

            try await server.shutdown()
        } catch {
            await server.shutdownAfterFailure()
            throw error
        }
    }

    @Test("the session ceiling counts every successful payload and rejects the whole lookup")
    func sessionResponseCeilingRejectsCumulativePayloads() async throws {
        let server = try await FakeIRRdServer.start(behavior: .twoSuccessfulRoutes)
        let sourcePayload = "DEFAULT,ALT"
        let firstRoutePayload = "10.0.0.0/8"
        let secondRoutePayload = "192.0.2.0/24"
        // Set the ceiling to exactly the two route payloads; rejection therefore proves
        // that the preceding successful source-discovery payload participates in the same budget.
        let routeOnlyBytes =
            firstRoutePayload.utf8.count + 1
            + secondRoutePayload.utf8.count + 1
        let accumulatedBytes = sourcePayload.utf8.count + 1 + routeOnlyBytes

        do {
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1",
                port: server.port,
                connectTimeout: .seconds(2),
                queryTimeout: .seconds(2),
                maximumSessionResponseBytes: routeOnlyBytes
            )
            let client = IRRdOriginRouteClient(configuration: configuration)
            await #expect(
                throws: IRRdOriginRouteClientError.sessionResponseTooLarge(
                    limit: routeOnlyBytes, accumulated: accumulatedBytes)
            ) {
                try await client.ipv4Routes(for: [AutonomousSystemNumber(701), AutonomousSystemNumber(64_500)])
            }

            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(
                server.commands.snapshot() == [
                    "!!",
                    "!n asroutes",
                    "!s-lc",
                    "!sDEFAULT,ALT",
                    "!gAS701",
                    "!gAS64500",
                ]
            )

            try await server.shutdown()
        } catch {
            await server.shutdownAfterFailure()
            throw error
        }
    }

    @Test("partial-frame byte drips cannot evade the response deadline")
    func queryTimeoutClosesSlowDripConnection() async throws {
        let server = try await FakeIRRdServer.start(behavior: .slowDripRoute)

        do {
            let client = IRRdOriginRouteClient(
                configuration: IRRdSessionConfiguration(
                    host: "127.0.0.1",
                    port: server.port,
                    connectTimeout: .seconds(2),
                    // Leave enough wall-clock margin for a contended shared runner. The
                    // 1,000-byte, 40 ms drip still needs roughly 40 seconds to complete its frame.
                    queryTimeout: .seconds(2)
                )
            )

            do {
                _ = try await client.ipv4Routes(for: [AutonomousSystemNumber(701)])
                Issue.record("Expected the stalled route query to time out")
            } catch let error as IRRdOriginRouteClientError {
                #expect(error == .timeout(operation: "response"))
            } catch {
                Issue.record("Expected a typed query timeout, received \(error)")
            }

            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(
                server.commands.snapshot() == [
                    "!!",
                    "!n asroutes",
                    "!s-lc",
                    "!sDEFAULT,ALT",
                    "!gAS701",
                ])

            try await server.shutdown()
        } catch {
            await server.shutdownAfterFailure()
            throw error
        }
    }

    @Test("task cancellation closes an in-flight query connection")
    func cancellationClosesConnection() async throws {
        let server = try await FakeIRRdServer.start(behavior: .stalledRoute)

        do {
            let client = IRRdOriginRouteClient(
                configuration: IRRdSessionConfiguration(
                    host: "127.0.0.1",
                    port: server.port,
                    connectTimeout: .seconds(2),
                    queryTimeout: .seconds(2)
                )
            )
            let query = Task {
                try await client.ipv4Routes(for: [AutonomousSystemNumber(701)])
            }

            try #require(await server.routeReceived.wait(timeout: .seconds(1)))
            query.cancel()

            do {
                _ = try await query.value
                Issue.record("Expected cancellation to end the in-flight query")
            } catch is CancellationError {
                // Expected.
            } catch {
                Issue.record("Expected CancellationError, received \(error)")
            }

            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(
                server.commands.snapshot() == [
                    "!!",
                    "!n asroutes",
                    "!s-lc",
                    "!sDEFAULT,ALT",
                    "!gAS701",
                ])

            try await server.shutdown()
        } catch {
            await server.shutdownAfterFailure()
            throw error
        }
    }

    @Test("a later server failure does not return an earlier ASN's partial result")
    func laterFailureDoesNotReturnPartialResults() async throws {
        let server = try await FakeIRRdServer.start(behavior: .partialResultThenFailure)

        do {
            let configuration = IRRdSessionConfiguration(
                host: "127.0.0.1",
                port: server.port,
                connectTimeout: .seconds(2),
                queryTimeout: .seconds(2)
            )
            let client = IRRdOriginRouteClient(configuration: configuration)
            await #expect(throws: IRRdOriginRouteClientError.serverFailure("synthetic second-query failure")) {
                try await client.ipv4Routes(for: [AutonomousSystemNumber(701), AutonomousSystemNumber(64_500)])
            }

            #expect(await server.connectionClosed.wait(timeout: .seconds(1)))
            #expect(
                server.commands.snapshot() == [
                    "!!",
                    "!n asroutes",
                    "!s-lc",
                    "!sDEFAULT,ALT",
                    "!gAS701",
                    "!gAS64500",
                ])

            try await server.shutdown()
        } catch {
            await server.shutdownAfterFailure()
            throw error
        }
    }
}

extension FakeIRRdServer {
    fileprivate func transport(sources: [String]? = nil) -> IRRdSessionClient {
        IRRdSessionClient(
            configuration: IRRdSessionConfiguration(
                host: "127.0.0.1", port: port, sources: sources, connectTimeout: .seconds(2), queryTimeout: .seconds(2)
            ), clientID: "irrresolve")
    }
}

private struct ObservedReply: Sendable {
    let command: IRRdCommand
    let response: IRRdResponse
}

private enum FixtureError: Error {
    case rejectedPayload
}

private struct FixtureOrigin: Decodable {
    let asn: UInt32
    let ipv4: [String]
    let ipv6: [String]
}
