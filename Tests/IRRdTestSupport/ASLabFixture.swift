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

package enum ASLabFixture {
    // CHANGE: Both suites read the same independent oracle from the test-support resource bundle.
    package static func expected(_ filename: String) throws -> Data {
        guard let directory = Bundle.module.url(forResource: "AS-LAB", withExtension: nil) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "AS-LAB"])
        }
        return try Data(contentsOf: directory.appendingPathComponent("expected").appendingPathComponent(filename))
    }
}
