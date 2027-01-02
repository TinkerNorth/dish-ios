// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import SwiftUI
import XCTest

/// Several viewers on one PC, as the Apple TV lanes and buttons tell it: who
/// else is watching, what the lane's status and header action say, and what
/// Play means on a PC that already streams.
final class TVMultiStreamMappersTests: XCTestCase {

    private let words = L10n.app

    private func screen(
        speaksProtocol8: Bool = false,
        link: LinkState = .connected,
        _ configure: (inout ScreenStateResponse) -> Void = { _ in }
    ) -> PcScreenFact {
        var state = ScreenStateResponse()
        configure(&state)
        return PcScreenFact(id: "pc-1", pcName: "Den PC", speaksProtocol8: speaksProtocol8, linkState: link, state: state)
    }

    private func pc(_ state: ConnectionState = .online(latencyMs: 0, controllers: 0)) -> ConnectionFact {
        ConnectionFact(id: "pc-1", name: "Den PC", address: "192.168.1.50", kind: .satellite, state: state)
    }

    private let onSelf = ScreenVideoLocationDto(on: "self")
    private let onOther = ScreenVideoLocationDto(on: "other")
    private let onCast = ScreenVideoLocationDto(on: "cast", target: "tv-1", name: "Living Room TV", sentBy: "self")

    // MARK: - Is it a multi-stream PC, and who watches

    func testAPCIsMultiStreamWhenItSpeaksProtocolEightOrItsStateSaysSo() {
        XCTAssertFalse(tvIsMultiStreamPc(nil))
        XCTAssertFalse(tvIsMultiStreamPc(screen()))
        XCTAssertTrue(tvIsMultiStreamPc(screen(speaksProtocol8: true)))
        XCTAssertTrue(tvIsMultiStreamPc(screen { $0.multiStream = MultiStreamMetaDto(enabled: true) }))
        XCTAssertFalse(tvIsMultiStreamPc(screen { $0.multiStream = MultiStreamMetaDto(enabled: false) }))
        XCTAssertFalse(tvIsMultiStreamPc(PcScreenFact(id: "pc-1", pcName: "Den PC")))
    }

    func testTheViewerCountIsTheLargestOfWhatThePCReportsAndOneForAPlainStream() {
        XCTAssertEqual(tvMultiStreamViewerCount(for: nil), 0)
        XCTAssertEqual(tvMultiStreamViewerCount(for: PcScreenFact(id: "pc-1", pcName: "Den PC")), 0)
        XCTAssertEqual(tvMultiStreamViewerCount(for: screen()), 0, "nothing is shown anywhere")
        XCTAssertEqual(tvMultiStreamViewerCount(for: screen { $0.video = self.onSelf }), 1, "a stream with no count has its one viewer")
        XCTAssertEqual(
            tvMultiStreamViewerCount(for: screen { $0.multiStream = MultiStreamMetaDto(enabled: true, activeViewerCount: 3) }),
            3
        )
        XCTAssertEqual(
            tvMultiStreamViewerCount(for: screen { $0.multiStream = MultiStreamMetaDto(enabled: true, activeVideoStreams: 2) }),
            2
        )
        XCTAssertEqual(tvMultiStreamViewerCount(for: screen { $0.displays = [HostDisplayDto(id: "d", attachCount: 4)] }), 4)
        XCTAssertEqual(
            tvMultiStreamViewerCount(for: screen { $0.roster = [StreamRosterEntryDto(streamId: "1"), StreamRosterEntryDto(streamId: "2")]
            }),
            2
        )
    }

