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
import Testing

@Suite("Public compact IRRd transport inputs")
struct IRRdCommandTests {
    @Test
    func normalizesASCIICaseWithoutChoosingTheSetClass() throws {
        let key = try #require(IRRdSetKey("as64496:rs-TEST_key"))
        #expect(key.value == "AS64496:RS-TEST_KEY")
        #expect(key == IRRdSetKey("AS64496:RS-TEST_KEY"))
        #expect(IRRdSetKey(String(repeating: "A", count: 255)) != nil)
    }

    @Test(arguments: [
        "", ":AS-LAB", "AS-LAB:", "AS-LAB::RS-X", "!iAS-LAB", "AS-LAB,1",
        "AS-LAB\r\n!q", "AS-LAB^+", "AS LÄB", "AS-ＬＡＢ", String(repeating: "A", count: 256),
    ])
    func rejectsInvalidWireKeys(_ key: String) {
        #expect(IRRdSetKey(key) == nil)
    }

    @Test(arguments: ["", "two words", "client\n!q", "mé", String(repeating: "A", count: 65)])
    func validatesClientIdentityBeforeAnEmptyBatch(_ clientID: String) async {
        let client = IRRdSessionClient(clientID: clientID)
        do {
            _ = try await client.execute([]) { _, _ in 0 }
            Issue.record("An invalid client ID should fail even when there are no commands")
        } catch IRRdSessionError.invalidConfiguration {
            // Invalid input must not become a connection failure.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test
    func emptyBatchHasNoNegotiatedSourcesOrResults() async throws {
        let client = IRRdSessionClient(
            configuration: .init(host: "127.0.0.1", port: 1, sources: ["LABA"]),
            clientID: "irrresolve"
        )
        let batch = try await client.execute([]) { _, _ in 1 }
        #expect(batch.selectedSources.isEmpty)
        #expect(batch.values.isEmpty)
    }
}
