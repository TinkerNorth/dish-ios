// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// `GET /api/server/capabilities`: what the satellite can do right now
/// (contract §ServerInfo). Dynamic, unauthenticated, additive: an older
/// server omits whole blocks and each reads as "not there". Lenient like the
/// other DTOs.
struct ServerCapabilitiesDTO: Decodable, Equatable {
    /// The newest protocol version the satellite speaks; absent means 1.
    var protocolVersion = ProtocolConstants.protocolVersionWhenAbsent
    var serverVersion = ""
    var maxControllers = ProtocolConstants.maxControllersPerConnection
    /// The preferred backend's id (e.g. `"hidmaestro"`, `"vigem"`, `"uinput"`,
    /// `"machid"`, `"none"`), or nil when omitted by a legacy satellite.
    var backendId: String?
    /// Whether the preferred backend can create virtual controllers: `true`
    /// when available, `false` when known unavailable (missing driver or
    /// macOS stub `"none"`), or `nil` when omitted by a legacy satellite.
    var backendAvailable: Bool?
    /// The motion backend works right now.
    var motionAvailable = false
    var host = ServerHostFeatures()
    var controllerAudio = ServerControllerAudio()
    /// The block was in the body: an older satellite omits it, which reads
    /// as unknown rather than off.
    var controllerAudioPresent = false
    /// Some listed backend is available and builds audio personas.
    var anyBackendAudio = false
    /// Each listed backend, most-preferred first, as the support file
    /// copies it for a satellite that cannot answer for itself.
    var backendRows: [CapabilityBackendFact] = []
    /// Client-side: a body arrived.
    var reachable = false

    init() {}

    private enum CodingKeys: String, CodingKey {
        case protocolVersion, serverVersion, maxControllers, backend, backends, motion, host, controllerAudio
    }

    private struct Availability: Decodable {
        var available: Bool?
    }

    private struct BackendBlock: Decodable {
        var id: String?
        var available: Bool?
    }

    private struct BackendRow: Decodable {
        var id: String?
        var available: Bool?
        var audio: Bool?
        var errorCode: String?
        var lifecycle: String?
        var driverVersion: String?
        var bundledVersion: String?
        var versionState: String?

        var fact: CapabilityBackendFact {
            CapabilityBackendFact(
                id: id ?? "",
                available: available,
                errorCode: errorCode,
                lifecycle: lifecycle,
                driverVersion: driverVersion,
                bundledVersion: bundledVersion,
                versionState: versionState,
                audio: audio
            )
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion)
            ?? ProtocolConstants.protocolVersionWhenAbsent
        serverVersion = try container.decodeIfPresent(String.self, forKey: .serverVersion) ?? ""
        maxControllers = try container.decodeIfPresent(Int.self, forKey: .maxControllers)
            ?? ProtocolConstants.maxControllersPerConnection
        let backend = try container.decodeIfPresent(BackendBlock.self, forKey: .backend)
        backendId = nonEmpty(backend?.id)
        backendAvailable = backendId != nil ? backend?.available : nil
        motionAvailable = try container.decodeIfPresent(Availability.self, forKey: .motion)?.available ?? false
        host = try container.decodeIfPresent(ServerHostFeatures.self, forKey: .host) ?? ServerHostFeatures()
        let audio = try container.decodeIfPresent(ServerControllerAudio.self, forKey: .controllerAudio)
        controllerAudio = audio ?? ServerControllerAudio()
        controllerAudioPresent = audio != nil
        let backends = (try? container.decodeIfPresent([BackendRow].self, forKey: .backends)) ?? []
        anyBackendAudio = backends.contains { ($0.available ?? false) && ($0.audio ?? false) }
        backendRows = backends.map(\.fact)
    }

