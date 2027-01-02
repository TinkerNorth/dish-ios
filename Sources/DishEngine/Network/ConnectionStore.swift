// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// The remembered satellites, their pairing keys and their TOFU pins. Rows,
/// the device id and the last sightings live in `UserDefaults`, as dish-mac
/// keeps them; pairing keys live in the injected `KeyStore` (the Keychain
/// in production); pins live in `CertPins`, which the TLS delegate reads off
/// the main actor. Rows are keyed on `DiscoveredServer.id` (contract
/// §Identity): a satellite that never advertised a machine id is keyed by
/// its address until it does, and its ghost row then collapses into the
/// stable one. Pins are keyed by host, the one thing the TLS layer knows at
/// verify time, and follow a satellite that moves address.
package final class ConnectionStore {
    private let defaults: UserDefaults
    private let keyStore: any KeyStore
    private let identityStore: any InstallIdentityStore
    private let settledDeviceId: String?
    /// The TOFU pins, shared with the TLS delegate.
    package let pins: CertPins

    static let legacyDeviceIdKey = "deviceId"
    static let screenGrantsKey = "screen_grants_v1"
    static let refusalsKey = "satellite_refusals_v1"
    private static let wifiListKey = "wifi_list"
    private static let lastSeenPrefix = "wifi_last_seen:"

    package init(
        defaults: UserDefaults,
        keyStore: any KeyStore,
        pins: CertPins,
        identityStore: any InstallIdentityStore = InMemoryInstallIdentityStore(),
        deviceId: String? = nil
    ) {
        self.defaults = defaults
        self.keyStore = keyStore
        self.pins = pins
        self.identityStore = identityStore
        settledDeviceId = deviceId
    }

    static func rememberedRows(from defaults: UserDefaults) -> [RememberedWifi] {
        switch PersistedJsonStore.loadData([RememberedWifi].self, from: defaults, forKey: wifiListKey) {
        case let .loaded(list): list
        case .missing, .corrupt: []
        }
    }

    /// Removes device-bound state from `UserDefaults` on backup restore (keeps
    /// the remembered PC list and TOFU pins so the person can re-pair once each).
    static func clearDeviceBoundState(from defaults: UserDefaults) {
        for key in [legacyDeviceIdKey, screenGrantsKey, refusalsKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Pre-warms pairing keys into the `KeyStore` cache off `@MainActor`.
    func warmKeyCache(ids: [String]) {
        guard !ids.isEmpty else { return }
        let keyStore = keyStore
        Task.detached(priority: .utility) {
            keyStore.warmCache(ids: ids)
        }
    }

    /// The satellite bindings kept across restarts, over the same defaults.
    @MainActor
    var bindingMemory: BindingMemoryStore {
        BindingMemoryStore(defaults: defaults)
    }

    /// Per-PC screen grants and remembered apps persisted across restarts (D-91).
    @MainActor
    func makeScreenGrantStore() -> ScreenGrantStore {
        ScreenGrantStore(defaults: defaults)
    }

    // MARK: - Device id

    /// Stable per-device id stored in `ThisDeviceOnly` Keychain (settled at
    /// startup by `InstallIdentity`). Never written to backup-eligible `UserDefaults`.
    func getOrCreateDeviceId() -> String {
        if let settledDeviceId, !settledDeviceId.isEmpty {
            return settledDeviceId
        }
        if let existing = identityStore.readDeviceId(), !existing.isEmpty {
            return existing
        }
        let fresh = InstallIdentity.mintSatelliteDeviceId()
        _ = identityStore.writeDeviceId(fresh)
        return fresh
    }

    // MARK: - Remembered servers

    func remembered() -> [RememberedWifi] {
        Self.rememberedRows(from: defaults)
    }

    /// Insert or refresh a satellite under its stable id. A result without a
    /// machine id only refreshes a stable row at its address; one with a
    /// machine id collapses the legacy ghosts at its address, carrying their
    /// key forward; a known satellite at a new address takes its pin along.
    func remember(_ server: DiscoveredServer) {
        if isBlank(server.machineId), refreshKnownBox(server) {
            return
        }
        let id = server.id
        if !isBlank(server.machineId) {
            collapseLegacyGhosts(server, stableId: id)
        }
        var list = remembered()
        let existingMac = list.first(where: { $0.id == id })?.macAddress
        let entry = RememberedWifi(
            id: id,
            name: server.name,
            ip: server.ip,
            udpPort: server.udpPort,
            pairPort: server.pairPort,
            httpPort: server.httpPort,
            machineId: server.machineId,
            macAddress: server.macAddress ?? existingMac
        )
        if let existingIndex = list.firstIndex(where: { $0.id == id }) {
            let old = list[existingIndex]
            if old == entry {
                return
            }
            migratePinOnAddressChange(oldIp: old.ip, newIp: server.ip)
            list[existingIndex] = entry
            persist(list)
            return
        }
        list.append(entry)
        persist(list)
    }

    /// Re-point remembered rows at a scan's addresses, so a reconnect after
    /// a DHCP move finds the satellite. Never adds a satellite.
    func refreshFromDiscovery(_ discovered: [DiscoveredServer]) {
        let rows = remembered()
        let knownIds = Set(rows.map(\.id))
        for server in discovered where !isBlank(server.machineId) {
            let upgradesLegacyRow = rows.contains { row in
                isBlank(row.machineId) && row.ip == server.ip && row.udpPort == server.udpPort
            }
            if knownIds.contains(server.id) || upgradesLegacyRow {
                remember(server)
            }
        }
    }

    /// Updates a remembered satellite's address and ports cleanly, preserving
    /// its pairing key and migrating its TLS TOFU pin when safe. Legacy rows
    /// without a `machineId` derive their id from `wifi:<ip>:<udpPort>` and
    /// migrate their pairing key and last sighting to the new id.
    @discardableResult
    func updateAddress(id: String, ip: String, httpPort: Int, pairPort: Int, udpPort: Int) -> RememberedWifi? {
        var list = remembered()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return nil }
        let old = list[index]
        let newId = isBlank(old.machineId) ? "wifi:\(ip):\(udpPort)" : old.id
        if newId != id, list.contains(where: { $0.id == newId }) {
            return nil
        }
        let updated = RememberedWifi(
            id: newId,
            name: old.name,
            ip: ip,
            udpPort: udpPort,
            pairPort: pairPort,
            httpPort: httpPort,
            machineId: old.machineId,
            macAddress: old.macAddress
        )
        if old.ip != ip {
            let otherUsesOldIp = list.enumerated().contains { $0.offset != index && $0.element.ip == old.ip }
            migratePinOnEditedAddress(oldIp: old.ip, newIp: ip, otherUsesOldIp: otherUsesOldIp)
        }
        if newId != id {
            if let key = sharedKey(for: id) {
                setSharedKey(key, for: newId)
            }
            keyStore.removePairingKey(for: id)
            if let seen = lastSeen(id) {
                markSeen(newId, at: seen)
            }
            defaults.removeObject(forKey: Self.lastSeenPrefix + id)
            migrateRefusal(from: id, to: newId, keepEvenIfKeyed: true)
        }
        list[index] = updated
        persist(list)
        return updated
    }

    /// The row, its key, its pin and its last sighting all go.
    func forget(_ id: String) {
        var list = remembered()
        if let row = list.first(where: { $0.id == id }) {
            forgetCertPin(host: row.ip)
        }
        list.removeAll { $0.id == id }
        persist(list)
        keyStore.removePairingKey(for: id)
        defaults.removeObject(forKey: Self.lastSeenPrefix + id)
        clearRefusal(of: id)
    }

    private func isWifiListCorrupt() -> Bool {
        if case .corrupt = PersistedJsonStore.loadData([RememberedWifi].self, from: defaults, forKey: Self.wifiListKey) {
            return true
        }
        return false
    }

    private func isRefusalsCorrupt() -> Bool {
        if case .corrupt = PersistedJsonStore.loadStringArray(from: defaults, forKey: Self.refusalsKey) {
            return true
        }
        return false
    }

    private func persist(_ list: [RememberedWifi]) {
        guard !isWifiListCorrupt(), let data = try? JSONEncoder().encode(list) else { return }
        defaults.set(data, forKey: Self.wifiListKey)
    }

    /// A stable row at this address takes a machine-id-less result's name
    /// and ports in place, so no ghost is minted beside it.
    private func refreshKnownBox(_ server: DiscoveredServer) -> Bool {
        var list = remembered()
        guard let index = list.firstIndex(where: { row in
            !isBlank(row.machineId) && row.ip == server.ip && row.udpPort == server.udpPort
        }) else { return false }
        var refreshed = list[index]
        refreshed.name = server.name
        refreshed.pairPort = server.pairPort
        refreshed.httpPort = server.httpPort
        if refreshed != list[index] {
            list[index] = refreshed
            persist(list)
        }
        return true
    }

    /// Every legacy row at the address hands its key to the stable id (the
    /// stable row's own key wins) and goes.
    private func collapseLegacyGhosts(_ server: DiscoveredServer, stableId: String) {
        let list = remembered()
        let ghosts = list.filter { row in
            isBlank(row.machineId) && row.ip == server.ip && row.udpPort == server.udpPort
        }
        guard !ghosts.isEmpty else { return }
        for ghost in ghosts {
            if sharedKey(for: stableId) == nil, let ghostKey = sharedKey(for: ghost.id) {
                setSharedKey(ghostKey, for: stableId)
            }
            keyStore.removePairingKey(for: ghost.id)
            migrateRefusal(from: ghost.id, to: stableId, keepEvenIfKeyed: false)
        }
        let ghostIds = Set(ghosts.map(\.id))
        persist(list.filter { !ghostIds.contains($0.id) })
    }

    /// The pin follows the box; a pin already trusted at the new address
    /// stays, and the old address's pin always goes.
    private func migratePinOnAddressChange(oldIp: String?, newIp: String) {
        guard let oldIp, oldIp != newIp else { return }
        if certPin(host: newIp) == nil, let oldPin = certPin(host: oldIp) {
            setCertPin(host: newIp, fingerprintHex: oldPin)
        }
        forgetCertPin(host: oldIp)
    }

    /// Migrates a pin on manual `Edit address`: never overwrites a different pin at
    /// `newIp` and only drops `oldIp`'s pin when no other remembered satellite uses
    /// `oldIp` and `newIp` did not already hold a different pin.
    private func migratePinOnEditedAddress(oldIp: String, newIp: String, otherUsesOldIp: Bool) {
        guard oldIp != newIp else { return }
        let oldPin = certPin(host: oldIp)
        let existingNewPin = certPin(host: newIp)
        if existingNewPin == nil, let oldPin {
            setCertPin(host: newIp, fingerprintHex: oldPin)
        }
        if !otherUsesOldIp, existingNewPin == nil || existingNewPin == oldPin {
            forgetCertPin(host: oldIp)
        }
    }

    private func isBlank(_ string: String) -> Bool {
        string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Last sighting

    /// When a session with the satellite was last up, for an offline row.
    func lastSeen(_ id: String) -> Date? {
        let seconds = defaults.double(forKey: Self.lastSeenPrefix + id)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    func markSeen(_ id: String, at moment: Date) {
        defaults.set(moment.timeIntervalSince1970, forKey: Self.lastSeenPrefix + id)
    }

    // MARK: - Pairing keys (hex, in the key store)

    func sharedKey(for id: String) -> String? {
        keyStore.pairingKeyHex(for: id)
    }

    func setSharedKey(_ keyHex: String, for id: String) {
        keyStore.setPairingKeyHex(keyHex, for: id)
    }

    /// Returns all live Satellite pairing key ids when the backing `KeyStore`
    /// can list them, or `nil` on a transient Keychain error so callers never
    /// demote paired PCs on transient read failures.
    func confirmedPairingKeyIds() -> Set<String>? {
        keyStore.pairingKeyIds().map(Set.init)
    }

    /// Only the key goes (a terminal 401, a close-notify `unpaired`): the row
    /// stays so it can read "Needs pairing".
    func forgetKey(for id: String) {
        keyStore.removePairingKey(for: id)
    }

    // MARK: - TOFU pins (SHA-256 fingerprint hex, by host)

    func certPin(host: String) -> String? {
        pins.pin(host: host)
    }

    func setCertPin(host: String, fingerprintHex: String) {
        pins.setPin(host: host, fingerprintHex: fingerprintHex)
    }

    func forgetCertPin(host: String) {
        pins.forget(host: host)
    }

    // MARK: - Persisted refusals (survive restarts without losing trust history)

    var refusals: Set<String> {
        Set(defaults.stringArray(forKey: Self.refusalsKey) ?? [])
    }

    /// Merges persisted refusals over any in-memory gaps recorded this run.
    func withRefusals(_ gaps: [String: PairingGap]) -> [String: PairingGap] {
        refusals.reduce(into: gaps) { $0[$1] = .refused }
    }

    /// Records a refusal only for a satellite still on the remembered list.
    func noteRefusal(of id: String) {
        guard remembered().contains(where: { $0.id == id }) else { return }
        persistRefusals(refusals.union([id]))
    }

    func clearRefusal(of id: String) {
        persistRefusals(refusals.subtracting([id]))
    }

    func migrateRefusal(from oldId: String, to newId: String, keepEvenIfKeyed: Bool) {
        let current = refusals
        guard current.contains(oldId) || current.contains(newId) else { return }
        let others = current.subtracting([oldId, newId])
        let stands = current.contains(oldId) && (keepEvenIfKeyed || sharedKey(for: newId) == nil)
        persistRefusals(stands ? others.union([newId]) : others)
    }

    private func persistRefusals(_ ids: Set<String>) {
        guard !isRefusalsCorrupt(), ids != refusals else { return }
        if ids.isEmpty {
            defaults.removeObject(forKey: Self.refusalsKey)
        } else {
            defaults.set(ids.sorted(), forKey: Self.refusalsKey)
        }
    }
}
