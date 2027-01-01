// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import Foundation
import SwiftUI
import XCTest

/// The Apple TV game detail and PC detail pages: how each names its game and
/// its PC, what its buttons say, and what it lists.
final class TVDetailPageMappersTests: XCTestCase {

    private let words = L10n.app
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func pc(
        name: String = "Den PC",
        kind: ConnectionKind = .satellite,
        state: ConnectionState = .online(latencyMs: 3, controllers: 0)
    ) -> ConnectionFact {
        ConnectionFact(id: "pc-1", name: name, address: "192.168.1.50", kind: kind, state: state, satelliteVersion: "3.0.0")
    }

    private func screen(
        speaksProtocol8: Bool = false,
        placement: ScreenVideoLocationDto = ScreenVideoLocationDto(),
        appId: String? = nil
    ) -> PcScreenFact {
        var state = ScreenStateResponse()
        state.video = placement
        state.app = appId.map { ScreenCurrentAppDto(id: $0, state: "running") }
        return PcScreenFact(id: "pc-1", pcName: "Screen name", speaksProtocol8: speaksProtocol8, linkState: .connected, state: state)
    }

    private func game(
        appId: String = "hades",
        paired: [ConnectionFact]? = nil,
        screens: [PcScreenFact] = [],
        apps: [ScreenAppDto]
    ) -> TVGameDetailPageState {
        tvGameDetailPageState(
            pcId: "pc-1",
            appId: appId,
            paired: paired ?? [pc()],
            homeCards: HomePlayCardsFacts(pcs: screens),
            apps: apps,
            now: now,
            words: words
        )
    }

    // MARK: - Game detail

    func testAGameIsTitledByItsKindThenItsNameThenItsId() {
        func title(_ appId: String, _ apps: [ScreenAppDto]) -> String {
            game(appId: appId, apps: apps).title
        }
        XCTAssertEqual(title("d", [ScreenAppDto(id: "d", kind: "desktop", name: "Whatever")]), words.desktopApp)
        XCTAssertEqual(title("bp", [ScreenAppDto(id: "bp", kind: "steamBigPicture", name: "Whatever")]), "Steam Big Picture")
        XCTAssertEqual(title("pn", [ScreenAppDto(id: "pn", kind: "playnite", name: "Whatever")]), "Playnite")
        XCTAssertEqual(title("hades", [ScreenAppDto(id: "hades", kind: "game", name: "Hades")]), "Hades")
        XCTAssertEqual(title("hades", [ScreenAppDto(id: "hades", kind: "game", name: "")]), "hades", "an unnamed game goes by its id")
        XCTAssertEqual(title("gone", []), "gone", "an app the PC no longer lists goes by its id")
        XCTAssertEqual(title(ScreenDecisions.desktopAppId, []), words.desktopApp)
    }

    /// The subtitle under the title names the paired PC and nothing else: a
    /// PC with no name, or one that is no longer paired, is "PC", whatever
    /// name its screen fact carries.
    func testTheSubtitleNamesThePairedPCAndIsThePlainWordOtherwise() {
        let named = PcScreenFact(id: "pc-1", pcName: "Screen name")
        let hades = [ScreenAppDto(id: "hades", kind: "game", name: "Hades")]
        XCTAssertEqual(game(apps: hades).pcName, "Den PC")
        XCTAssertEqual(game(paired: [pc(name: "")], screens: [named], apps: hades).pcName, words.pc, "a paired PC with an empty name")
        XCTAssertEqual(game(paired: [], screens: [named], apps: hades).pcName, words.pc, "a PC that is no longer paired")
        XCTAssertEqual(game(paired: [], apps: hades).pcName, words.pc)
    }

    func testTheDesktopIsNeverRunningHasNoHeroAndDrawsThePCSymbol() {
        let byKind = game(appId: "d", apps: [ScreenAppDto(id: "d", kind: "desktop", name: "Desktop", running: true, hasArt: true)])
        XCTAssertTrue(byKind.isDesktop)
        XCTAssertFalse(byKind.isRunning)
        XCTAssertNil(byKind.heroRequest)
        XCTAssertEqual(byKind.symbol, DishSymbol.pc)
        let byId = game(appId: ScreenDecisions.desktopAppId, apps: [])
        XCTAssertTrue(byId.isDesktop)
        XCTAssertEqual(byId.symbol, DishSymbol.pc)
    }

