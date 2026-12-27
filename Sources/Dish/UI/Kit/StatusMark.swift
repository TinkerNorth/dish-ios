// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// What stands beside a status line: a filled dot, a hollow ring, a warning
/// triangle, an error cross, or the smallest spinner of something under way.
enum StatusMark: Equatable {
    case dot(Color)
    case ring(Color)
    case triangle(Color)
    case cross(Color)
    case busy
}

/// The mark drawn beside a card or row status line.
struct StatusMarkView: View {
    let mark: StatusMark

    var body: some View {
        switch mark {
        case let .dot(color):
            StatusDot(color: color)
        case let .ring(color):
            Circle()
                .strokeBorder(color, lineWidth: DishSize.ringStroke)
                .frame(width: DishSize.statusDot, height: DishSize.statusDot)
        case let .triangle(color):
            Image(systemName: DishSymbol.warning)
                .font(DishFont.caption)
                .foregroundStyle(color)
                .frame(width: DishSize.statusMarkGlyph, height: DishSize.statusMarkGlyph)
        case let .cross(color):
            Image(systemName: DishSymbol.statusCross)
                .font(DishFont.caption)
                .foregroundStyle(color)
                .frame(width: DishSize.statusMarkGlyph, height: DishSize.statusMarkGlyph)
        case .busy:
            ProgressView().controlSize(.mini)
        }
    }
}
