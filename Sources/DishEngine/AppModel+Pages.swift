// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// A page that needs something running only while it is on screen.
package enum ShownPage: Hashable {
    /// Home tab: shows live discovery cards while idle & primed, and stops
    /// browsing during active streaming sessions.
    case home
    /// Words an offline PC's last sighting, so it runs the clock, and looks
    /// for PCs on the Wi‑Fi as it opens once the Local Network primer has
    /// been seen.
    case connections
    /// Setup's Pick your PC step: runs continuous Satellite and Moonlight
    /// discovery once Local Network is primed, even if another session streams.
    case setupPickPC
    /// Asks the App Store what it sells each time it opens.
    case support
    /// The low-power dim words the time.
    case dim
    /// PlayCover (gamepad, touchpad, or mouse) is presented full-screen.
    case play
    /// Diagnostics re-reads the sessions' words, the pads' rates and the
    /// lock statistics once a second while it shows.
    case diagnostics
    /// The controller page reads the rates Diagnostics does, ticking while it shows.
    case controller
    /// Dedicated Edit binding page: runs live discovery for the destination picker.
    case editBinding
    /// PC detail page: runs clock for last-seen and 1 Hz diagnostics for live telemetry.
    case pcDetail
    /// The Add a PC by address / Custom connection sheet words only its own attempt's failure.
    case addByAddress
}

/// The pages' lifecycle intents.
package extension AppModel {
    /// The task a page started, when it asked for one, so a test can wait
    /// for it.
    @discardableResult
    func pageAppeared(_ page: ShownPage) -> Task<Void, Never>? {
        visiblePages.insert(page)
        defer {
            syncContinuousDiscovery()
            syncDiagnosticsRunning()
        }
        switch page {
        case .home:
            syncClockRunning()
            return nil
        case .connections:
            syncClockRunning()
            scanIfPrimed()
            return nil
        case .editBinding:
            scanIfPrimed()
            return nil
        case .pcDetail:
            syncClockRunning()
            return nil
        case .setupPickPC:
            scanIfPrimed()
            return nil
        case .dim:
            syncClockRunning()
            dimDrift.start()
            return nil
        case .play:
            return nil
        case .support:
            return loadTips()
        case .diagnostics, .controller:
            return nil
        case .addByAddress:
            clearAddedByAddressNotice()
            return nil
        }
    }

    func pageDisappeared(_ page: ShownPage) {
        visiblePages.remove(page)
        switch page {
        case .home, .connections, .pcDetail:
            syncClockRunning()
        case .dim:
            syncClockRunning()
            dimDrift.stop()
        case .addByAddress:
            cancelCustomConnection()
        case .play, .setupPickPC, .editBinding, .support, .diagnostics, .controller:
            break
        }
        syncContinuousDiscovery()
        syncDiagnosticsRunning()
    }

    private func syncClockRunning() {
        let needsClock = !visiblePages.isDisjoint(with: [.home, .connections, .pcDetail, .dim])
        if needsClock {
            clock.start()
        } else {
            clock.stop()
        }
    }

    internal func syncDiagnosticsRunning() {
        let onLiveHome = visiblePages.contains(.home) && hasActiveStreamingSession
        let needsDiagnostics = !visiblePages.isDisjoint(with: [.diagnostics, .controller, .pcDetail]) || onLiveHome
        if needsDiagnostics {
            diagnostics.start()
        } else {
            diagnostics.stop()
        }
    }
}
