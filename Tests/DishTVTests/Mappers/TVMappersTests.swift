// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import SwiftUI
import XCTest

/// The Apple TV app tiles and a PC's status lines: which apps a PC offers,
/// how each tile is drawn, and how a PC's link and host pipeline are worded.
final class TVMappersTests: XCTestCase {

    private let words = L10n.app

    private func pc(
        name: String = "Den PC",
        kind: ConnectionKind = .satellite,
        state: ConnectionState = .online(latencyMs: 0, controllers: 0),
        version: String? = nil
    ) -> ConnectionFact {
        ConnectionFact(id: "pc-1", name: name, address: "192.168.1.50", kind: kind, state: state, satelliteVersion: version)
    }

    private func screen(
        name: String = "Screen name",
        link: LinkState = .connected,
        remembered: [RememberedScreenApp] = [],
        _ configure: (inout ScreenStateResponse) -> Void = { _ in }
    ) -> PcScreenFact {
        var state = ScreenStateResponse()
        configure(&state)
        return PcScreenFact(id: "pc-1", pcName: name, linkState: link, rememberedApps: remembered, state: state)
    }

    // MARK: - Which apps a PC offers

    func testAPCOffersItsLiveAppsThenItsRememberedOnesThenAMoonlightHostsThenItsDesktop() {
        let live = screen(remembered: [RememberedScreenApp(id: "old", kind: "game", name: "Old")]) { state in
            state.apps = [ScreenAppDto(id: "live", kind: "game", name: "Live"), ScreenAppDto(id: "hidden", kind: "game", hidden: true)]
        }
        XCTAssertEqual(tvAllApps(pc: pc(), screen: live, words: words).map(\.appId), ["live"], "a hidden app is not offered")

        let remembered = screen(remembered: [RememberedScreenApp(id: "old", kind: "game", name: "Old", hasArt: true, artEtag: "e1")])
        let fromMemory = tvAllApps(pc: pc(), screen: remembered, words: words)
        XCTAssertEqual(fromMemory.map(\.appId), ["old"])
        XCTAssertEqual(fromMemory.first?.isRunning, false, "a remembered app is not known to run")
        XCTAssertEqual(
            fromMemory.first?.artworkRequest,
            AppArtworkRequest(pcId: "pc-1", appId: "old", kind: .cover, etag: "e1", maxPixelSize: 540)
        )

        let moonlight = [
            ScreenAppDto(id: "ml", kind: "game", name: "Moonlight game", running: true),
            ScreenAppDto(id: "gone", hidden: true)
        ]
        let fromHost = tvAllApps(pc: pc(kind: .moonlight), screen: nil, moonlightApps: moonlight, words: words)
        XCTAssertEqual(fromHost.map(\.appId), ["ml"])
        XCTAssertEqual(fromHost.first?.isSelected, true, "the app a Moonlight host runs is the current one")
        XCTAssertEqual(fromHost.first?.subtitle, words.appRunning)

        let bare = tvAllApps(pc: pc(), screen: nil, words: words)
        XCTAssertEqual(bare.map(\.appId), [ScreenDecisions.desktopAppId])
        XCTAssertEqual(bare.first?.title, words.desktopApp)
        XCTAssertEqual(bare.first?.symbol, DishSymbol.pc)
        XCTAssertNil(bare.first?.subtitle)
    }

    func testAllAppsNeedsAPCToNameAndGoesByThePCThenItsScreenThenItsId() {
        XCTAssertEqual(tvAllApps(pc: nil, screen: nil, words: words).map(\.appId), [])
        XCTAssertEqual(
            tvAllApps(pc: pc(), screen: screen(), words: words).first?.accessibilityLabel,
            words.playAppOnPC(words.desktopApp, "Den PC")
        )
        XCTAssertEqual(
            tvAllApps(pc: pc(name: ""), screen: screen(), words: words).first?.accessibilityLabel,
            words.playAppOnPC(words.desktopApp, "Screen name")
        )
        XCTAssertEqual(
            tvAllApps(pc: nil, screen: screen(), words: words).first?.accessibilityLabel,
            words.playAppOnPC(words.desktopApp, "Screen name")
        )
        XCTAssertEqual(
            tvAllApps(pc: pc(name: ""), screen: nil, words: words).first?.accessibilityLabel,
            words.playAppOnPC(words.desktopApp, "pc-1")
        )
    }

