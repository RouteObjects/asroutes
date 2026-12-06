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
import Testing

@testable import ASRoutesCLI

@Suite("bounded ASN stdin")
struct ASNStandardInputTests {
    /// Reads scheduled chunks without making assumptions about an OS pipe's boundaries.
    private func parse(
        _ chunks: [Data], bytes: Int = 4 * 1024 * 1024, records: Int = 100_000
    ) throws -> [UInt32] {
        var iterator = chunks.makeIterator()
        return try ASNStandardInput.read(maximumBytes: bytes, maximumRecords: records) { _ in iterator.next() }.map(
            \.rawValue)
    }

    @Test
    func everySplitPreservesLinesAndFirstSeenOrder() throws {
        let input = Data("AS42\r\n7\n42\nAS4294967295\r\n0".utf8)
        for split in 0...input.count {
            let chunks = [Data(input.prefix(split)), Data(input.dropFirst(split))].filter { !$0.isEmpty }
            #expect(try parse(chunks) == [42, 7, .max, 0])
        }
        #expect(try parse(input.map { Data([$0]) }) == [42, 7, .max, 0])
        #expect(try parse([]).isEmpty)
    }

    @Test(arguments: [
        "", " 701", "701 ", "701\t", "AS701 AS702", "+1", "as1", "AS01", "1.1", "4294967296",
        "AS-SET", "1\r2", "1\r\r", "\u{001B}[31m", "AS" + String(repeating: "4", count: 32),
    ])
    func invalidSecondLineIsRejectedWithoutEcho(_ value: String) {
        #expect(throws: ASNStandardInput.Failure.invalidASN(line: 2)) {
            try parse([Data("42\n\(value)\n".utf8)])
        }
    }

    @Test
    func rejectsBareCRAtEOFAndInvalidUTF8() {
        for suffix in [Data("AS701\r".utf8), Data([0xFF]), Data("\r\n".utf8)] {
            #expect(throws: ASNStandardInput.Failure.invalidASN(line: 2)) {
                try parse([Data("42\n".utf8), suffix])
            }
        }
    }

    @Test
    func exactByteAndRecordBudgetsIncludeDelimitersAndDuplicates() throws {
        let input = Data("1\r\nAS1\n".utf8)
        #expect(try parse([input], bytes: 7, records: 2) == [1])
        #expect(try parse([Data("1\nAS1".utf8)], bytes: 5, records: 2) == [1])
        #expect(try parse([], bytes: 0, records: 0).isEmpty)
        #expect(throws: ASNStandardInput.Failure.tooManyBytes(limit: 6, line: 2)) {
            try parse([input], bytes: 6)
        }
        #expect(throws: ASNStandardInput.Failure.tooManyRecords(limit: 2, line: 3)) {
            try parse([input, Data("1".utf8)], records: 2)
        }
    }

    @Test
    func limitsRequestedReadSizeAndProbesOneByteAtCeiling() throws {
        var requested: [Int] = []
        let result = try ASNStandardInput.read(maximumBytes: 5) { count in
            requested.append(count)
            return requested.count == 1 ? Data("AS42\n".utf8) : nil
        }
        #expect(requested == [6, 1])
        #expect(result.map(\.rawValue) == [42])
    }

    @Test
    func propagatesReadFailureAfterValidInput() {
        enum ReadError: Error, Equatable { case failed }
        var calls = 0
        #expect(throws: ReadError.failed) {
            try ASNStandardInput.read { _ in
                calls += 1
                if calls == 1 { return Data("AS42\n".utf8) }
                throw ReadError.failed
            }
        }
    }

    @Test
    func noticesCancellationBeforeTheNextRead() async {
        let reading = Task {
            var calls = 0
            return try ASNStandardInput.read { _ in
                calls += 1
                if calls == 1 {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return Data("AS42\n".utf8)
                }
                Issue.record("Read again after cancellation")
                return nil
            }
        }
        await #expect(throws: CancellationError.self) { try await reading.value }
    }
}
