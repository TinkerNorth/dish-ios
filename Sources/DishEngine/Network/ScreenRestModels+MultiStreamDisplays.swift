// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Structured `virtualDisplayDriver` object returned by `GET /api/screen/displays`
/// (`MS-IOS-02`, `ERR-WIRE-10`) with 6-state `versionState` and legacy string fallback.
package struct VirtualDisplayDriverDto: Decodable, Equatable, Sendable {
    package var id: String
    package var installed: Bool
    package var version: String?
    package var bundledVersion: String?
    package var versionState: VirtualDisplayDriverVersionState
    package var inDriverEncode: Bool
    package var maxRefreshHz: Int
    package var maxDisplays: Int

    package init(
        id: String = "none",
        installed: Bool = false,
        version: String? = nil,
        bundledVersion: String? = nil,
        versionState: VirtualDisplayDriverVersionState = .notInstalled,
        inDriverEncode: Bool = false,
        maxRefreshHz: Int = 0,
        maxDisplays: Int = 0
    ) {
        self.id = id
        self.installed = installed
        self.version = version
        self.bundledVersion = bundledVersion
        self.versionState = versionState
        self.inDriverEncode = inDriverEncode
        self.maxRefreshHz = maxRefreshHz
        self.maxDisplays = maxDisplays
    }

    private enum CodingKeys: String, CodingKey {
        case id, installed, version, bundledVersion, versionState, inDriverEncode, maxRefreshHz, maxDisplays
    }

    package init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let legacyName = try? single.decode(String.self)
        {
            let trimmed = legacyName.trimmingCharacters(in: .whitespacesAndNewlines)
            id = trimmed.isEmpty ? "none" : trimmed
            installed = !trimmed.isEmpty && trimmed != "none"
            version = nil
            bundledVersion = nil
            versionState = installed ? .current : .notInstalled
            inDriverEncode = false
            maxRefreshHz = 0
            maxDisplays = 0
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try nonEmpty(container.decodeIfPresent(String.self, forKey: .id)) ?? "none"
        installed = try container.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        version = try nonEmpty(container.decodeIfPresent(String.self, forKey: .version))
        bundledVersion = try nonEmpty(container.decodeIfPresent(String.self, forKey: .bundledVersion))
        let rawState = try nonEmpty(container.decodeIfPresent(String.self, forKey: .versionState))
        versionState = VirtualDisplayDriverVersionState(wireName: rawState)
        inDriverEncode = try container.decodeIfPresent(Bool.self, forKey: .inDriverEncode) ?? false
        maxRefreshHz = try container.decodeIfPresent(Int.self, forKey: .maxRefreshHz) ?? 0
        maxDisplays = try container.decodeIfPresent(Int.self, forKey: .maxDisplays) ?? 0
    }
}

/// Nested `activeApp` object inside a v8 `MultiStreamSessionSummaryDto`.
package struct MultiStreamActiveAppDto: Decodable, Equatable, Sendable {
    package var id: String
    package var name: String
    package var state: String

    package init(id: String = "", name: String = "", state: String = "running") {
        self.id = id
        self.name = name
        self.state = state
    }

    private enum CodingKeys: String, CodingKey { case id, name, state }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? "running"
    }
}

