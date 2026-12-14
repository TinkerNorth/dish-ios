// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

extension L10n {

    // MARK: - Network reachability & play link-loss guard

    var noNetworkConnection: String {
        catalog.text("No network connection")
    }

    var noNetworkConnectionDetail: String {
        catalog.text("Connect to Wi-Fi to find PCs and stream controllers.")
    }

    var onCellularWarning: String {
        catalog.text("On cellular")
    }

    var onCellularDetail: String {
        catalog.text("Connect to Wi-Fi to reach PCs on your local network.")
    }

    var offlinePlayGuardBody: String {
        catalog.text("Dish lost contact with your PC. Reconnect to keep playing or leave this screen.")
    }

    var leave: String {
        catalog.text("Leave")
    }

    // MARK: - Fluid controller cards, rename & capability matrix

    /// Device-varied: "Can’t be read on iPhone" / "Can’t be read on iPad".
    var cantBeReadOnIPhone: String {
        catalog.text("Can’t be read on iPhone")
    }

    var noControllersConnectedBody: String {
        catalog.text("Connect a wired or Bluetooth controller, or use the on-screen gamepad.")
    }

    var sendsTo: String {
        catalog.text("Sends to")
    }

    var rates: String {
        catalog.text("Rates")
    }

    var renameController: String {
        catalog.text("Rename controller")
    }

    var controllerNamePlaceholder: String {
        catalog.text("Controller name")
    }

    var resetName: String {
        catalog.text("Reset name")
    }

    var save: String {
        catalog.text("Save")
    }

    var extendedButtons: String {
        catalog.text("Back buttons")
    }

    var whatReachesYourGame: String {
        catalog.text("What reaches your game")
    }

    var thisController: String {
        catalog.text("This controller")
    }

    var offInSettings: String {
        catalog.text("Off in Settings")
    }

    var moonlight: String {
        catalog.text("Moonlight")
    }

    var noFreeSlots: String {
        catalog.text("No free slots")
    }

    var pairBeforeBinding: String {
        catalog.text("Pair this PC before binding.")
    }

    var addAPC: String {
        catalog.text("Add a PC")
    }

    var capabilityActive: String {
        catalog.text("Active")
    }

    var capabilityOff: String {
        catalog.text("Off")
    }

    var capabilityUnavailable: String {
        catalog.text("Unavailable")
    }

    var capabilityPadLacks: String {
        catalog.text("Not on this controller")
    }

    var capabilityTypeLacks: String {
        catalog.text("Not on emulated type")
    }

    var capabilityReceiverLacks: String {
        catalog.text("Not supported by PC")
    }

    var capabilityHostSinkLacks: String {
        catalog.text("Host can’t receive for this type")
    }

    // MARK: - Binding editor & D-71 confirmations / Undo

    var stopStreamingAndUnbind: String {
        catalog.text("Stop streaming and unbind?")
    }

    var stopStreamingAndUnbindBody: String {
        catalog.text("This controller is streaming right now. Unbinding disconnects it from your PC.")
    }

    var controllerUnbound: String {
        catalog.text("Controller unbound")
    }

    var undo: String {
        catalog.text("Undo")
    }

    var discardBindingChanges: String {
        catalog.text("Discard binding changes?")
    }

    var discardBindingChangesBody: String {
        catalog.text("Your destination and emulation changes haven’t been applied yet.")
    }

    var keepEditing: String {
        catalog.text("Keep editing")
    }

    var discard: String {
        catalog.text("Discard")
    }

    var apply: String {
        catalog.text("Apply")
    }

    func lastUsedOn(_ pcName: String) -> String {
        catalog.format("Last used on %@", pcName)
    }

    // MARK: - Protocol v5 pointer, PC states & privacy-isolated slots

    var pointer: String {
        catalog.text("Pointer")
    }

    var pointerReady: String {
        catalog.text("Ready")
    }

    var mouseControlIsOff: String {
        catalog.text("Mouse control is off")
    }

    var mouseControlNotSupported: String {
        catalog.text("Mouse control not supported")
    }

    var needsSatellite25: String {
        catalog.text("Needs Satellite 2.5 or later")
    }

    var updateDish: String {
        catalog.text("Update Dish")
    }

    var pcIsBusy: String {
        catalog.text("PC is busy")
    }

    var satelliteStopped: String {
        catalog.text("Satellite stopped")
    }

    var disconnectedOnPC: String {
        catalog.text("Disconnected on PC")
    }

    func slotsBreakdown(_ used: Int, _ maxSlots: Int, _ yours: Int, _ elsewhere: Int) -> String {
        catalog.format("%lld of %lld · %lld yours · %lld elsewhere", used, maxSlots, yours, elsewhere)
    }

    func usedElsewhere(_ count: Int) -> String {
        catalog.format("%lld used elsewhere", count)
    }

