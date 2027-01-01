// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishTestSupport
import Foundation
import XCTest
@testable import DishEngine

/// Narrow-fake suite for `GameLibraryCoordinator`: Satellite catalog merge,
/// remembered fallback, Moonlight live + cached library synthesis, scanning
/// state, async/sync refresh, and artwork fetch routing.
@MainActor
final class GameLibraryCoordinatorTests: XCTestCase {

    private struct Rig {
        let library: GameLibraryCoordinator
        let gateway: FakeScreenRestGateway
        let screen: ScreenSessionManager
        let network: NetworkStack
        let mlGateway: ScriptedMoonlightGateway
    }

    private func makeRig() throws -> Rig {
        let defaults = try TestDefaults.fresh(self)
        let gateway = FakeScreenRestGateway()
        let screen = ScreenSessionManager.quiet(gateway: gateway)
        let mlGateway = ScriptedMoonlightGateway()
        let moonlight = MoonlightConnectionManager(
            store: MoonlightHostStore(defaults: defaults),
            gateway: mlGateway,
            identity: nil,
            edges: FakeMoonlightEdges(),
            discover: { [] }
        )
        let network = TestNetwork.stack(defaults: defaults, moonlight: moonlight)
        let library = GameLibraryCoordinator(screen: screen, network: network)
        return Rig(library: library, gateway: gateway, screen: screen, network: network, mlGateway: mlGateway)
    }

    func testSatelliteLibraryFallsBackToRememberedAppsAndMergesLiveStatus() async throws {
        let rig = try makeRig()
        let pcId = "mid:den"
        rig.network.wifi.screenGrants.recordApps(
            [ScreenAppDto(id: "elden", kind: "game", name: "Elden Ring")],
            for: pcId
        )
        XCTAssertEqual(rig.library.libraryApps(for: pcId).map(\.id), ["elden"])
        XCTAssertFalse(rig.library.isScanningLibrary(for: pcId))

        var state = ScreenStateResponse()
        state.httpStatus = 200
        state.reachable = true
        state.apps = [
            ScreenAppDto(id: "elden", kind: "game", name: "Elden Ring", running: true),
            ScreenAppDto(id: "secret", kind: "game", name: "Hidden", hidden: true)
        ]
        rig.gateway.fetchScreenResponse = state
        var libraryResponse = ScreenLibraryResponse()
        libraryResponse.apps = [
            ScreenAppDto(id: "elden", kind: "game", name: "Elden Ring"),
            ScreenAppDto(id: "secret", kind: "game", name: "Hidden", hidden: true)
        ]
        libraryResponse.etag = "v1"
        libraryResponse.httpStatus = 200
        libraryResponse.reachable = true
        rig.gateway.libraryResponse = libraryResponse
        _ = await rig.screen.refreshScreenState(for: pcId)
        _ = await rig.screen.refreshLibrary(for: pcId, force: true)
        let merged = rig.library.libraryApps(for: pcId)
        XCTAssertEqual(merged.map(\.id), ["elden"], "hidden apps are filtered out")
        XCTAssertEqual(merged.first?.running, true)
    }

    func testMoonlightLibraryUsesCachedAppsMarksActiveAndBuildsMapByPc() throws {
        let rig = try makeRig()
        let host = MoonlightHost(name: "Living Room", address: "10.0.0.5", uniqueId: "ml-1")
        var record = RememberedMoonlightHost(host: host, paired: true)
        record.cachedApps = [
            RememberedMoonlightApp(id: "1", title: "Desktop", hdrSupported: false),
            RememberedMoonlightApp(id: "2", title: "Hades", hdrSupported: true)
        ]
        rig.network.moonlight.store.put(record)
        rig.network.moonlight.publishRemembered()
        rig.network.moonlight.activeVideoHostId = host.id
        rig.network.moonlight.activeVideoAppId = "2"

        let apps = rig.library.moonlightLibraryApps(for: host.id)
        XCTAssertEqual(apps.map(\.id), ["1", "2"])
        XCTAssertEqual(apps.map(\.kind), ["launcher", "game"])
        XCTAssertEqual(apps.map(\.running), [false, true])
        XCTAssertEqual(rig.library.libraryApps(for: host.id).map(\.id), ["1", "2"])
        XCTAssertEqual(rig.library.buildMoonlightAppsByPc()[host.id]?.map(\.id), ["1", "2"])
        XCTAssertFalse(rig.library.isScanningLibrary(for: host.id))
    }

    func testRefreshAndArtworkFetchRouteToSatelliteOrMoonlight() async throws {
        let rig = try makeRig()
        let pcId = "mid:den"
        rig.library.refreshGameLibrary(for: pcId, force: true)
        await rig.library.refreshGameLibraryAsync(for: pcId, force: false)

        let host = MoonlightHost(name: "Office", address: "10.0.0.8", uniqueId: "ml-2")
        rig.network.moonlight.store.put(RememberedMoonlightHost(host: host, paired: true))
        await rig.library.refreshGameLibraryAsync(for: host.id)

        let unsupportedKind = await rig.library.fetchAppArtworkBytes(pcId: host.id, appId: "1", kind: .icon)
        XCTAssertNil(unsupportedKind.data, "Moonlight artwork supports cover and hero only")
        let satArt = await rig.library.fetchAppArtworkBytes(pcId: pcId, appId: "elden", kind: .cover, ifNoneMatch: "etag")
        XCTAssertNil(satArt.data)
    }
}
