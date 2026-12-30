// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import Foundation
import SwiftUI
import XCTest

/// The Apple TV Home, All apps and Connections pages: the lanes' footer, the
/// tiles' colours, the library's filters and sort, and the Add PC form.
final class TVBrowsePageMappersTests: XCTestCase {

    private let words = L10n.app

    private func pc(
        _ id: String = "pc-1",
        name: String = "Den PC",
        kind: ConnectionKind = .satellite,
        state: ConnectionState = .online(latencyMs: 3, controllers: 0)
    ) -> ConnectionFact {
        ConnectionFact(id: id, name: name, address: "192.168.1.50", kind: kind, state: state)
    }

    private func pad(_ id: String, connected: Bool = true, boundTo destination: String? = nil) -> ControllerFact {
        ControllerFact(
            id: id,
            name: id,
            link: .bluetooth,
            batteryPercent: nil,
            connected: connected,
            destination: destination.map { DestinationFact(id: $0, name: $0, health: .online) }
        )
    }

    private func home(paired: [ConnectionFact], controllers: [ControllerFact]) -> TVHomePageState {
        tvHomePageState(
            paired: paired,
            homeCards: HomePlayCardsFacts(),
            wakingPcIds: [],
            controllers: controllers,
            macResolver: { _ in false },
            words: words
        )
    }

    private func tiles(_ apps: [ScreenAppDto], online: Bool = true) -> [TVPlayTileItem] {
        tvLibraryTiles(pcId: "pc-1", pcName: "Den PC", apps: apps, currentAppId: nil, online: online, customAppIds: [], words: words)
    }

    // MARK: - Home

    func testHomeSortsThePhysicalControllersIntoBoundAndAvailable() {
        let state = home(paired: [pc()], controllers: [
            pad(onScreenSlotId),
            pad("bound", boundTo: "pc-1"),
            pad("free"),
            pad("away", connected: false),
            pad("bound-away", connected: false, boundTo: "pc-1")
        ])
        XCTAssertEqual(state.boundControllers.map(\.id), ["bound", "bound-away"])
        XCTAssertEqual(state.availableControllers.map(\.id), ["free"], "a controller that is neither bound nor connected is not offered")
        XCTAssertEqual(state.lanes.map(\.id), ["pc-1"])
        XCTAssertFalse(state.showNoControllersFooter)
    }

    func testTheNoControllersFooterNeedsALaneAndNoControllerToShow() {
        XCTAssertTrue(home(paired: [pc()], controllers: [pad(onScreenSlotId)]).showNoControllersFooter)
        XCTAssertFalse(home(paired: [], controllers: []).showNoControllersFooter, "with no PC there is nothing to play on yet")
        XCTAssertFalse(home(paired: [pc()], controllers: [pad("free")]).showNoControllersFooter)
        XCTAssertFalse(home(paired: [pc()], controllers: [pad("bound", boundTo: "pc-1")]).showNoControllersFooter)
    }

    // MARK: - Tiles

    func testOnlyARunningAppThatIsNotTheDesktopCanBeClosed() {
        let drawn = tiles([
            ScreenAppDto(id: "running", kind: "game", name: "Running", running: true),
            ScreenAppDto(id: "idle", kind: "game", name: "Idle"),
            ScreenAppDto(id: ScreenDecisions.desktopAppId, kind: "game", name: "Desktop", running: true)
        ])
        XCTAssertEqual(drawn.map(tvTileCanClose), [true, false, false])
    }

