// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Thin Layer-4 `@Observable` UI store exposing D-104 game library catalogs,
/// per-game custom settings badges, ETag refresh intents, and authenticated
/// artwork fetches (`ERR-R4-17`: 2 flat refs).
@MainActor
@Observable
package final class LibraryStore {
    @ObservationIgnored private let library: GameLibraryCoordinator
    @ObservationIgnored private let streamSettings: StreamSettingsCoordinator

    init(library: GameLibraryCoordinator, streamSettings: StreamSettingsCoordinator) {
        self.library = library
        self.streamSettings = streamSettings
    }

    package var moonlightAppsByPc: [String: [ScreenAppDto]] {
        library.buildMoonlightAppsByPc()
    }

    package func libraryApps(for pcId: String) -> [ScreenAppDto] {
        library.libraryApps(for: pcId)
    }

    package func isScanningLibrary(for pcId: String) -> Bool {
        library.isScanningLibrary(for: pcId)
    }

    package func customSettingsAppIds(for pcId: String) -> Set<String> {
        streamSettings.customSettingsAppIds(for: pcId)
    }

    package func refreshGameLibrary(for pcId: String, force: Bool = false) {
        library.refreshGameLibrary(for: pcId, force: force)
    }

    package func refreshGameLibraryAsync(for pcId: String, force: Bool = false) async {
        await library.refreshGameLibraryAsync(for: pcId, force: force)
    }

    package func fetchAppArtworkBytes(
        pcId: String,
        appId: String,
        kind: AppArtKind = .cover,
        ifNoneMatch: String? = nil
    ) async -> AppArtworkFetchResult {
        await library.fetchAppArtworkBytes(pcId: pcId, appId: appId, kind: kind, ifNoneMatch: ifNoneMatch)
    }
}
