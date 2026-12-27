// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

package extension L10n {

    // MARK: - Home

    var activeBindings: String {
        catalog.text("Active bindings")
    }

    var availableControllers: String {
        catalog.text("Available controllers")
    }

    var availableConnections: String {
        catalog.text("Available connections")
    }

    var toPC: String {
        catalog.text("To PC")
    }

    var fromPC: String {
        catalog.text("From PC")
    }

    var expandSessionControls: String {
        catalog.text("Expand session controls")
    }

    var collapseSessionControls: String {
        catalog.text("Collapse session controls")
    }

    var noActiveBindings: String {
        catalog.text("No active bindings")
    }

    var noActiveBindingsBody: String {
        catalog.text("Connect a controller to a PC to start playing.")
    }

    var addABinding: String {
        catalog.text("Add a binding")
    }

    // MARK: - Binding card & EditBindingPage

    var editBinding: String {
        catalog.text("Edit binding")
    }

    var openBinding: String {
        catalog.text("Open binding")
    }

    var bindElsewhere: String {
        catalog.text("Bind elsewhere")
    }

    var slotLabel: String {
        catalog.text("Slot")
    }

    var waiting: String {
        catalog.text("Waiting")
    }

    var waitingForController: String {
        catalog.text("Waiting for controller")
    }

    var waitingForPC: String {
        catalog.text("Waiting for PC")
    }

    var paused: String {
        catalog.text("Paused")
    }

    var noFreeSlot: String {
        catalog.text("No free slot")
    }

    var couldntApply: String {
        catalog.text("Couldn’t apply")
    }

    var cantBeRead: String {
        catalog.text("Can’t be read")
    }

    var seeWhy: String {
        catalog.text("See why")
    }

    var seeAll: String {
        catalog.text("See all")
    }

    var motionStopped: String {
        catalog.text("Motion stopped")
    }

    func problemsCount(_ count: Int) -> String {
        catalog.format("%lld problems", count)
    }

    func pcFullOf(_ used: Int, _ max: Int) -> String {
        catalog.format("PC full · %lld of %lld", used, max)
    }

    var controllerSettings: String {
        catalog.text("Controller settings")
    }

    var bindingNotFound: String {
        catalog.text("Binding not found.")
    }

    var onScreenController: String {
        catalog.text("On-screen controller")
    }

    // MARK: - Hardware-only ControllerCard & ControllerPage

    var notConnected: String {
        catalog.text("Not connected")
    }

    var supports: String {
        catalog.text("Supports")
    }

    var sticksAndButtons: String {
        catalog.text("Sticks & buttons")
    }

    func streamingTo(_ name: String) -> String {
        catalog.format("Streaming · %@", name)
    }

    func checkingWith(_ name: String) -> String {
        catalog.format("Checking… · %@", name)
    }

    var onScreenLayout: String {
        catalog.text("On-screen layout")
    }

    var arrangeControlsTitle: String {
        catalog.text("Arrange controls")
    }

    var capabilities: String {
        catalog.text("Capabilities")
    }

    var forgetController: String {
        catalog.text("Forget controller")
    }

    var forgetControllerTitle: String {
        catalog.text("Forget this controller?")
    }

    var forgetControllerMessage: String {
        catalog.text("Its custom name, dead zones, feature switches, and standing binding are removed.")
    }

    // MARK: - PcDetailPage bind & edit address

    var bindAController: String {
        catalog.text("Bind a controller")
    }

    var editAddress: String {
        catalog.text("Edit address")
    }

    var copyAddress: String {
        catalog.text("Copy address")
    }

    var saveAddress: String {
        catalog.text("Save address")
    }
}
