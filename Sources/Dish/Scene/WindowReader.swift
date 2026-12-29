// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import DishTokens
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

/// D-80 horizontal window width class evaluated from actual window points.
enum WidthClass: Int, Equatable, Comparable {
    /// `< 600 pt` (`< DishLayout.windowMedium`)
    case compact = 0
    /// `600 ..< 840 pt` (`windowMedium ..< windowExpanded`)
    case medium = 1
    /// `840 ..< 1200 pt` (`windowExpanded ..< windowLarge`)
    case expanded = 2
    /// `1200 ..< 1600 pt` (`windowLarge ..< windowXlarge`)
    case large = 3
    /// `>= 1600 pt` (`>= windowXlarge`)
    case xlarge = 4

    static func < (lhs: WidthClass, rhs: WidthClass) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// D-80 vertical window height class evaluated from actual window points and
/// `verticalSizeClass`.
enum HeightClass: Int, Equatable, Comparable {
    /// `< 480 pt` (`< DishLayout.windowHeightCompact`) or `verticalSizeClass == .compact`
    case compact = 0
    /// `480 ..< 900 pt` (`windowHeightCompact ..< windowHeightMedium`)
    case medium = 1
    /// `>= 900 pt` (`>= windowHeightMedium`)
    case expanded = 2

    static func < (lhs: HeightClass, rhs: HeightClass) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// The window as the scene reads it at its root: SwiftUI's size classes,
/// orientation shape, safe-area content dimensions in points, safe insets,
/// and D-80 2D `WidthClass × HeightClass`. A page lays out from these,
/// never from SwiftUI's own size classes (ViewPurityTests, V13).
struct WindowFacts: Equatable {
    let width: SizeClass
    let height: SizeClass
    let shape: WindowShape
    let widthPoints: CGFloat
    let heightPoints: CGFloat
    let safeAreaInsets: EdgeInsets

    init(
        width: SizeClass,
        height: SizeClass,
        shape: WindowShape,
        widthPoints: CGFloat? = nil,
        heightPoints: CGFloat? = nil,
        safeAreaInsets: EdgeInsets = EdgeInsets()
    ) {
        let fallback = Self.defaultSize(width: width, height: height, shape: shape)
        self.width = width
        self.height = height
        self.shape = shape
        self.widthPoints = widthPoints ?? fallback.width
        self.heightPoints = heightPoints ?? fallback.height
        self.safeAreaInsets = safeAreaInsets
    }

    var size: CGSize {
        CGSize(width: widthPoints, height: heightPoints)
    }

    var totalWidthPoints: CGFloat {
        widthPoints + safeAreaInsets.leading + safeAreaInsets.trailing
    }

    var totalHeightPoints: CGFloat {
        heightPoints + safeAreaInsets.top + safeAreaInsets.bottom
    }

    var widthClass: WidthClass {
        windowWidthClass(totalWidthPoints)
    }

    var heightClass: HeightClass {
        windowHeightClass(totalHeightPoints, verticalSizeClass: height)
    }

    var isCompactHeight: Bool {
        heightClass == .compact
    }

    /// D-80 page inset: `24 pt` (`pageInsetMedium`) on medium+ widths, `16 pt` on compact.
    var pageInset: CGFloat {
        widthClass >= .medium ? DishSpace.pageMedium : DishSpace.page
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

func windowWidthClass(_ widthPoints: CGFloat) -> WidthClass {
    if widthPoints < DishLayout.windowMedium {
        return .compact
    }
    if widthPoints < DishLayout.windowExpanded {
        return .medium
    }
    if widthPoints < DishLayout.windowLarge {
        return .expanded
    }
    if widthPoints < DishLayout.windowXlarge {
        return .large
    }
    return .xlarge
}

func windowHeightClass(_ heightPoints: CGFloat, verticalSizeClass: SizeClass = .regular) -> HeightClass {
    if verticalSizeClass == .compact || heightPoints < DishLayout.windowHeightCompact {
        return .compact
    }
    if heightPoints < DishLayout.windowHeightMedium {
        return .medium
    }
    return .expanded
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
    size: CGSize? = nil,
    safeAreaInsets: EdgeInsets = EdgeInsets()
) -> WindowFacts {
    WindowFacts(
        width: sizeClass(width),
        height: sizeClass(height),
        shape: shape,
        widthPoints: size?.width,
        heightPoints: size?.height,
        safeAreaInsets: safeAreaInsets
    )
}

private struct WindowGeometry: Equatable {
    let size: CGSize
    let safeAreaInsets: EdgeInsets
}

/// The scene's reader of the window, at its root: the one place the size
/// classes are read and the window is measured, handed down as
/// `windowFacts` to every page, cover and sheet under it.
struct WindowReader: ViewModifier {
    var onWindowChanged: (@MainActor (WindowFacts) -> Void)?
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.verticalSizeClass) private var height
    @State private var geometry = WindowGeometry(size: CGSize(width: 393, height: 852), safeAreaInsets: EdgeInsets())

    func body(content: Content) -> some View {
        let totalSize = CGSize(
            width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
            height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
        )
        let resolved = windowFacts(
            width: width,
            height: height,
            shape: windowShape(totalSize),
            size: geometry.size,
            safeAreaInsets: geometry.safeAreaInsets
        )
        content
            .onGeometryChange(for: WindowGeometry.self) { proxy in
                WindowGeometry(size: proxy.size, safeAreaInsets: proxy.safeAreaInsets)
            } action: {
                geometry = $0
            }
            .onChange(of: resolved, initial: true) { _, next in
                onWindowChanged?(next)
            }
            .environment(\.windowFacts, resolved)
    }
}