    func testAllAppsEnablesItsTilesWhileThePCCanBeReachedAndMarksCustomSettings() {
        func tile(_ fact: ConnectionFact?, _ screenFact: PcScreenFact?) -> TVPlayTileItem? {
            tvAllApps(pc: fact, screen: screenFact, customAppIds: [ScreenDecisions.desktopAppId], words: words).first
        }
        XCTAssertEqual(tile(pc(), nil)?.isEnabled, true)
        XCTAssertEqual(tile(pc(state: .offline(lastSeen: nil)), nil)?.isEnabled, false)
        XCTAssertEqual(tile(pc(state: .needsPairing), nil)?.isEnabled, false)
        XCTAssertEqual(tile(nil, screen(link: .connected))?.isEnabled, true)
        XCTAssertEqual(tile(nil, screen(link: .saved))?.isEnabled, false)
        XCTAssertEqual(tile(pc(), nil)?.hasCustomSettings, true)
        XCTAssertEqual(tvAllApps(pc: pc(), screen: nil, words: words).first?.hasCustomSettings, false)
    }

    func testTheAppOnScreenIsTheCurrentOneOnlyWhileAScreenIsShown() {
        let showing = screen { state in
            state.apps = [ScreenAppDto(id: "a", kind: "game", name: "A"), ScreenAppDto(id: "b", kind: "game", name: "B")]
            state.app = ScreenCurrentAppDto(id: "b", state: "running")
            state.video = ScreenVideoLocationDto(on: "other")
        }
        XCTAssertEqual(tvAllApps(pc: pc(), screen: showing, words: words).map(\.isSelected), [false, true])
        let idle = screen { state in
            state.apps = [ScreenAppDto(id: "a", kind: "game", name: "A"), ScreenAppDto(id: "b", kind: "game", name: "B")]
            state.app = ScreenCurrentAppDto(id: "b", state: "running")
        }
        XCTAssertEqual(tvAllApps(pc: pc(), screen: idle, words: words).map(\.isSelected), [false, false])
    }

    // MARK: - How a tile is drawn

    private func library(_ apps: [ScreenAppDto], current: String? = nil, custom: Set<String> = []) -> [TVPlayTileItem] {
        tvLibraryTiles(pcId: "pc-1", pcName: "Den PC", apps: apps, currentAppId: current, online: true, customAppIds: custom, words: words)
    }

    func testATileIsTitledAndShapedByItsKind() {
        let drawn = library([
            ScreenAppDto(id: "d", kind: "desktop", name: "Whatever", running: true),
            ScreenAppDto(id: "bp", kind: "steamBigPicture", name: "Whatever"),
            ScreenAppDto(id: "pn", kind: "playnite", name: "Whatever"),
            ScreenAppDto(id: "l", kind: "launcher", name: "Heroic"),
            ScreenAppDto(id: "g", kind: "game", name: "Hades"),
            ScreenAppDto(id: "unnamed", kind: "game", name: ""),
            ScreenAppDto(id: ScreenDecisions.desktopAppId, kind: "game", name: "Desktop by id"),
            ScreenAppDto(id: "hidden", kind: "game", name: "Hidden", hidden: true)
        ])
        XCTAssertEqual(drawn.map(\.appId), ["d", "bp", "pn", "l", "g", "unnamed", ScreenDecisions.desktopAppId])
        XCTAssertEqual(
            drawn.map(\.title),
            [words.desktopApp, "Steam Big Picture", "Playnite", "Heroic", "Hades", "unnamed", "Desktop by id"]
        )
        XCTAssertEqual(drawn.map(\.symbol), [
            DishSymbol.pc, DishSymbol.appGeneric, DishSymbol.appPlaynite, DishSymbol.appGeneric,
            DishSymbol.appGeneric, DishSymbol.appGeneric, DishSymbol.appGeneric
        ])
        XCTAssertEqual(drawn.map(\.isWidescreen), [true, true, true, true, false, false, true])
        XCTAssertEqual(drawn.map(\.isBigPicture), [false, true, false, false, false, false, false])
        XCTAssertEqual(drawn.first?.isRunning, false, "the desktop is never shown as running")
        XCTAssertEqual(drawn.map(\.id).first, "pc-1:d")
        XCTAssertEqual(drawn.map(\.pcId).first, "pc-1")
        XCTAssertEqual(drawn.map(\.isAllApps), Array(repeating: false, count: 7))
    }

