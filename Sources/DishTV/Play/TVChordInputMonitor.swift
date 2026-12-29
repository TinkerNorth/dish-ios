// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if os(tvOS)
import Foundation

/// Off-`@MainActor` event-driven controller chord actor (`D-97`, `D-109`):
/// fires strictly on `GCController` button edges and spawns a single cancellable
/// 800 ms hold task ONLY while `Start` is held alone (0 Hz idle in Game Mode,
/// strict Swift concurrency isolation, zero `@MainActor` polling timer).
actor TVChordInputMonitor {
    private var machines: [ObjectIdentifier: TVControllerChordMachine] = [:]
    private var pressedMasks: [ObjectIdentifier: UInt8] = [:]
    private var holdTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var onSummonOverlay: @MainActor () -> Void = {}
    private var onToggleInputMode: @MainActor () -> Void = {}
    private var suppressed = false

    func configure(
        onSummonOverlay: @escaping @MainActor () -> Void,
        onToggleInputMode: @escaping @MainActor () -> Void
    ) {
        self.onSummonOverlay = onSummonOverlay
        self.onToggleInputMode = onToggleInputMode
    }

    func setSuppressed(_ value: Bool) {
        suppressed = value
        if value {
            for task in holdTasks.values {
                task.cancel()
            }
            holdTasks.removeAll(keepingCapacity: true)
        }
    }

    func detach(id: ObjectIdentifier) {
        holdTasks.removeValue(forKey: id)?.cancel()
        machines.removeValue(forKey: id)
        pressedMasks.removeValue(forKey: id)
    }

    func stopAll() {
        for task in holdTasks.values {
            task.cancel()
        }
        holdTasks.removeAll()
        machines.removeAll()
        pressedMasks.removeAll()
    }

    func setButton(id: ObjectIdentifier, bit: UInt8, pressed: Bool) {
        var mask = pressedMasks[id] ?? 0
        if pressed {
            mask |= bit
        } else {
            mask &= ~bit
        }
        pressedMasks[id] = mask
        evaluate(
            id: id,
            lb: (mask & 0x01) != 0,
            rb: (mask & 0x02) != 0,
            select: (mask & 0x04) != 0,
            start: (mask & 0x08) != 0
        )
    }

    func evaluate(id: ObjectIdentifier, lb: Bool, rb: Bool, select: Bool, start: Bool) {
        guard !suppressed else { return }
        let nowMs = DispatchTime.now().uptimeNanoseconds / 1_000_000
        var machine = machines[id] ?? TVControllerChordMachine()
        let result = machine.step(
            leftShoulder: lb,
            rightShoulder: rb,
            selectPressed: select,
            startPressed: start,
            nowMs: nowMs
        )
        machines[id] = machine
        if result.summonOverlay {
            holdTasks.removeValue(forKey: id)?.cancel()
            let cb = onSummonOverlay
            Task { @MainActor in cb() }
            return
        }
        if result.toggleInputMode {
            holdTasks.removeValue(forKey: id)?.cancel()
            let cb = onToggleInputMode
            Task { @MainActor in cb() }
            return
        }
        updateHoldTimer(id: id, startOnly: start && !lb && !rb && !select)
    }

    private func updateHoldTimer(id: ObjectIdentifier, startOnly: Bool) {
        guard startOnly else {
            holdTasks.removeValue(forKey: id)?.cancel()
            return
        }
        guard holdTasks[id] == nil else { return }
        holdTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await self?.fireStartHold(id: id)
        }
    }

    private func fireStartHold(id: ObjectIdentifier) {
        holdTasks.removeValue(forKey: id)
        guard !suppressed else { return }
        var cur = machines[id] ?? TVControllerChordMachine()
        let fireMs = DispatchTime.now().uptimeNanoseconds / 1_000_000
        let fired = cur.step(leftShoulder: false, rightShoulder: false, selectPressed: false, startPressed: true, nowMs: fireMs)
        machines[id] = cur
        if fired.toggleInputMode {
            let cb = onToggleInputMode
            Task { @MainActor in cb() }
        }
    }
}
#endif