    /// What the support file copies from this probe, with the catalog's
    /// schema version when a catalog was read.
    func facts(catalogVersion: Int?) -> SatelliteCapabilitiesFacts {
        let audio = controllerAudio
        return SatelliteCapabilitiesFacts(
            serverVersion: serverVersion,
            protocolVersion: protocolVersion,
            backends: backendRows,
            controllerAudio: controllerAudioPresent
                ? CapabilityAudioFact(enabled: audio.enabled, mic: audio.mic, speaker: audio.speaker, hapticAudio: audio.hapticAudio)
                : nil,
            catalogVersion: catalogVersion
        )
    }
}

/// One host feature's static `supported` and runtime `available`.
struct ServerHostFeature: Decodable, Equatable {
    var supported = false
    var available = false

    init(supported: Bool = false, available: Bool = false) {
        self.supported = supported
        self.available = available
    }

    private enum CodingKeys: String, CodingKey { case supported, available }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        supported = try container.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
    }
}

/// One display or sound strategy advertised in `capabilities.host.{screen,sound}.strategies[]`.
package struct HostStrategyOption: Decodable, Equatable, Sendable, Identifiable {
    package var id: String
    package var supported: Bool
    package var available: Bool
    package var reason: String?

    package init(id: String = "", supported: Bool = false, available: Bool = false, reason: String? = nil) {
        self.id = id
        self.supported = supported
        self.available = available
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey { case id, supported, available, reason }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        supported = try container.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        reason = try nonEmpty(container.decodeIfPresent(String.self, forKey: .reason))
    }
}

/// Host virtual display driver summary in `capabilities.host.screen.virtualDisplayDriver`.
package struct HostVirtualDisplayDriver: Decodable, Equatable, Sendable {
    package var id: String
    package var installed: Bool
    package var version: String?
    package var bundledVersion: String?
    package var versionState: String?
    package var inDriverEncode: Bool
    package var maxRefreshHz: Int

    package init(
        id: String = "none",
        installed: Bool = false,
        version: String? = nil,
        bundledVersion: String? = nil,
        versionState: String? = nil,
        inDriverEncode: Bool = false,
        maxRefreshHz: Int = 0
    ) {
        self.id = id
        self.installed = installed
        self.version = version
        self.bundledVersion = bundledVersion
        self.versionState = versionState
        self.inDriverEncode = inDriverEncode
        self.maxRefreshHz = maxRefreshHz
    }

    private enum CodingKeys: String, CodingKey {
        case id, installed, version, bundledVersion, versionState, inDriverEncode, maxRefreshHz
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? "none"
        installed = try container.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        version = try nonEmpty(container.decodeIfPresent(String.self, forKey: .version))
        bundledVersion = try nonEmpty(container.decodeIfPresent(String.self, forKey: .bundledVersion))
        versionState = try nonEmpty(container.decodeIfPresent(String.self, forKey: .versionState))
        inDriverEncode = try container.decodeIfPresent(Bool.self, forKey: .inDriverEncode) ?? false
        maxRefreshHz = try container.decodeIfPresent(Int.self, forKey: .maxRefreshHz) ?? 0
    }
}

/// Privacy-safe display descriptor in `capabilities.host.screen.displays[]`.
package struct HostDisplayDescriptor: Decodable, Equatable, Sendable, Identifiable {
    package var id: String
    package var label: String
    package var width: Int
    package var height: Int
    package var refreshHz: Int
    package var hdr10: Bool
    package var primary: Bool
    package var virtual: Bool

    package init(
        id: String = "",
        label: String = "",
        width: Int = 0,
        height: Int = 0,
        refreshHz: Int = 0,
        hdr10: Bool = false,
        primary: Bool = false,
        virtual: Bool = false
    ) {
        self.id = id
        self.label = label
        self.width = width
        self.height = height
        self.refreshHz = refreshHz
        self.hdr10 = hdr10
        self.primary = primary
        self.virtual = virtual
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, width, height, refreshHz, hdr10, primary, virtual
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        width = try container.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try container.decodeIfPresent(Int.self, forKey: .height) ?? 0
        refreshHz = try container.decodeIfPresent(Int.self, forKey: .refreshHz) ?? 0
        hdr10 = try container.decodeIfPresent(Bool.self, forKey: .hdr10) ?? false
        primary = try container.decodeIfPresent(Bool.self, forKey: .primary) ?? false
        virtual = try container.decodeIfPresent(Bool.self, forKey: .virtual) ?? false
    }
}