    func testATilesColoursFollowWhetherItIsEnabledAndHasArt() throws {
        let enabled = try XCTUnwrap(tiles([ScreenAppDto(id: "a", kind: "game", name: "A")]).first)
        let disabled = try XCTUnwrap(tiles([ScreenAppDto(id: "a", kind: "game", name: "A")], online: false).first)
        XCTAssertEqual(tvTileTitleColor(enabled, hasArt: true), DishTheme.artOnScrim)
        XCTAssertEqual(tvTileTitleColor(enabled, hasArt: false), DishTheme.onSurface)
        XCTAssertEqual(tvTileTitleColor(disabled, hasArt: true), DishTheme.disabled)
        XCTAssertEqual(tvTileTitleColor(disabled, hasArt: false), DishTheme.disabled)
        XCTAssertEqual(tvTileSubtitleColor(hasArt: true), DishTheme.artOnScrim)
        XCTAssertEqual(tvTileSubtitleColor(hasArt: false), DishTheme.primary)
        XCTAssertEqual(tvTileGlyphColor(enabled), DishTheme.primary)
        XCTAssertEqual(tvTileGlyphColor(disabled), DishTheme.disabled)
    }

    // MARK: - All apps

    private let hades = ScreenAppDto(id: "hades", kind: "game", name: "Hades", running: true, source: "steam", hdrSupported: true)
    private let celeste = ScreenAppDto(id: "celeste", kind: "game", name: "Celeste", source: "itch")
    private let bigPicture = ScreenAppDto(id: "bp", kind: "steamBigPicture", name: "Steam", source: "system")

    private func allApps(
        paired: [ConnectionFact],
        screens: [PcScreenFact] = [],
        apps: [ScreenAppDto],
        customIds: Set<String> = [],
        scanning: Bool = false,
        filter: LibraryFilterKind = .all,
        sort: LibrarySortOrder = .recommended,
        focused: String? = nil
    ) -> TVAllAppsPageState {
        tvAllAppsPageState(
            pcId: "pc-1",
            paired: paired,
            homeCards: HomePlayCardsFacts(pcs: screens),
            rawApps: apps,
            customIds: customIds,
            scanning: scanning,
            query: TVLibraryQuery(searchQuery: "", filter: filter, sort: sort, focusedAppId: focused),
            words: words
        )
    }

    func testThePageIsNamedForThePCThenItsScreenThenTheLibrary() {
        let screen = PcScreenFact(id: "pc-1", pcName: "Screen name")
        XCTAssertEqual(allApps(paired: [pc()], screens: [screen], apps: []).pcName, "Den PC")
        XCTAssertEqual(allApps(paired: [pc(name: "")], screens: [screen], apps: []).pcName, "Screen name")
        XCTAssertEqual(allApps(paired: [], screens: [screen], apps: []).pcName, "Screen name")
        XCTAssertEqual(allApps(paired: [pc(name: "")], apps: []).pcName, words.libraryTitle)
        XCTAssertEqual(allApps(paired: [], apps: []).pcName, words.libraryTitle)
    }

    func testTilesAreEnabledWhileThePCCanBeReached() {
        func enabled(_ paired: [ConnectionFact], _ screens: [PcScreenFact] = []) -> Bool? {
            allApps(paired: paired, screens: screens, apps: [celeste]).posters.first?.isEnabled
        }
        XCTAssertEqual(enabled([pc()]), true)
        XCTAssertEqual(enabled([pc(state: .connecting)]), true)
        XCTAssertEqual(enabled([pc(state: .offline(lastSeen: nil))]), false)
        XCTAssertEqual(enabled([pc(state: .needsPairing)]), false)
        XCTAssertEqual(
            enabled([], [PcScreenFact(id: "pc-1", pcName: "S", linkState: .connected)]),
            true,
            "a PC no longer paired goes by its link"
        )
        XCTAssertEqual(enabled([], [PcScreenFact(id: "pc-1", pcName: "S", linkState: .saved)]), false)
        XCTAssertEqual(enabled([]), false)
    }

    func testTheAppOnScreenIsTheSelectedTile() {
        var state = ScreenStateResponse()
        state.app = ScreenCurrentAppDto(id: "celeste", state: "running")
        state.video = ScreenVideoLocationDto(on: "self")
        let showing = PcScreenFact(id: "pc-1", pcName: "S", linkState: .connected, state: state)
        XCTAssertEqual(allApps(paired: [pc()], screens: [showing], apps: [hades, celeste]).posters.map(\.isSelected), [false, true])

        state.video = ScreenVideoLocationDto(on: "none")
        let idle = PcScreenFact(id: "pc-1", pcName: "S", linkState: .connected, state: state)
        XCTAssertEqual(allApps(paired: [pc()], screens: [idle], apps: [hades, celeste]).posters.map(\.isSelected), [false, false])
    }

