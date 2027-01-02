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
        case hostName, hostname, macAddress, macAddresses, canSleep, protocolVersion, error, code
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let camelHost = try nonEmpty(container.decodeIfPresent(String.self, forKey: .hostName))
        let lowerHost = try nonEmpty(container.decodeIfPresent(String.self, forKey: .hostname))
        hostname = camelHost ?? lowerHost ?? ""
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

/// One artwork variant entry inside D-104 `app.art.{cover,hero,logo,icon}`.
package struct ScreenAppArtVariantDto: Decodable, Equatable, Sendable {
    package var available: Bool
    package var etag: String?
    package var aspect: String?

    package init(available: Bool = false, etag: String? = nil, aspect: String? = nil) {
        self.available = available
        self.etag = etag
        self.aspect = aspect
    }

    private enum CodingKeys: String, CodingKey { case available, etag, aspect }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        etag = try nonEmpty(container.decodeIfPresent(String.self, forKey: .etag))
        aspect = try nonEmpty(container.decodeIfPresent(String.self, forKey: .aspect))
    }
}

/// D-104 structured artwork descriptor (`cover`, `hero`, `logo`, `icon`).
package struct ScreenAppArtDto: Decodable, Equatable, Sendable {
    package var cover: ScreenAppArtVariantDto?
    package var hero: ScreenAppArtVariantDto?
    package var logo: ScreenAppArtVariantDto?
    package var icon: ScreenAppArtVariantDto?

    package init(
        cover: ScreenAppArtVariantDto? = nil,
        hero: ScreenAppArtVariantDto? = nil,
        logo: ScreenAppArtVariantDto? = nil,
        icon: ScreenAppArtVariantDto? = nil
    ) {
        self.cover = cover
        self.hero = hero
        self.logo = logo
        self.icon = icon
    }

    package func variant(_ kind: AppArtKind) -> ScreenAppArtVariantDto? {
        switch kind {
        case .cover: cover
        case .hero: hero
        case .logo: logo
        case .icon: icon
        }
    }
}

/// One app listed by `GET /api/screen` (`apps[]`) or `GET /api/screen/library`
/// with additive Protocol 7 & D-104 offline library metadata.
package struct ScreenAppDto: Decodable, Equatable, Sendable, Identifiable {
    package var id: String
    package var kind: String
    package var name: String
    package var running: Bool
    package var closing: Bool
    package var closeTimedOut: Bool
    package var closeState: String?
    package var source: String?
    package var category: String?
    package var steamAppId: String?
    package var hasArt: Bool
    package var artEtag: String?
    package var closable: Bool
    package var sortTitle: String?
    package var installed: Bool
    package var lastPlayed: Double?
    package var playtimeMinutes: Int?
    package var sizeOnDiskBytes: Int64?
    package var releaseYear: Int?
    package var genres: [String]
    package var favorite: Bool
    package var hidden: Bool
    package var hdrSupported: Bool
    package var art: ScreenAppArtDto?

    package var isStillRunning: Bool {
        closeTimedOut || closeState == "stillRunning"
    }

    package func hasArtwork(for kind: AppArtKind) -> Bool {
        if let variant = art?.variant(kind) {
            return variant.available
        }
        return kind == .cover && hasArt
    }

    package func artworkEtag(for kind: AppArtKind) -> String? {
        if let variant = art?.variant(kind), let tag = variant.etag {
            return tag
        }
        return kind == .cover ? artEtag : nil
    }

    package init(
        id: String = "",
        kind: String = "",
        name: String = "",
        running: Bool = false,
        closing: Bool = false,
        closeTimedOut: Bool = false,
        closeState: String? = nil,
        source: String? = nil,
        category: String? = nil,
        steamAppId: String? = nil,
        hasArt: Bool = false,
        artEtag: String? = nil,
        closable: Bool = true,
        sortTitle: String? = nil,
        installed: Bool = true,
        lastPlayed: Double? = nil,
        playtimeMinutes: Int? = nil,
        sizeOnDiskBytes: Int64? = nil,
        releaseYear: Int? = nil,
        genres: [String] = [],
        favorite: Bool = false,
        hidden: Bool = false,
        hdrSupported: Bool = false,
        art: ScreenAppArtDto? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.running = running
        self.closing = closing
        self.closeTimedOut = closeTimedOut
        self.closeState = closeState
        self.source = source
        self.category = category
        self.steamAppId = steamAppId
        self.hasArt = hasArt
        self.artEtag = artEtag
        self.closable = closable
        self.sortTitle = sortTitle
        self.installed = installed
        self.lastPlayed = lastPlayed
        self.playtimeMinutes = playtimeMinutes
        self.sizeOnDiskBytes = sizeOnDiskBytes
        self.releaseYear = releaseYear
        self.genres = genres
        self.favorite = favorite
        self.hidden = hidden
        self.hdrSupported = hdrSupported
        self.art = art
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, running, closing, closeTimedOut, closeState
        case source, category, steamAppId, hasArt, artEtag, closable
        case sortTitle, installed, lastPlayed, playtimeMinutes, sizeOnDiskBytes
        case releaseYear, genres, favorite, hidden, hdrSupported, art
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        running = try container.decodeIfPresent(Bool.self, forKey: .running) ?? false
        closing = try container.decodeIfPresent(Bool.self, forKey: .closing) ?? false
        closeTimedOut = try container.decodeIfPresent(Bool.self, forKey: .closeTimedOut) ?? false
        closeState = try nonEmpty(container.decodeIfPresent(String.self, forKey: .closeState))
        source = try nonEmpty(container.decodeIfPresent(String.self, forKey: .source))
        category = try nonEmpty(container.decodeIfPresent(String.self, forKey: .category))
        steamAppId = try nonEmpty(container.decodeIfPresent(String.self, forKey: .steamAppId))
        art = try container.decodeIfPresent(ScreenAppArtDto.self, forKey: .art)
        let rawHasArt = try container.decodeIfPresent(Bool.self, forKey: .hasArt) ?? false
        hasArt = rawHasArt || (art?.cover?.available == true)
        artEtag = try nonEmpty(container.decodeIfPresent(String.self, forKey: .artEtag)) ?? art?.cover?.etag
        closable = try container.decodeIfPresent(Bool.self, forKey: .closable) ?? (id != ScreenDecisions.desktopAppId)
        sortTitle = try nonEmpty(container.decodeIfPresent(String.self, forKey: .sortTitle))
        installed = try container.decodeIfPresent(Bool.self, forKey: .installed) ?? true
        lastPlayed = Self.decodeTimestamp(from: container, key: .lastPlayed)
        playtimeMinutes = try container.decodeIfPresent(Int.self, forKey: .playtimeMinutes)
        sizeOnDiskBytes = try container.decodeIfPresent(Int64.self, forKey: .sizeOnDiskBytes)
        releaseYear = try container.decodeIfPresent(Int.self, forKey: .releaseYear)
        genres = try container.decodeIfPresent([String].self, forKey: .genres) ?? []
        favorite = try container.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        hdrSupported = try container.decodeIfPresent(Bool.self, forKey: .hdrSupported) ?? false
    }

    private static func decodeTimestamp(from container: KeyedDecodingContainer<CodingKeys>, key: CodingKeys) -> Double? {
        if let value = try? container.decodeIfPresent(Double.self, forKey: key), value > 0 {
            return value
        }
        if let text = try? container.decodeIfPresent(String.self, forKey: key), !text.isEmpty {
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) {
                return date.timeIntervalSince1970
            }
            if let date = try? Date.ISO8601FormatStyle().parse(text) {
                return date.timeIntervalSince1970
            }
        }
        return nil
    }
}