/// Additive D-95 / D-103 `capabilities.host.screen` block. Backward-compatible with
/// earlier Protocol 6 Satellites that emit only `{ "supported", "available" }`.
package struct ServerHostScreenCapabilities: Decodable, Equatable, Sendable {
    package var supported = false
    package var available = false
    package var strategyConfigured: String?
    package var strategyActive: String?
    package var strategies: [HostStrategyOption] = []
    package var virtualDisplayDriver: HostVirtualDisplayDriver?
    package var hdrMode: String?
    package var hdr10Supported = false
    package var matchClientMode: Bool?
    package var refreshMultiplier: String?
    package var blankPhysicalSupported = false
    package var blankPhysicalEnabled = false
    package var encoderName: String?
    package var softwareEncoder = false
    package var displays: [HostDisplayDescriptor] = []
    package var codecs: [String] = []
    package var encoders: [HostEncoderDescriptor] = []
    package var chroma444 = false
    package var pyrowave = false
    package var virtualDisplayMaxWidth = 0
    package var virtualDisplayMaxHeight = 0
    package var virtualDisplayMaxRefreshHz = 0
    package var physicalMaxRefreshHz = 0
    package var liveReconfigureSupported = false
    package var pacingModes: [String] = []
    package var maxAudioChannels = 0
    package var librarySupported = false
    package var forceCloseSupported = false

    /// True when the host advertised any D-95 strategy or encoder metadata.
    package var hasStrategyMetadata: Bool {
        strategyActive != nil
            || strategyConfigured != nil
            || hdrMode != nil
            || virtualDisplayDriver != nil
            || encoderName != nil
            || softwareEncoder
    }

    package init(
        supported: Bool = false,
        available: Bool = false,
        strategyConfigured: String? = nil,
        strategyActive: String? = nil,
        strategies: [HostStrategyOption] = [],
        virtualDisplayDriver: HostVirtualDisplayDriver? = nil,
        hdrMode: String? = nil,
        hdr10Supported: Bool = false,
        matchClientMode: Bool? = nil,
        refreshMultiplier: String? = nil,
        blankPhysicalSupported: Bool = false,
        blankPhysicalEnabled: Bool = false,
        encoderName: String? = nil,
        softwareEncoder: Bool = false,
        displays: [HostDisplayDescriptor] = [],
        codecs: [String] = [],
        encoders: [HostEncoderDescriptor] = [],
        chroma444: Bool = false,
        pyrowave: Bool = false,
        virtualDisplayMaxWidth: Int = 0,
        virtualDisplayMaxHeight: Int = 0,
        virtualDisplayMaxRefreshHz: Int = 0,
        physicalMaxRefreshHz: Int = 0,
        liveReconfigureSupported: Bool = false,
        pacingModes: [String] = [],
        maxAudioChannels: Int = 0,
        librarySupported: Bool = false,
        forceCloseSupported: Bool = false
    ) {
        self.supported = supported
        self.available = available
        self.strategyConfigured = strategyConfigured
        self.strategyActive = strategyActive
        self.strategies = strategies
        self.virtualDisplayDriver = virtualDisplayDriver
        self.hdrMode = hdrMode
        self.hdr10Supported = hdr10Supported
        self.matchClientMode = matchClientMode
        self.refreshMultiplier = refreshMultiplier
        self.blankPhysicalSupported = blankPhysicalSupported
        self.blankPhysicalEnabled = blankPhysicalEnabled
        self.encoderName = encoderName
        self.softwareEncoder = softwareEncoder
        self.displays = displays
        self.codecs = codecs
        self.encoders = encoders
        self.chroma444 = chroma444
        self.pyrowave = pyrowave
        self.virtualDisplayMaxWidth = virtualDisplayMaxWidth
        self.virtualDisplayMaxHeight = virtualDisplayMaxHeight
        self.virtualDisplayMaxRefreshHz = virtualDisplayMaxRefreshHz
        self.physicalMaxRefreshHz = physicalMaxRefreshHz
        self.liveReconfigureSupported = liveReconfigureSupported
        self.pacingModes = pacingModes
        self.maxAudioChannels = maxAudioChannels
        self.librarySupported = librarySupported
        self.forceCloseSupported = forceCloseSupported
    }

    private enum CodingKeys: String, CodingKey {
        case supported, available, strategyConfigured, strategyActive, strategies
        case virtualDisplayDriver, hdrMode, hdr10Supported, matchClientMode, refreshMultiplier
        case blankPhysicalSupported, blankPhysicalEnabled, encoderName, softwareEncoder, displays
        case codecs, encoders, chroma444, pyrowave
        case virtualDisplayMaxWidth, virtualDisplayMaxHeight, virtualDisplayMaxRefreshHz, physicalMaxRefreshHz
        case liveReconfigureSupported, pacingModes, maxAudioChannels, librarySupported, forceCloseSupported
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        supported = try container.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        strategyConfigured = try nonEmpty(container.decodeIfPresent(String.self, forKey: .strategyConfigured))
        strategyActive = try nonEmpty(container.decodeIfPresent(String.self, forKey: .strategyActive))
        strategies = (try? container.decodeIfPresent([HostStrategyOption].self, forKey: .strategies)) ?? []
        virtualDisplayDriver = try? container.decodeIfPresent(HostVirtualDisplayDriver.self, forKey: .virtualDisplayDriver)
        hdrMode = try nonEmpty(container.decodeIfPresent(String.self, forKey: .hdrMode))
        hdr10Supported = try container.decodeIfPresent(Bool.self, forKey: .hdr10Supported) ?? false
        matchClientMode = try container.decodeIfPresent(Bool.self, forKey: .matchClientMode)
        refreshMultiplier = try nonEmpty(container.decodeIfPresent(String.self, forKey: .refreshMultiplier))
        blankPhysicalSupported = try container.decodeIfPresent(Bool.self, forKey: .blankPhysicalSupported) ?? false
        blankPhysicalEnabled = try container.decodeIfPresent(Bool.self, forKey: .blankPhysicalEnabled) ?? false
        encoderName = try nonEmpty(container.decodeIfPresent(String.self, forKey: .encoderName))
        softwareEncoder = try container.decodeIfPresent(Bool.self, forKey: .softwareEncoder) ?? false
        displays = (try? container.decodeIfPresent([HostDisplayDescriptor].self, forKey: .displays)) ?? []
        codecs = (try? container.decodeIfPresent([String].self, forKey: .codecs)) ?? []
        encoders = (try? container.decodeIfPresent([HostEncoderDescriptor].self, forKey: .encoders)) ?? []
        chroma444 = try container.decodeIfPresent(Bool.self, forKey: .chroma444) ?? false
        pyrowave = try container.decodeIfPresent(Bool.self, forKey: .pyrowave) ?? false
        virtualDisplayMaxWidth = try container.decodeIfPresent(Int.self, forKey: .virtualDisplayMaxWidth) ?? 0
        virtualDisplayMaxHeight = try container.decodeIfPresent(Int.self, forKey: .virtualDisplayMaxHeight) ?? 0
        virtualDisplayMaxRefreshHz = try container.decodeIfPresent(Int.self, forKey: .virtualDisplayMaxRefreshHz) ?? 0
        physicalMaxRefreshHz = try container.decodeIfPresent(Int.self, forKey: .physicalMaxRefreshHz) ?? 0
        liveReconfigureSupported = try container.decodeIfPresent(Bool.self, forKey: .liveReconfigureSupported) ?? false
        pacingModes = (try? container.decodeIfPresent([String].self, forKey: .pacingModes)) ?? []
        maxAudioChannels = try container.decodeIfPresent(Int.self, forKey: .maxAudioChannels) ?? 0
        librarySupported = try container.decodeIfPresent(Bool.self, forKey: .librarySupported) ?? false
        forceCloseSupported = try container.decodeIfPresent(Bool.self, forKey: .forceCloseSupported) ?? false
    }
}

