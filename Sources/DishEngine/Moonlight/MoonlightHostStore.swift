// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// What the dish remembers about Moonlight hosts, under the fleet's keys: the
// hosts it has paired with or shown durable interest in, the pad bindings
// that put a controller back on its host, and the one client id every
// request carries. The host id is the address, never the uniqueid: a scan
// meets a host before it has been asked who it is and a typed address meets
// it after, so an id built from the answer named one host twice.

import DishCore
import Foundation

/// A Moonlight host (Sunshine, Apollo, Vibepollo, Wolf, Punktfunk) as discovery
/// or the user named it.
package struct MoonlightHost: Equatable, Sendable {
    package var name: String
    package var address: String
    package var httpPort: UInt16 = MoonlightProtocol.httpPort
    package var httpsPort: UInt16 = MoonlightProtocol.httpsPort
    /// What the host answered /serverinfo with; empty until asked.
    package var uniqueId = ""
    package var manual = false
    /// Zero-config learned MAC address (normalized `AA:BB:CC:DD:EE:FF`) for WoL & dedup.
    package var macAddress: String?
    /// Host software flavor classified from `/serverinfo` (Apollo, Vibepollo, Sunshine, Wolf, Punktfunk).
    package var vendorKind: HostSoftwareKind = .gamestream

    package init(
        name: String,
        address: String,
        httpPort: UInt16 = MoonlightProtocol.httpPort,
        httpsPort: UInt16 = MoonlightProtocol.httpsPort,
        uniqueId: String = "",
        manual: Bool = false,
        macAddress: String? = nil,
        vendorKind: HostSoftwareKind = .gamestream
    ) {
        self.name = name
        self.address = address
        self.httpPort = httpPort
        self.httpsPort = httpsPort
        self.uniqueId = uniqueId
        self.manual = manual
        self.macAddress = normalizeMacAddress(macAddress)
        self.vendorKind = vendorKind
    }

    package var id: String {
        MoonlightHostStore.hostId(address: address)
    }

    var endpoint: MoonlightEndpoint {
        MoonlightEndpoint(address: address, httpPort: httpPort, httpsPort: httpsPort)
    }
}

/// Persisted offline Moonlight game entry so offline Moonlight Home cards
/// keep showing cached games across restarts (`D-104`).
package struct RememberedMoonlightApp: Equatable, Codable, Sendable {
    package var id: String
    package var title: String
    package var hdrSupported: Bool

    package init(id: String, title: String, hdrSupported: Bool = false) {
        self.id = id
        self.title = title
        self.hdrSupported = hdrSupported
    }
}

/// One remembered host. `paired` is whether the host ever accepted this
/// device, as opposed to a host the user only added by address or bound to;
/// both belong in the list, only the first is trust.
package struct RememberedMoonlightHost: Equatable, Codable {
    package var id: String
    package var name: String
    package var address: String
    package var httpPort: UInt16 = MoonlightProtocol.httpPort
    package var httpsPort: UInt16 = MoonlightProtocol.httpsPort
    package var uniqueId = ""
    /// The app the session creator settled on, per host: every pad on the host shares the one session.
    package var lastAppId = ""
    package var lastAppName = ""
    /// The emulated-type pick, a CONTROLLER_ARRIVAL type or the Auto sentinel.
    package var emulatedType = Int(MoonlightControllerType.auto)
    package var paired = true
    /// Persisted refusal: the host stopped trusting this device or was replaced.
    package var refused = false
    package var macAddress: String?
    package var vendorKind: HostSoftwareKind = .gamestream
    package var cachedApps: [RememberedMoonlightApp] = []

    package var host: MoonlightHost {
        MoonlightHost(
            name: name,
            address: address,
            httpPort: httpPort,
            httpsPort: httpsPort,
            uniqueId: uniqueId,
            macAddress: macAddress,
            vendorKind: vendorKind
        )
    }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
        address = try values.decode(String.self, forKey: .address)
        httpPort = try values.decodeIfPresent(UInt16.self, forKey: .httpPort) ?? MoonlightProtocol.httpPort
        httpsPort = try values.decodeIfPresent(UInt16.self, forKey: .httpsPort) ?? MoonlightProtocol.httpsPort
        uniqueId = try values.decodeIfPresent(String.self, forKey: .uniqueId) ?? ""
        lastAppId = try values.decodeIfPresent(String.self, forKey: .lastAppId) ?? ""
        lastAppName = try values.decodeIfPresent(String.self, forKey: .lastAppName) ?? ""
        emulatedType = try values.decodeIfPresent(Int.self, forKey: .emulatedType) ?? Int(MoonlightControllerType.auto)
        paired = try values.decodeIfPresent(Bool.self, forKey: .paired) ?? true
        refused = try values.decodeIfPresent(Bool.self, forKey: .refused) ?? false
        macAddress = try normalizeMacAddress(values.decodeIfPresent(String.self, forKey: .macAddress))
        vendorKind = try values.decodeIfPresent(HostSoftwareKind.self, forKey: .vendorKind) ?? .gamestream
        cachedApps = try values.decodeIfPresent([RememberedMoonlightApp].self, forKey: .cachedApps) ?? []
    }

    package init(host: MoonlightHost, paired: Bool, refused: Bool = false) {
        id = host.id
        name = host.name
        address = host.address
        httpPort = host.httpPort
        httpsPort = host.httpsPort
        uniqueId = host.uniqueId
        self.paired = paired
        self.refused = refused
        macAddress = host.macAddress
        vendorKind = host.vendorKind
    }
}