    func testOthersAreWatchingWhenAnySignSaysSo() {
        XCTAssertFalse(tvMultiStreamHasOtherViewers(nil))
        XCTAssertFalse(tvMultiStreamHasOtherViewers(screen()))
        XCTAssertTrue(tvMultiStreamHasOtherViewers(screen { $0.video = self.onOther }), "the screen is on another device")
        XCTAssertFalse(tvMultiStreamHasOtherViewers(screen { $0.video = self.onSelf }), "a PC without multi-stream has only this viewer")
        func enabled(_ configure: @escaping (inout ScreenStateResponse) -> Void) -> Bool {
            tvMultiStreamHasOtherViewers(screen { state in
                state.multiStream = MultiStreamMetaDto(enabled: true)
                configure(&state)
            })
        }
        XCTAssertFalse(enabled { _ in })
        XCTAssertTrue(enabled { $0.multiStream?.otherActiveVideoStreams = 1 })
        XCTAssertTrue(enabled { $0.roster = [StreamRosterEntryDto(streamId: "2", isSelf: false)] })
        XCTAssertFalse(enabled { $0.roster = [StreamRosterEntryDto(streamId: "1", isSelf: true)] })
        XCTAssertTrue(enabled { $0.displays = [HostDisplayDto(id: "d", attachCount: 1)] })
        XCTAssertFalse(
            enabled {
                $0.video = self.onSelf
                $0.displays = [HostDisplayDto(id: "d", attachCount: 1)]
            },
            "the attached viewer is this Apple TV"
        )
        XCTAssertTrue(enabled { $0.multiStream?.sessions = [MultiStreamSessionSummaryDto(displayId: "d", viewerCount: 1, isOwn: false)] })
        XCTAssertFalse(enabled { $0.multiStream?.sessions = [MultiStreamSessionSummaryDto(displayId: "d", viewerCount: 1, isOwn: true)] })
        XCTAssertFalse(enabled { $0.multiStream?.sessions = [MultiStreamSessionSummaryDto(displayId: "d", viewerCount: 0, isOwn: false)] })
    }

    func testTheLiveAppIsNamedByItsKindItsNameTheSessionsOrTheDesktop() {
        func name(_ kind: String, _ appName: String = "Hades") -> String {
            tvMultiStreamLiveAppName(for: screen { state in
                state.apps = [ScreenAppDto(id: "app", kind: kind, name: appName)]
                state.app = ScreenCurrentAppDto(id: "app", state: "running")
            }, words: words)
        }
        XCTAssertEqual(name("desktop"), words.desktopApp)
        XCTAssertEqual(name("steamBigPicture"), "Steam Big Picture")
        XCTAssertEqual(name("playnite"), "Playnite")
        XCTAssertEqual(name("game"), "Hades")
        XCTAssertEqual(name("game", ""), "app", "an unnamed app goes by its id")

        let fromSession = screen { state in
            state.multiStream = MultiStreamMetaDto(
                enabled: true,
                sessions: [MultiStreamSessionSummaryDto(displayId: "d", activeApp: MultiStreamActiveAppDto(id: "c", name: "Celeste"))]
            )
        }
        XCTAssertEqual(tvMultiStreamLiveAppName(for: fromSession, words: words), "Celeste")
        XCTAssertEqual(tvMultiStreamLiveAppName(for: screen(), words: words), words.desktopApp)
        XCTAssertEqual(tvMultiStreamLiveAppName(for: nil, words: words), words.desktopApp)
    }

    // MARK: - Lane status

    func testALaneHasALiveStatusOnlyForAConnectedMultiStreamPC() {
        XCTAssertNil(tvLaneLiveStatus(screen: nil, words: words))
        XCTAssertNil(tvLaneLiveStatus(screen: screen { $0.video = self.onSelf }, words: words), "not a multi-stream PC")
        XCTAssertNil(tvLaneLiveStatus(screen: screen(speaksProtocol8: true, link: .saved) { $0.video = self.onSelf }, words: words))
        XCTAssertNil(tvLaneLiveStatus(screen: screen(speaksProtocol8: true), words: words), "nobody is watching")
    }

    func testTheLiveStatusSaysWhereTheScreenIsAndHowManyWatch() {
        func status(_ configure: @escaping (inout ScreenStateResponse) -> Void) -> String? {
            let live = tvLaneLiveStatus(screen: screen(speaksProtocol8: true, configure), words: words)
            XCTAssertEqual(live?.color, DishTheme.success)
            return live?.text
        }
        XCTAssertEqual(status { $0.video = self.onCast }, words.liveOnTargetStatus("Living Room TV"))
        XCTAssertEqual(status { $0.video = self.onSelf }, words.showingHereStatus)
        XCTAssertEqual(
            status {
                $0.video = self.onSelf
                $0.multiStream = MultiStreamMetaDto(enabled: true, activeViewerCount: 3)
            },
            words.liveStreamStatus(words.desktopApp, words.activeViewersCount(3))
        )
        XCTAssertEqual(status { $0.video = self.onOther }, words.liveStreamStatus(words.desktopApp, words.singleViewerCount))
        XCTAssertEqual(
            status { $0.multiStream = MultiStreamMetaDto(enabled: true, activeViewerCount: 2, otherActiveVideoStreams: 2) },
            words.liveStreamStatus(words.desktopApp, words.activeViewersCount(2)),
            "others watch a screen that is not shown here"
        )
    }

