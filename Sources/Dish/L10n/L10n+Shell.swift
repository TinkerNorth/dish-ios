// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

extension L10n {

    // MARK: - Tabs

    var home: String {
        catalog.text("Home")
    }

    var controllers: String {
        catalog.text("Controllers")
    }

    var connections: String {
        catalog.text("Connections")
    }

    var settings: String {
        catalog.text("Settings")
    }

    var configureBinding: String {
        catalog.text("Configure binding")
    }

    var open: String {
        catalog.text("Open")
    }

    // MARK: - Menu bar & keyboard shortcuts

    var navigate: String {
        catalog.text("Navigate")
    }

    var dimTheScreen: String {
        catalog.text("Dim the screen")
    }

    // MARK: - Deep-link and Quick Action fallback notices

    var controllerNotFound: String {
        catalog.text("Controller not found.")
    }

    var pcNotFound: String {
        catalog.text("PC not found.")
    }

    var mouseControlUnavailable: String {
        catalog.text("No online PC has mouse control ready.")
    }

    var touchpadUnavailable: String {
        catalog.text("No bound controller is ready for the touchpad.")
    }

    // MARK: - The page beside a list, on an iPad

    var pickAController: String {
        catalog.text("Pick a controller")
    }

    var pickAPC: String {
        catalog.text("Pick a PC")
    }
}
