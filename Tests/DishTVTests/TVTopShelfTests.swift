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

    func testSnapshotPreservesArtFilenamesWithinFourKilobyteBudget() throws {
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
        let screen = PcScreenFact(
            id: "mid:living-room",
            pcName: "Living Room PC",
            linkState: .connected,
            rememberedApps: [
                RememberedScreenApp(id: "hades2", kind: "game", name: "Hades II", hasArt: true)
            ]
        )
        let artFiles = [TVTopShelfStore.artLookupKey(pcId: "mid:living-room", appId: "hades2"): "abc123.jpg"]
        let snapshot = TVTopShelfStore.makeSnapshot(
            paired: [pc],
            screenPcs: [screen],
            desktopName: "Desktop",
            artFiles: artFiles
        )
        XCTAssertTrue(TVTopShelfStore.save(snapshot, to: defaults))
        let loaded = TVTopShelfStore.load(from: defaults)
        XCTAssertEqual(loaded?.pcs.first?.apps.first?.artFile, "abc123.jpg")
    }
}
