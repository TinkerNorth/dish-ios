// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Alive tick, slot sync requests, and slot-table editing on `WifiConnection`.
extension WifiConnection {

    enum TickOutcome {
        case running
        case sessionEnded
    }

    struct SlotRequest {
        let index: Int
        let revision: UInt64
    }

    // MARK: - Alive Tick & Reconcile

    func startAliveTick() {
        let interval = tickIntervalNs
        let task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self else { return }
                if aliveTick() == .sessionEnded {
                    return
                }
            }
        }
        mutateRuntime { $0.aliveTask = task }
    }

    @discardableResult
    func aliveTick() -> TickOutcome {
        guard let live = client else {
            readRuntime(\.hooks).onDead()
            return .sessionEnded
        }
        tickSnapshotsAndRekey(live)
        let closeReason = live.sessionCloseReason.load(ordering: .acquiring)
        if closeReason >= 0 {
            readRuntime(\.hooks).onClose(UInt8(truncatingIfNeeded: closeReason))
            return .sessionEnded
        }
        guard live.connectionAlive.load(ordering: .acquiring) else {
            readRuntime(\.hooks).onDead()
            return .sessionEnded
        }
        flipLiveOrFaltering(live)
        publishLatency(live)
        evaluateReconcile()
        return .running
    }

    private func flipLiveOrFaltering(_ live: SatelliteClient) {
        let faltering = live.missedAcks.load(ordering: .acquiring) >= ProtocolConstants.heartbeatMissNotResponding
        let want: SessionState = faltering ? .faltering : .live
        if state != want, hasLiveSession {
            setSessionState(want)
        }
    }

    private func publishLatency(_ live: SatelliteClient) {
        let snapshot = live.latencySnapshot()
        let rounded = snapshot.p50OneWayMs.map { ($0 * 10).rounded() / 10 }
        telemetry.update(rounded)
        latencySamples = snapshot.samples
        if snapshot.samples > 0, !hasReached {
            hasReached = true
        }
    }

    private func evaluateReconcile() {
        guard !reconcileInFlight, let ack = lastHeartbeatAck else { return }
        let drifted = reconcileNeeded(
            serverEpoch: Int(ack.epoch),
            serverBitmap: Int(ack.bitmap),
            lastAppliedEpoch: lastAppliedEpoch,
            expectedBitmap: expectedBitmap(slotTable.appliedSlots())
        )
        if drifted {
            readRuntime(\.hooks).reconcile()
        }
    }

    private func tickSnapshotsAndRekey(_ live: SatelliteClient) {
        lastHeartbeatAck = live.heartbeatAckSnapshot()
        let nextOther = lastHeartbeatAck.map {
            SatelliteSlots.elsewhereSlots(totalActive: $0.activeCount, activeBitmap: $0.bitmap)
        } ?? 0
        if nextOther != otherSlots {
            otherSlots = nextOther
        }
        let refused = live.pointerRefused.load(ordering: .acquiring)
        if refused != pointerRefused {
            pointerRefused = refused
        }
        let needsRekey = counterNeedsRepush(live.sendCounter)
        if needsRekey, !readRuntime(\.rekeyRequested) {
            mutateRuntime { $0.rekeyRequested = true }
            onRekeyNeeded?()
        }
        if !needsRekey {
            mutateRuntime { $0.rekeyRequested = false }
        }
    }

    // MARK: - Controller Requests & Renewal

    func convergeIndices(_ indices: Set<Int>) {
        guard hasLiveSession, !indices.isEmpty else { return }
        mutateRuntime { rt in
            for index in indices {
                rt.syncingIndices[index] = nil
            }
            rt.pendingIndices.formUnion(indices)
        }
        onTopologyChanged?()
    }

    func takeSlotRequests() -> [SlotRequest] {
        mutateRuntime { rt in
            rt.slotSyncRevision &+= 1
            let requests = rt.pendingIndices.sorted().map { SlotRequest(index: $0, revision: rt.slotSyncRevision) }
            rt.pendingIndices = []
            for request in requests {
                rt.syncingIndices[request.index] = request.revision
            }
            return requests
        }
    }

    func isCurrent(_ request: SlotRequest) -> Bool {
        readRuntime { $0.syncingIndices[request.index] == request.revision }
    }

    func finishSlotSync(_ request: SlotRequest) {
        if isCurrent(request) {
            mutateRuntime { $0.syncingIndices[request.index] = nil }
        }
    }

    func adoptRenewal(epoch: Int) -> Set<Int> {
        let registering = mutateRuntime { rt -> Set<Int> in
            let active = rt.pendingIndices.union(rt.syncingIndices.keys)
            rt.syncingIndices = [:]
            rt.pendingIndices = []
            rt.sessionRevision &+= 1
            rt.reconcileInFlight = false
            rt.lastAppliedEpoch = epoch
            return active
        }
        setRegisteringController(false)
        return registering
    }

    func setLastAppliedEpoch(_ epoch: Int) {
        lastAppliedEpoch = epoch
    }

    func setReconcileInFlight(_ inFlight: Bool) {
        reconcileInFlight = inFlight
    }

    func setSlotSyncInFlight(_ inFlight: Bool) {
        setRegisteringController(inFlight || !readRuntime(\.syncingIndices).isEmpty)
    }

    // MARK: - Slots

    var maxControllers: Int {
        slotTable.maxControllers
    }

    func setMaxControllers(_ count: Int) {
        let clamped = min(max(count, 1), ProtocolConstants.maxControllersPerConnection)
        if slotTable.maxControllers != clamped {
            editSlots { $0.maxControllers = clamped }
        }
    }

    var boundSlotIds: [String] {
        slotTable.boundSlotIds
    }

    var hasRoomForAnotherSlot: Bool {
        slotTable.hasRoom
    }

    func controllerIndex(of slotId: String) -> Int? {
        slotTable.controllerIndex(of: slotId)
    }

    func slotId(at index: Int) -> String? {
        slotTable.slotId(at: index)
    }

    func descriptor(for slotId: String) -> ControllerDescriptor? {
        slotTable.descriptor(for: slotId)
    }

    var desiredDescriptors: [ControllerDescriptor] {
        slotTable.descriptors
    }

    func desiredSlots() -> [DesiredSlot] {
        slotTable.desiredSlots()
    }

    func isSlotApplied(_ slotId: String) -> Bool {
        slotTable.isApplied(slotId)
    }

    func applyCount(of slotId: String) -> Int {
        slotTable.applyCount(of: slotId)
    }

    @discardableResult
    func attachSlot(_ slotId: String, controllerType: Int, capabilities: ControllerCapabilities, emulateAs: EmulatedPad) -> Int? {
        let before = slotTable.descriptor(for: slotId)
        let index = editSlots { $0.attach(slotId, controllerType: controllerType, capabilities: capabilities, emulateAs: emulateAs) }
        guard let index else { return nil }
        if before != nil, before == slotTable.descriptor(for: slotId) {
            convergeIndices([index])
        }
        return index
    }

    func detachSlot(_ slotId: String) {
        editSlots { $0.detach(slotId) }
    }

    func markSlotApplied(_ slotId: String) {
        editSlots { $0.markApplied(slotId) }
    }

    func recordSlotApply(_ apply: SlotApply, for slotId: String) {
        editSlots { $0.recordApply(apply, for: slotId) }
    }

    var slotsInIndexOrder: [(slotId: String, slot: SatelliteSlot, descriptor: ControllerDescriptor)] {
        slotTable.boundSlotIds.compactMap { slotId in
            guard let slot = slotTable.slots[slotId], let descriptor = slotTable.descriptor(for: slotId) else { return nil }
            return (slotId, slot, descriptor)
        }
    }

    func setCapabilities(_ capabilities: ControllerCapabilities, for slotId: String) {
        editSlots { $0.setCapabilities(capabilities, for: slotId) }
    }

    func setEmulateAs(_ pad: EmulatedPad, for slotId: String) {
        editSlots { $0.setEmulateAs(pad, for: slotId) }
    }

    func setControllerType(_ type: Int, for slotId: String) {
        editSlots { $0.setControllerType(type, for: slotId) }
    }

    func setTypeOffersDs4(_ offers: Bool, for slotId: String) {
        editSlots { $0.setTypeOffersDs4(offers, for: slotId) }
    }

    func setForwardingFlags(_ flags: ForwardingFlags) {
        editSlots { $0.connectionFlags = flags }
    }

    func setSlotFlags(_ flags: [String: ForwardingFlags]) {
        editSlots { $0.slotFlags = flags }
    }

    func setHostMouseControl(_ available: Bool) {
        editSlots { $0.hostMouseControl = available }
    }

    var hostMouseControl: Bool {
        slotTable.hostMouseControl
    }

    var wantsMouseControl: Bool {
        sessionPointerActive || slotTable.wantsMouseControl
    }

    func setSessionPointerActive(_ active: Bool) {
        guard sessionPointerActive != active else { return }
        sessionPointerActive = active
        if hasLiveSession {
            onTopologyChanged?()
        }
    }

    func typeOffersDs4(for slotId: String) -> Bool {
        slotTable.typeOffersDs4(for: slotId)
    }
}
