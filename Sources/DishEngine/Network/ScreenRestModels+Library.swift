// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Protocol 7 `GET /api/host` response (zero-config MAC learning & sleep capability).
package struct HostInfoDto: Decodable, Equatable, Sendable, RestStamped {
    package var hostname = ""
    package var macAddresses: [String] = []
    package var canSleep = false
    package var protocolVersion = ProtocolConstants.protocolVersionWhenAbsent
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package var primaryMacAddress: String? {
        macAddresses.compactMap(normalizeMacAddress).first
    }

    package init() {}

    private enum CodingKeys: String, CodingKey {
        case hostname, macAddress, macAddresses, canSleep, protocolVersion, error, code
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostname = try container.decodeIfPresent(String.self, forKey: .hostname) ?? ""
        var macs = try container.decodeIfPresent([String].self, forKey: .macAddresses) ?? []
        if let single = try nonEmpty(container.decodeIfPresent(String.self, forKey: .macAddress)), !macs.contains(single) {
            macs.insert(single, at: 0)
        }
        macAddresses = macs.compactMap(normalizeMacAddress)
        canSleep = try container.decodeIfPresent(Bool.self, forKey: .canSleep) ?? false
        protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion) ?? ProtocolConstants.protocolVersionWhenAbsent
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}

/// Protocol 7 `GET /api/screen/library` full app & game library response.
package struct ScreenLibraryResponse: Decodable, Equatable, Sendable, RestStamped {
    package var apps: [ScreenAppDto] = []
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package init() {}

    private enum CodingKeys: String, CodingKey { case apps, error, code }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        apps = try container.decodeIfPresent([ScreenAppDto].self, forKey: .apps) ?? []
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}

// MARK: - Cast targets (`GET /api/screen/targets`)

package struct CastTargetDto: Decodable, Equatable, Sendable, Identifiable {
    package var id: String
    package var kind: String
    package var name: String
    package var model: String?

    package init(id: String = "", kind: String = "cast", name: String = "", model: String? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.model = model
    }

    private enum CodingKeys: String, CodingKey { case id, kind, name, model }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "cast"
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        model = try nonEmpty(container.decodeIfPresent(String.self, forKey: .model))
    }
}

package struct ScreenTargetsResponse: Decodable, Equatable, Sendable, RestStamped {
    package var searching = false
    package var targets: [CastTargetDto] = []
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package init() {}

    private enum CodingKeys: String, CodingKey { case searching, targets, error, code }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        searching = try container.decodeIfPresent(Bool.self, forKey: .searching) ?? false
        targets = try container.decodeIfPresent([CastTargetDto].self, forKey: .targets) ?? []
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}
