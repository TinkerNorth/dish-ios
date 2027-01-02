// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Zero-Hz-idle Desktop Mode virtual mouse driver (`D-99`, `arch/03`, `N3`).
///
/// Stays completely dormant (0 Hz, zero timer wakeups) whenever sticks and
/// buttons are centered/released, waking on the first non-neutral `PadFeed`
/// edge and ticking at 60 Hz strictly while input is active. Releases every
/// held button/key cleanly on stop or pad detach.
@MainActor
package final class DesktopVirtualMouseDriver {
    private static let tickIntervalNs: UInt64 = 16_000_000

    private let processor: GamepadInputProcessor
    private var mappers: [String: DesktopVirtualMouseMapper] = [:]
    private var lastButtonsByPad: [String: UInt8] = [:]
    private var lastDpadByPad: [String: UInt8] = [:]
    private var combinedButtons: UInt8 = 0
    private var combinedDpad: UInt8 = 0
    private var isEnabled = false
    private var tickTask: Task<Void, Never>?

    package var onPointerRel: (@MainActor (Int16, Int16, UInt8, Int16, Int16) -> Void)?
    package var onKeyboard: (@MainActor (Bool, UInt16, UInt8) -> Void)?
    package var onToggleKeyboard: (@MainActor () -> Void)?

    package var isRunning: Bool {
        isEnabled
    }

    package var isTickLoopActive: Bool {
        tickTask != nil
    }

    package init(processor: GamepadInputProcessor) {
        self.processor = processor
    }

    isolated deinit {
        tickTask?.cancel()
    }

    package func setActive(_ active: Bool) {
        if active {
            start()
        } else {
            stop()
        }
    }

    package func start() {
        guard !isEnabled else { return }
        isEnabled = true
        wake()
    }

    /// Wakes the 60 Hz scan loop on any non-neutral pad report while enabled.
    package func wake() {
        guard isEnabled else { return }
        if !stepOnce() {
            armFeedsForNextWake()
            return
        }
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.tickIntervalNs)
                guard !Task.isCancelled, let self, isEnabled else { return }
                if !stepOnce() {
                    tickTask = nil
                    armFeedsForNextWake()
                    return
                }
            }
        }
    }

    package func stop() {
        isEnabled = false
        tickTask?.cancel()
        tickTask = nil
        releaseAllHeldInputs()
        mappers.removeAll(keepingCapacity: true)
        lastButtonsByPad.removeAll(keepingCapacity: true)
        lastDpadByPad.removeAll(keepingCapacity: true)
    }

    /// Evaluates one tick across active feeds; returns `true` while any pad
    /// holds non-neutral input and `false` once everything settles to rest.
    @discardableResult
    package func stepOnce() -> Bool {
        let active = processor.activeFeeds()
        pruneDetachedPads(keeping: Set(active.map(\.deviceId)))
        var totalDx = 0
        var totalDy = 0
        var totalScrollV = 0
        var totalScrollH = 0
        var toggleKeyboard = false
        var anyNonNeutral = false
        for entry in active {
            let report = entry.feed.record.read()?.filtered ?? .released
            if report != .released {
                anyNonNeutral = true
            }
            var mapper = mappers[entry.deviceId] ?? DesktopVirtualMouseMapper()
            let frame = mapper.map(report: report)
            mappers[entry.deviceId] = mapper
            lastButtonsByPad[entry.deviceId] = frame.buttons
            lastDpadByPad[entry.deviceId] = frame.dpadMask
            totalDx += Int(frame.dx)
            totalDy += Int(frame.dy)
            totalScrollV += Int(frame.scrollV)
            totalScrollH += Int(frame.scrollH)
            if frame.toggleVirtualKeyboard {
                toggleKeyboard = true
            }
        }
        emitPointerIfChanged(
            dx: Int16(clamping: totalDx),
            dy: Int16(clamping: totalDy),
            scrollV: Int16(clamping: totalScrollV),
            scrollH: Int16(clamping: totalScrollH)
        )
        emitDpadChanges()
        if toggleKeyboard {
            onToggleKeyboard?()
        }
        return anyNonNeutral || combinedButtons != 0 || combinedDpad != 0
    }

    private func armFeedsForNextWake() {
        for entry in processor.activeFeeds() {
            entry.feed.desktopActivityArmed.store(false, ordering: .releasing)
        }
    }

    private func pruneDetachedPads(keeping activeIds: Set<String>) {
        for id in Array(mappers.keys) where !activeIds.contains(id) {
            mappers.removeValue(forKey: id)
            lastButtonsByPad.removeValue(forKey: id)
            lastDpadByPad.removeValue(forKey: id)
        }
    }

    private func emitPointerIfChanged(dx: Int16, dy: Int16, scrollV: Int16, scrollH: Int16) {
        let nextButtons = lastButtonsByPad.values.reduce(UInt8(0)) { $0 | $1 }
        if dx != 0 || dy != 0 || scrollV != 0 || scrollH != 0 || nextButtons != combinedButtons {
            combinedButtons = nextButtons
            onPointerRel?(dx, dy, nextButtons, scrollV, scrollH)
        }
    }

    private func emitDpadChanges() {
        let nextDpad = lastDpadByPad.values.reduce(UInt8(0)) { $0 | $1 }
        guard nextDpad != combinedDpad else { return }
        let changed = nextDpad ^ combinedDpad
        combinedDpad = nextDpad
        for entry in DesktopVirtualMouseMapper.dpadArrowUsages where (changed & entry.bit) != 0 {
            onKeyboard?((nextDpad & entry.bit) != 0, entry.hidUsage, 0)
        }
    }

    private func releaseAllHeldInputs() {
        if combinedButtons != 0 {
            combinedButtons = 0
            onPointerRel?(0, 0, 0, 0, 0)
        }
        if combinedDpad != 0 {
            let held = combinedDpad
            combinedDpad = 0
            for entry in DesktopVirtualMouseMapper.dpadArrowUsages where (held & entry.bit) != 0 {
                onKeyboard?(false, entry.hidUsage, 0)
            }
        }
    }
}
