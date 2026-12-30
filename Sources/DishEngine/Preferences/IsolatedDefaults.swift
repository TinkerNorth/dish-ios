// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

package extension UserDefaults {
    /// The defaults kept under `suite`, apart from the app's own, for the
    /// stores a container fills in by itself and for the previews. A suite
    /// the system refuses to open (the app's own identifier, the global
    /// domain) yields plain defaults, so the caller always has somewhere to
    /// write.
    static func isolated(suite: String) -> UserDefaults {
        UserDefaults(suiteName: suite) ?? UserDefaults()
    }
}