/// Protocol 7 / D-104 `GET /api/screen/library` full app & game library response
/// with strong `ETag` and `304 Not Modified` support.
package struct ScreenLibraryResponse: Decodable, Equatable, Sendable, RestStamped {
    package var epoch: UInt32 = 0
    package var scanning = false
    package var apps: [ScreenAppDto] = []
    package var etag: String?
    package var notModified = false
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package init() {}

    private enum CodingKeys: String, CodingKey { case epoch, scanning, etag, apps, error, code }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        epoch = try container.decodeIfPresent(UInt32.self, forKey: .epoch) ?? 0
        scanning = try container.decodeIfPresent(Bool.self, forKey: .scanning) ?? false
        etag = try nonEmpty(container.decodeIfPresent(String.self, forKey: .etag))
        apps = try container.decodeIfPresent([ScreenAppDto].self, forKey: .apps) ?? []
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}

/// Result of an authenticated `GET /api/screen/apps/{id}/art` or Moonlight `/appasset` fetch.
package struct AppArtworkFetchResult: Equatable, Sendable {
    package let data: Data?
    package let etag: String?
    package let notModified: Bool
    package let variant: String?
    package let aspect: String?

    package init(
        data: Data? = nil,
        etag: String? = nil,
        notModified: Bool = false,
        variant: String? = nil,
        aspect: String? = nil
    ) {
        self.data = data
        self.etag = etag
        self.notModified = notModified
        self.variant = variant
        self.aspect = aspect
    }
}

// MARK: - Cast targets (`GET /api/screen/targets`)

package struct CastTargetDto: Decodable, Equatable, Sendable, Identifiable {
    package var id: String
    package var kind: String
    package var name: String
    package var model: String?
    package var capabilityTier: String?
    package var nativeDish: NativeDishTargetDto?

    package init(
        id: String = "",
        kind: String = "cast",
        name: String = "",
        model: String? = nil,
        capabilityTier: String? = nil,
        nativeDish: NativeDishTargetDto? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.model = model
        self.capabilityTier = capabilityTier
        self.nativeDish = nativeDish
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, name, model, capabilityTier, nativeDish
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "cast"
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        model = try nonEmpty(container.decodeIfPresent(String.self, forKey: .model))
        capabilityTier = try nonEmpty(container.decodeIfPresent(String.self, forKey: .capabilityTier))
        nativeDish = try container.decodeIfPresent(NativeDishTargetDto.self, forKey: .nativeDish)
    }
}

package struct ScreenTargetsResponse: Decodable, Equatable, Sendable, RestStamped {
    package var searching = false
    package var castBlocked = false
    package var targets: [CastTargetDto] = []
    package var error: String?
    package var code: String?
    package var httpStatus = 0
    package var reachable = false

    package init() {}

    private enum CodingKeys: String, CodingKey { case searching, castBlocked, targets, error, code }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        searching = try container.decodeIfPresent(Bool.self, forKey: .searching) ?? false
        castBlocked = try container.decodeIfPresent(Bool.self, forKey: .castBlocked) ?? false
        targets = try container.decodeIfPresent([CastTargetDto].self, forKey: .targets) ?? []
        error = try nonEmpty(container.decodeIfPresent(String.self, forKey: .error))
        code = try nonEmpty(container.decodeIfPresent(String.self, forKey: .code))
    }
}