    func testAGameSaysWhetherItRunsWhereItCameFromAndWhatKindOfHostHasIt() {
        let running = game(apps: [ScreenAppDto(id: "hades", kind: "game", name: "Hades", running: true, source: "steam")])
        XCTAssertFalse(running.isDesktop)
        XCTAssertTrue(running.isRunning)
        XCTAssertFalse(running.isBigPicture)
        XCTAssertFalse(running.isMoonlight)
        XCTAssertEqual(running.symbol, DishSymbol.appGeneric)
        XCTAssertEqual(running.sourceBadge, "Steam")
        XCTAssertEqual(running.closeConfirmTitle, words.closeAppConfirmTitle("Hades"))
        XCTAssertEqual(running.closeConfirmMessage, words.closeAppConfirmBody)
        XCTAssertEqual(running.playTitle, words.playSection)

        let idle = game(paired: [pc(kind: .moonlight)], apps: [ScreenAppDto(id: "hades", kind: "steamBigPicture", name: "x")])
        XCTAssertFalse(idle.isRunning)
        XCTAssertTrue(idle.isBigPicture)
        XCTAssertTrue(idle.isMoonlight)
        XCTAssertNil(idle.sourceBadge)
        XCTAssertFalse(game(apps: []).isRunning, "an app the PC no longer lists is not running")
    }

    func testThePlayButtonReturnsToTheStreamThatShowsThisGameHere() {
        let hades = [ScreenAppDto(id: "hades", kind: "game", name: "Hades")]
        let here = screen(placement: ScreenVideoLocationDto(on: "self"), appId: "hades")
        XCTAssertEqual(game(screens: [here], apps: hades).playTitle, words.returnToStreamAction)
    }

    func testTheHeroIsTheWideArtThenTheCoverThenNothing() {
        func hero(_ app: ScreenAppDto) -> AppArtworkRequest? {
            game(apps: [app]).heroRequest
        }
        let both = ScreenAppArtDto(
            cover: ScreenAppArtVariantDto(available: true, etag: "c1"),
            hero: ScreenAppArtVariantDto(available: true, etag: "h1")
        )
        XCTAssertEqual(
            hero(ScreenAppDto(id: "hades", kind: "game", name: "Hades", art: both)),
            AppArtworkRequest(pcId: "pc-1", appId: "hades", kind: .hero, etag: "h1", maxPixelSize: 1280)
        )
        let coverOnly = ScreenAppArtDto(cover: ScreenAppArtVariantDto(available: true, etag: "c1"), hero: ScreenAppArtVariantDto())
        XCTAssertEqual(
            hero(ScreenAppDto(id: "hades", kind: "game", name: "Hades", art: coverOnly)),
            AppArtworkRequest(pcId: "pc-1", appId: "hades", kind: .cover, etag: "c1", maxPixelSize: 1280)
        )
        XCTAssertEqual(
            hero(ScreenAppDto(id: "hades", kind: "game", name: "Hades", hasArt: true, artEtag: "legacy")),
            AppArtworkRequest(pcId: "pc-1", appId: "hades", kind: .cover, etag: "legacy", maxPixelSize: 1280),
            "a PC that reports only the old cover flag still has a cover"
        )
        XCTAssertNil(hero(ScreenAppDto(id: "hades", kind: "game", name: "Hades")))
        XCTAssertNil(game(apps: []).heroRequest)
    }

    func testTheMetadataListsOnlyWhatTheGameReportsInOneOrder() {
        let full = ScreenAppDto(
            id: "hades",
            kind: "game",
            name: "Hades",
            source: "gog",
            lastPlayed: now.timeIntervalSince1970 - 7200,
            playtimeMinutes: 150,
            sizeOnDiskBytes: 20_000_000_000,
            releaseYear: 2020,
            genres: ["Action", "Roguelike"]
        )
        let listed = game(apps: [full]).metadata
        XCTAssertEqual(listed.map(\.label), [
            words.lastPlayedLabel, words.playtimeLabel, words.releaseYearLabel, words.genresLabel, words.installSizeLabel, words.sourceLabel
        ])
        XCTAssertEqual(listed.map(\.value), [
            GameLibraryFormatting.formattedLastPlayed(epochSeconds: full.lastPlayed, now: now),
            words.hoursCount(2),
            "2020",
            "Action, Roguelike",
            GameLibraryFormatting.formattedDiskSize(bytes: 20_000_000_000),
            "GOG"
        ])

        let bare = ScreenAppDto(
            id: "hades",
            kind: "game",
            name: "Hades",
            lastPlayed: 0,
            playtimeMinutes: 0,
            sizeOnDiskBytes: 0,
            releaseYear: 0
        )
        XCTAssertEqual(game(apps: [bare]).metadata.map(\.label), [], "a zero is a datum the PC does not have")
        XCTAssertEqual(game(apps: []).metadata.map(\.label), [])
        let minutes = ScreenAppDto(id: "hades", kind: "game", name: "Hades", playtimeMinutes: 45)
        XCTAssertEqual(game(apps: [minutes]).metadata.map(\.value), [words.minutes(45)])
    }

    // MARK: - PC detail

    private func detail(
        paired: [ConnectionFact] = [],
        found: [ConnectionFact] = [],
        screens: [PcScreenFact] = [],
        power: PcPowerFacts = PcPowerFacts()
    ) -> TVConnectionDetailPageState {
        tvConnectionDetailPageState(
            pcId: "pc-1",
            paired: paired,
            found: found,
            homeCards: HomePlayCardsFacts(pcs: screens),
            power: power,
            words: words
        )
    }