    func slotsAccessibility(_ used: Int, _ maxSlots: Int, _ yours: Int, _ elsewhere: Int) -> String {
        catalog.format("%lld of %lld slots used, %lld yours, %lld elsewhere", used, maxSlots, yours, elsewhere)
    }

    func slotsAccessibilityYoursOnly(_ used: Int, _ maxSlots: Int) -> String {
        catalog.format("%lld of %lld slots used", used, maxSlots)
    }

    func disabledReasonHint(_ pcName: String, _ reason: String) -> String {
        catalog.format("%@, %@", pcName, reason)
    }

    var securityTrustSection: String {
        catalog.text("Security")
    }

    var tofuPinnedTitle: String {
        catalog.text("Identity verified")
    }

    var tofuPinnedDetail: String {
        catalog.text("This PC’s certificate is pinned to this device.")
    }

    var tofuMismatchDetail: String {
        catalog.text("This PC’s certificate changed since pairing. Re-pair or forget it before reconnecting.")
    }

    var uipiPointerRefusedTitle: String {
        catalog.text("Pointer paused by Windows")
    }

    var uipiPointerRefusedDetail: String {
        catalog.text("An elevated window is in focus. Switch back to a regular window to move the cursor.")
    }

    // MARK: - Multi-PC SessionBar (S2–S8)

    func pcCount(_ count: Int) -> String {
        catalog.format("%lld PCs", count)
    }

    func pcsStreamingDisconnected(_ streaming: Int, _ disconnected: Int) -> String {
        catalog.format("%lld streaming · %lld disconnected", streaming, disconnected)
    }

    func pcsDisconnected(_ count: Int) -> String {
        catalog.format("%lld PCs disconnected", count)
    }

    func reconnectPCs(_ count: Int) -> String {
        catalog.format("Reconnect %lld PCs", count)
    }

    var expandSessions: String {
        catalog.text("Show sessions")
    }

    var collapseSessions: String {
        catalog.text("Hide sessions")
    }

    // MARK: - Unified host[:port] & IPv6

    var enterHostAddressPrompt: String {
        catalog.text("Enter the PC’s IP address or hostname.")
    }

    var ipv6BracketsRequired: String {
        catalog.text("Wrap IPv6 addresses in brackets, like [fd00::1]:9443.")
    }

    var invalidPort: String {
        catalog.text("Port must be between 1 and 65535.")
    }

    var advanced: String {
        catalog.text("Advanced")
    }

    var udpPort: String {
        catalog.text("UDP port")
    }

    var defaultPortPlaceholder: String {
        catalog.text("9876")
    }

    // MARK: - Canonical 9-section Settings (D-72)

    /// Device-varied: "This phone" / "This iPad".
    var thisPhone: String {
        catalog.text("This phone")
    }

    var powerAndScreen: String {
        catalog.text("Power and screen")
    }

    var platformAndInput: String {
        catalog.text("Platform and input")
    }

    var updatesAndControllerDb: String {
        catalog.text("Updates and controller database")
    }

    var diagnosticsAndSupport: String {
        catalog.text("Diagnostics and support")
    }

    var aboutAndSupportDish: String {
        catalog.text("About and Support Dish")
    }

    var crashReports: String {
        catalog.text("Crash reports")
    }

    var crashReportsDisclosure: String {
        catalog.text("Off by default. Sends anonymous crash logs only if you turn this on.")
    }

    // MARK: - 5 canonical gamepad skins & PadArrange (D-73)

    var skinXbox: String {
        catalog.text("Xbox")
    }

    var skinXbox360: String {
        catalog.text("Xbox 360")
    }

    var skinPlayStation: String {
        catalog.text("PlayStation")
    }

    var skinDualSense: String {
        catalog.text("DualSense")
    }

    var skinSwitch: String {
        catalog.text("Switch")
    }

    var padSkinTitle: String {
        catalog.text("Skin")
    }

    var arrangeControls: String {
        catalog.text("Arrange")
    }

    var resetLayout: String {
        catalog.text("Reset layout")
    }

    var sizeLabel: String {
        catalog.text("Size")
    }

    var showControl: String {
        catalog.text("Show")
    }

    var hideControl: String {
        catalog.text("Hide")
    }

    var clusterLeftStick: String {
        catalog.text("Left stick")
    }

    var clusterLeftClickStick: String {
        catalog.text("L3 stick")
    }

    var clusterDpad: String {
        catalog.text("D-pad")
    }

    var clusterFaceButtons: String {
        catalog.text("Face buttons")
    }

    var clusterRightStick: String {
        catalog.text("Right stick")
    }

    var clusterRightClickStick: String {
        catalog.text("R3 stick")
    }

    var clusterShoulders: String {
        catalog.text("Shoulders")
    }

    var clusterTriggers: String {
        catalog.text("Triggers")
    }

    var clusterCenter: String {
        catalog.text("Center buttons")
    }

    var clusterTouchpad: String {
        catalog.text("Touchpad")
    }

    var micMuteLabel: String {
        catalog.text("Mute")
    }
}
