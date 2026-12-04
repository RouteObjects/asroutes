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

/// A single IRRd set-key operand safe to interpolate into a compact command.
///
/// This type enforces a bounded wire token, **not** an RPSL object class or its full
/// naming rules. Clients that distinguish AS-sets and route-sets must validate that
/// distinction before querying. ASCII case is folded to uppercase.
public struct IRRdSetKey: Hashable, Sendable {
    /// The uppercase key as sent on the wire.
    public let value: String

    /// Rejects unbounded tokens, empty components, command delimiters, and control bytes.
    public init?(_ text: String) {
        guard (1...255).contains(text.utf8.count) else { return nil }
        let components = text.split(separator: ":", omittingEmptySubsequences: false)
        guard
            components.allSatisfy({ component in
                guard let first = component.utf8.first, isLetter(first),
                    let last = component.utf8.last, isAlphaNumeric(last)
                else { return false }
                return component.utf8.allSatisfy { isAlphaNumeric($0) || $0 == 45 || $0 == 95 }
            })
        else { return nil }
        self.value = text.uppercased()
    }
}

/// An IRRd data request. Control commands, raw command strings and arbitrary modifiers
/// are intentionally not representable.
public enum IRRdCommand: Hashable, Sendable {
    /// IPv4 prefixes for one numeric origin ASN.
    case ipv4Origin(UInt32)
    /// IPv6 prefixes for one numeric origin ASN.
    case ipv6Origin(UInt32)
    /// Server-recursive members of a named set. The answer depends on the set's class.
    case recursiveMembers(IRRdSetKey)

    var line: String {
        switch self {
        case .ipv4Origin(let number): "!gAS\(number)\n"
        case .ipv6Origin(let number): "!6AS\(number)\n"
        case .recursiveMembers(let key): "!i\(key.value),1\n"
        }
    }
}

/// One successfully completed batch of queries and the sources used for that session.
public struct IRRdBatchResult<Value: Sendable>: Sendable {
    /// Effective source priority after the server acknowledged selection. Empty if no
    /// session was opened. These source names are not per-result provenance.
    public let selectedSources: [String]
    /// One transformed result per input command, in order (including repeated commands).
    public let values: [Value]
}

private func isLetter(_ byte: UInt8) -> Bool {
    (65...90).contains(byte) || (97...122).contains(byte)
}

private func isAlphaNumeric(_ byte: UInt8) -> Bool {
    isLetter(byte) || (48...57).contains(byte)
}

func isValidClientID(_ value: String) -> Bool {
    (1...64).contains(value.utf8.count)
        && value.utf8.allSatisfy { isAlphaNumeric($0) || $0 == 45 || $0 == 46 || $0 == 95 }
}
