// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

// Only a single streaming destination can own the compact mouse shortcut.
// Named per-PC commands stay in the expanded list and controls sheet.
import DishSharedUI

struct SessionQuickControls {
    let summary: String
    private(set) var mouse: (id: String, title: String)?
    private(set) var dimTitle: String?
    private(set) var reconnectTitle: String?
    private(set) var reconnectId: String?

    init(_ state: SessionBarState) {
        switch state {
        case let .streaming(name, line, _, dim, pointer, id):
            summary = [name, line].joined(separator: lineSeparator)
            mouse = pointer.map { (id, $0) }
            dimTitle = dim
        case let .problem(name, line, reconnect, id):
            summary = [name, line].joined(separator: lineSeparator)
            reconnectTitle = reconnect
            reconnectId = id
        case let .reconnecting(name, line):
            summary = [name, line].joined(separator: lineSeparator)
        case let .multi(multi):
            summary = [multi.title, multi.line].joined(separator: lineSeparator)
            reconnectTitle = multi.reconnectAllTitle
            dimTitle = multi.dimTitle
        }
    }
}
