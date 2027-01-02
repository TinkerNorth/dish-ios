// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Narrow-fake suite covering every fact and intent on `LibraryStore`.
@MainActor
final class LibraryStoreTests: XCTestCase {

    private func makeRig() throws -> (
        store: LibraryStore,
        network: NetworkStack,
        streamSettings: StreamSettingsCoordinator
    ) {
        let defaults = try TestDefaults.fresh(self)
        let network = TestNetwork.stack(defaults: defaults)
        let screen = ScreenSessionManager.quiet()
        let streamSettings = StreamSettingsCoordinator(
            layers: StreamSettingsLayers(stores: StreamSettingsStores(defaults: defaults)),
            screen: screen,
            network: network,
            hardwareCaps: FakeHardwareCaps(codecs: ["h264"], chroma444: false),
            audioOutput: FakeAudioOutput(channels: 2, deviceName: ""),
            debounceTicker: ManualTicker()
        )
        let library = GameLibraryCoordinator(screen: screen, network: network)
        return (LibraryStore(library: library, streamSettings: streamSettings), network, streamSettings)
    }

    func testLibraryStoreForwardsAppsScanningCustomIdsRefreshAndArtwork() async throws {
        let rig = try makeRig()
        let pcId = "mid:den"
        rig.network.wifi.screenGrants.recordApps(
            [ScreenAppDto(id: "hades", kind: "game", name: "Hades")],
            for: pcId
        )
        rig.streamSettings.layers.updateGame(for: pcId, appId: "hades") { $0.bitrate = .mbps50 }

        XCTAssertEqual(rig.store.libraryApps(for: pcId).map(\.id), ["hades"])
        XCTAssertFalse(rig.store.isScanningLibrary(for: pcId))
        XCTAssertEqual(rig.store.customSettingsAppIds(for: pcId), ["hades"])

        rig.store.refreshGameLibrary(for: pcId, force: false)
        await rig.store.refreshGameLibraryAsync(for: pcId, force: true)
        let art = await rig.store.fetchAppArtworkBytes(pcId: pcId, appId: "hades", kind: .cover, ifNoneMatch: nil)
        XCTAssertNil(art.data)
    }
}
