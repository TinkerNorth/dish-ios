// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// A stream's settings through their four layers, over nothing but a
/// `UserDefaults` of the test's own.
@MainActor
final class StreamSettingsLayersTests: XCTestCase {

    private let pc = "pc-den"
    private let game = "elden"

    private func makeLayers() throws -> StreamSettingsLayers {
        try StreamSettingsLayers(stores: StreamSettingsStores(defaults: TestDefaults.fresh(self)))
    }

    private func live(_ change: (inout SparseStreamSettings) -> Void) -> SparseStreamSettings {
        var sparse = SparseStreamSettings.empty
        change(&sparse)
        return sparse
    }

    func testAStreamResolvesThroughEveryLayerAndTheNearestOneWins() throws {
        let layers = try makeLayers()
        layers.updateGlobal {
            $0.frameRate = .fps60
            $0.codec = .hevc
        }
        layers.update(for: pc) { $0.frameRate = .fps90 }
        layers.updateGame(for: pc, appId: game) { $0.frameRate = .fps120 }
        layers.setLive(live { $0.frameRate = .fps30 }, for: pc)

        XCTAssertEqual(layers.settings(for: pc).frameRate, .fps90)
        XCTAssertEqual(layers.resolved(for: pc, includeLive: false).frameRate, .fps90)
        XCTAssertEqual(layers.resolved(for: pc, appId: game, includeLive: false).frameRate, .fps120)
        XCTAssertEqual(layers.resolved(for: pc, appId: game).frameRate, .fps30)
        XCTAssertEqual(layers.resolved(for: pc, appId: game).codec, .hevc, "what no nearer layer sets comes from the defaults")
        XCTAssertEqual(layers.resolved(for: "another-pc", appId: game).frameRate, .fps60, "a layer belongs to its PC")
    }

    func testAPCInheritsTheDefaultsAndAGameInheritsItsPC() throws {
        let layers = try makeLayers()
        layers.updateGlobal { $0.frameRate = .fps60 }
        layers.update(for: pc) { $0.frameRate = .fps90 }

        XCTAssertEqual(layers.inherited(for: pc, appId: nil).frameRate, .fps60)
        XCTAssertEqual(layers.inherited(for: pc, appId: game).frameRate, .fps90)
    }

    func testSavingThePictureToThePCLeavesTheLiveSoundAndClearsThatKnobFromTheGame() throws {
        let layers = try makeLayers()
        layers.updateGame(for: pc, appId: game) {
            $0.frameRate = .fps90
            $0.audio = .stereo
        }
        layers.setLive(live {
            $0.frameRate = .fps120
            $0.audio = .surround51
        }, for: pc)

        layers.saveLive(.video, toPc: pc, playing: game)

        XCTAssertEqual(layers.sparse(for: pc).frameRate, .fps120)
        XCTAssertNil(layers.sparse(for: pc).audio, "the sound was not saved")
        XCTAssertNil(layers.gameSparse(for: pc, appId: game).frameRate, "the game no longer hides what the PC was given")
        XCTAssertEqual(layers.gameSparse(for: pc, appId: game).audio, .stereo)
        XCTAssertFalse(layers.hasLive(.video, for: pc))
        XCTAssertTrue(layers.hasLive(.audio, for: pc))
        XCTAssertEqual(layers.resolved(for: pc, appId: game).frameRate, .fps120)
    }

    func testSavingTheSoundToTheGameLeavesTheLivePicture() throws {
        let layers = try makeLayers()
        layers.setLive(live {
            $0.frameRate = .fps120
            $0.audio = .surround51
        }, for: pc)

        layers.saveLive(.audio, toGame: game, on: pc)

        XCTAssertEqual(layers.gameSparse(for: pc, appId: game).audio, .surround51)
        XCTAssertNil(layers.gameSparse(for: pc, appId: game).frameRate)
        XCTAssertEqual(layers.customAppIds(for: pc), [game])
        XCTAssertTrue(layers.hasLive(.video, for: pc))
        XCTAssertFalse(layers.hasLive(.audio, for: pc))
    }

    func testNothingIsSavedForAGameWithoutAnIdOrWithoutLiveKnobsOfThatKind() throws {
        let layers = try makeLayers()
        layers.setLive(live { $0.audio = .surround51 }, for: pc)

        layers.saveLive(.audio, toGame: "", on: pc)
        layers.saveLive(.video, toGame: game, on: pc)
        layers.saveLive(.video, toPc: pc, playing: game)

        XCTAssertEqual(layers.customAppIds(for: pc), [])
        XCTAssertEqual(layers.sparse(for: pc), .empty)
        XCTAssertTrue(layers.hasLive(for: pc))
    }

    func testResettingOneKindOfLiveKnobKeepsTheOtherAndAnEmptyLayerIsNone() throws {
        let layers = try makeLayers()
        layers.setLive(live {
            $0.frameRate = .fps120
            $0.audio = .surround51
        }, for: pc)

        layers.resetLive(.video, for: pc)
        XCTAssertFalse(layers.hasLive(.video, for: pc))
        XCTAssertTrue(layers.hasLive(.audio, for: pc))

        layers.resetLive(.audio, for: pc)
        XCTAssertFalse(layers.hasLive(for: pc))
        XCTAssertNil(layers.live.state[pc], "an empty layer is taken away, not kept empty")
    }

    func testResetsAndForgettingAPCReachTheirOwnStoredLayerOnly() throws {
        let layers = try makeLayers()
        layers.updateGlobal { $0.frameRate = .fps60 }
        layers.update(for: pc) { $0.frameRate = .fps90 }
        layers.updateGame(for: pc, appId: game) { $0.frameRate = .fps120 }

        layers.resetGame(for: pc, appId: game)
        XCTAssertEqual(layers.resolved(for: pc, appId: game).frameRate, .fps90)
        layers.reset(for: pc)
        XCTAssertEqual(layers.resolved(for: pc, appId: game).frameRate, .fps60)

        layers.update(for: pc) { $0.frameRate = .fps90 }
        layers.updateGame(for: pc, appId: game) { $0.frameRate = .fps120 }
        layers.removeStored(for: pc)
        XCTAssertEqual(layers.sparse(for: pc), .empty)
        XCTAssertEqual(layers.customAppIds(for: pc), [])

        layers.resetGlobal()
        XCTAssertEqual(layers.globalDefaults, .defaults)
    }

    func testMigratingPcIdMovesPerPcAndPerGameOverrides() throws {
        let layers = try makeLayers()
        layers.update(for: "old-pc") { $0.frameRate = .fps120 }
        layers.updateGame(for: "old-pc", appId: game) { $0.codec = .hevc }

        layers.migratePcId(from: "old-pc", to: "new-pc")

        XCTAssertEqual(layers.sparse(for: "new-pc").frameRate, .fps120)
        XCTAssertEqual(layers.gameSparse(for: "new-pc", appId: game).codec, .hevc)
        XCTAssertEqual(layers.sparse(for: "old-pc"), .empty)
        XCTAssertEqual(layers.customAppIds(for: "old-pc"), [])
    }
}
