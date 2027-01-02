// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import XCTest
@testable import Dish

final class PlayCardMappersTests: XCTestCase {

    private let desktop = ScreenAppDto(id: "desktop", kind: "desktop", name: "Desktop", running: true, closing: false)
    private let steam = ScreenAppDto(id: "steam", kind: "steamBigPicture", name: "Steam Big Picture", running: false, closing: false)
    private let playnite = ScreenAppDto(id: "playnite", kind: "playnite", name: "Playnite", running: false, closing: false)

    private func makeFact(
        id: String = "den",
        name: String = "Den PC",
        linkState: LinkState = .connected,
        notice: ConnectionFailure? = nil,
        screenCapabilityPresent: Bool = true,
        screenSupported: Bool = true,
        soundSupported: Bool = true,
        screenGranted: Bool = true,
        screenDenyReason: String? = nil,
        rememberedApps: [RememberedScreenApp] = [],
        state: ScreenStateResponse? = nil,
        pendingAppId: String? = nil,
        closingAppIds: Set<String> = [],
        pictureFailedNotice: Bool = false
    ) -> PcScreenFact {
        PcScreenFact(
            id: id,
            pcName: name,
            linkState: linkState,
            notice: notice,
            showsPlayCard: true,
            screenCapabilityPresent: screenCapabilityPresent,
            screenSupported: screenSupported,
            soundSupported: soundSupported,
            screenGranted: screenGranted,
            screenDenyReason: screenDenyReason,
            rememberedApps: rememberedApps,
            state: state,
            pendingAppId: pendingAppId,
            closingAppIds: closingAppIds,
            pictureFailedNotice: pictureFailedNotice
        )
    }

    private func makeState(
        apps: [ScreenAppDto] = [],
        app: ScreenCurrentAppDto? = nil,
        video: ScreenVideoLocationDto = ScreenVideoLocationDto(),
        audio: ScreenAudioLocationDto = ScreenAudioLocationDto(),
        ended: ScreenEndedDto? = nil
    ) -> ScreenStateResponse {
        var response = ScreenStateResponse()
        response.apps = apps
        response.app = app
        response.video = video
        response.audio = audio
        response.ended = ended
        return response
    }

    func testA1ThroughA3ReadyAppRowDesktopNeverHasRunningDot() {
        let runningSteam = ScreenAppDto(id: "steam", kind: "steamBigPicture", name: "Steam Big Picture", running: true, closing: false)
        let state = makeState(apps: [desktop, runningSteam, playnite])
        let card = playCardState(makeFact(state: state), connection: nil)

        XCTAssertEqual(card.status.text, "Ready")
        XCTAssertEqual(card.status.mark, .ring(DishTheme.primary))
        XCTAssertNil(card.soundButton)
        XCTAssertNil(card.secondaryButton)
        XCTAssertEqual(card.tiles.count, 3)
        XCTAssertFalse(card.tiles[0].running, "Desktop never gets a running dot")
        XCTAssertTrue(card.tiles[1].running)
        XCTAssertEqual(card.tiles[1].icon, .bigPicture)
        XCTAssertEqual(card.tiles[1].accessibilityValue, "Running")
        XCTAssertEqual(card.tiles[1].accessibilityLabel, "Play Steam Big Picture on Den PC")
        XCTAssertEqual(card.tiles[2].icon, .symbol(DishSymbol.appPlaynite))
    }

    func testA5A6A7A29A32PictureElsewhereActionsSoundOffAndUnsupportedSound() {
        let castVideo = ScreenVideoLocationDto(on: "cast", target: "tv1", name: "Living room TV", sentBy: "self")
        let mutedAudio = ScreenAudioLocationDto(on: "none", route: "none")
        let activeApp = ScreenCurrentAppDto(id: "steam", state: "running")
        let a32State = makeState(
            apps: [desktop, steam, playnite],
            app: activeApp,
            video: castVideo,
            audio: mutedAudio
        )
        let a32 = playCardState(makeFact(state: a32State), connection: nil)
        XCTAssertEqual(a32.status.text, "On Living room TV")
        XCTAssertEqual(a32.status.soundOffSuffix, "Sound off")
        XCTAssertEqual(a32.soundButton?.symbol, DishSymbol.soundOff)
        XCTAssertEqual(a32.soundButton?.isOn, false)
        XCTAssertEqual(a32.soundButton?.disabled, false)
        XCTAssertEqual(a32.secondaryButton?.title, "Stop")
        XCTAssertTrue(a32.tiles[1].selected)
        XCTAssertEqual(a32.tiles[1].accessibilityLabel, "Play Steam Big Picture on Den PC, shown on Living room TV")
        XCTAssertTrue(a32.menu.actions.contains { $0.action == .soundWithScreen(pcId: "den") })

        // A6: picture on another device, sound here
        let a6State = makeState(
            apps: [desktop, steam],
            app: activeApp,
            video: ScreenVideoLocationDto(on: "other"),
            audio: ScreenAudioLocationDto(on: "self", route: "device")
        )
        let a6 = playCardState(makeFact(state: a6State), connection: nil)
        XCTAssertEqual(a6.status.text, "On another device")
        XCTAssertNil(a6.status.soundOffSuffix)
        XCTAssertEqual(a6.soundButton?.isOn, true)
        XCTAssertEqual(a6.soundButton?.symbol, DishSymbol.soundActive)
        XCTAssertEqual(a6.tiles[1].accessibilityLabel, "Play Steam Big Picture on Den PC, shown on another device")

        // A29: sound not supported disables Sound here while keeping Stop live
        let a29 = playCardState(makeFact(soundSupported: false, state: a32State), connection: nil)
        XCTAssertNil(a29.status.soundOffSuffix, "Sound not supported supersedes Sound off")
        XCTAssertEqual(a29.soundButton?.disabled, true)
        XCTAssertEqual(a29.soundButton?.accessibilityValue, "Sound not supported")
        XCTAssertEqual(a29.secondaryButton?.disabled, false)
    }