    func testALibraryTileSaysRunningOrWhereItCameFromAndCarriesItsMarks() {
        let drawn = library(
            [
                ScreenAppDto(id: "run", kind: "game", name: "Run", running: true, source: "steam", hdrSupported: true),
                ScreenAppDto(id: "idle", kind: "game", name: "Idle", source: "gog"),
                ScreenAppDto(id: "plain", kind: "game", name: "Plain")
            ],
            current: "idle",
            custom: ["plain"]
        )
        XCTAssertEqual(drawn.map(\.subtitle), [words.appRunning, "GOG", nil])
        XCTAssertEqual(drawn.map(\.sourceBadge), ["Steam", "GOG", nil])
        XCTAssertEqual(drawn.map(\.isRunning), [true, false, false])
        XCTAssertEqual(drawn.map(\.isSelected), [false, true, false])
        XCTAssertEqual(drawn.map(\.hasCustomSettings), [false, false, true])
        XCTAssertEqual(drawn.map(\.hdrSupported), [true, false, false])
        XCTAssertEqual(drawn.map(\.accessibilityLabel).first, words.playAppOnPC("Run", "Den PC"))
    }

    func testAPosterPrefersItsCoverALauncherItsHeroAndTheDesktopHasNoArt() {
        let both = ScreenAppArtDto(
            cover: ScreenAppArtVariantDto(available: true, etag: "c"),
            hero: ScreenAppArtVariantDto(available: true, etag: "h")
        )
        let heroOnly = ScreenAppArtDto(hero: ScreenAppArtVariantDto(available: true, etag: "h"))
        let drawn = library([
            ScreenAppDto(id: "poster", kind: "game", name: "Poster", art: both),
            ScreenAppDto(id: "launcher", kind: "launcher", name: "Launcher", art: both),
            ScreenAppDto(id: "wide-only", kind: "game", name: "Wide only", art: heroOnly),
            ScreenAppDto(id: "none", kind: "game", name: "None"),
            ScreenAppDto(id: "d", kind: "desktop", name: "Desktop", art: both)
        ])
        XCTAssertEqual(
            drawn[0].artworkRequest,
            AppArtworkRequest(pcId: "pc-1", appId: "poster", kind: .cover, etag: "c", maxPixelSize: 540)
        )
        XCTAssertEqual(drawn[0].heroRequest, AppArtworkRequest(pcId: "pc-1", appId: "poster", kind: .hero, etag: "h", maxPixelSize: 1280))
        XCTAssertEqual(
            drawn[1].artworkRequest,
            AppArtworkRequest(pcId: "pc-1", appId: "launcher", kind: .hero, etag: "h", maxPixelSize: 760)
        )
        XCTAssertEqual(
            drawn[2].artworkRequest,
            AppArtworkRequest(pcId: "pc-1", appId: "wide-only", kind: .hero, etag: "h", maxPixelSize: 540),
            "a poster with no cover falls back to its hero"
        )
        XCTAssertNil(drawn[3].artworkRequest)
        XCTAssertNil(drawn[3].heroRequest)
        XCTAssertNil(drawn[4].artworkRequest, "the desktop draws its symbol")
        XCTAssertNil(drawn[4].heroRequest)
    }

    // MARK: - A PC's status and detail lines