    func testAPCIsDrawnFromThePairedListThenTheFoundListAndIsOfflineWhenInNeither() {
        let paired = detail(paired: [pc()], found: [pc(name: "Found name")])
        XCTAssertEqual(paired.title, "Den PC")
        XCTAssertEqual(paired.pc?.name, "Den PC")
        XCTAssertTrue(paired.online)
        XCTAssertEqual(paired.statusText, [words.online, words.latency(3)].joined(separator: lineSeparator))
        XCTAssertEqual(paired.statusColor, DishTheme.success)
        XCTAssertEqual(paired.statusDetail, [words.satelliteVersion("3.0.0"), "192.168.1.50"].joined(separator: lineSeparator))

        XCTAssertEqual(detail(found: [pc(name: "Found name", state: .needsPairing)]).title, "Found name")
        XCTAssertEqual(detail(paired: [pc(name: "")]).title, "192.168.1.50", "a PC with no name goes by its address")

        let unknown = detail()
        XCTAssertNil(unknown.pc)
        XCTAssertEqual(unknown.title, words.pc)
        XCTAssertEqual(unknown.statusText, words.offline)
        XCTAssertEqual(unknown.statusColor, DishTheme.muted)
        XCTAssertFalse(unknown.online)
        XCTAssertEqual(unknown.statusDetail, "")
        XCTAssertEqual(unknown.appShortcuts.map(\.appId), [])
        XCTAssertEqual(unknown.hostPipeline, words.notAvailable)
    }

    func testOnlyASatelliteCanBeSentToSleepAndOnlyAPCThatAsksForItIsPaired() {
        let satellite = detail(paired: [pc()])
        XCTAssertTrue(satellite.canSleep)
        XCTAssertFalse(satellite.isMoonlight)
        XCTAssertFalse(satellite.needsPairing)

        let moonlight = detail(paired: [pc(kind: .moonlight)])
        XCTAssertFalse(moonlight.canSleep)
        XCTAssertTrue(moonlight.isMoonlight)

        XCTAssertTrue(detail(found: [pc(state: .needsPairing)]).needsPairing)

        let unknown = detail()
        XCTAssertFalse(unknown.canSleep)
        XCTAssertFalse(unknown.isMoonlight)
        XCTAssertFalse(unknown.needsPairing)
    }

    func testThePrimaryButtonShowsTheScreenHereUnlessTheStreamHasItsOwnWord() {
        XCTAssertEqual(detail(paired: [pc()]).showHereTitle, words.showHere)
        let here = screen(placement: ScreenVideoLocationDto(on: "self"), appId: "hades")
        XCTAssertEqual(detail(paired: [pc()], screens: [here]).showHereTitle, words.returnToStreamAction)
    }

    func testTheStopButtonSaysWhatStoppingMeansForWhereTheScreenIs() {
        func stop(_ placement: ScreenVideoLocationDto, multiStream: Bool) -> String? {
            detail(paired: [pc()], screens: [screen(speaksProtocol8: multiStream, placement: placement)]).stopButtonTitle
        }
        let onSelf = ScreenVideoLocationDto(on: "self")
        let onCast = ScreenVideoLocationDto(on: "cast", target: "tv-1", name: "Living Room TV", sentBy: "self")
        XCTAssertEqual(stop(onSelf, multiStream: false), words.stopAction)
        XCTAssertEqual(stop(onSelf, multiStream: true), words.leaveStreamAction)
        XCTAssertEqual(stop(onCast, multiStream: false), words.stopAction)
        XCTAssertEqual(stop(onCast, multiStream: true), words.stopCastingAction)
        XCTAssertNil(stop(ScreenVideoLocationDto(on: "other"), multiStream: true))
        XCTAssertNil(stop(ScreenVideoLocationDto(on: "none"), multiStream: true))
        XCTAssertNil(detail(paired: [pc()]).stopButtonTitle, "a PC with no screen fact has nothing to stop")
    }

    func testThePageOffersTheFirstFourAppsAndCarriesThePowerFacts() {
        var state = ScreenStateResponse()
        state.apps = (1 ... 6).map { ScreenAppDto(id: "app-\($0)", kind: "game", name: "App \($0)") }
        let listing = PcScreenFact(id: "pc-1", pcName: "S", linkState: .connected, state: state)
        let page = detail(paired: [pc()], screens: [listing], power: PcPowerFacts(hasLearnedMac: true, isWaking: true))
        XCTAssertEqual(page.appShortcuts.map(\.appId), ["app-1", "app-2", "app-3", "app-4"])
        XCTAssertTrue(page.hasLearnedMac)
        XCTAssertTrue(page.waking)
        let plain = detail(paired: [pc()])
        XCTAssertFalse(plain.hasLearnedMac)
        XCTAssertFalse(plain.waking)
        XCTAssertEqual(plain.appShortcuts.map(\.appId), [ScreenDecisions.desktopAppId], "a PC that lists nothing still offers its desktop")
    }
}