    func testA17SoundHereAloneHidesStopAndShowsActiveSoundToggle() {
        let state = makeState(
            apps: [desktop],
            video: ScreenVideoLocationDto(on: "none"),
            audio: ScreenAudioLocationDto(on: "self", route: "device")
        )
        let card = playCardState(makeFact(state: state), connection: nil)
        XCTAssertEqual(card.status.text, "Ready")
        XCTAssertEqual(card.soundButton?.isOn, true)
        XCTAssertNil(card.secondaryButton)
    }

    func testA8ToA13EndingsAndNowBeforeThenPrecedence() {
        func cardWith(ended: ScreenEndedDto, video: ScreenVideoLocationDto = ScreenVideoLocationDto(on: "none")) -> PlayCardState {
            playCardState(makeFact(state: makeState(apps: [desktop], video: video, ended: ended)), connection: nil)
        }
        XCTAssertEqual(cardWith(ended: ScreenEndedDto(reason: "appExited", what: "picture", epoch: 1)).status.text, "App closed")
        XCTAssertEqual(cardWith(ended: ScreenEndedDto(reason: "stopped", what: "picture", epoch: 2)).status.text, "Stopped")
        XCTAssertEqual(cardWith(ended: ScreenEndedDto(reason: "launchFailed", what: "picture", epoch: 3)).status.text, "Couldn’t start")
        XCTAssertEqual(
            cardWith(ended: ScreenEndedDto(reason: "captureFailed", what: "picture", epoch: 4)).status.text,
            "Couldn’t show the screen"
        )
        XCTAssertEqual(cardWith(ended: ScreenEndedDto(reason: "viewerLost", what: "picture", epoch: 5)).status.text, "Connection lost")
        // Now-before-then: takeover with picture on another device hides ending
        XCTAssertEqual(
            cardWith(
                ended: ScreenEndedDto(reason: "takenOver", what: "picture", epoch: 6),
                video: ScreenVideoLocationDto(on: "other")
            ).status.text,
            "On another device"
        )
        // Sound ending never appears on the card status
        XCTAssertEqual(cardWith(ended: ScreenEndedDto(reason: "takenOver", what: "sound", epoch: 7)).status.text, "Ready")
    }

    func testA15MoreThanThreeAppsUsesAllAppsOverflowCarryingHiddenRunningAndSelection() {
        let extra1 = ScreenAppDto(id: "kodi", kind: "unknown", name: "Kodi", running: false, closing: false)
        let extra2 = ScreenAppDto(id: "retro", kind: "unknown", name: "RetroArch", running: true, closing: false)
        let state = makeState(
            apps: [desktop, steam, playnite, extra1, extra2],
            app: ScreenCurrentAppDto(id: "retro", state: "running"),
            video: ScreenVideoLocationDto(on: "other")
        )
        let card = playCardState(makeFact(state: state), connection: nil)
        XCTAssertEqual(card.tiles.count, 3)
        XCTAssertEqual(card.tiles[2].name, "All apps")
        XCTAssertTrue(card.tiles[2].isAllApps)
        XCTAssertTrue(card.tiles[2].running)
        XCTAssertTrue(card.tiles[2].selected)
        XCTAssertEqual(card.tiles[2].action, .openGameLibrary(pcId: "den"))
        XCTAssertTrue(card.tiles[1].menu.actions.contains { $0.action == .openGameDetail(pcId: "den", appId: "steam") })
    }