    // MARK: - Play, and closing an app

    func testPlayReturnsToTheStreamJoinsOneMovesTheScreenHereOrJustPlays() {
        XCTAssertEqual(tvResolvePlayCta(screen: nil, appId: nil, words: words), words.playSection)
        XCTAssertEqual(
            tvResolvePlayCta(screen: screen(link: .saved) { $0.video = self.onSelf }, appId: nil, words: words),
            words.playSection
        )
        XCTAssertEqual(tvResolvePlayCta(screen: screen(), appId: nil, words: words), words.playSection)

        let here = screen {
            $0.video = self.onSelf
            $0.app = ScreenCurrentAppDto(id: "hades", state: "running")
        }
        XCTAssertEqual(tvResolvePlayCta(screen: here, appId: nil, words: words), words.returnToStreamAction)
        XCTAssertEqual(tvResolvePlayCta(screen: here, appId: "hades", words: words), words.returnToStreamAction)
        XCTAssertEqual(tvResolvePlayCta(screen: here, appId: "celeste", words: words), words.playSection, "another game starts over")
        let hereNoApp = screen(link: .unstable) { $0.video = self.onSelf }
        XCTAssertEqual(tvResolvePlayCta(screen: hereNoApp, appId: "celeste", words: words), words.returnToStreamAction)

        XCTAssertEqual(tvResolvePlayCta(screen: screen { $0.video = self.onOther }, appId: nil, words: words), words.moveScreenHereAction)
        let multi = screen(speaksProtocol8: true) { $0.video = self.onOther }
        XCTAssertEqual(tvResolvePlayCta(screen: multi, appId: nil, words: words), words.joinStreamAction)
    }

    func testClosingAnAppSeveralPeopleWatchSaysItClosesForAllOfThem() {
        XCTAssertEqual(tvCloseAppConfirmMessage(appName: "Hades", screen: nil, words: words), words.closeAppConfirmBody)
        XCTAssertEqual(
            tvCloseAppConfirmMessage(appName: "Hades", screen: screen { $0.video = self.onSelf }, words: words),
            words.closeAppConfirmBody
        )
        let shared = screen { $0.multiStream = MultiStreamMetaDto(enabled: true, activeViewerCount: 3) }
        XCTAssertEqual(tvCloseAppConfirmMessage(appName: "Hades", screen: shared, words: words), words.closesAppForAllViewers("Hades", 3))
    }

    // MARK: - Lane header action

    func testTheLaneHeaderOffersWhatThePCNeedsFirst() {
        func action(
            _ state: ConnectionState = .online(latencyMs: 0, controllers: 0),
            _ screenFact: PcScreenFact? = nil,
            moonlightRunning: Bool = false,
            hasMac: Bool = false,
            waking: Bool = false
        ) -> TVLaneHeaderAction? {
            tvResolveLaneHeaderAction(pc: pc(state), screen: screenFact, moonlightRunning: moonlightRunning, hasMac: hasMac, waking: waking)
        }
        XCTAssertEqual(action(.needsPairing, screen { $0.video = self.onSelf }), .pair(pcId: "pc-1"))
        XCTAssertEqual(action(.offline(lastSeen: nil), hasMac: true, waking: true), .cancelWake(pcId: "pc-1"))
        XCTAssertEqual(
            tvResolveLaneHeaderAction(
                pc: pc(.offline(lastSeen: nil)),
                screen: nil,
                moonlightRunning: false,
                hasMac: true,
                wakePhase: .timedOut
            ),
            .retryWake(pcId: "pc-1")
        )
        XCTAssertEqual(action(.offline(lastSeen: nil), hasMac: true), .wake(pcId: "pc-1", waking: false))
        XCTAssertEqual(action(.offline(lastSeen: nil)), .reconnect(pcId: "pc-1"))

        XCTAssertEqual(action(.connecting, screen { $0.video = self.onSelf }), .stop(pcId: "pc-1"))
        XCTAssertEqual(action(.connecting, screen(speaksProtocol8: true) { $0.video = self.onSelf }), .returnToStream(pcId: "pc-1"))
        XCTAssertEqual(action(.connecting, screen { $0.video = self.onCast }), .stop(pcId: "pc-1"))
        XCTAssertEqual(action(.connecting, screen(speaksProtocol8: true) { $0.video = self.onCast }), .stopCasting(pcId: "pc-1"))

        XCTAssertEqual(action(.connecting, screen(speaksProtocol8: true) { $0.video = self.onOther }), .joinStream(pcId: "pc-1"))
        XCTAssertNil(action(.connecting, screen { $0.video = self.onOther }), "a PC without multi-stream has no stream to join")
        XCTAssertEqual(action(moonlightRunning: true), .stop(pcId: "pc-1"))
        XCTAssertNil(action())
        XCTAssertNil(action(.connecting, screen()))
    }

