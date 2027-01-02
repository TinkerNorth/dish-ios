// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization

/// Wait-free callback container notified strictly on rare Play chord trigger edges.
package final class PlayChordCallbacks: Sendable {
    package let onOverlayChord: @Sendable () -> Void
    package let onModeToggleChord: @Sendable () -> Void
    package let onStartHoldArmed: @Sendable () -> Void
    package let onDesktopActivity: @Sendable () -> Void

    package init(
        onOverlayChord: @escaping @Sendable () -> Void,
        onModeToggleChord: @escaping @Sendable () -> Void,
        onStartHoldArmed: @escaping @Sendable () -> Void = {},
        onDesktopActivity: @escaping @Sendable () -> Void = {}
    ) {
        self.onOverlayChord = onOverlayChord
        self.onModeToggleChord = onModeToggleChord
        self.onStartHoldArmed = onStartHoldArmed
        self.onDesktopActivity = onDesktopActivity
    }
}

/// Zero-allocation, lock-free Play chord filter integrated directly into `PadFeed`
/// (`LH-XPLAT-10`): strips `LB+RB+Select+Start` and `Hold Start 800 ms` bits BEFORE
/// wire send so zero chord buttons ever leak to the active PC game.
extension PadFeed {
    private static var holdFiredBit: UInt64 {
        1
    }

    private static var overlayLatchedBit: UInt64 {
        2
    }

    func resetPlayChordState() {
        chordStartSinceNs.store(0, ordering: .releasing)
        chordFlags.store(0, ordering: .releasing)
    }

    func publishFiltered(_ filtered: GamepadReport, nowNs: UInt64) {
        let mode = playModeWord.load(ordering: .acquiring)
        let chordsEnabled = (mode & 1) != 0
        let rawSuppressed = (mode & 2) != 0
        guard chordsEnabled else {
            if !rawSuppressed {
                sendOnCurrentRoute(filtered)
            }
            return
        }
        let outcome = filterPlayChords(filtered, nowNs: nowNs)
        guard !rawSuppressed else {
            if filtered != .released, !desktopActivityArmed.exchange(true, ordering: .acquiringAndReleasing) {
                chordCallbacks.withValue { $0?.onDesktopActivity() }
            }
            return
        }
        if outcome.emitSyntheticStartTap {
            let withStart = GamepadReport(
                buttons: outcome.wireReport.buttons | HoldStartSuppressor.startBit,
                lt: outcome.wireReport.lt,
                rt: outcome.wireReport.rt,
                lx: outcome.wireReport.lx,
                ly: outcome.wireReport.ly,
                rx: outcome.wireReport.rx,
                ry: outcome.wireReport.ry,
                extButtons: outcome.wireReport.extButtons
            )
            sendOnCurrentRoute(withStart)
        }
        sendOnCurrentRoute(outcome.wireReport)
    }

    /// Evaluates elapsed Start-hold duration when no further HID reports arrive
    /// while Start is held still (invoked from the single-shot 800 ms watchdog).
    package func pollPlayStartHold(nowNs: UInt64 = uptimeNs()) {
        guard arePlayChordsEnabled else { return }
        let since = chordStartSinceNs.load(ordering: .acquiring)
        guard since != 0, nowNs >= since, (nowNs &- since) >= HoldStartSuppressor.holdThresholdNs else { return }
        if claimHoldFiredFlag(), chordStartSinceNs.load(ordering: .acquiring) == since {
            chordCallbacks.withValue { $0?.onModeToggleChord() }
        }
    }

    private func filterPlayChords(_ report: GamepadReport, nowNs: UInt64) -> (wireReport: GamepadReport, emitSyntheticStartTap: Bool) {
        if let stripped = filterOverlayChord(report) {
            return (stripped, false)
        }
        return filterStartHold(report, nowNs: nowNs)
    }

    private func filterOverlayChord(_ report: GamepadReport) -> GamepadReport? {
        let allDown = (report.buttons & OverlayChordDetector.chordMask) == OverlayChordDetector.chordMask
        let wasLatched = (chordFlags.load(ordering: .acquiring) & Self.overlayLatchedBit) != 0
        if allDown {
            if !wasLatched {
                updateChordFlag(Self.overlayLatchedBit, set: true)
                chordStartSinceNs.store(0, ordering: .releasing)
                updateChordFlag(Self.holdFiredBit, set: false)
                chordCallbacks.withValue { $0?.onOverlayChord() }
            }
            return report.strippingButtons(OverlayChordDetector.chordMask)
        }
        if wasLatched {
            if (report.buttons & OverlayChordDetector.chordMask) != 0 {
                return report.strippingButtons(OverlayChordDetector.chordMask)
            }
            updateChordFlag(Self.overlayLatchedBit, set: false)
        }
        return nil
    }

    private func filterStartHold(_ report: GamepadReport, nowNs: UInt64) -> (wireReport: GamepadReport, emitSyntheticStartTap: Bool) {
        let startDown = (report.buttons & HoldStartSuppressor.startBit) != 0
        let wire = report.strippingButtons(HoldStartSuppressor.startBit)
        if startDown {
            let since = chordStartSinceNs.load(ordering: .acquiring)
            if since == 0 {
                updateChordFlag(Self.holdFiredBit, set: false)
                chordStartSinceNs.store(max(nowNs, 1), ordering: .releasing)
                chordCallbacks.withValue { $0?.onStartHoldArmed() }
                return (wire, false)
            }
            if nowNs >= since, (nowNs &- since) >= HoldStartSuppressor.holdThresholdNs, claimHoldFiredFlag() {
                chordCallbacks.withValue { $0?.onModeToggleChord() }
            }
            return (wire, false)
        }
        let prevSince = chordStartSinceNs.exchange(0, ordering: .acquiringAndReleasing)
        guard prevSince != 0 else { return (report, false) }
        let wasHold = (chordFlags.load(ordering: .acquiring) & Self.holdFiredBit) != 0
        updateChordFlag(Self.holdFiredBit, set: false)
        return (wire, !wasHold)
    }

    private func claimHoldFiredFlag() -> Bool {
        while true {
            let flags = chordFlags.load(ordering: .acquiring)
            guard (flags & Self.holdFiredBit) == 0 else { return false }
            let (exchanged, _) = chordFlags.compareExchange(
                expected: flags,
                desired: flags | Self.holdFiredBit,
                ordering: .acquiringAndReleasing
            )
            if exchanged {
                return true
            }
        }
    }

    private func updateChordFlag(_ bit: UInt64, set: Bool) {
        while true {
            let flags = chordFlags.load(ordering: .acquiring)
            let next = set ? (flags | bit) : (flags & ~bit)
            let (exchanged, _) = chordFlags.compareExchange(
                expected: flags,
                desired: next,
                ordering: .acquiringAndReleasing
            )
            if exchanged {
                return
            }
        }
    }
}