    func testEveryLinkStateHasItsStatusWordsColourAndWhetherItCountsAsOnline() {
        func status(_ state: ConnectionState) -> (text: String, color: Color, online: Bool) {
            tvConnectionStatus(pc(state: state), words: words)
        }
        XCTAssertEqual(
            status(.online(latencyMs: 4, controllers: 0)).text,
            [words.online, words.latency(4)].joined(separator: lineSeparator)
        )
        XCTAssertEqual(status(.online(latencyMs: 0, controllers: 0)).text, words.online, "no measured latency leaves it out")
        XCTAssertEqual(status(.online(latencyMs: 4, controllers: 0)).color, DishTheme.success)
        XCTAssertTrue(status(.online(latencyMs: 4, controllers: 0)).online)

        XCTAssertEqual(
            status(.unsteady(latencyMs: 9, controllers: 0)).text,
            [words.unsteady, words.latency(9)].joined(separator: lineSeparator)
        )
        XCTAssertEqual(status(.unsteady(latencyMs: 0, controllers: 0)).text, words.unsteady)
        XCTAssertEqual(status(.unsteady(latencyMs: 9, controllers: 0)).color, DishTheme.warning)
        XCTAssertTrue(status(.unsteady(latencyMs: 9, controllers: 0)).online)

        XCTAssertEqual(status(.connecting).text, words.connecting)
        XCTAssertEqual(status(.connecting).color, DishTheme.primary)
        XCTAssertFalse(status(.connecting).online)
        XCTAssertEqual(status(.needsPairing).text, words.pair)
        XCTAssertEqual(status(.needsPairing).color, DishTheme.warning)
        XCTAssertFalse(status(.needsPairing).online)
        XCTAssertEqual(status(.offline(lastSeen: nil)).text, words.offline)
        XCTAssertEqual(status(.offline(lastSeen: nil)).color, DishTheme.muted)
        XCTAssertFalse(status(.offline(lastSeen: nil)).online)
    }

    func testTheDetailLineNamesTheKindOfHostAndItsAddress() {
        XCTAssertEqual(
            tvConnectionDetail(pc(version: "3.1.0"), words: words),
            [words.satelliteVersion("3.1.0"), "192.168.1.50"].joined(separator: lineSeparator)
        )
        XCTAssertEqual(tvConnectionDetail(pc(), words: words), [words.setupSatellite, "192.168.1.50"].joined(separator: lineSeparator))
        XCTAssertEqual(
            tvConnectionDetail(pc(kind: .moonlight), words: words),
            [words.moonlightHost, "192.168.1.50"].joined(separator: lineSeparator)
        )
        XCTAssertEqual(
            tvConnectionDetail(pc(kind: .bluetooth), words: words),
            [words.linkBluetooth, "192.168.1.50"].joined(separator: lineSeparator)
        )
        let noAddress = ConnectionFact(id: "pc-1", name: "Den PC", address: "", kind: .moonlight, state: .connecting)
        XCTAssertEqual(
            tvConnectionDetail(noAddress, words: words),
            words.moonlightHost,
            "a host with no address is named by its kind alone"
        )
    }

    // MARK: - Host pipeline

    func testAPCWithNoScreenFactOrNothingToSayHasNoPipeline() {
        XCTAssertEqual(tvHostPipelineSummary(screen: nil, words: words), words.notAvailable)
        XCTAssertEqual(tvHostPipelineSummary(screen: PcScreenFact(id: "pc-1", pcName: "S"), words: words), words.notAvailable)
    }

    func testALiveStreamNamesItsDisplayCodecRangeSoundAndEncoder() {
        var state = ScreenStateResponse()
        state.stream = ScreenStreamDto(
            video: ScreenStreamVideoDto(codec: "hevc", hdr: "hdr10", displayMode: "Virtual"),
            audio: ScreenStreamAudioDto(soundStrategy: "virtual")
        )
        let live = PcScreenFact(
            id: "pc-1",
            pcName: "S",
            screenSupported: true,
            hostScreenCapabilities: ServerHostScreenCapabilities(strategyActive: "physical", encoderName: "NVENC", softwareEncoder: true),
            hostSoundCapabilities: ServerHostSoundCapabilities(strategyActive: "shared"),
            state: state
        )
        XCTAssertEqual(
            tvHostPipelineSummary(screen: live, words: words),
            [words.virtualDisplay, "HEVC", words.hdr10, words.virtualSound, "NVENC", words.softwareEncoding]
                .joined(separator: lineSeparator),
            "what the stream reports wins over what the host is set to"
        )
    }

