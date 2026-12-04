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

// CHANGE: These consumer tests use only the public library import, not @testable or the CLI.
@Test func typedOriginQueriesAreAvailableWithOnlyTheIRRdClientImport() async throws {
    let configuration = IRRdSessionConfiguration(
        host: "irr.example",
        port: 4343,
        sources: ["LAB"],
        connectTimeout: .seconds(3),
        queryTimeout: .seconds(7),
        maximumResponseBytes: 1024,
        maximumSessionResponseBytes: 4096
    )
    let client = IRRdOriginRouteClient(configuration: configuration)
    #expect(client.configuration == configuration)
    let ipv4: [ASOriginIPv4Routes] = try await client.ipv4Routes(for: [])
    let ipv6: [ASOriginIPv6Routes] = try await client.ipv6Routes(for: [])
    #expect(ipv4.isEmpty)
    #expect(ipv6.isEmpty)
}

@Test func originAndSessionAPIsUseTheSamePublicConfiguration() async throws {
    let origin = IRRdOriginRouteClient(configuration: .init(host: "irr.example", sources: ["LAB"]))
    let session = IRRdSessionClient(configuration: origin.configuration, clientID: "test")
    #expect(session.configuration == origin.configuration)
    let batch: IRRdBatchResult<IRRdResponse> = try await session.execute([]) { _, response in response }
    #expect(batch.values.isEmpty)
}
