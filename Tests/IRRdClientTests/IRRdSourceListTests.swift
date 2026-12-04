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

import Testing

@testable import IRRdClient

@Suite("IRRd source selection")
struct IRRdSourceListTests {
    @Test("configured source names are normalized and exact-deduplicated")
    func normalizesConfiguredSources() throws {
        #expect(
            try IRRdSourceList.normalizeConfigured([" radb ", "RIPE-NONAUTH", "RADB"])
                == ["RADB", "RIPE-NONAUTH"]
        )
    }

    @Test("configured source names use IRRd's protocol-safe grammar")
    func rejectsUnsafeConfiguredSources() {
        let invalidLists = [
            [String](),
            ["A"],
            ["-RADB"],
            ["RADB-"],
            ["RAD B"],
            ["RADB\tALT"],
            ["RADB\n!q"],
            ["RÁDB"],
        ]

        for sources in invalidLists {
            #expect(throws: IRRdSessionError.self) {
                try IRRdSourceList.normalizeConfigured(sources)
            }
        }
    }

    @Test("server-discovered source names cannot inject a follow-up command")
    func rejectsUnsafeDiscoveredSources() {
        #expect(
            throws: IRRdSessionError.protocolViolation(
                "!s-lc returned a malformed source list"
            )
        ) {
            try IRRdSourceList.parseDiscovered("DEFAULT,ALT\n!q")
        }
    }
}
