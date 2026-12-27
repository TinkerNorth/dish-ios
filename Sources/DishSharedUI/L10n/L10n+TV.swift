// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// D-97..D-102 Apple TV (tvOS) 10-foot vocabulary: device noun (`This Apple TV`),
/// Play Lanes, TV controller guidance, zero-typing pairing, QR modals, Top Shelf,
/// and Apple TV display/audio diagnostics.
package extension L10n {

    var thisAppleTV: String {
        catalog.text("This Apple TV")
    }

    var appleTV: String {
        catalog.text("Apple TV")
    }

    var tvNothingToPlayYet: String {
        catalog.text("Nothing to play yet")
    }

    var tvPairPcToPlayBody: String {
        catalog.text("Pair a PC to play it on this Apple TV.")
    }

    var tvConnectControllerOrPhone: String {
        catalog.text("Connect a controller to this Apple TV, or use Dish on your phone.")
    }

    var tvNoControllersPaired: String {
        catalog.text("No controllers paired to this Apple TV")
    }

    var tvPairControllerInstructions: String {
        catalog.text("Pair a Bluetooth controller in Apple TV Settings › Remotes and Devices › Bluetooth, or use Dish on your phone.")
    }

    var tvScanWithPhone: String {
        catalog.text("Scan with your phone")
    }

    var tvScanQrLinkBody: String {
        catalog.text("Scan this QR code with your phone to open this link.")
    }

    var tvCompanionQrHint: String {
        catalog.text("Scan with Dish on your phone to assist pairing or enter a custom address.")
    }

    var tvRefreshRate: String {
        catalog.text("Refresh rate")
    }

    var tvCalibratedLatency: String {
        catalog.text("A/V calibrated latency")
    }

    var tvGameModeHelpTitle: String {
        catalog.text("Game Mode on your TV")
    }

    var tvGameModeHelpBody: String {
        paragraph(
            catalog.text("Turn on Game Mode or PC Mode on your TV’s HDMI input to cut display lag."),
            catalog.text("Set Apple TV to 4K SDR with Match Dynamic Range and Match Frame Rate turned on.")
        )
    }

    var tvAddPc: String {
        catalog.text("Add PC")
    }

    var tvAddPcPrompt: String {
        paragraph(
            catalog.text("Enter your PC’s address or hostname."),
            catalog.text("Dish detects Satellite, Sunshine, Apollo, Vibepollo, Wolf, and Punktfunk automatically.")
        )
    }

    var tvProbingHost: String {
        catalog.text("Probing host…")
    }

    var tvHostDidNotAnswer: String {
        catalog.text("Host didn’t answer.")
    }

    var tvProtocolOverride: String {
        catalog.text("Protocol override")
    }

    var tvDesktopCursor: String {
        catalog.text("Desktop cursor")
    }

    var tvDesktopCursorHint: String {
        catalog.text("Use the Siri Remote touchpad or right stick to move the cursor. Hold Start to switch modes.")
    }

    var tvRenameThisAppleTV: String {
        catalog.text("Rename this Apple TV")
    }

    var tvOverlayShortcutHint: String {
        catalog.text("Press Menu on the Siri Remote or LB + RB + Select + Start on a controller to open controls.")
    }

    func tvAcceptCodeOnPc(_ pcName: String) -> String {
        catalog.format("Accept this code in Satellite on %@.", pcName)
    }

    var tvStreamDefaults: String {
        catalog.text("Stream defaults")
    }

    var tvPrivacy: String {
        catalog.text("Privacy")
    }

    var tvUserDefaultsBudget: String {
        catalog.text("Settings storage")
    }

    var tvStorageLimitWarning: String {
        catalog.text("Apple TV settings storage is close to its 500 KB limit.")
    }

    func tvMemoryKbOfLimit(_ usedKb: Int, _ limitKb: Int) -> String {
        catalog.format("%lld KB of %lld KB", usedKb, limitKb)
    }

    var tvShowQrCode: String {
        catalog.text("Show QR code")
    }
}
