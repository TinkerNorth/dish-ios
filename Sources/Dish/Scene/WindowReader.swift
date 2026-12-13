// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// A window's room along one way, as SwiftUI's size class gives it.
enum SizeClass: Equatable {
    case compact
    case regular
}

/// Whether a window is on its side: an iPad's window can stand either way
/// on any screen, and its size classes are regular both ways in each.
enum WindowShape: Equatable {
    case portrait
    case landscape
}

/// The window as the scene reads it at its root: the size class across and
/// down, its orientation shape, and its width/height in points. A page lays
/// out from these, never from SwiftUI's own (ViewPurityTests, V13).
struct WindowFacts: Equatable {
    let width: SizeClass
    let height: SizeClass
    let shape: WindowShape
    let widthPoints: CGFloat
    let heightPoints: CGFloat

    init(
        width: SizeClass,
        height: SizeClass,
        shape: WindowShape,
        widthPoints: CGFloat? = nil,
        heightPoints: CGFloat? = nil
    ) {
        let fallback = Self.defaultSize(width: width, height: height, shape: shape)
        self.width = width
        self.height = height
        self.shape = shape
        self.widthPoints = widthPoints ?? fallback.width
        self.heightPoints = heightPoints ?? fallback.height
    }

    private static func defaultSize(width: SizeClass, height: SizeClass, shape: WindowShape) -> CGSize {
        switch (width, height, shape) {
        case (.regular, .regular, .landscape): CGSize(width: 1194, height: 834)
        case (.regular, .regular, .portrait): CGSize(width: 834, height: 1194)
        case (.regular, .compact, .landscape): CGSize(width: 932, height: 430)
        case (_, _, .landscape): CGSize(width: 852, height: 393)
        case (_, _, .portrait): CGSize(width: 393, height: 852)
        }
    }

    /// An iPhone held upright: the window before the scene has read it.
    static let phone = WindowFacts(width: .compact, height: .regular, shape: .portrait, widthPoints: 393, heightPoints: 852)
}

/// A class SwiftUI has not given yet is the phone's.
func sizeClass(_ sizeClass: UserInterfaceSizeClass?) -> SizeClass {
    switch sizeClass {
    case .regular: .regular
    case .compact, nil: .compact
    @unknown default: .compact
    }
}

/// Wider than tall is on its side; a square window is not.
func windowShape(_ size: CGSize) -> WindowShape {
    let onItsSide = size.width > size.height
    return onItsSide ? .landscape : .portrait
}

func windowFacts(
    width: UserInterfaceSizeClass?,
    height: UserInterfaceSizeClass?,
    shape: WindowShape,
    size: CGSize? = nil
) -> WindowFacts {
    WindowFacts(
        width: sizeClass(width),
        height: sizeClass(height),
        shape: shape,
        widthPoints: size?.width,
        heightPoints: size?.height
    )
}

/// The scene's reader of the window, at its root: the one place the size
/// classes are read and the window is measured, handed down as
/// `windowFacts` to every page, cover and sheet under it.
struct WindowReader: ViewModifier {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @State private var size = CGSize(width: 393, height: 852)

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self, of: \.size, action: { size = $0 })
            .environment(\.windowFacts, windowFacts(width: width, height: height, shape: windowShape(size), size: size))
    }
}
