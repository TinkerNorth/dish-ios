// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishEngine

/// Every preference intent lands in the facts the shell draws.
@MainActor
final class AppLifecycleCoordinatorPreferencesTests: XCTestCase {

    /// No pads: the simulator vends any controller plugged into the Mac it
    /// runs on, once GameController has looked, which an empty source holds
    /// out of the facts.
    private func makeContainer() throws -> AppContainer {
        try AppContainer(defaults: TestDefaults.fresh(self), controllerSource: FakeControllerSource())
    }

    func testAFreshModelPublishesRealEmptyFactsAndTheDefaults() throws {
        let facts = try makeContainer().shellFacts
        XCTAssertEqual(facts.controllers.map(\.id), [onScreenSlotId], "the on-screen controller is always listed")
        XCTAssertEqual(facts.paired, [])
        XCTAssertEqual(facts.found, [])
        XCTAssertFalse(facts.scanning)
        XCTAssertNil(facts.session)
        XCTAssertEqual(facts.localNetwork, .unknown)
        XCTAssertEqual(
            facts.preferences,
            PreferencesFacts(deviceName: "", keepScreenOn: true, dimAfter: .twentySeconds, appearance: .system)
        )
    }

    func testSettingTheDeviceNameChangesTheFacts() throws {
        let container = try makeContainer()
        container.settingsStore.setDeviceName("Den iPhone")
        XCTAssertEqual(container.shellFacts.preferences.deviceName, "Den iPhone")
    }

    /// iOS tells an app only the model's own name, so an unnamed device is
    /// the iPhone or the iPad the scene says it runs on.
    func testAnUnnamedDeviceIntroducesItselfAsTheDeviceTheSceneSaysItIs() {
        XCTAssertEqual(wireDeviceName("", on: .phone), "iPhone")
        XCTAssertEqual(wireDeviceName("", on: .pad), "iPad")
        XCTAssertEqual(wireDeviceName("Den iPad", on: .pad), "Den iPad", "the person's own name wins")
    }

    func testTheModelNamesTheSatelliteTheDeviceItWasBuiltFor() throws {
        let defaults = try TestDefaults.fresh(self)
        let pad = AppContainer(defaults: defaults, deviceKind: .pad)
        XCTAssertEqual(pad.network.wifi.deviceName(), "iPad")
        pad.settingsStore.setDeviceName("Den iPad")
        XCTAssertEqual(pad.network.wifi.deviceName(), "Den iPad")
        let phone = try AppContainer(defaults: TestDefaults.fresh(self))
        XCTAssertEqual(phone.network.wifi.deviceName(), "iPhone", "an iPhone is the default")
    }

    func testTheOnScreenPadsFeelIsKeptInTheContainersDefaults() throws {
        let defaults = try TestDefaults.fresh(self)
        let container = AppContainer(defaults: defaults, controllerSource: FakeControllerSource())
        container.playStore.setPadHapticsEnabled(false)
        XCTAssertFalse(container.playStore.padHapticsEnabled)
        XCTAssertFalse(PadArrangeStore(defaults: defaults).hapticsEnabled, "kept in the defaults the container was given")
    }

    func testTurningKeepScreenOnOffChangesTheFacts() throws {
        let container = try makeContainer()
        container.settingsStore.setKeepScreenOn(false)
        XCTAssertFalse(container.shellFacts.preferences.keepScreenOn)
    }

    func testChoosingADimDelayChangesTheFacts() throws {
        let container = try makeContainer()
        container.settingsStore.setDimAfter(.never)
        XCTAssertEqual(container.shellFacts.preferences.dimAfter, .never)
    }

    func testChoosingAnAppearanceChangesTheFacts() throws {
        let container = try makeContainer()
        container.settingsStore.setAppearance(.dark)
        XCTAssertEqual(container.shellFacts.preferences.appearance, .dark)
    }

    func testTheModelSharesItsDefaultsWithTheOnboardingStore() throws {
        let defaults = try TestDefaults.fresh(self)
        AppContainer(defaults: defaults).onboarding.markWelcomeComplete()
        XCTAssertTrue(OnboardingPreferenceStore(defaults: defaults).state.welcomeCompleted)
    }
}
