// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishTV
import Foundation
import XCTest

final class TVTopShelfTests: XCTestCase {

    func testSnapshotRoundTripIsUnderFourKilobytesWithZeroSecrets() throws {
        let suiteName = "dish.tv.tests.topshelf.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pc = ConnectionFact(
            id: "mid:living-room",
            name: "Living Room PC",
            address: "192.168.1.42",
            kind: .satellite,
            state: .online(latencyMs: 3, controllers: 1)
        )
        let screen = PcScreenFact(
            id: "mid:living-room",
            pcName: "Living Room PC",
            linkState: .connected,
            rememberedApps: [
                RememberedScreenApp(id: "desktop", kind: "desktop", name: "Desktop"),
                RememberedScreenApp(id: "steamBigPicture", kind: "steamBigPicture", name: "Steam Big Picture")
            ]
        )

        let snapshot = TVTopShelfStore.makeSnapshot(paired: [pc], screenPcs: [screen], desktopName: "Desktop")
        XCTAssertTrue(TVTopShelfStore.save(snapshot, to: defaults))

        let rawData = try XCTUnwrap(defaults.data(forKey: TVTopShelfSnapshot.defaultsKey))
        XCTAssertLessThanOrEqual(rawData.count, TVTopShelfSnapshot.maxEncodedBytes)
        let rawString = try XCTUnwrap(String(data: rawData, encoding: .utf8))
        XCTAssertFalse(rawString.contains("sharedKey"))
        XCTAssertFalse(rawString.contains("pairingKey"))

        let loaded = TVTopShelfStore.load(from: defaults)
        XCTAssertEqual(loaded, snapshot)
        XCTAssertEqual(loaded?.pcs.first?.apps.map(\.id), ["desktop", "steamBigPicture"])

        // Unpaired / empty snapshot clears storage cleanly for static brand banner fallback.
        XCTAssertTrue(TVTopShelfStore.save(TVTopShelfSnapshot(pcs: []), to: defaults))
        XCTAssertNil(TVTopShelfStore.load(from: defaults))
    }

    func testDeepLinkPlayAndPcUrlsRoundTripThroughParser() throws {
        let playURL = try XCTUnwrap(TVTopShelfSnapshot.playURL(pcId: "mid:living-room", appId: "steamBigPicture"))
        XCTAssertEqual(playURL.absoluteString, "dish://play/mid:living-room/steamBigPicture")
        XCTAssertEqual(parseTVDishURL(playURL), .play(pcId: "mid:living-room", appId: "steamBigPicture"))

        let queryURL = try XCTUnwrap(URL(string: "dish://play?pc=mid:den&app=desktop"))
        XCTAssertEqual(parseTVDishURL(queryURL), .play(pcId: "mid:den", appId: "desktop"))

        let displayURL = try XCTUnwrap(TVTopShelfSnapshot.displayURL(pcId: "mid:living-room"))
        XCTAssertEqual(parseTVDishURL(displayURL), .pc(pcId: "mid:living-room"))

        let appURL = try XCTUnwrap(TVTopShelfSnapshot.appURL(pcId: "mid:living-room", appId: "hades2"))
        XCTAssertEqual(appURL.absoluteString, "dish://app/mid:living-room/hades2")
        XCTAssertEqual(parseTVDishURL(appURL), .app(pcId: "mid:living-room", appId: "hades2"))

        let invalidURL = try XCTUnwrap(URL(string: "https://dish.tinkernorth.com"))
        XCTAssertNil(parseTVDishURL(invalidURL))
    }

    func testSnapshotPreservesValidArtFilenamesRejectsTraversalAndFiltersHiddenApps() throws {
        let suiteName = "dish.tv.tests.topshelf.art.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let pc = ConnectionFact(
            id: "mid:living-room",
            name: "Living Room PC",
            address: "192.168.1.42",
            kind: .satellite,
            state: .online(latencyMs: 3, controllers: 1)
        )
        var screenState = ScreenStateResponse()
        screenState.apps = [
            ScreenAppDto(id: "hades2", kind: "game", name: "Hades II", hasArt: true, hidden: false),
            ScreenAppDto(id: "secret", kind: "game", name: "Hidden", hasArt: true, hidden: true),
            ScreenAppDto(id: "badart", kind: "game", name: "Bad Art", hasArt: true, hidden: false)
        ]
        let screen = PcScreenFact(
            id: "mid:living-room",
            pcName: "Living Room PC",
            linkState: .connected,
            state: screenState
        )
        let validHexFile = "0123456789abcdef0123456789abcdef.jpg"
        let artFiles = [
            TVTopShelfStore.artLookupKey(pcId: "mid:living-room", appId: "hades2"): validHexFile,
            TVTopShelfStore.artLookupKey(pcId: "mid:living-room", appId: "badart"): "../escape.jpg"
        ]
        let snapshot = TVTopShelfStore.makeSnapshot(
            paired: [pc],
            screenPcs: [screen],
            desktopName: "Desktop",
            artFiles: artFiles
        )
        XCTAssertTrue(TVTopShelfStore.save(snapshot, to: defaults))
        let loaded = TVTopShelfStore.load(from: defaults)
        XCTAssertEqual(loaded?.pcs.first?.apps.map(\.id), ["hades2", "badart"])
        XCTAssertEqual(loaded?.pcs.first?.apps[0].artFile, validHexFile)
        XCTAssertNil(loaded?.pcs.first?.apps[1].artFile, "Traversal or non-hex artFile must be rejected")
    }

    func testSnapshotSaveDropsOptionalArtFilesToStayWithin4096Bytes() throws {
        let suiteName = "dish.tv.tests.topshelf.budget.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let longHexFile = String(repeating: "a", count: 64) + ".jpg"
        let pcs: [TVTopShelfPC] = (1 ... 6).map { pcIndex in
            let apps: [TVTopShelfApp] = (1 ... 4).map { appIndex in
                TVTopShelfApp(
                    id: "steam_app_\(pcIndex)_\(appIndex)_identifier",
                    name: String(repeating: "GameTitle", count: 6) + " \(pcIndex)-\(appIndex)",
                    kind: "game",
                    artFile: longHexFile
                )
            }
            return TVTopShelfPC(
                id: "mid:workstation-pc-\(pcIndex)",
                name: "Living Room Gaming Workstation \(pcIndex)",
                apps: apps
            )
        }
        let oversized = TVTopShelfSnapshot(pcs: pcs)
        let rawEncoded = try JSONEncoder().encode(oversized)
        XCTAssertGreaterThan(rawEncoded.count, TVTopShelfSnapshot.maxEncodedBytes)

        XCTAssertTrue(TVTopShelfStore.save(oversized, to: defaults))
        let persistedData = try XCTUnwrap(defaults.data(forKey: TVTopShelfSnapshot.defaultsKey))
        XCTAssertLessThanOrEqual(persistedData.count, TVTopShelfSnapshot.maxEncodedBytes)
        let loaded = try XCTUnwrap(TVTopShelfStore.load(from: defaults))
        XCTAssertEqual(loaded.pcs.count, 6)
        XCTAssertTrue(
            loaded.pcs.flatMap(\.apps).contains(where: { $0.artFile == nil }),
            "Optional artFile fields must be dropped progressively to fit within 4096 B"
        )
    }
}
