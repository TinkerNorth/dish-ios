// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Owns live per-controller REST convergence (`PUT`/`DELETE /api/connections/{id}/controllers/{idx}`),
/// motion backend status recording, and slot apply result tracking.
@MainActor
final class SatelliteSlotSyncCoordinator {
    let motionStatus = MotionBackendStatusStore()
    private let auth: SatelliteAuthContext
    var onSlotApplied: (@MainActor (String, String) -> Void)?
    var onSlotNotApplied: (@MainActor (String, String) -> Void)?
    var onTerminalAuth: (@MainActor (String, Bool) -> Void)?
    var onRefreshTypes: (@MainActor (WifiConnection, String) -> Void)?
    var onHealMouseGrant: (@MainActor (WifiConnection) async -> Void)?

    init(auth: SatelliteAuthContext) {
        self.auth = auth
    }

    func syncSlots(_ conn: WifiConnection) async {
        guard conn.hasLiveSession, let connectionId = conn.connectionId else { return }
        let revision = conn.sessionRevision
        conn.setSlotSyncInFlight(true)
        defer {
            if conn.sessionRevision == revision {
                conn.setSlotSyncInFlight(false)
            }
        }
        onRefreshTypes?(conn, conn.id)
        for request in conn.takeSlotRequests() {
            guard conn.isCurrent(request) else { continue }
            await syncIndex(request, conn: conn, connectionId: connectionId)
            guard conn.sessionRevision == revision else { return }
            conn.finishSlotSync(request)
        }
        if conn.hasLiveSession, conn.connectionId == connectionId, conn.wantsMouseControl != conn.mouseControlGranted {
            await onHealMouseGrant?(conn)
        }
    }

    func resendSlot(_ slotId: String, on conn: WifiConnection) async {
        guard let index = conn.controllerIndex(of: slotId) else { return }
        conn.convergeIndices([index])
        await syncSlots(conn)
    }

    func recordSessionSlots(
        _ controllers: [ControllerApplyDto],
        sent: SatelliteSlotTable,
        on conn: WifiConnection,
        registering: Set<Int> = []
    ) -> Set<Int> {
        let previous = sent.descriptorsByIndex()
        let current = conn.slotTable.descriptorsByIndex()
        var changed = changedIndices(previous, current)
        for index in previous.keys where sent.slotId(at: index) != conn.slotId(at: index) {
            changed.insert(index)
        }
        let confirmed = controllers.filter { previous[$0.ctrlIdx] != nil && !changed.contains($0.ctrlIdx) }
        for descriptor in sent.descriptors where !changed.contains(descriptor.ctrlIdx) {
            guard conn.state == .linking || registering.contains(descriptor.ctrlIdx) else { continue }
            let applied = confirmed.first { $0.ctrlIdx == descriptor.ctrlIdx }
            recordSlotOutcome(applied, index: descriptor.ctrlIdx, conn: conn)
        }
        recordSessionBackend(confirmed, on: conn)
        return changed
    }

    func recordSlotOutcome(_ applied: ControllerApplyDto?, index: Int, conn: WifiConnection) {
        guard let slotId = conn.slotId(at: index) else { return }
        if let applied {
            conn.recordSlotApply(SlotApply(appliedType: applied.appliedType, backend: applied.backend, result: applied.result), for: slotId)
        }
        if let applied, applied.slotIsLive {
            conn.markBackendApplySucceeded()
            conn.markSlotApplied(slotId)
            motionStatus.setStatus(
                MotionBackendStatus(sinkSupportedForType: applied.motionSinkSupportedForType, backendOk: applied.motionBackendOk),
                for: SlotKey(connectionId: conn.id, slotId: slotId)
            )
            onSlotApplied?(conn.id, slotId)
        } else {
            if applied?.resultCode == .backendUnavailable {
                conn.markBackendApplyUnavailable()
            }
            onSlotNotApplied?(slotId, conn.id)
        }
    }

    func recordSessionBackend(_ controllers: [ControllerApplyDto], on conn: WifiConnection) {
        if controllers.contains(where: { $0.resultCode == .backendUnavailable }) {
            conn.markBackendApplyUnavailable()
        } else if controllers.contains(where: \.slotIsLive) {
            conn.markBackendApplySucceeded()
        }
    }

    private func syncIndex(_ request: WifiConnection.SlotRequest, conn: WifiConnection, connectionId: String) async {
        let index = request.index
        guard let slotId = conn.slotId(at: index), let descriptor = conn.descriptor(for: slotId) else {
            let server = conn.server
            _ = await auth.http.deleteController(
                ip: server.ip,
                port: server.httpPort,
                connectionId: connectionId,
                ctrlIdx: index,
                deviceId: auth.deviceId,
                hmacProof: auth.proofFor(conn.id)
            )
            return
        }
        let server = conn.server
        let resp = await auth.http.putController(
            ip: server.ip,
            port: server.httpPort,
            connectionId: connectionId,
            deviceId: auth.deviceId,
            hmacProof: auth.proofFor(conn.id),
            descriptor: descriptor
        )
        guard conn.isCurrent(request), conn.hasLiveSession else { return }
        if resp.unauthorized || resp.verdict == .unauthorized {
            onTerminalAuth?(conn.id, false)
            return
        }
        guard conn.slotId(at: descriptor.ctrlIdx) == slotId, conn.descriptor(for: slotId) == descriptor else { return }
        if resp.controller.map(\.slotIsLive) ?? false {
            conn.setLastAppliedEpoch(resp.epoch)
        }
        recordSlotOutcome(resp.controller, index: descriptor.ctrlIdx, conn: conn)
    }
}
