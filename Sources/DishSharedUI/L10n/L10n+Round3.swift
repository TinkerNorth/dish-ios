// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Round-3 localized vocabulary for D-110 Audio/Video separation, D-112 Multi-Stream
/// dynamic CTAs, Path B pairing errors, and tvOS navigation confirmations.
package extension L10n {

    // MARK: - D-110 Audio & Video Separation

    var videoStreamTitle: String {
        catalog.text("Video stream")
    }

    var videoSectionTitle: String {
        catalog.text("Video")
    }

    var audioSectionTitle: String {
        catalog.text("Audio")
    }

    var whereSoundPlaysSection: String {
        catalog.text("Where sound plays")
    }

    var audioRouteThisDeviceOnly: String {
        catalog.text("This device only")
    }

    var audioRouteHereAndPc: String {
        catalog.text("Here + PC speakers")
    }

    var audioRoutePcSpeakersOnly: String {
        catalog.text("PC speakers only")
    }

    var audioOutputDeviceLabel: String {
        catalog.text("Output device")
    }

    func audioAutoOutputSummary(_ layout: String, _ device: String) -> String {
        catalog.format("Auto · %@ on %@", layout, device)
    }

    func audioCapturedStereoBanner(_ captured: String, _ requested: String) -> String {
        catalog.format(
            "PC is capturing %@ from its current speakers. Switch to Virtual sound for %@.",
            captured,
            requested
        )
    }

    var audioMoonlightRoutingNote: String {
        catalog.text("PC sound routing is set on your Moonlight PC.")
    }

    var audioRecoveringStatus: String {
        catalog.text("Recovering…")
    }

    var saveVideoForThisGame: String {
        catalog.text("Save video for this game")
    }

    var saveVideoForThisPc: String {
        catalog.text("Save video for this PC")
    }

    var resetVideoToDefault: String {
        catalog.text("Reset video to default")
    }

    var saveAudioForThisGame: String {
        catalog.text("Save audio for this game")
    }

    var saveAudioForThisPc: String {
        catalog.text("Save audio for this PC")
    }

    var resetAudioToDefault: String {
        catalog.text("Reset audio to default")
    }

    var audioSourceLabel: String {
        catalog.text("Audio source")
    }

    var audioSourceSystem: String {
        catalog.text("System audio")
    }

    var audioSourceApp: String {
        catalog.text("App audio")
    }

    var audioSourceExcludeVoice: String {
        catalog.text("Exclude voice chat")
    }

    // MARK: - D-112 Multi-Stream CTAs & Reasons

    var joinStreamAction: String {
        catalog.text("Join stream")
    }

    var startNewScreenAction: String {
        catalog.text("Start new screen")
    }

    var returnToStreamAction: String {
        catalog.text("Return to stream")
    }

    var openRemoteAction: String {
        catalog.text("Open remote")
    }

    var stopCastingAction: String {
        catalog.text("Stop casting")
    }

    var moveScreenHereAction: String {
        catalog.text("Move screen here")
    }

    var joinLiveScreenAction: String {
        catalog.text("Join live screen")
    }

    func liveStreamStatus(_ app: String, _ viewers: String) -> String {
        catalog.format("Live · %@ · %@", app, viewers)
    }

    func liveOnTargetStatus(_ target: String) -> String {
        catalog.format("Live on %@", target)
    }

    var showingHereStatus: String {
        catalog.text("Showing here")
    }

    var singleViewerCount: String {
        catalog.text("1 viewer")
    }

    func activeViewersCount(_ count: Int) -> String {
        catalog.format("%lld viewers", count)
    }

    func closesAppForAllViewers(_ app: String, _ count: Int) -> String {
        catalog.format("Closes %@ for all %lld viewers. Unsaved progress may be lost.", app, count)
    }

    var startNewScreenDriverOutdated: String {
        catalog.text("Update the virtual display driver on this PC to start a separate screen.")
    }

    var startNewScreenDriverMissing: String {
        catalog.text("Install the virtual display driver on this PC to start a separate screen.")
    }

    var startNewScreenSingleMonitor: String {
        catalog.text("This PC has one monitor and no virtual display driver installed.")
    }

    var startNewScreenDriverUnhealthy: String {
        catalog.text("The virtual display driver on this PC needs attention in Satellite.")
    }

    var startNewScreenOsUnsupported: String {
        catalog.text("Virtual displays are not supported on this PC.")
    }

    var startNewScreenSharedFocusNote: String {
        catalog.text("A separate virtual screen shares PC keyboard and game focus with other viewers.")
    }

    func unusedPhysicalMonitorSubtitle(_ resolution: String) -> String {
        catalog.format("Unused physical display · %@", resolution)
    }

    func stoppedOnPcMessage(_ pcName: String) -> String {
        catalog.format("Stopped on %@.", pcName)
    }

    var confirmTakeOverTitle: String {
        catalog.text("Take over screen?")
    }

    var confirmTakeOverMessage: String {
        catalog.text("This disconnects other viewers currently watching this screen.")
    }

    var discardPendingChangesTitle: String {
        catalog.text("Discard pending changes?")
    }

    var discardPendingChangesMessage: String {
        catalog.text("You have unapplied stream changes.")
    }
}
