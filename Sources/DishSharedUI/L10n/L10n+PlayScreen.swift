// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// D-91 Play, screen, sound, and apps vocabulary (V-19: a PC has a `screen`
/// and `sound`, never a "speaker").
package extension L10n {

    // MARK: - Play section, cards & app tiles

    var playSection: String {
        catalog.text("Play")
    }

    var appsSection: String {
        catalog.text("Apps")
    }

    var allApps: String {
        catalog.text("All apps")
    }

    var desktopApp: String {
        catalog.text("Desktop")
    }

    var screenStarting: String {
        catalog.text("Starting…")
    }

    var appRunning: String {
        catalog.text("Running")
    }

    var appClosing: String {
        catalog.text("Closing…")
    }

    var closeAction: String {
        catalog.text("Close")
    }

    var closeAppAction: String {
        catalog.text("Close app")
    }

    var appStillRunning: String {
        catalog.text("Still running")
    }

    var showHere: String {
        catalog.text("Show here")
    }

    var showOn: String {
        catalog.text("Show on")
    }

    var soundHere: String {
        catalog.text("Sound here")
    }

    var soundWithTheScreen: String {
        catalog.text("Sound with the screen")
    }

    var soundLabel: String {
        catalog.text("Sound")
    }

    var soundOff: String {
        catalog.text("Sound off")
    }

    var soundNotSupported: String {
        catalog.text("Sound not supported")
    }

    var withTheScreen: String {
        catalog.text("With the screen")
    }

    var screenLabel: String {
        catalog.text("Screen")
    }

    var screenAndSoundSection: String {
        catalog.text("Screen and sound")
    }

    var screenOffOnThePC: String {
        catalog.text("Screen off on the PC")
    }

    var screenNotSupported: String {
        catalog.text("Screen not supported")
    }

    var screenNotAvailable: String {
        catalog.text("Screen not available")
    }

    var pictureLabel: String {
        catalog.text("Picture")
    }

    // MARK: - D-95 Host pipeline summary

    var hostPipeline: String {
        catalog.text("Host pipeline")
    }

    var virtualDisplay: String {
        catalog.text("Virtual display")
    }

    var physicalMonitor: String {
        catalog.text("Physical monitor")
    }

    var hdr10: String {
        catalog.text("HDR10")
    }

    var sdr: String {
        catalog.text("SDR")
    }

    var virtualSound: String {
        catalog.text("Virtual sound")
    }

    var sharedSpeakers: String {
        catalog.text("Shared speakers")
    }

    var softwareEncoding: String {
        catalog.text("Software encoding")
    }

    var usingSoftwareEncodingOnThePC: String {
        catalog.text("Using software encoding on the PC.")
    }

    var noControls: String {
        catalog.text("No controls")
    }

    var controlsLabel: String {
        catalog.text("Controls")
    }

    var onAnotherDevice: String {
        catalog.text("On another device")
    }

    func onTarget(_ name: String) -> String {
        catalog.format("On %@", name)
    }

    var lookingForTVs: String {
        catalog.text("Looking for TVs…")
    }

    var noTVsFound: String {
        catalog.text("No TVs found")
    }

    var pcSoundNowPlaying: String {
        catalog.text("PC sound")
    }

    var stopAction: String {
        catalog.text("Stop")
    }

    var screenStopped: String {
        catalog.text("Stopped")
    }

    var appClosed: String {
        catalog.text("App closed")
    }

    var couldntStart: String {
        catalog.text("Couldn’t start")
    }

    var couldntShowTheScreen: String {
        catalog.text("Couldn’t show the screen")
    }

    var couldntPlayTheSound: String {
        catalog.text("Couldn’t play the sound")
    }

    var anotherDeviceTookTheSound: String {
        catalog.text("Another device took the sound")
    }

    var soundConnectionLost: String {
        catalog.text("Sound connection lost")
    }

    var soundStopped: String {
        catalog.text("Sound stopped")
    }

    func theScreenStaysOn(_ target: String) -> String {
        catalog.format("The screen stays on %@.", target)
    }

    func alsoStopsTheScreenOn(_ target: String) -> String {
        catalog.format("Also stops the screen on %@.", target)
    }

    var pictureStopsHereAppKeepsRunning: String {
        catalog.text("The picture stops here. The app keeps running.")
    }

    func closeAppConfirmTitle(_ appName: String) -> String {
        catalog.format("Close %@?", appName)
    }

    var closeAppConfirmBody: String {
        catalog.text("The PC asks the app to close. Anything not saved in the app may be lost.")
    }

    var closeAppStopsEverywhereNote: String {
        catalog.text("The picture stops on every device when it has closed.")
    }

    var turnOnAllowScreenHint: String {
        catalog.text("Turn on “Allow screen and sound” in Satellite on the PC.")
    }

    var openSatelliteSettingsHint: String {
        catalog.text("Open Settings in Satellite on the PC to see why.")
    }

    func needsSatelliteVersionOrLater(_ version: String) -> String {
        catalog.format("Needs Satellite %@ or later", version)
    }

    func playAppOnPC(_ appName: String, _ pcName: String) -> String {
        catalog.format("Play %@ on %@", appName, pcName)
    }

    func playAppOnPCShownOn(_ appName: String, _ pcName: String, _ target: String) -> String {
        catalog.format("Play %@ on %@, shown on %@", appName, pcName, target)
    }

    func playAppOnPCShownOnAnotherDevice(_ appName: String, _ pcName: String) -> String {
        catalog.format("Play %@ on %@, shown on another device", appName, pcName)
    }

    func controllersBoundToPC(_ count: Int, _ pcName: String) -> String {
        catalog.format("%lld controllers bound to %@", count, pcName)
    }

    func controllerBoundToPC(_ controllerName: String, _ pcName: String) -> String {
        catalog.format("%@ bound to %@", controllerName, pcName)
    }

    var pairAgain: String {
        catalog.text("Pair again")
    }

    var notAvailable: String {
        catalog.text("Not available")
    }

    var pictureStatsSeparator: String {
        " · "
    }

    func framesPerSecond(_ fps: Int) -> String {
        catalog.format("%lld fps", fps)
    }

    func pictureStats(width: Int, height: Int, fps: Int, latencyMs: Int?) -> String {
        let dims = "\(width) × \(height)"
        let rate = framesPerSecond(fps)
        if let latencyMs {
            return [dims, rate, latency(latencyMs)].joined(separator: pictureStatsSeparator)
        }
        return [dims, rate].joined(separator: pictureStatsSeparator)
    }

    // MARK: - D-96 Video-Player Command Overlay, Live Telemetry HUD & Force Close

    var resumeAction: String {
        catalog.text("Resume")
    }

    var leaveStreamAction: String {
        catalog.text("Leave stream")
    }

    var leaveStreamHint: String {
        catalog.text("Stops viewing here. The app keeps running on the PC so you can resume later.")
    }

    func closesAppOnPcHint(_ appName: String) -> String {
        catalog.format("Closes %@ on the PC and stops the stream.", appName)
    }

    var forceCloseAction: String {
        catalog.text("Force close")
    }

    func forceCloseConfirmTitle(_ appName: String) -> String {
        catalog.format("Force close %@?", appName)
    }

    func appIsStillRunning(_ appName: String) -> String {
        catalog.format("%@ is still running.", appName)
    }

    func unsavedProgressWillBeLost(_ appName: String) -> String {
        catalog.format("Unsaved progress in %@ will be lost.", appName)
    }

    var muteAction: String {
        micMuteLabel
    }

    var unmuteAction: String {
        catalog.text("Unmute")
    }

    var soundOn: String {
        catalog.text("Sound on")
    }

    var soundElsewhere: String {
        catalog.text("Sound elsewhere")
    }

    var noSound: String {
        catalog.text("No sound")
    }

    var captureVirtual: String {
        catalog.text("Virtual")
    }

    var captureMirror: String {
        catalog.text("Mirror")
    }

    func telemetryRtt(_ ms: Int) -> String {
        catalog.format("RTT %lld ms", ms)
    }

    func telemetryDecode(_ ms: Int) -> String {
        catalog.format("dec %lld ms", ms)
    }

    func telemetryMbps(_ value: String) -> String {
        catalog.format("%@ Mbps", value)
    }

    func telemetryLossPercent(_ value: String) -> String {
        catalog.format("%@%% loss", value)
    }

    var showOverlayControls: String {
        catalog.text("Show controls")
    }

    var dismissAction: String {
        catalog.text("Dismiss")
    }
}
