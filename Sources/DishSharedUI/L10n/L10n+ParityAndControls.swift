// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// D-105..D-109 localized vocabulary for the canonical 11-stop bitrate guide,
/// rich `Audio stream` sheet/drawer, 14-field Telemetry HUD, Protocol 8
/// multi-stream, Chromecast companion UX, 5-mode translucent controls, and tvOS.
package extension L10n {

    // MARK: - Canonical 11-stop bitrate guide & 11th knob

    func bitrateSavedLabel(_ mbps: Int) -> String {
        catalog.format("%lld Mbps (Saved)", mbps)
    }

    var bitrateGuideTitle: String {
        catalog.text("What each bitrate means")
    }

    var bitrateTierAutoExplanation: String {
        paragraph(
            catalog.text("Adapts smoothly between 2 and 150 Mbps on Satellite based on display mode and Wi-Fi quality."),
            catalog.text("On Moonlight PCs, picks a fixed target for the chosen mode.")
        )
    }

    var bitrateTier5Explanation: String {
        catalog.text("Very tight links or 720p at 30 fps over distant Wi-Fi or mobile hotspots.")
    }

    var bitrateTier10Explanation: String {
        catalog.text("Light 720p at 60 fps or low-bandwidth 1080p at 30 fps.")
    }

    var bitrateTier20Explanation: String {
        catalog.text("Everyday 1080p at 60 fps on crowded 5 GHz Wi-Fi.")
    }

    var bitrateTier35Explanation: String {
        catalog.text("Sharp 1080p at 60 to 120 fps or balanced 1440p at 60 fps.")
    }

    var bitrateTier50Explanation: String {
        catalog.text("Crisp 1440p at 120 fps or everyday 4K at 60 fps SDR.")
    }

    var bitrateTier80Explanation: String {
        catalog.text("High-detail 4K at 60 fps HDR10 on strong 5 or 6 GHz Wi-Fi.")
    }

    var bitrateTier100Explanation: String {
        catalog.text("Fast-motion 4K at 60 to 120 fps HDR10 on Wi-Fi 6E/7 or Ethernet.")
    }

    var bitrateTier150Explanation: String {
        catalog.text("Matches Satellite Auto ceiling. Reference 4K at 120 fps on wired gigabit Ethernet.")
    }

    var bitrateTier200Explanation: String {
        catalog.text("Lifts cap above Auto for 4K high-refresh HDR10 on wired Ethernet.")
    }

    var bitrateTier250Explanation: String {
        catalog.text("Maximum wired LAN ceiling for 4K or 5K at 120 Hz and 4:4:4 desktop text.")
    }

    func bitrateAutoEstimate(_ startMbps: Int, _ floorMbps: Int, _ ceilingMbps: Int) -> String {
        catalog.format("Satellite starts near %lld Mbps and adapts from %lld to %lld Mbps.", startMbps, floorMbps, ceilingMbps)
    }

    var soundCaptureLabel: String {
        catalog.text("PC sound capture")
    }

    var soundStrategyLockedNote: String {
        catalog.text("Locked by Satellite settings on the PC.")
    }

    // MARK: - Rich Audio stream sheet & tvOS drawer

    var audioStreamTitle: String {
        catalog.text("Audio stream")
    }

    var audioLiveHealthSection: String {
        catalog.text("Live health")
    }

    var audioStreamRouteSection: String {
        catalog.text("Stream route")
    }

    var audioOutputDeviceSection: String {
        catalog.text("Audio output")
    }

    var audioLocalMuteLabel: String {
        catalog.text("Mute on this device")
    }

    var audioLocalMuteHint: String {
        catalog.text("Silences playback here immediately without changing the PC stream.")
    }

    var audioStatusLabel: String {
        catalog.text("Status")
    }

    var audioPlayingStatus: String {
        catalog.text("Playing")
    }

    var audioMutedLocallyStatus: String {
        catalog.text("Muted locally")
    }

    var audioWaitingStatus: String {
        catalog.text("Waiting")
    }

    var audioFormatLabel: String {
        catalog.text("Format")
    }

    var audioBufferLabel: String {
        catalog.text("Output buffer")
    }

    var audioHardwareBurstLabel: String {
        catalog.text("Hardware burst")
    }

    var audioUnderrunsLabel: String {
        catalog.text("Underruns")
    }

    var bringSoundHereAction: String {
        catalog.text("Bring sound here")
    }

    func audioPlayingOnTarget(_ name: String) -> String {
        catalog.format("Playing on %@", name)
    }

    // MARK: - 14-Field Telemetry HUD

    func telemetryCaptureMs(_ value: String) -> String {
        catalog.format("Cap %@ ms", value)
    }

    func telemetryEncodeMs(_ value: String) -> String {
        catalog.format("Enc %@ ms", value)
    }

    func telemetryQueueMs(_ value: String) -> String {
        catalog.format("Queue %@ ms", value)
    }

    func telemetryJitterMs(_ value: String) -> String {
        catalog.format("Jitter %@ ms", value)
    }

    func telemetryPresentMs(_ value: String) -> String {
        catalog.format("Pres %@ ms", value)
    }

    func telemetryDroppedCount(_ count: Int) -> String {
        catalog.format("Drop %lld", count)
    }

    func telemetryOpusKbps(_ kbps: Int) -> String {
        catalog.format("Opus %lld kbps", kbps)
    }

    // MARK: - Protocol 8 Multi-Stream & Input Policy

    var inputPolicyInteractive: String {
        catalog.text("Interactive")
    }

    var inputPolicyGamepadOnly: String {
        catalog.text("Gamepad only")
    }

    var inputPolicyViewOnly: String {
        catalog.text("View only")
    }

    var inputPolicyPendingApproval: String {
        catalog.text("Waiting for approval")
    }

    var multiStreamJoinTitle: String {
        catalog.text("Stream already active")
    }

    var watchOrPlayTogetherAction: String {
        catalog.text("Watch or play together")
    }

    var watchOrPlayTogetherSubtitle: String {
        catalog.text("Join the active screen without interrupting other viewers.")
    }

    var ownVirtualScreenAction: String {
        catalog.text("My own virtual screen")
    }

    var ownVirtualScreenSubtitle: String {
        catalog.text("Create a separate virtual display tuned for this device.")
    }

    var takeOverScreenAction: String {
        catalog.text("Take over screen")
    }

    var takeOverScreenSubtitle: String {
        catalog.text("Move the current screen exclusively to this device.")
    }

    func viewersCount(_ count: Int) -> String {
        catalog.format("%lld viewers", count)
    }

    var streamRosterTitle: String {
        catalog.text("Active viewers")
    }

    var panicMuteGuestsAction: String {
        catalog.text("Pause guest input")
    }

    var unmuteGuestsAction: String {
        catalog.text("Restore guest input")
    }

    var kickViewerAction: String {
        catalog.text("Disconnect viewer")
    }

    var displaysSectionTitle: String {
        catalog.text("Displays")
    }

    var virtualDisplayLimitReached: String {
        catalog.text("Virtual display limit reached on this PC.")
    }

    func pinBurnedRetryWait(_ seconds: Int) -> String {
        catalog.format("Too many PIN attempts. Try again in %lld seconds.", seconds)
    }

    // MARK: - Chromecast UX Overhaul

    func castTargetUnavailable(_ targetName: String?) -> String {
        let resolved = (targetName?.isEmpty == false) ? (targetName ?? tvGeneric) : tvGeneric
        return catalog.format("%@ is no longer available.", resolved)
    }

    var tvGeneric: String {
        catalog.text("TV")
    }

    func playOnPrefix(_ target: String) -> String {
        catalog.format("Play on: %@", target)
    }

    func playingOnPrefix(_ target: String) -> String {
        catalog.format("Playing on: %@", target)
    }

    var moveScreenAction: String {
        catalog.text("Move screen to…")
    }

    var pullHereAction: String {
        catalog.text("Pull here")
    }

    var destinationSheetTitle: String {
        catalog.text("Play destination")
    }

    var dishOnTvSection: String {
        catalog.text("Dish on TV (Recommended)")
    }

    var chromecastSection: String {
        catalog.text("Chromecast (No app needed)")
    }

    func showWebCastAdvanced(_ name: String) -> String {
        catalog.format("Show web Cast for %@ (advanced)", name)
    }

    var castFirewallBlockedHint: String {
        catalog.text("Chromecast discovery appears blocked on the PC’s network firewall.")
    }

    var castCompanionRemoteTitle: String {
        catalog.text("TV remote")
    }

    var castRemoteAction: String {
        catalog.text("Remote")
    }

    var castPrivateListening: String {
        catalog.text("Private listening")
    }

    var castTvSpeakers: String {
        catalog.text("TV speakers")
    }

    var castOverlayHudLabel: String {
        catalog.text("Telemetry HUD on TV")
    }

    var castOverlayOff: String {
        catalog.text("Off")
    }

    var castOverlayIntro: String {
        catalog.text("Intro")
    }

    var castOverlayAlways: String {
        catalog.text("Always")
    }

    var stopTvStreamAction: String {
        catalog.text("Stop TV stream")
    }

    var showDesktopOnTvAction: String {
        catalog.text("Show Desktop on TV")
    }

    // MARK: - 5-Mode Translucent Controls & Soft Keyboard

    var controlModeClean: String {
        catalog.text("None")
    }

    var controlModeGamepad: String {
        catalog.text("Gamepad")
    }

    var controlModeHybrid: String {
        catalog.text("Hybrid")
    }

    var nativeMultiTouchLabel: String {
        catalog.text("Native multi-touch")
    }

    var mouseDockLabel: String {
        catalog.text("Mouse dock")
    }

    var dragLockLabel: String {
        catalog.text("Drag lock")
    }

    var resetZoomAction: String {
        catalog.format("Reset %lld%%", 100)
    }

    var overlayOpacityLabel: String {
        catalog.text("Overlay opacity")
    }

    var stickModeLabel: String {
        catalog.text("Thumbsticks")
    }

    var stickModeFloating: String {
        catalog.text("Floating")
    }

    var stickModeFixed: String {
        catalog.text("Fixed")
    }

    var padFeedbackLabel: String {
        catalog.text("Touch feedback")
    }

    var customizeControlsAction: String {
        catalog.text("Customize")
    }

    var hybridFullPadOption: String {
        catalog.text("Full pad + mouse")
    }

    var hybridLeftStickOption: String {
        catalog.text("Left stick + mouse")
    }

    var controllerConnectedHiddenToast: String {
        catalog.text("Controller connected. On-screen controls hidden.")
    }

    var quickControlsMenuLabel: String {
        catalog.text("Quick controls")
    }

    // MARK: - Pair Relay & tvOS Polish

    var pairRelayTitle: String {
        catalog.text("Finish pairing TV")
    }

    func pairRelayConfirmBody(_ pin: String, _ pcName: String) -> String {
        catalog.format("Confirm code %@ to pair this TV with %@.", pin, pcName)
    }

    var pairRelayContinueAction: String {
        catalog.text("Continue to pairing")
    }

    var applyChangesAction: String {
        catalog.text("Apply changes")
    }

    var discardChangesAction: String {
        catalog.text("Discard")
    }

    var searchLibraryPrompt: String {
        catalog.text("Search games and apps")
    }

    var motionSectionTitle: String {
        catalog.text("Motion")
    }

    var rumbleSectionTitle: String {
        catalog.text("Rumble")
    }

    var lightBarSectionTitle: String {
        catalog.text("Light bar")
    }
}