/// Privacy-safe session summary returned inside `multiStream.sessions[]`.
package struct MultiStreamSessionSummaryDto: Decodable, Equatable, Sendable, Identifiable {
    package var displayId: String
    package var displayLabel: String
    package var displayKind: String
    package var activeApp: MultiStreamActiveAppDto?
    package var viewerCount: Int
    package var joinable: Bool
    package var isOwn: Bool
    package var hasAudio: Bool
    package var includesCast: Bool
    package var castTargetName: String?

    package var id: String {
        displayId
    }

    package var appId: String? {
        activeApp?.id.isEmpty == false ? activeApp?.id : nil
    }

    package var appName: String? {
        activeApp?.name.isEmpty == false ? activeApp?.name : nil
    }

    package init(
        displayId: String = "",
        displayLabel: String = "",
        displayKind: String = "physical",
        activeApp: MultiStreamActiveAppDto? = nil,
        viewerCount: Int = 0,
        joinable: Bool = true,
        isOwn: Bool = false,
        hasAudio: Bool = false,
        includesCast: Bool = false,
        castTargetName: String? = nil
    ) {
        self.displayId = displayId
        self.displayLabel = displayLabel
        self.displayKind = displayKind
        self.activeApp = activeApp
        self.viewerCount = viewerCount
        self.joinable = joinable
        self.isOwn = isOwn
        self.hasAudio = hasAudio
        self.includesCast = includesCast
        self.castTargetName = castTargetName
    }

    private enum CodingKeys: String, CodingKey {
        case displayId, displayLabel, displayKind, activeApp
        case appId, appName, viewerCount, joinable, isOwn, includesSelf
        case hasAudio, includesCast, castTargetName
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        displayId = try container.decodeIfPresent(String.self, forKey: .displayId) ?? ""
        displayLabel = try container.decodeIfPresent(String.self, forKey: .displayLabel) ?? ""
        displayKind = try container.decodeIfPresent(String.self, forKey: .displayKind) ?? "physical"
        if let nested = try container.decodeIfPresent(MultiStreamActiveAppDto.self, forKey: .activeApp) {
            activeApp = nested
        } else if let legacyAppId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .appId)) {
            let legacyName = try nonEmpty(container.decodeIfPresent(String.self, forKey: .appName)) ?? legacyAppId
            activeApp = MultiStreamActiveAppDto(id: legacyAppId, name: legacyName, state: "running")
        } else {
            activeApp = nil
        }
        viewerCount = try container.decodeIfPresent(Int.self, forKey: .viewerCount) ?? 0
        joinable = try container.decodeIfPresent(Bool.self, forKey: .joinable) ?? true
        let own = try container.decodeIfPresent(Bool.self, forKey: .isOwn)
        let selfFlag = try container.decodeIfPresent(Bool.self, forKey: .includesSelf)
        isOwn = own ?? selfFlag ?? false
        hasAudio = try container.decodeIfPresent(Bool.self, forKey: .hasAudio) ?? false
        includesCast = try container.decodeIfPresent(Bool.self, forKey: .includesCast) ?? false
        castTargetName = try nonEmpty(container.decodeIfPresent(String.self, forKey: .castTargetName))
    }
}

/// `GET /api/screen/displays` response matching live Satellite `displaysResponseJson`.
package struct ScreenDisplaysResponseDto: Decodable, Equatable, Sendable, RestStamped {
    package var epoch: UInt32 = 0
    package var maxVirtualDisplays = 0
    package var activeVirtualDisplays = 0
    package var canStartSeparateScreen: Bool?
    package var canCreateVirtualDisplay: Bool?
    package var hasUnusedPhysicalDisplay: Bool?
    package var separateScreenReason: String?
    package var virtualDisplayUnavailableReason: String?
    package var virtualDisplayDriverInfo: VirtualDisplayDriverDto?
    package var displays: [HostDisplayDto] = []
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    /// Legacy driver identifier accessor for existing callers.
    package var virtualDisplayDriver: String? {
        virtualDisplayDriverInfo?.id
    }

    package init() {}

    private enum CodingKeys: String, CodingKey {
        case epoch, maxVirtualDisplays, activeVirtualDisplays
        case canStartSeparateScreen, canCreateVirtualDisplay, hasUnusedPhysicalDisplay
        case separateScreenReason, virtualDisplayUnavailableReason
        case virtualDisplayDriver, displays, error, code
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
        maxVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .maxVirtualDisplays) ?? 0
        activeVirtualDisplays = try container.decodeIfPresent(Int.self, forKey: .activeVirtualDisplays) ?? 0
        canStartSeparateScreen = try container.decodeIfPresent(Bool.self, forKey: .canStartSeparateScreen)
        canCreateVirtualDisplay = try container.decodeIfPresent(Bool.self, forKey: .canCreateVirtualDisplay)
        hasUnusedPhysicalDisplay = try container.decodeIfPresent(Bool.self, forKey: .hasUnusedPhysicalDisplay)
        separateScreenReason = try nonEmpty(container.decodeIfPresent(String.self, forKey: .separateScreenReason))
        virtualDisplayUnavailableReason = try nonEmpty(
            container.decodeIfPresent(String.self, forKey: .virtualDisplayUnavailableReason)
        )
        virtualDisplayDriverInfo = try container.decodeIfPresent(
            VirtualDisplayDriverDto.self,
            forKey: .virtualDisplayDriver
        )
        displays = try container.decodeIfPresent([HostDisplayDto].self, forKey: .displays) ?? []
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}

/// `GET /api/screen/streams` response (`ERR-WIRE-09`: sole client roster endpoint).
package struct ScreenStreamsRosterResponseDto: Decodable, Equatable, Sendable, RestStamped {
    package var epoch: UInt32 = 0
    package var multiStream = MultiStreamMetaDto()
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package init() {}

    private enum CodingKeys: String, CodingKey { case epoch, error, code }

    package init(from decoder: Decoder) throws {
        multiStream = try MultiStreamMetaDto(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}
