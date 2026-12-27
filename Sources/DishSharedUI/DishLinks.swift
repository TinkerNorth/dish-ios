// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Every page outside the app that Dish links to. Tips are App Store
/// purchases, so the fleet's donation pages are not among them.
package enum DishLinks {
    /// The fleet's website.
    package static let website = URL(string: "https://dish.tinkernorth.com")
    /// This client's source.
    package static let source = URL(string: "https://github.com/TinkerNorth/dish-ios")
    /// This client's privacy policy, as the repository publishes it.
    package static let privacy = URL(string: "https://github.com/TinkerNorth/dish-ios/blob/main/PRIVACY.md")
    /// The free Satellite host app, as the desktops' wizard offers it.
    package static let satellite = URL(string: "https://dish.tinkernorth.com/downloads/satellite")
    /// Sunshine's project page: the Moonlight host the hosts page offers
    /// when the scan finds none, as dish-mac's does.
    package static let sunshine = URL(string: "https://github.com/LizardByte/Sunshine")
    /// Apple's Lightning to USB 3 Camera Adapter, the one a wired pad needs on
    /// a Lightning iPhone, offered from the Wired on this iPhone sheet.
    package static let lightningAdapter = URL(string: "https://www.apple.com/shop/product/MK0W2AM/A/lightning-to-usb-3-camera-adapter")
}

/// A link a page opens through `openURL`.
package struct PageLink: Equatable, Identifiable {
    package let title: String
    package let url: URL?

    package init(title: String, url: URL?) {
        self.title = title
        self.url = url
    }

    package var id: String {
        title
    }
}
