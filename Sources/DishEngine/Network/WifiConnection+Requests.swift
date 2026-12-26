// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

// MARK: - Alive tick & controller/reconcile requests

extension WifiConnection {

    enum TickOutcome {
        case running
        case sessionEnded
    }

    func startAliveTick() {
        let interval = tickIntervalNs
        aliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self else { return }
                if aliveTick() == .sessionEnded {
                    return
                }
            }
        }
    }

    /// One alive poll: a latched close first, then death, then the live and
    /// faltering flip, then the readouts and the drift check.
    @discardableResult
    func aliveTick() -> TickOutcome {
        guard let live = client else {
            hooks.onDead()
            return .sessionEnded
        }
        tickSnapshotsAndRekey(live)
        let closeReason = live.sessionCloseReason.get()
        if closeReason >= 0 {
            hooks.onClose(UInt8(truncatingIfNeeded: closeReason))
            return .sessionEnded
        }
        guard live.connectionAlive.get() else {
            hooks.onDead()
            return .sessionEnded
        }
        flipLiveOrFaltering(live)
        publishLatency(live)
        evaluateReconcile()
        return .running
    }

    private func flipLiveOrFaltering(_ live: SatelliteClient) {
        let faltering = live.missedAcks.get() >= ProtocolConstants.heartbeatMissNotResponding
        let want: SessionState = faltering ? .faltering : .live
        if state != want, hasLiveSession {
            state = want
        }
    }

    /// Written into the isolated telemetry holder only when the displayed figure
    /// moved, so structural connection observers never churn on heartbeat ticks.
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
            hooks.reconcile()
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
        let refused = live.pointerRefused.get()
        if refused != pointerRefused {
            pointerRefused = refused
        }
        let needsRekey = counterNeedsRepush(live.sendCounter)
        if needsRekey, !rekeyRequested {
            rekeyRequested = true
            onRekeyNeeded?()
        }
        if !needsRekey {
            rekeyRequested = false
        }
    }

    // MARK: - Controller requests

    /// Queue the indices for the manager's per-slot routes; nothing while no
    /// session, whose next PUT carries the whole set.
    func convergeIndices(_ indices: Set<Int>) {
        guard hasLiveSession, !indices.isEmpty else { return }
        for index in indices {
            syncingIndices[index] = nil
        }
        pendingIndices.formUnion(indices)
        onTopologyChanged?()
    }

    /// Reapplying the same pad can send an identical descriptor. Only the
    /// latest request for its index can complete the current apply.
    func takeSlotRequests() -> [SlotRequest] {
        slotSyncRevision &+= 1
        let requests = pendingIndices.sorted().map { SlotRequest(index: $0, revision: slotSyncRevision) }
        pendingIndices = []
        for request in requests {
            syncingIndices[request.index] = request.revision
        }
        return requests
    }

    func isCurrent(_ request: SlotRequest) -> Bool {
        syncingIndices[request.index] == request.revision
    }

    func finishSlotSync(_ request: SlotRequest) {
        if isCurrent(request) {
            syncingIndices[request.index] = nil
        }
    }

    // MARK: - Reconcile state

    /// A new grant replaces the outstanding slot requests. Hand their
    /// registrations to the grant before dropping replies to the old session.
    func adoptRenewal(epoch: Int) -> Set<Int> {
        let registering = pendingIndices.union(syncingIndices.keys)
        syncingIndices = [:]
        pendingIndices = []
        sessionRevision &+= 1
        isRegisteringController = false
        reconcileInFlight = false
        lastAppliedEpoch = epoch
        return registering
    }

    func setLastAppliedEpoch(_ epoch: Int) {
        lastAppliedEpoch = epoch
    }

    func setReconcileInFlight(_ inFlight: Bool) {
        reconcileInFlight = inFlight
    }

    func setSlotSyncInFlight(_ inFlight: Bool) {
        isRegisteringController = inFlight || !syncingIndices.isEmpty
    }
}
