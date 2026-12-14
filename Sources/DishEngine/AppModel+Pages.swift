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
    /// The Add a PC by address / Custom connection sheet words only its own attempt's failure.
    case addByAddress
    /// Browses for Moonlight hosts as it opens, and ends a pairing it leaves behind.
    case moonlightHosts
}

/// The pages' lifecycle intents.
package extension AppModel {
    /// The task a page started, when it asked for one, so a test can wait
    /// for it.
    @discardableResult
    func pageAppeared(_ page: ShownPage) -> Task<Void, Never>? {
        visiblePages.insert(page)
        defer { syncContinuousDiscovery() }
        switch page {
        case .home:
            syncClockRunning()
            return nil
        case .connections:
            syncClockRunning()
            scanIfPrimed()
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
            syncDiagnosticsRunning()
            return nil
        case .addByAddress:
            clearAddedByAddressNotice()
            return nil
        case .moonlightHosts:
            scanMoonlightHosts()
            return nil
        }
    }

    func pageDisappeared(_ page: ShownPage) {
        visiblePages.remove(page)
        switch page {
        case .home, .connections:
            syncClockRunning()
        case .dim:
            syncClockRunning()
            dimDrift.stop()
        case .addByAddress:
            clearCustomConnectionCompletion()
        case .play, .setupPickPC, .support:
            break
        case .diagnostics, .controller:
            syncDiagnosticsRunning()
        case .moonlightHosts:
            leftMoonlightHosts()
        }
        syncContinuousDiscovery()
    }

    private func syncClockRunning() {
        let needsClock = !visiblePages.isDisjoint(with: [.home, .connections, .dim])
        if needsClock {
            clock.start()
        } else {
            clock.stop()
        }
    }

    private func syncDiagnosticsRunning() {
        let needsDiagnostics = !visiblePages.isDisjoint(with: [.diagnostics, .controller])
        if needsDiagnostics {
            diagnostics.start()
        } else {
            diagnostics.stop()
        }
    }
}
