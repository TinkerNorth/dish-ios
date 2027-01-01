// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Suite covering every fact and intent on `SettingsStore`.
@MainActor
final class SettingsStoreTests: XCTestCase {

    func testSettingsStoreForwardsPreferencesLowPowerPagesAndDisplayUpdates() throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        let store = container.settingsStore

        store.setDeviceName("Living Room iPhone")
        store.setKeepScreenOn(false)
        store.setDimAfter(.never)
        store.setAppearance(.dark)
        store.setCrashReportingEnabled(false)
        store.setTelemetryHudMode(.compact)

        XCTAssertEqual(store.preferencesFacts.deviceName, "Living Room iPhone")
        XCTAssertFalse(store.preferencesFacts.keepScreenOn)
        XCTAssertEqual(store.preferencesFacts.dimAfter, .never)
        XCTAssertEqual(store.preferencesFacts.appearance, .dark)
        XCTAssertFalse(store.preferencesFacts.crashReportingEnabled)
        XCTAssertEqual(store.telemetryHudMode, .compact)

        store.setDimAllowed(true)
        store.touched()
        store.lowPowerHandled()
        XCTAssertFalse(store.lowPowerDue)

        store.pageAppeared(.support)
        store.pageDisappeared(.support)

        let metrics = ScreenDisplayMetrics(widthPx: 2556, heightPx: 1179, maxFps: 120, maxEdrHeadroom: 2.0)
        store.updateDisplayMetrics(metrics)
        XCTAssertEqual(store.displayMetrics, metrics)
        store.updateClientFormFactor(isTablet: true)
        store.updateNowPlayingTitle("PC Sound")
        store.updateAcceptLanguage("en-US")
    }

    func testSettingsStoreForwardsThreeTierStreamSettingsControllerDbAndTips() async throws {
        let container = try makeCoordinatorTestContainer(defaults: TestDefaults.fresh(self))
        let store = container.settingsStore
        let pcId = "mid:den"

        store.updateGlobalStreamSettings { $0.bitrate = .mbps50 }
        XCTAssertEqual(store.globalStreamDefaults.bitrate, .mbps50)
        XCTAssertEqual(store.inheritedStreamSettings(for: pcId, appId: nil).bitrate, .mbps50)

        store.updateQuickSettings(for: pcId) { $0.resolution = .p1440 }
        XCTAssertEqual(store.pcStreamSettingsFacts(for: pcId).current.resolution, .p1440)
        XCTAssertEqual(store.resolvedStreamSettings(for: pcId, appId: nil, includeLiveSession: false).resolution, .p1440)
        XCTAssertNotNil(store.streamCapabilityGate(for: pcId))

        store.updatePerGameSparseSettings(for: pcId, appId: "elden") { $0.frameRate = .fps120 }
        XCTAssertEqual(store.perGameSparseSettings(for: pcId, appId: "elden").frameRate, .fps120)
        store.resetPerGameSettings(for: pcId, appId: "elden")
        XCTAssertNil(store.perGameSparseSettings(for: pcId, appId: "elden").frameRate)

        store.resetQuickSettings(for: pcId)
        store.resetGlobalStreamSettings()
        XCTAssertEqual(store.globalStreamDefaults, .defaults)

        store.setControllerDbChecks(false)
        XCTAssertFalse(store.controllerDbFacts.status.checksEnabled)
        store.checkControllerDbNow()

        await store.loadTips().value
        await store.tip(.small).value
        await store.restoreTips().value
        XCTAssertEqual(store.supportFacts.moment, .nothingToRestore)
    }
}
