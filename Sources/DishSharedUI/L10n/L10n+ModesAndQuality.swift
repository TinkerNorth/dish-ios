// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// D-98..D-102 localized vocabulary for Game/Desktop modes, 6-control Stream
/// Quick Settings, Wake-on-LAN, vendor pairing, and single-fix diagnostics.
package extension L10n {

    var gameMode: String {
        catalog.text("Game mode")
    }

    var desktopMode: String {
        catalog.text("Desktop mode")
    }

    var inputModeLabel: String {
        catalog.text("Input mode")
    }

    var touchStyleLabel: String {
        catalog.text("Touch style")
    }

    var trackpadStyle: String {
        catalog.text("Trackpad")
    }

    var directTouchStyle: String {
        catalog.text("Direct touch")
    }

    var keyboardLabel: String {
        catalog.text("Keyboard")
    }

    var switchAppAction: String {
        catalog.text("Switch app")
    }

    var streamQualityTitle: String {
        catalog.text("Stream quality")
    }

    var resolutionLabel: String {
        catalog.text("Resolution")
    }

    var frameRateLabel: String {
        catalog.text("Frame rate")
    }

    var bitrateLabel: String {
        catalog.text("Bitrate")
    }

    var codecLabel: String {
        catalog.text("Codec")
    }

    var hdrLabel: String {
        catalog.text("HDR")
    }

    var resetToAuto: String {
        catalog.text("Reset to Auto")
    }

    var audioStereo: String {
        catalog.text("Stereo")
    }

    var audioSurround51: String {
        catalog.text("5.1 Surround")
    }

    var audioSurround71: String {
        catalog.text("7.1 Surround")
    }

    var telemetryCompact: String {
        catalog.text("Compact")
    }

    var telemetryFull: String {
        catalog.text("Full")
    }

    var soundMutedBadge: String {
        catalog.text("Sound muted")
    }

    var wakePcAction: String {
        catalog.text("Wake PC")
    }

    var wakingStatus: String {
        catalog.text("Waking…")
    }

    var stillWaitingForPc: String {
        catalog.text("Still waiting for the PC")
    }

    func pcDidNotWake(_ name: String) -> String {
        catalog.format("%@ didn't wake up. Check Wake-on-LAN in BIOS or Windows network settings.", name)
    }

    var sleepPcAction: String {
        catalog.text("Put PC to sleep")
    }

    var openWebUiAction: String {
        catalog.text("Open web UI")
    }

    func typePinInVendor(_ pin: String, _ vendor: String) -> String {
        catalog.format("Enter %@ in %@’s PIN page on your PC.", pin, vendor)
    }

    func diagnosticUdpBlocked(_ port: Int) -> String {
        catalog.format("UDP port %lld may be blocked by your PC’s firewall.", port)
    }

    var diagnosticDisplayOff: String {
        catalog.text("The PC’s display looks off or asleep.")
    }

    func diagnosticHighLoss(_ percent: String) -> String {
        catalog.format("High packet loss (%@%%).", percent)
    }

    func diagnosticDecoderFailed(_ codec: String) -> String {
        catalog.format("%@ hardware decode failed.", codec)
    }

    var lowerBitrateAction: String {
        catalog.text("Lower bitrate")
    }

    var switchToH264Action: String {
        catalog.text("Switch to H.264")
    }

    var enableVirtualDisplayAction: String {
        catalog.text("Enable virtual display")
    }
}