/// Additive D-95 `capabilities.host.sound` block. Backward-compatible with
/// earlier Protocol 6 Satellites that emit only `{ "supported", "available" }`.
package struct ServerHostSoundCapabilities: Decodable, Equatable, Sendable {
    package var supported = false
    package var available = false
    package var strategyConfigured: String?
    package var strategyActive: String?
    package var strategies: [HostStrategyOption] = []
    package var periodMs: Double?

    package init(
        supported: Bool = false,
        available: Bool = false,
        strategyConfigured: String? = nil,
        strategyActive: String? = nil,
        strategies: [HostStrategyOption] = [],
        periodMs: Double? = nil
    ) {
        self.supported = supported
        self.available = available
        self.strategyConfigured = strategyConfigured
        self.strategyActive = strategyActive
        self.strategies = strategies
        self.periodMs = periodMs
    }

    private enum CodingKeys: String, CodingKey {
        case supported, available, strategyConfigured, strategyActive, strategies, periodMs
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        supported = try container.decodeIfPresent(Bool.self, forKey: .supported) ?? false
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        strategyConfigured = try nonEmpty(container.decodeIfPresent(String.self, forKey: .strategyConfigured))
        strategyActive = try nonEmpty(container.decodeIfPresent(String.self, forKey: .strategyActive))
        strategies = (try? container.decodeIfPresent([HostStrategyOption].self, forKey: .strategies)) ?? []
        periodMs = try container.decodeIfPresent(Double.self, forKey: .periodMs)
    }
}