    func testAnIdlePCNamesWhatTheHostIsSetTo() {
        let physical = PcScreenFact(
            id: "pc-1",
            pcName: "S",
            screenSupported: true,
            hostScreenCapabilities: ServerHostScreenCapabilities(strategyActive: "physical"),
            hostSoundCapabilities: ServerHostSoundCapabilities(strategyActive: "shared")
        )
        XCTAssertEqual(
            tvHostPipelineSummary(screen: physical, words: words),
            [words.physicalMonitor, words.sdr, words.sharedSpeakers].joined(separator: lineSeparator)
        )
        let hdrHost = PcScreenFact(
            id: "pc-1",
            pcName: "S",
            hostScreenCapabilities: ServerHostScreenCapabilities(strategyActive: "virtual", hdr10Supported: true)
        )
        XCTAssertEqual(
            tvHostPipelineSummary(screen: hdrHost, words: words),
            [words.virtualDisplay, words.hdr10].joined(separator: lineSeparator)
        )
        let unsupported = PcScreenFact(id: "pc-1", pcName: "S", hostScreenCapabilities: ServerHostScreenCapabilities(strategyActive: ""))
        XCTAssertEqual(
            tvHostPipelineSummary(screen: unsupported, words: words),
            words.notAvailable,
            "no range is claimed for a PC without a screen"
        )
    }
}

final class TVMappersLinkRecordTests: XCTestCase {

    func testOfflineWakeAndPlayRequiresPairedRecordAndRefusesUnpairedOrRefusedPcs() {
        let words = L10n.app
        let pairedOffline = ConnectionFact(
            id: "pc-paired",
            name: "Paired PC",
            address: "192.168.1.50",
            kind: .satellite,
            state: .offline(lastSeen: nil),
            record: .paired
        )
        let unpairedOffline = ConnectionFact(
            id: "pc-unpaired",
            name: "Unpaired PC",
            address: "192.168.1.51",
            kind: .satellite,
            state: .offline(lastSeen: nil),
            record: .unpaired
        )
        let refusedOffline = ConnectionFact(
            id: "pc-refused",
            name: "Refused PC",
            address: "192.168.1.52",
            kind: .satellite,
            state: .offline(lastSeen: nil),
            record: .refused
        )
        let lanes = tvPlayLanes(
            paired: [pairedOffline, unpairedOffline, refusedOffline],
            screenPcs: [],
            wakingPcIds: [],
            macResolver: { _ in true },
            words: words
        )
        XCTAssertTrue(lanes[0].canWakeOnPlay)
        XCTAssertTrue(lanes[0].tiles.allSatisfy(\.isEnabled))
        XCTAssertEqual(lanes[0].headerAction, .wake(pcId: "pc-paired", waking: false))

        XCTAssertFalse(lanes[1].canWakeOnPlay, "D5: unpaired offline PC must not enable wake-on-play tiles")
        XCTAssertTrue(lanes[1].tiles.allSatisfy { !$0.isEnabled })
        XCTAssertEqual(lanes[1].headerAction, .pair(pcId: "pc-unpaired"))

        XCTAssertFalse(lanes[2].canWakeOnPlay, "D5: refused offline PC must not enable wake-on-play tiles")
        XCTAssertTrue(lanes[2].tiles.allSatisfy { !$0.isEnabled })
        XCTAssertEqual(lanes[2].headerAction, .pair(pcId: "pc-refused"))
    }

    func testFoundRowShowsOfflineStatusForOfflineBackupRestoredPc() {
        let offlineFound = ConnectionFact(
            id: "mid:offline-found",
            name: "Desk PC",
            address: "192.168.1.55",
            kind: .satellite,
            state: .offline(lastSeen: nil),
            record: .unpaired
        )
        let facts = ConnectionsFacts(
            paired: [],
            found: [offlineFound],
            scanning: false,
            localNetwork: .allowed,
            localNetworkPrimed: true,
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let page = tvConnectionsPageState(facts: facts, deduplicated: [], words: L10n.app)
        XCTAssertEqual(page.found.count, 1)
        XCTAssertTrue(page.found[0].detail.hasPrefix(L10n.app.offline), "offline found row on tvOS must surface Offline")
    }
}
