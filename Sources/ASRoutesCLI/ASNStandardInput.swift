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

enum ASNStandardInput {
    enum Failure: Error, Equatable, CustomStringConvertible {
        case invalidASN(line: Int)
        case tooManyBytes(limit: Int, line: Int)
        case tooManyRecords(limit: Int, line: Int)

        var description: String {
            switch self {
            case .invalidASN(let line):
                "stdin line \(line): expected one canonical ASN, such as 701 or AS701."
            case .tooManyBytes(let limit, let line):
                "stdin line \(line): input exceeds the \(limit)-byte limit."
            case .tooManyRecords(let limit, let line):
                "stdin line \(line): input exceeds the \(limit)-record limit."
            }
        }
    }

    static func read(from handle: FileHandle) throws -> [AutonomousSystemNumber] {
        try read { try handle.read(upToCount: $0) }
    }

    static func read(
        maximumBytes: Int = 4 * 1024 * 1024,
        maximumRecords: Int = 100_000,
        readChunk: (Int) throws -> Data?
    ) throws -> [AutonomousSystemNumber] {
        var result: [AutonomousSystemNumber] = []
        var seen: Set<AutonomousSystemNumber> = []
        var consumed = 0
        var lineNumber = 1
        var line: [UInt8] = []
        var pendingCR = false

        func finishLine() throws {
            // Only accepted canonical spellings ever become values. Don't echo arbitrary input in errors.
            guard let asn = ASNOperandParser.parseCanonicalOperand(String(decoding: line, as: UTF8.self)) else {
                throw Failure.invalidASN(line: lineNumber)
            }
            if seen.insert(asn).inserted { result.append(asn) }
            line.removeAll(keepingCapacity: true)
            lineNumber += 1
            pendingCR = false
        }

        while true {
            try Task.checkCancellation()
            // At the byte ceiling, probe just one more byte to distinguish EOF from overflow.
            let count = min(16 * 1024 - 1, maximumBytes - consumed) + 1
            guard let chunk = try readChunk(count), !chunk.isEmpty else { break }
            for byte in chunk {
                guard consumed < maximumBytes else { throw Failure.tooManyBytes(limit: maximumBytes, line: lineNumber) }
                consumed += 1
                guard lineNumber <= maximumRecords else {
                    throw Failure.tooManyRecords(limit: maximumRecords, line: lineNumber)
                }

                // CHANGE: Frame bytes before parsing so CRLF may straddle reads, lone CR is not
                // whitespace, and a producer cannot force an unbounded allocation for a single line.
                if byte == 0x0A {
                    try finishLine()
                } else if pendingCR {
                    throw Failure.invalidASN(line: lineNumber)
                } else if byte == 0x0D {
                    pendingCR = true
                } else {
                    // UInt32.max is ten digits; the optional uppercase AS adds two bytes.
                    guard byte < 0x80, line.count < 12 else { throw Failure.invalidASN(line: lineNumber) }
                    line.append(byte)
                }
            }
        }
        try Task.checkCancellation()
        guard !pendingCR else { throw Failure.invalidASN(line: lineNumber) }
        if !line.isEmpty { try finishLine() }
        return result
    }
}