/// The receiver's own inventory. `catalog.supported` is the presence signal:
/// a server that emits the block sets it, so a default here means an older
/// satellite.
struct ServerHostFeatures: Decodable, Equatable {
    var catalog = ServerHostFeature()
    var mouseControl = ServerHostFeature()
    var keyboardControl = ServerHostFeature()
    var rumble = ServerHostFeature()
    var screen = ServerHostScreenCapabilities()
    /// True when `host.screen` was present in the JSON (absent on Satellites older than protocol 6).
    var screenPresent = false
    var sound = ServerHostSoundCapabilities()

    init() {}

    private enum CodingKeys: String, CodingKey { case catalog, mouseControl, keyboardControl, rumble, screen, sound }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        catalog = try container.decodeIfPresent(ServerHostFeature.self, forKey: .catalog) ?? ServerHostFeature()
        mouseControl = try container.decodeIfPresent(ServerHostFeature.self, forKey: .mouseControl) ?? ServerHostFeature()
        keyboardControl = try container.decodeIfPresent(ServerHostFeature.self, forKey: .keyboardControl)
            ?? ServerHostFeature()
        rumble = try container.decodeIfPresent(ServerHostFeature.self, forKey: .rumble) ?? ServerHostFeature()
        let decodedScreen = try container.decodeIfPresent(ServerHostScreenCapabilities.self, forKey: .screen)
        screen = decodedScreen ?? ServerHostScreenCapabilities()
        screenPresent = decodedScreen != nil
        sound = try container.decodeIfPresent(ServerHostSoundCapabilities.self, forKey: .sound)
            ?? ServerHostSoundCapabilities()
    }
}

/// The host's controller-audio switches, each ANDed with `enabled` by the
/// server so a client learns what will actually flow.
struct ServerControllerAudio: Decodable, Equatable {
    var enabled = false
    var mic = false
    var speaker = false
    var hapticAudio = false

    init() {}

    private enum CodingKeys: String, CodingKey { case enabled, mic, speaker, hapticAudio }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        mic = try container.decodeIfPresent(Bool.self, forKey: .mic) ?? false
        speaker = try container.decodeIfPresent(Bool.self, forKey: .speaker) ?? false
        hapticAudio = try container.decodeIfPresent(Bool.self, forKey: .hapticAudio) ?? false
    }
}
