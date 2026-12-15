// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The device the app runs on, as the scene reads it once.
enum DeviceIdiom: Equatable {
    case phone
    case pad
}

/// Which way the app may turn. The scene turns the window to it.
enum ScreenOrientation: Equatable {
    case portrait
    case landscape
    /// Portrait and both landscape orientations (iPhone Info.plist mask).
    case allButUpsideDown
    /// Any of the four: whichever way the device is held (iPad Info.plist mask).
    case any
}

/// Both iPhone and iPad follow the device freely across every screen (D-80):
/// iPhone unlocks portrait and both landscape orientations so horizontal
/// controllers and desk stands rotate naturally on Shell, Setup, Pairing,
/// Settings, and Play; iPad turns all four ways.
func screenOrientation(for _: Cover?, idiom: DeviceIdiom) -> ScreenOrientation {
    switch idiom {
    case .phone: .allButUpsideDown
    case .pad: .any
    }
}