/// A controller slot kept on its host across restarts.
struct RememberedMoonlightBinding: Equatable, Codable {
    var slotId: String
    var hostId: String
    var controllerType: Int
}

/// The fleet's keys, in the same defaults the satellite rows live in. On
/// the main actor, where every reader of `UserDefaults` in this engine is.
@MainActor
final class MoonlightHostStore {
    nonisolated static let hostsKey = "moonlight_host_list"
    nonisolated static let bindingsKey = "moonlight_binding_list"
    nonisolated static let legacyUniqueIdKey = "moonlight_uniqueid"
    nonisolated static let idPrefix = "moonlight:"
    nonisolated static let uniqueIdLength = 16

    private let defaults: UserDefaults
    private let identityStore: any InstallIdentityStore
    private let settledUniqueId: String?

    init(
        defaults: UserDefaults,
        identityStore: any InstallIdentityStore = InMemoryInstallIdentityStore(),
        uniqueId: String? = nil
    ) {
        self.defaults = defaults
        self.identityStore = identityStore
        settledUniqueId = uniqueId
    }

    nonisolated static func hostId(address: String) -> String {
        idPrefix + address
    }

    nonisolated static func hasPairedHost(in defaults: UserDefaults) -> Bool {
        guard let raw = defaults.data(forKey: hostsKey),
              let hosts = try? JSONDecoder().decode([RememberedMoonlightHost].self, from: raw) else { return false }
        return hosts.contains(where: \.paired)
    }

    /// Clears device-bound Moonlight trust on backup restore: removes legacy
    /// `moonlight_uniqueid` and marks remembered hosts unpaired so the new device
    /// pairs cleanly under its own Keychain identity while keeping the host list.
    nonisolated static func clearDeviceBoundState(from defaults: UserDefaults) {
        defaults.removeObject(forKey: legacyUniqueIdKey)
        guard let raw = defaults.data(forKey: hostsKey),
              var hosts = try? JSONDecoder().decode([RememberedMoonlightHost].self, from: raw) else { return }
        for index in hosts.indices {
            hosts[index].paired = false
            hosts[index].refused = false
        }
        defaults.set(try? JSONEncoder().encode(hosts), forKey: hostsKey)
    }

    // MARK: - Hosts

    func hosts() -> [RememberedMoonlightHost] {
        readHosts()
    }

    func host(id: String) -> RememberedMoonlightHost? {
        hosts().first { $0.id == id }
    }

    func put(_ host: RememberedMoonlightHost) {
        writeHosts(readHosts().filter { $0.id != host.id } + [host])
    }

    func removeHost(id: String) {
        writeHosts(readHosts().filter { $0.id != id })
    }

    // MARK: - Bindings

    func bindings() -> [RememberedMoonlightBinding] {
        readBindings()
    }

    func bindings(forHost hostId: String) -> [RememberedMoonlightBinding] {
        bindings().filter { $0.hostId == hostId }
    }

    func putBinding(_ binding: RememberedMoonlightBinding) {
        writeBindings(readBindings().filter { $0.slotId != binding.slotId } + [binding])
    }

    func removeBinding(slotId: String) {
        writeBindings(readBindings().filter { $0.slotId != slotId })
    }

    // MARK: - The client id

    /// Sixteen hex characters stored in `ThisDeviceOnly` Keychain (settled at
    /// startup by `InstallIdentity`). Never written to backup-eligible `UserDefaults`.
    func uniqueId() -> String {
        if let settledUniqueId, settledUniqueId.count == Self.uniqueIdLength {
            return settledUniqueId
        }
        if let stored = identityStore.readMoonlightUniqueId(), stored.count == Self.uniqueIdLength {
            return stored
        }
        let fresh = InstallIdentity.mintMoonlightUniqueId()
        _ = identityStore.writeMoonlightUniqueId(fresh)
        return fresh
    }

    private func readHosts() -> [RememberedMoonlightHost] {
        switch PersistedJsonStore.loadData([RememberedMoonlightHost].self, from: defaults, forKey: Self.hostsKey) {
        case let .loaded(hosts): hosts
        case .missing, .corrupt: []
        }
    }

    private func writeHosts(_ hosts: [RememberedMoonlightHost]) {
        if case .corrupt = PersistedJsonStore.loadData([RememberedMoonlightHost].self, from: defaults, forKey: Self.hostsKey) {
            return
        }
        defaults.set(try? JSONEncoder().encode(hosts), forKey: Self.hostsKey)
    }

    private func readBindings() -> [RememberedMoonlightBinding] {
        switch PersistedJsonStore.loadData([RememberedMoonlightBinding].self, from: defaults, forKey: Self.bindingsKey) {
        case let .loaded(bindings): bindings
        case .missing, .corrupt: []
        }
    }

    private func writeBindings(_ bindings: [RememberedMoonlightBinding]) {
        if case .corrupt = PersistedJsonStore.loadData([RememberedMoonlightBinding].self, from: defaults, forKey: Self.bindingsKey) {
            return
        }
        defaults.set(try? JSONEncoder().encode(bindings), forKey: Self.bindingsKey)
    }
}
