// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import UIKit

/// The app delegate UIKit asks which ways the window may turn. `DishScene`
/// reads the device idiom once and gives this delegate its mask immediately
/// (`.allButUpsideDown` on iPhone, `.all` on iPad); before the scene attaches,
/// the window's trait idiom answers when available, defaulting to
/// `.allButUpsideDown` so iPhone never locks to portrait.
@MainActor
public final class OrientationLock: NSObject, UIApplicationDelegate {
    private var followedMask: UIInterfaceOrientationMask?

    var mask: UIInterfaceOrientationMask {
        followedMask ?? .allButUpsideDown
    }

    override public init() {
        super.init()
    }

    convenience init(idiom: DeviceIdiom) {
        self.init()
        follow(screenOrientation(for: nil, idiom: idiom))
    }

    public func application(_: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if let followedMask {
            return followedMask
        }
        if let window {
            return initialInterfaceMask(for: deviceIdiom(window.traitCollection.userInterfaceIdiom))
        }
        return .allButUpsideDown
    }

    /// Answers with `orientation`'s mask from now on.
    func follow(_ orientation: ScreenOrientation) {
        followedMask = interfaceMask(orientation)
    }
}

/// The initial orientation mask for a device before `DishScene` runs.
func initialInterfaceMask(for idiom: DeviceIdiom) -> UIInterfaceOrientationMask {
    interfaceMask(screenOrientation(for: nil, idiom: idiom))
}

/// The window's mask for an orientation.
func interfaceMask(_ orientation: ScreenOrientation) -> UIInterfaceOrientationMask {
    switch orientation {
    case .portrait: .portrait
    case .landscape: .landscape
    case .allButUpsideDown: .allButUpsideDown
    case .any: .all
    }
}

/// The device as Dish lays out for it: an iPad, or an iPhone for every
/// other idiom UIKit names, none of which Dish runs on.
func deviceIdiom(_ idiom: UIUserInterfaceIdiom) -> DeviceIdiom {
    switch idiom {
    case .pad: .pad
    case .phone, .unspecified, .tv, .carPlay, .mac, .vision: .phone
    @unknown default: .phone
    }
}