    func testTheHeroFollowsTheFocusedTileAndFallsBackToTheFirst() {
        let focusedSecond = allApps(paired: [pc()], apps: [hades, celeste], focused: "celeste")
        XCTAssertEqual(focusedSecond.focusedTile?.appId, "celeste")
        XCTAssertEqual(focusedSecond.heroMeta, ["Den PC", "Itch"].joined(separator: lineSeparator))

        let unknownFocus = allApps(paired: [pc()], apps: [hades, celeste], focused: "gone")
        XCTAssertEqual(unknownFocus.focusedTile?.appId, "hades")
        XCTAssertEqual(unknownFocus.heroMeta, ["Den PC", "Steam", words.hdrLabel].joined(separator: lineSeparator))

        let empty = allApps(paired: [pc()], apps: [])
        XCTAssertNil(empty.focusedTile)
        XCTAssertEqual(empty.heroMeta, "")
        XCTAssertTrue(empty.isEmpty)
    }

    func testLaunchersAndPostersAreToldApartByTheirShape() {
        let state = allApps(paired: [pc()], apps: [bigPicture, hades, celeste], scanning: true)
        XCTAssertEqual(state.launchers.map(\.appId), ["bp"])
        XCTAssertEqual(state.posters.map(\.appId), ["hades", "celeste"])
        XCTAssertFalse(state.isEmpty)
        XCTAssertTrue(state.scanning)
        XCTAssertFalse(allApps(paired: [pc()], apps: [hades]).scanning)
    }

    func testTheFilterChipsOfferOnlyWhatTheLibraryHolds() {
        let plain = allApps(paired: [pc()], apps: [ScreenAppDto(id: "a", kind: "game", name: "A")])
        XCTAssertEqual(plain.filters.map(\.kind), [.all, .installed])
        XCTAssertEqual(plain.filters.map(\.title), [words.filterAll, words.filterInstalled])
        XCTAssertEqual(plain.filters.map(\.selected), [true, false])
        XCTAssertNil(plain.clearFilterTitle)

        let rich = allApps(paired: [pc()], apps: [hades, celeste, bigPicture], customIds: ["hades"], filter: .source("steam"))
        XCTAssertEqual(rich.filters.map(\.kind), [.all, .installed, .running, .source("itch"), .source("steam"), .customSettings])
        XCTAssertEqual(
            rich.filters.map(\.title),
            [words.filterAll, words.filterInstalled, words.appRunning, "Itch", "Steam", words.filterCustomSettings],
            "a source the app has no name for is capitalised, and the system's own launchers are no source"
        )
        XCTAssertEqual(rich.filters.filter(\.selected).map(\.kind), [.source("steam")])
        XCTAssertEqual(rich.clearFilterTitle, words.clearFiltersAction)
    }

    func testARunningDesktopOffersNoRunningFilterAndABlankSourceNoSourceFilter() {
        let desktop = ScreenAppDto(id: ScreenDecisions.desktopAppId, kind: "desktop", name: "Desktop", running: true)
        XCTAssertEqual(allApps(paired: [pc()], apps: [desktop]).filters.map(\.kind), [.all, .installed])
        let blank = ScreenAppDto(id: "a", kind: "game", name: "A", source: " ")
        XCTAssertEqual(allApps(paired: [pc()], apps: [blank]).filters.map(\.kind), [.all, .installed])
    }

    func testTheSortButtonNamesEveryOrder() {
        let names: [LibrarySortOrder: String] = [
            .recommended: words.defaultBadge,
            .recentlyPlayed: words.sortRecentlyPlayed,
            .mostPlayed: words.sortMostPlayed,
            .nameAscending: words.sortNameAscending
        ]
        XCTAssertEqual(Set(names.keys), Set(LibrarySortOrder.allCases))
        for (sort, name) in names {
            XCTAssertEqual(
                allApps(paired: [pc()], apps: [], sort: sort).sortButtonTitle,
                [words.sortLabel, name].joined(separator: lineSeparator)
            )
        }
    }