    func testA9A26A33A14A22ToA28ConnectionAndGrantStates() {
        let remembered = [
            RememberedScreenApp(id: "desktop", kind: "desktop", name: "Desktop"),
            RememberedScreenApp(id: "steam", kind: "steamBigPicture", name: "Steam Big Picture")
        ]
        // A9: Not connected keeps remembered tiles live
        let a9 = playCardState(makeFact(linkState: .ready, rememberedApps: remembered), connection: nil)
        XCTAssertEqual(a9.status.text, "Not connected")
        XCTAssertEqual(a9.tiles.count, 2)
        XCTAssertTrue(a9.tiles.allSatisfy(\.enabled))

        // A21: Offline (asleep/not heard) disables tiles with no fix
        let a21 = playCardState(makeFact(linkState: .saved, rememberedApps: remembered), connection: nil)
        XCTAssertEqual(a21.status.text, "Offline")
        XCTAssertTrue(a21.tiles.allSatisfy { !$0.enabled })
        XCTAssertNil(a21.secondaryButton)

        // A26: Connecting keeps tiles live
        let a26 = playCardState(makeFact(linkState: .connecting, rememberedApps: remembered), connection: nil)
        XCTAssertEqual(a26.status.text, "Connecting…")
        XCTAssertTrue(a26.tiles.allSatisfy(\.enabled))

        // A33: Pending press answers immediately with Starting…
        let a33 = playCardState(makeFact(linkState: .connecting, rememberedApps: remembered, pendingAppId: "steam"), connection: nil)
        XCTAssertEqual(a33.status.text, "Starting…")
        XCTAssertEqual(a33.status.mark, .busy)
        XCTAssertTrue(a33.tiles.allSatisfy(\.enabled))

        // A25: Unstable disables tiles AND keeps actions disabled
        let castState = makeState(apps: [desktop], video: ScreenVideoLocationDto(on: "cast", target: "tv1", name: "TV"))
        let a25 = playCardState(makeFact(linkState: .unstable, state: castState), connection: nil)
        XCTAssertEqual(a25.status.text, "Stopped responding")
        XCTAssertTrue(a25.tiles.allSatisfy { !$0.enabled })
        XCTAssertEqual(a25.soundButton?.disabled, true)
        XCTAssertEqual(a25.secondaryButton?.disabled, true)

        // A22/A23/A24: Refusal disables tiles and removes stream actions
        let a22 = playCardState(
            makeFact(screenGranted: false, screenDenyReason: ProtocolConstants.hostDenyDisabledByHost, state: castState),
            connection: nil
        )
        XCTAssertEqual(a22.status.text, "Screen off on the PC")
        XCTAssertTrue(a22.tiles.allSatisfy { !$0.enabled })
        XCTAssertNil(a22.soundButton)
        XCTAssertNil(a22.secondaryButton)

        // A27/A28: Failure notices surface fix in bar
        let a28 = playCardState(makeFact(linkState: .saved, notice: .identityChanged), connection: nil)
        XCTAssertEqual(a28.secondaryButton?.title, "Pair again")
        XCTAssertEqual(a28.secondaryButton?.emphasis, .tonal)
        XCTAssertTrue(a28.tiles.allSatisfy { !$0.enabled })
    }

    func testSoundEndingAndAutoBoundToastMessages() {
        XCTAssertEqual(soundEndedMessage(for: .takenOver), "Another device took the sound")
        XCTAssertEqual(soundEndedMessage(for: .captureFailed), "Couldn’t play the sound")
        XCTAssertEqual(soundEndedMessage(for: .viewerLost), "Sound connection lost")
        XCTAssertEqual(soundEndedMessage(for: .stopped), "Sound stopped")
        XCTAssertEqual(autoBoundToastMessage(names: ["DualSense"], pcName: "Den PC"), "DualSense bound to Den PC")
        XCTAssertEqual(autoBoundToastMessage(names: ["Pad 1", "Pad 2"], pcName: "Den PC"), "2 controllers bound to Den PC")
    }

    func testUnpairedFoundPlayCardDisablesTilesAndOffersPairSeparatelyFromRefusedStale() {
        let foundCard = playCardState(makeFact(linkState: .found), connection: nil)
        XCTAssertEqual(foundCard.status.text, "Not paired yet")
        XCTAssertEqual(foundCard.status.mark, .ring(DishTheme.muted))
        XCTAssertEqual(foundCard.secondaryButton?.title, "Pair")
        XCTAssertTrue(foundCard.tiles.allSatisfy { !$0.enabled })

        let staleCard = playCardState(makeFact(linkState: .stale), connection: nil)
        XCTAssertEqual(staleCard.status.text, "Needs pairing")
        XCTAssertEqual(staleCard.status.mark, .triangle(DishTheme.warning))
        XCTAssertEqual(staleCard.secondaryButton?.title, "Pair again")
        XCTAssertTrue(staleCard.tiles.allSatisfy { !$0.enabled })
    }
}
