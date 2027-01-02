// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Owns persisted Moonlight host records (`rememberedHosts`), standing pad
/// bindings (`rememberedBindings`), remembered app picks, and emulated-type picks.
@MainActor
@Observable
final class MoonlightBindingMemory {
    var rememberedHosts: [RememberedMoonlightHost] = [] {
        didSet {
            rememberedHostsById = Dictionary(rememberedHosts.map { ($0.id, $0) }) { first, _ in first }
        }
    }

    var rememberedBindings: [RememberedMoonlightBinding] = []

    @ObservationIgnored private var rememberedHostsById: [String: RememberedMoonlightHost] = [:]
    @ObservationIgnored let store: MoonlightHostStore
    @ObservationIgnored var onPoolChanged: (@MainActor () -> Void)?

    init(store: MoonlightHostStore) {
        self.store = store
        rememberedHosts = store.hosts()
        rememberedHostsById = Dictionary(rememberedHosts.map { ($0.id, $0) }) { first, _ in first }
        rememberedBindings = store.bindings()
    }

    func rememberedHost(id: String) -> RememberedMoonlightHost? {
        guard !rememberedHosts.isEmpty else { return nil }
        return rememberedHostsById[id]
    }

    func rememberInterest(_ host: MoonlightHost) {
        guard store.host(id: host.id) == nil else { return }
        rememberPaired(host, paired: false)
    }

    func rememberApp(hostId: String, appId: String, appName: String, fallbackHost: () -> MoonlightHost?) {
        guard var record = store.host(id: hostId) else {
            guard let host = fallbackHost() else { return }
            rememberPaired(host, appId: appId, appName: appName, paired: false)
            return
        }
        record.lastAppId = appId
        record.lastAppName = appName
        store.put(record)
        publishRemembered()
    }

    func rememberedEmulatedType(hostId: String) -> UInt8 {
        MoonlightPadRules.migrateStoredType(store.host(id: hostId)?.emulatedType ?? Int(MoonlightControllerType.auto))
    }

    func setEmulatedType(hostId: String, type: UInt8) {
        guard var record = store.host(id: hostId) else { return }
        record.emulatedType = Int(type)
        store.put(record)
        publishRemembered()
    }

    func rememberedAppId(hostId: String) -> String {
        store.host(id: hostId)?.lastAppId ?? ""
    }

    func rememberedAppName(hostId: String) -> String {
        store.host(id: hostId)?.lastAppName ?? ""
    }

    func rememberBinding(slotId: String, hostId: String, controllerType: Int) {
        store.putBinding(RememberedMoonlightBinding(slotId: slotId, hostId: hostId, controllerType: controllerType))
        publishBindings()
    }

    func forgetBinding(slotId: String) {
        store.removeBinding(slotId: slotId)
        publishBindings()
    }

    func publishBindings() {
        let rows = store.bindings()
        guard rows != rememberedBindings else { return }
        rememberedBindings = rows
    }

    func rememberPaired(
        _ host: MoonlightHost,
        appId: String? = nil,
        appName: String? = nil,
        paired: Bool,
        answeredUniqueId: String = ""
    ) {
        let known = store.host(id: host.id)
        let isPaired = paired || known?.paired == true
        let isRefused = paired ? false : (known?.refused ?? false)
        var record = RememberedMoonlightHost(host: host, paired: isPaired, refused: isRefused)
        record.uniqueId = answeredUniqueId.isEmpty ? (known?.uniqueId ?? "") : answeredUniqueId
        record.lastAppId = appId ?? known?.lastAppId ?? ""
        record.lastAppName = appName ?? known?.lastAppName ?? ""
        record.emulatedType = known?.emulatedType ?? Int(MoonlightControllerType.auto)
        store.put(record)
        publishRemembered()
    }

    /// Persists that a previously paired host stopped trusting this device or was
    /// replaced so restarts keep the row on `Needs pairing` rather than `Offline`.
    func noteTrustRevoked(hostId: String) {
        guard var record = store.host(id: hostId), record.paired || !record.refused else { return }
        record.paired = false
        record.refused = true
        store.put(record)
        publishRemembered()
    }

    func keepFirstUniqueId(_ hostId: String, _ info: MoonlightServerInfo) {
        guard var record = store.host(id: hostId), record.uniqueId.isEmpty, !info.uniqueId.isEmpty else { return }
        record.uniqueId = info.uniqueId
        store.put(record)
        publishRemembered()
    }

    func publishRemembered() {
        let rows = store.hosts()
        guard rows != rememberedHosts else { return }
        rememberedHosts = rows
        onPoolChanged?()
    }

    func removeHostAndBindings(id: String) {
        store.removeHost(id: id)
        for binding in store.bindings(forHost: id) {
            store.removeBinding(slotId: binding.slotId)
        }
        publishRemembered()
        publishBindings()
    }

    func migrateHostRecord(from id: String, to newId: String, record: RememberedMoonlightHost) {
        if newId != id {
            store.removeHost(id: id)
            for binding in store.bindings(forHost: id) {
                store.putBinding(RememberedMoonlightBinding(
                    slotId: binding.slotId,
                    hostId: newId,
                    controllerType: binding.controllerType
                ))
            }
        }
        store.put(record)
        publishBindings()
        publishRemembered()
    }
}
