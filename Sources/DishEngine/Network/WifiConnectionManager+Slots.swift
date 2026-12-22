// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// The live converge of a session's pads over the per-controller routes
/// (contract §Controller): each index whose descriptor changed is PUT whole,
/// or DELETEd once its pad let go, without rotating the token; the session
/// lives on either way.
extension WifiConnectionManager {

    /// Converge the indices the connection queued, lowest first.
    func syncSlots(_ conn: WifiConnection) async {
        guard conn.hasLiveSession, let connectionId = conn.connectionId else { return }
        let revision = conn.sessionRevision
        conn.setSlotSyncInFlight(true)
        defer {
            if conn.sessionRevision == revision {
                conn.setSlotSyncInFlight(false)
            }
        }
        refreshControllerTypes(conn, id: conn.id)
        let pending = conn.takePendingIndices()
        for index in pending.sorted() {
            guard conn.sessionRevision == revision else { return }
            await syncIndex(index, conn: conn, connectionId: connectionId)
        }
        guard conn.sessionRevision == revision else { return }
        await healMouseGrant(conn, connectionId: connectionId)
    }

    /// A whole PUT heals a mouse grant that differs from what the slots want.
    private func healMouseGrant(_ conn: WifiConnection, connectionId: String) async {
        guard conn.hasLiveSession, conn.connectionId == connectionId, conn.wantsMouseControl != conn.mouseControlGranted else { return }
        await rekeySession(conn)
    }

    /// Ask the satellite again for one bound slot: an apply on a binding it
    /// already carries, for the host to confirm.
    func resendSlot(_ slotId: String, on conn: WifiConnection) async {
        guard let index = conn.controllerIndex(of: slotId) else { return }
        conn.convergeIndices([index])
        await syncSlots(conn)
    }

    /// The index's pad, PUT whole; an index no pad holds is DELETEd.
    private func syncIndex(_ index: Int, conn: WifiConnection, connectionId: String) async {
        guard let slotId = conn.slotId(at: index), let descriptor = conn.descriptor(for: slotId) else {
            return await deleteSlot(index, conn: conn, connectionId: connectionId)
        }
        await putSlot(descriptor, slotId: slotId, conn: conn, connectionId: connectionId)
    }

    private func putSlot(_ descriptor: ControllerDescriptor, slotId: String, conn: WifiConnection, connectionId: String) async {
        let revision = conn.sessionRevision
        let server = conn.server
        let resp = await http.putController(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            deviceId: deviceId,
            hmacProof: proofFor(conn.id),
            descriptor: descriptor
        )
        guard conn.sessionRevision == revision, conn.hasLiveSession else { return }
        if resp.unauthorized || resp.verdict == .unauthorized {
            handleTerminalAuth(conn.id, loud: false)
            return
        }
        guard conn.slotId(at: descriptor.ctrlIdx) == slotId, conn.descriptor(for: slotId) == descriptor else { return }
        let landed = resp.controller.map(\.slotIsLive) ?? false
        if landed {
            conn.setLastAppliedEpoch(resp.epoch)
        }
        recordSlotOutcome(resp.controller, index: descriptor.ctrlIdx, conn: conn)
    }

    /// A replacement binding can offer the very same descriptor on the old
    /// index. Match both the owner and the descriptor before using the result.
    func recordSessionSlots(_ controllers: [ControllerApplyDto], sent: SatelliteSlotTable, on conn: WifiConnection) -> Set<Int> {
        let previous = sent.descriptorsByIndex()
        let current = conn.slotTable.descriptorsByIndex()
        var changed = changedIndices(previous, current)
        for index in previous.keys where sent.slotId(at: index) != conn.slotId(at: index) {
            changed.insert(index)
        }
        let confirmed = controllers.filter { previous[$0.ctrlIdx] != nil && !changed.contains($0.ctrlIdx) }
        // Only the initial grant completes registration. A renewal rotates the
        // existing session without replaying registration callbacks.
        if conn.state == .linking {
            for descriptor in sent.descriptors where !changed.contains(descriptor.ctrlIdx) {
                let applied = confirmed.first { $0.ctrlIdx == descriptor.ctrlIdx }
                recordSlotOutcome(applied, index: descriptor.ctrlIdx, conn: conn)
            }
        }
        recordSessionBackend(confirmed, on: conn)
        return changed
    }

    /// The slot still on the index the PUT carried takes its result; one
    /// that let go meanwhile has nothing to record.
    func recordSlotOutcome(_ applied: ControllerApplyDto?, index: Int, conn: WifiConnection) {
        guard let slotId = conn.slotId(at: index) else { return }
        if let applied {
            conn.recordSlotApply(SlotApply(appliedType: applied.appliedType, backend: applied.backend, result: applied.result), for: slotId)
        }
        if let applied, applied.slotIsLive {
            conn.markBackendApplySucceeded()
            conn.markSlotApplied(slotId)
            recordMotionStatus(applied, connectionId: conn.id, slotId: slotId)
            onSlotApplied?(conn.id, slotId)
        } else {
            if applied?.resultCode == .backendUnavailable {
                conn.markBackendApplyUnavailable()
            }
            reportSlotNotApplied(slotId, on: conn.id)
        }
    }

    /// The satellite's word on motion for the binding it just applied.
    private func recordMotionStatus(_ applied: ControllerApplyDto, connectionId: String, slotId: String) {
        motionStatus.setStatus(
            MotionBackendStatus(sinkSupportedForType: applied.motionSinkSupportedForType, backendOk: applied.motionBackendOk),
            for: SlotKey(connectionId: connectionId, slotId: slotId)
        )
    }

    /// A single denied slot takes precedence over its successful siblings.
    func recordSessionBackend(_ controllers: [ControllerApplyDto], on conn: WifiConnection) {
        if controllers.contains(where: { $0.resultCode == .backendUnavailable }) {
            conn.markBackendApplyUnavailable()
        } else if controllers.contains(where: \.slotIsLive) {
            conn.markBackendApplySucceeded()
        }
    }

    /// Best-effort: a failed DELETE self-heals through the enriched-ack
    /// reconcile or the next session PUT.
    private func deleteSlot(_ index: Int, conn: WifiConnection, connectionId: String) async {
        let server = conn.server
        _ = await http.deleteController(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            ctrlIdx: index,
            deviceId: deviceId,
            hmacProof: proofFor(conn.id)
        )
    }
}
