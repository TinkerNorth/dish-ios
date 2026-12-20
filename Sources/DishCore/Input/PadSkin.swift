// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The 5 canonical on-screen controller skins (D-73):
/// `Xbox`, `Xbox 360`, `PlayStation` (DualShock 4 with lightbar),
/// `DualSense` (with lightbar and DualSense mic-mute button), and `Switch`.
public enum PadSkin: String, CaseIterable, Codable, Hashable, Sendable {
    case xbox
    case xbox360
    case playStation
    case dualSense
    case switchPro

    public init(emulatedPad: EmulatedPad) {
        switch emulatedPad {
        case .xboxWireless: self = .xbox
        case .dualShock4: self = .playStation
        case .dualSense, .dualSenseEdge: self = .dualSense
        case .switchPro: self = .switchPro
        }
    }

    public var hasLightbar: Bool {
        self == .playStation || self == .dualSense
    }

    public var hasMicMuteButton: Bool {
        self == .dualSense
    }

    public var hasTouchpad: Bool {
        self == .playStation || self == .dualSense
    }
}

/// Independent orientation slots for PadArrange persistence (D-73).
public enum PadArrangeOrientation: String, CaseIterable, Codable, Hashable, Sendable {
    case landscape
    case upright
}

/// Individually arrangeable control clusters on the on-screen gamepad.
public enum PadCluster: String, CaseIterable, Codable, Hashable, Sendable {
    case leftStick
    case leftClickStick
    case dpad
    case rightStick
    case rightClickStick
    case faceButtons
    case shoulders
    case triggers
    case trackpad
    case centerButtons

    /// Clusters the player may show or hide in PadArrange.
    public var isOptional: Bool {
        switch self {
        case .leftClickStick, .rightClickStick, .trackpad, .centerButtons: true
        case .leftStick, .dpad, .rightStick, .faceButtons, .shoulders, .triggers: false
        }
    }
}

/// Per-cluster geometry customization for PadArrange (offsets in points,
/// scale clamped to ergonomic bounds `0.75 ... 1.35`, visibility flag).
public struct PadClusterLayout: Codable, Equatable, Sendable {
    public var offsetX: Double
    public var offsetY: Double
    public var scale: Double
    public var visible: Bool

    public static let `default` = PadClusterLayout(offsetX: 0, offsetY: 0, scale: 1.0, visible: true)
    public static let minScale = 0.75
    public static let maxScale = 1.35
    public static let maxOffset = 120.0

    public init(offsetX: Double = 0, offsetY: Double = 0, scale: Double = 1.0, visible: Bool = true) {
        self.offsetX = max(-Self.maxOffset, min(Self.maxOffset, offsetX))
        self.offsetY = max(-Self.maxOffset, min(Self.maxOffset, offsetY))
        self.scale = max(Self.minScale, min(Self.maxScale, scale))
        self.visible = visible
    }
}

/// Complete PadArrange configuration for one `(skin, orientation)` pair.
public struct PadSkinArrangement: Codable, Equatable, Sendable {
    public var clusters: [PadCluster: PadClusterLayout]

    public static let `default` = PadSkinArrangement(clusters: [:])

    public init(clusters: [PadCluster: PadClusterLayout] = [:]) {
        self.clusters = clusters
    }

    public func layout(for cluster: PadCluster) -> PadClusterLayout {
        clusters[cluster] ?? .default
    }

    public func updating(_ cluster: PadCluster, _ transform: (inout PadClusterLayout) -> Void) -> PadSkinArrangement {
        let before = clusters[cluster] ?? .default
        var entry = before
        transform(&entry)
        entry = PadClusterLayout(offsetX: entry.offsetX, offsetY: entry.offsetY, scale: entry.scale, visible: entry.visible)
        guard entry != before else { return self }
        var next = self
        next.clusters[cluster] = entry
        return next
    }
}