    func testTheSortOrderStepsThroughEveryOrderAndWraps() {
        XCTAssertEqual(tvNextLibrarySort(after: .recommended), .recentlyPlayed)
        XCTAssertEqual(tvNextLibrarySort(after: .recentlyPlayed), .mostPlayed)
        XCTAssertEqual(tvNextLibrarySort(after: .mostPlayed), .nameAscending)
        XCTAssertEqual(tvNextLibrarySort(after: .nameAscending), .recommended)
    }

    func testTheCloseDialogNamesTheAppOrSaysOneIsStillRunning() {
        XCTAssertEqual(tvCloseAppFallbackTitle("Hades", words: words), "Hades")
        XCTAssertEqual(tvCloseAppFallbackTitle(nil, words: words), words.appStillRunning)
    }

    // MARK: - Connections and Add PC

    private func host(_ id: String, ip: String) -> DeduplicatedHost {
        DeduplicatedHost(
            id: id,
            name: id,
            ip: ip,
            normalizedMac: nil,
            activeProtocol: .satellite,
            activeSoftware: .satellite,
            activeId: id,
            availableProtocols: [.satellite],
            candidates: [],
            isPaired: false
        )
    }

    private func found(_ id: String, address: String) -> ConnectionFact {
        ConnectionFact(id: id, name: id, address: address, kind: .satellite, state: .needsPairing)
    }

    func testAPCFoundTwiceIsListedOnceUnderTheEntryDeduplicationKept() {
        let all = [found("sat", address: "10.0.0.5"), found("ml", address: "10.0.0.5"), found("other", address: "10.0.0.9")]
        XCTAssertEqual(
            tvDeduplicatedFoundConnections(found: all, deduplicated: [host("sat", ip: "10.0.0.5")]).map(\.id),
            ["sat", "other"],
            "the second protocol of a covered address goes; an address nothing covers stays"
        )
        XCTAssertEqual(tvDeduplicatedFoundConnections(found: all, deduplicated: []).map(\.id), ["sat", "ml", "other"])
    }

    func testAConnectionRowGoesByItsNameAndByItsAddressWhenItHasNone() {
        XCTAssertEqual(tvConnectionRowName(pc(name: "Den PC")), "Den PC")
        XCTAssertEqual(tvConnectionRowName(pc(name: "")), "192.168.1.50")
    }

    func testAnAddressIsRefusedInTheWordsOfWhatIsWrongWithIt() {
        XCTAssertNil(tvAddPcValidationError("192.168.1.50", words: words))
        XCTAssertNil(tvAddPcValidationError("  den-pc.local:9877  ", words: words), "surrounding space is not part of the address")
        XCTAssertNil(tvAddPcValidationError("[fe80::1]", words: words))
        XCTAssertEqual(tvAddPcValidationError("fe80::1", words: words), words.ipv6BracketsRequired)
        XCTAssertEqual(tvAddPcValidationError("192.168.1.50:99999", words: words), words.invalidPort)
        XCTAssertEqual(tvAddPcValidationError("den pc", words: words), words.invalidAddress)
        XCTAssertEqual(tvAddPcValidationError("   ", words: words), words.invalidAddress)
    }

    func testAddPCCanBeSubmittedOnceSomethingIsTypedAndNoProbeRuns() {
        XCTAssertTrue(tvCanSubmitAddPc(probing: false, address: "192.168.1.50"))
        XCTAssertFalse(tvCanSubmitAddPc(probing: true, address: "192.168.1.50"))
        XCTAssertFalse(tvCanSubmitAddPc(probing: false, address: ""))
        XCTAssertFalse(tvCanSubmitAddPc(probing: false, address: " \n "))
    }
}