    // MARK: - Join drawer

    func testFocusLandsOnJoinStreamUnlessARefusedJoinOffersAScreenToFallBackTo() {
        XCTAssertEqual(tvMultiStreamJoinInitialFocus(facts: MultiStreamFacts(enabled: true)), .join)
        let refused = MultiStreamConflictNotice(code: "STREAM_LIMIT_REACHED", message: "")
        XCTAssertEqual(tvMultiStreamJoinInitialFocus(facts: MultiStreamFacts(enabled: true, joinConflict: refused)), .join)
        let withFallback = MultiStreamConflictNotice(code: "STREAM_LIMIT_REACHED", message: "", fallbackAttachDisplayId: "main")
        XCTAssertEqual(tvMultiStreamJoinInitialFocus(facts: MultiStreamFacts(enabled: true, joinConflict: withFallback)), .fallbackJoin)
    }

    func testTheJoinDrawerIsTitledForItsPCAndAttachesToTheFirstJoinableScreen() {
        let facts = MultiStreamFacts(
            enabled: true,
            maxVirtualDisplays: 2,
            displays: [
                HostDisplayDto(id: "main", name: "Main", width: 3840, height: 2160, refreshHz: 60, primary: true, attachCount: 1),
                HostDisplayDto(id: "side", name: "", width: 0, height: 0, refreshHz: 75)
            ]
        )
        let state = tvMultiStreamJoinState(pcName: "Den PC", facts: facts, words: words)
        XCTAssertEqual(state.title, "\(words.multiStreamJoinTitle) · Den PC")
        XCTAssertEqual(state.joinDisplayId, "main")
        XCTAssertTrue(state.startNewEnabled)
        XCTAssertNil(state.startNewDisabledNote)
        XCTAssertNil(state.takeOverTitle, "a guest cannot take the screen over")
        XCTAssertNil(state.takeOverSubtitle)
        XCTAssertNil(state.conflictMessage)
        XCTAssertNil(state.conflictFallbackDisplayId)
        XCTAssertEqual(state.unusedPhysicalDisplays.map(\.id), ["side"], "a screen someone watches is not unused")
        XCTAssertEqual(state.unusedPhysicalDisplays.map(\.title), [words.physicalMonitor], "a monitor with no name is a physical monitor")
        XCTAssertEqual(state.unusedPhysicalDisplays.map(\.subtitle), [words.unusedPhysicalMonitorSubtitle("75 Hz")])
        XCTAssertEqual(tvMultiStreamJoinState(pcName: "", facts: MultiStreamFacts(), words: words).title, words.multiStreamJoinTitle)
        XCTAssertEqual(tvMultiStreamJoinState(pcName: "", facts: MultiStreamFacts(), words: words).joinDisplayId, "primary")
    }

    func testAnUnusedMonitorIsListedWithItsSizeAndAnAdminMayTakeOver() {
        let facts = MultiStreamFacts(
            enabled: true,
            isAdmin: true,
            displays: [HostDisplayDto(id: "side", name: "Side", width: 1920, height: 1080, refreshHz: 60)]
        )
        let state = tvMultiStreamJoinState(pcName: "Den PC", facts: facts, words: words)
        XCTAssertEqual(state.unusedPhysicalDisplays.map(\.title), ["Side"])
        XCTAssertEqual(state.unusedPhysicalDisplays.map(\.subtitle), [words.unusedPhysicalMonitorSubtitle("1920×1080 · 60 Hz")])
        XCTAssertEqual(state.takeOverTitle, words.takeOverScreenAction)
        XCTAssertEqual(state.takeOverSubtitle, words.takeOverScreenSubtitle)
    }

