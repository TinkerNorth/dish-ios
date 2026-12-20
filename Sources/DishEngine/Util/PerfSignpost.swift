// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import os

/// Zero-overhead `OSSignposter` wrapper for Instruments profiling of startup
/// phases, `ConnectionHub` rebuilds, and page mappers. Lives in `DishEngine`
/// so `Dish` UI mappers can emit signposts without expanding `Dish`'s allowed
/// system imports.
package enum DishSignpost {
    private static let signposter = OSSignposter(subsystem: "com.tinkernorth.dish", category: "Performance")

    @inline(__always)
    package static func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval(name, id: id)
        defer { signposter.endInterval(name, state) }
        return try body()
    }
}