    func testASeparateScreenThatCannotStartSaysWhy() {
        func note(_ reason: String?, driver: VirtualDisplayDriverVersionState? = nil, maxVirtual: Int = 0) -> String? {
            let facts = MultiStreamFacts(
                enabled: true,
                maxVirtualDisplays: maxVirtual,
                canCreateVirtualDisplayFlag: false,
                separateScreenReason: reason,
                virtualDisplayDriver: driver.map { VirtualDisplayDriverDto(versionState: $0) }
            )
            let state = tvMultiStreamJoinState(pcName: "Den PC", facts: facts, words: words)
            XCTAssertFalse(state.startNewEnabled)
            return state.startNewDisabledNote
        }
        XCTAssertEqual(note("driver_outdated"), words.startNewScreenDriverOutdated)
        XCTAssertEqual(note(nil, driver: .outdated), words.startNewScreenDriverOutdated)
        XCTAssertEqual(note("DRIVER_UNHEALTHY"), words.startNewScreenDriverUnhealthy, "the reason is read whatever its case")
        XCTAssertEqual(note(nil, driver: .unhealthy), words.startNewScreenDriverUnhealthy)
        XCTAssertEqual(note("os_unsupported"), words.startNewScreenOsUnsupported)
        XCTAssertEqual(note("driver_not_installed"), words.startNewScreenDriverMissing)
        XCTAssertEqual(note("driver_missing"), words.startNewScreenDriverMissing)
        XCTAssertEqual(note(nil, driver: .notInstalled), words.startNewScreenDriverMissing)
        XCTAssertEqual(note("single_display_only"), words.startNewScreenSingleMonitor)
        XCTAssertEqual(note("single_monitor"), words.startNewScreenSingleMonitor)
        XCTAssertEqual(note("limit_reached"), words.virtualDisplayLimitReached)
        XCTAssertEqual(
            note("something_new", maxVirtual: 2),
            words.virtualDisplayLimitReached,
            "a PC that has virtual displays has used them up"
        )
        XCTAssertEqual(note("something_new"), words.startNewScreenDriverMissing)
    }

    func testTheReasonAHostGivesForItsVirtualDisplayIsReadWhenItGivesNoOther() {
        let facts = MultiStreamFacts(enabled: true, canCreateVirtualDisplayFlag: false, virtualDisplayUnavailableReason: "os_unsupported")
        XCTAssertEqual(
            tvMultiStreamJoinState(pcName: "", facts: facts, words: words).startNewDisabledNote,
            words.startNewScreenOsUnsupported
        )
    }

    func testAJoinConflictIsWordedByItsCodeAndCarriesTheScreenToFallBackTo() {
        func conflict(_ code: String, message: String = "") -> TVMultiStreamJoinState {
            let notice = MultiStreamConflictNotice(code: code, message: message, fallbackAttachDisplayId: "main")
            return tvMultiStreamJoinState(pcName: "", facts: MultiStreamFacts(enabled: true, joinConflict: notice), words: words)
        }
        XCTAssertEqual(conflict(ProtocolConstants.v8ErrorVirtualDisplayDriverOutdated).conflictMessage, words.startNewScreenDriverOutdated)
        XCTAssertEqual(
            conflict(ProtocolConstants.v8ErrorVirtualDisplayDriverUnavailable).conflictMessage,
            words.startNewScreenDriverMissing
        )
        for code in [
            ProtocolConstants.v8ErrorVirtualDisplayLimitReached,
            ProtocolConstants.v8ErrorStreamLimitReached,
            ProtocolConstants.v8ErrorCastLimitReached
        ] {
            XCTAssertEqual(conflict(code).conflictMessage, words.virtualDisplayLimitReached, code)
        }
        XCTAssertEqual(conflict("SOMETHING_NEW", message: "The PC said no").conflictMessage, "The PC said no")
        XCTAssertEqual(conflict("SOMETHING_NEW").conflictMessage, words.couldntShowTheScreen)
        XCTAssertEqual(conflict("SOMETHING_NEW").conflictFallbackDisplayId, "main")
    }

    func testTenthsAreWrittenWithOneDecimalInTheLocalesOwnMark() {
        XCTAssertEqual(tvFormatTenths(12.34, locale: Locale(identifier: "en_US")), "12.3")
        XCTAssertEqual(tvFormatTenths(12.34, locale: Locale(identifier: "de_DE")), "12,3")
        XCTAssertEqual(tvFormatTenths(5, locale: Locale(identifier: "en_US")), "5.0")
    }
}
