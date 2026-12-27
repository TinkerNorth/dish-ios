// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import XCTest
@testable import Dish

/// The pads and PCs the setup pages are shown in these tests.
enum SetupFixture {
    static let dualSense = SetupPadInput(id: "pad-1", name: "DualSense", link: .usbC, batteryPercent: 84, family: .dualSense)
    static let xbox = SetupPadInput(id: "pad-2", name: "Xbox Wireless", link: .bluetooth, batteryPercent: nil, family: .xboxWireless)
    static let livingRoom = SetupPCInput(id: "lr", name: "Living Room PC", address: "192.168.1.24", kind: .satellite, paired: false)
    static let office = SetupPCInput(id: "office", name: "Office PC", address: "192.168.1.31", kind: .satellite, paired: true)
    /// A PC typed by its address: the pool lists it before it has a name.
    static let typed = SetupPCInput(id: "wifi:192.168.1.50:9876", name: "", address: "192.168.1.50", kind: .satellite, paired: false)
    static let den = SetupPCInput(id: "den", name: "Den PC", address: "192.168.1.40", kind: .moonlightHost, paired: false)

    static func inputs(
        pads: [SetupPadInput] = [],
        found: [SetupPCInput] = [],
        scanning: Bool = false,
        localNetwork: LocalNetworkStatus = .allowed,
        byAddress: String? = nil,
        port: DevicePort = .usbC
    ) -> SetupInputs {
        SetupInputs(detectedPads: pads, found: found, scanning: scanning, localNetwork: localNetwork, addedByAddress: byAddress, port: port)
    }

    static func walk(_ start: SetupStart, _ events: [SetupEvent], localNetwork: LocalNetworkStatus = .allowed) -> SetupState {
        events.reduce(SetupState(start: start)) { reduceSetup($0, $1, localNetwork: localNetwork).state }
    }
}

final class SetupMappersTests: XCTestCase {

    // MARK: - Inputs

    func testEmptyFactsSeeNoPadsAndHearNoPCs() {
        let inputs = setupInputs(facts: FactsFixture.shell(localNetwork: .denied))
        XCTAssertEqual(inputs, SetupInputs(detectedPads: [], found: [], scanning: false, localNetwork: .denied))
    }

    func testTheDevicesPortReachesSetup() {
        XCTAssertEqual(setupInputs(facts: FactsFixture.shell(port: .lightning)).port, .lightning)
        XCTAssertEqual(setupInputs(facts: FactsFixture.shell()).port, .usbC)
    }

    func testTheFactsPadsAndPCsReachSetupPairedFirst() {
        let pad = AttachedPadFact(id: "pad-1", name: "DualSense", family: .dualSense, link: .usbC, batteryPercent: 84)
        let den = ConnectionFact(id: "den", name: "Den PC", address: "192.168.1.40", kind: .satellite, state: .needsPairing)
        let office = ConnectionFact(
            id: "office",
            name: "Office PC",
            address: "192.168.1.31",
            kind: .moonlight,
            state: .offline(lastSeen: nil)
        )
        let facts = FactsFixture.shell(attachedPads: [pad], paired: [office], found: [den, office], scanning: true, localNetwork: .allowed)
        let inputs = setupInputs(facts: facts)
        XCTAssertEqual(
            inputs.detectedPads,
            [SetupPadInput(id: "pad-1", name: "DualSense", link: .usbC, batteryPercent: 84, family: .dualSense)]
        )
        XCTAssertEqual(inputs.found.map(\.id), ["office", "den"], "a paired PC leads and is not listed twice")
        XCTAssertEqual(inputs.found.map(\.paired), [true, false])
        XCTAssertEqual(inputs.found.map(\.kind), [.moonlightHost, .satellite])
        XCTAssertEqual(inputs.found.first?.address, "192.168.1.31")
        XCTAssertTrue(inputs.scanning)
        XCTAssertEqual(inputs.localNetwork, .allowed)
        XCTAssertNil(inputs.addedByAddress)
    }

    func testThePCAddedByAddressReachesSetup() {
        let added = AddedByAddressFact(id: "wifi:192.168.1.50:9876", reaching: true, failure: nil)
        let facts = FactsFixture.shell(addedByAddress: added)
        XCTAssertEqual(setupInputs(facts: facts).addedByAddress, "wifi:192.168.1.50:9876")

        let moonlightFacts = ShellFacts(
            controllers: [],
            attachedPads: [],
            paired: [],
            found: [],
            scanning: false,
            session: nil,
            localNetwork: .allowed,
            preferences: FactsFixture.preferences,
            now: FactsFixture.now,
            setup: nil,
            addedMoonlightByAddress: AddedMoonlightByAddressFact(
                hostId: "moonlight:192.168.1.80",
                address: "192.168.1.80",
                connecting: false,
                notAnswered: false,
                completed: true
            )
        )
        XCTAssertEqual(setupInputs(facts: moonlightFacts).addedByAddress, "moonlight:192.168.1.80")
    }

    // MARK: - The cover

    private func facts(_ walk: SetupState?, localNetwork: LocalNetworkStatus = .allowed) -> ShellFacts {
        FactsFixture.shell(localNetwork: localNetwork, setup: walk)
    }

    func testWithoutAWalkThereIsNoCover() {
        XCTAssertNil(setupCoverState(facts: facts(nil), width: .compact))
    }

    func testTheCoverCarriesTheWalksChromeAndItsStepOverTheFacts() throws {
        let pad = AttachedPadFact(id: "pad-1", name: "DualSense", family: .dualSense, link: .usbC, batteryPercent: 84)
        let walk = SetupFixture.walk(.input, [])
        let facts = FactsFixture.shell(attachedPads: [pad], setup: walk)
        let cover = try XCTUnwrap(setupCoverState(facts: facts, width: .compact))
        XCTAssertEqual(cover.chrome, setupChromeState(walk))
        XCTAssertEqual(cover.step, .input(inputStepState(setupInputs(facts: facts))))
    }

    func testOnACompactWidthSetupFillsTheScreen() throws {
        let cover = try XCTUnwrap(setupCoverState(facts: facts(SetupFixture.walk(.welcome, [])), width: .compact))
        XCTAssertNil(cover.column)
    }

    func testOnARegularWidthSetupStandsInAReadableColumn() throws {
        let cover = try XCTUnwrap(setupCoverState(facts: facts(SetupFixture.walk(.welcome, [])), width: .regular))
        XCTAssertEqual(cover.column, DishSize.setupColumn)
    }

    func testEveryStepDrawsItsOwnState() {
        let inputs = setupInputs(facts: facts(nil))
        let welcome = SetupFixture.walk(.welcome, [])
        XCTAssertEqual(setupStepState(welcome, inputs), .welcome(welcomeStepState()))
        let primer = SetupFixture.walk(.input, [.pickInput(.wired)], localNetwork: .unknown)
        XCTAssertEqual(setupStepState(primer, inputs), .localNetwork(localNetworkStepState()))
        let bluetooth = SetupFixture.walk(.input, [.pickInput(.bluetooth)], localNetwork: .unknown)
        XCTAssertEqual(setupStepState(bluetooth, inputs), .bluetoothPairing(bluetoothPairingStepState(inputs)))
        let pick = SetupFixture.walk(.input, [.pickInput(.wired)], localNetwork: .allowed)
        XCTAssertEqual(setupStepState(pick, inputs), .pickPC(pickPCStepState(inputs)))
        let review = SetupFixture.walk(.input, [.pickInput(.wired), .pickDestination(.satellite(id: "office"))], localNetwork: .allowed)
        XCTAssertEqual(setupStepState(review, inputs), .review(reviewStepState(review.draft, inputs)))
    }

    /// Setup offers satellites and Moonlight hosts; the ladder's Bluetooth
    /// rung is no PC on iOS and reads as the client's own wire.
    func testEachKindOfPCReadsAsItsSetupKind() {
        XCTAssertEqual(setupPCKind(.satellite), .satellite)
        XCTAssertEqual(setupPCKind(.moonlight), .moonlightHost)
        XCTAssertEqual(setupPCKind(.bluetooth), .satellite)
    }

    func testABluetoothPadKeepsItsLink() {
        let pad = AttachedPadFact(
            id: "pad-2",
            name: "Xbox Wireless Controller",
            family: .xboxWireless,
            link: .bluetooth,
            batteryPercent: nil
        )
        XCTAssertEqual(setupPadInput(pad).link, .bluetooth)
        XCTAssertNil(setupPadInput(pad).batteryPercent)
    }

    func testTheEntriesOpenTheWalkWhereTheBoardsDo() {
        XCTAssertEqual(setupStart(.firstRun), .welcome)
        XCTAssertEqual(setupStart(.guide), .welcome)
        XCTAssertEqual(setupStart(.addController), .input)
    }

    // MARK: - Chrome

    func testTheWelcomeHasNoTitleNoStepAndNoBackButSkips() {
        let chrome = setupChromeState(SetupState(start: .welcome))
        XCTAssertEqual(chrome, SetupChromeState(title: nil, subtitle: nil, showsBack: false, back: "Back", skip: "Skip"))
    }

    func testInputCountsOneOfThreeWithBackToTheWelcome() {
        let chrome = setupChromeState(SetupFixture.walk(.welcome, [.next]))
        XCTAssertEqual(chrome.title, "Set up Dish")
        XCTAssertEqual(chrome.subtitle, "Input · 1 of 3")
        XCTAssertTrue(chrome.showsBack)
    }

    func testInputOpenedByAddAControllerHasNoBack() {
        let chrome = setupChromeState(SetupState(start: .input))
        XCTAssertEqual(chrome.subtitle, "Input · 1 of 3")
        XCTAssertFalse(chrome.showsBack)
    }

    func testBothDestinationPagesCountTwoOfThree() {
        let primer = SetupFixture.walk(.input, [.pickInput(.wired)], localNetwork: .unknown)
        let pickPC = SetupFixture.walk(.input, [.pickInput(.wired)], localNetwork: .allowed)
        XCTAssertEqual(setupChromeState(primer).subtitle, "Destination · 2 of 3")
        XCTAssertEqual(setupChromeState(pickPC).subtitle, "Destination · 2 of 3")
        XCTAssertTrue(setupChromeState(pickPC).showsBack)
    }

    func testReviewCountsThreeOfThree() {
        let review = SetupFixture.walk(.input, [.pickInput(.wired), .pickDestination(.satellite(id: "office"))])
        XCTAssertEqual(setupChromeState(review).subtitle, "Binding · 3 of 3")
    }

    // MARK: - Welcome

    func testTheWelcomeSaysWhatDishIsWithThreeFeaturesAndTheDownload() {
        let state = welcomeStepState()
        XCTAssertEqual(state.headline, "Turn your iPhone into a wireless PC gamepad")
        XCTAssertEqual(state.intro, "Dish pairs with Satellite on your PC and sends every press over your own Wi‑Fi.")
        XCTAssertEqual(state.features.map(\.symbol), ["gamecontroller", "iphone", "lock.shield"])
        XCTAssertEqual(state.features.map(\.title), ["Bring the controller you own", "Or play on the screen", "Stays on your network"])
        XCTAssertEqual(
            state.features.first?.body,
            "Plug in a wired pad or use one paired to this iPhone. Dish carries it to your PC."
        )
        XCTAssertEqual(state.features.last?.body, "Encrypted and LAN-only. No account, no tracking.")
        XCTAssertEqual(state.primary, "Continue")
        XCTAssertEqual(state.getSatellite.title, "Get Satellite for your PC")
        XCTAssertEqual(state.getSatellite.url?.absoluteString, "https://dish.tinkernorth.com/downloads/satellite")
    }

    // MARK: - Input

    func testWithNoPadSeenTheFoundSectionIsLeftOut() {
        let state = inputStepState(SetupFixture.inputs())
        XCTAssertNil(state.found)
        XCTAssertEqual(state.title, "How do you want to play?")
        XCTAssertEqual(state.body, "Pick an input. Each sets up a little differently.")
    }

    func testTheThreeWaysInWithBestOnWired() {
        let state = inputStepState(SetupFixture.inputs())
        XCTAssertEqual(state.chooseTitle, "Or choose")
        XCTAssertEqual(state.choices.map(\.pick), [.wired, .bluetooth, .onScreen])
        XCTAssertEqual(state.choices.map(\.title), ["Wired controller", "Bluetooth controller", "On-screen gamepad"])
        XCTAssertEqual(state.choices.map(\.body), [
            "Plugged into your iPhone’s USB-C port. Lowest latency.",
            "A pad paired to this iPhone in Settings › Bluetooth.",
            "Touch buttons on the glass."
        ])
        XCTAssertEqual(state.choices.map(\.chip), [ChipState(text: "Best", tone: .success), nil, nil])
        XCTAssertEqual(
            state.footnote,
            "Dish reads any controller iOS supports: DualSense, DualShock 4, Xbox Wireless and Switch Pro."
        )
    }

    /// A Lightning iPhone hosts no pad over a plain cable: the wired row says
    /// the adapter is the way, in place of BEST, and the note under the
    /// choices opens the sheet.
    func testOnALightningIPhoneWiredRunsThroughTheAdapterAndTheNoteSaysSo() throws {
        let state = inputStepState(SetupFixture.inputs(port: .lightning))
        let wired = try XCTUnwrap(state.choices.first)
        XCTAssertEqual(wired.pick, .wired)
        XCTAssertEqual(wired.body, "Through Apple’s Lightning to USB Camera Adapter. Lowest latency.")
        XCTAssertEqual(wired.chip, ChipState(text: "Adapter", tone: .warning))
        XCTAssertEqual(state.adapter, adapterNote(port: .lightning))
        XCTAssertEqual(state.choices.dropFirst().map(\.chip), [nil, nil], "the other ways in are as they were")
        XCTAssertNil(inputStepState(SetupFixture.inputs()).adapter, "a USB-C iPhone hosts a pad over any data cable")
    }

    func testAPadPluggedIntoALightningIPhoneNamesItsPort() {
        let state = inputStepState(SetupFixture.inputs(pads: [SetupFixture.dualSense, SetupFixture.xbox], port: .lightning))
        XCTAssertEqual(state.found?.pads.map(\.detail), ["Plugged in · Lightning · 84%", "Connected · Bluetooth"])
    }

    func testASeenPadLeadsWithItsLinkAndBatteryAndPicksItself() {
        let state = inputStepState(SetupFixture.inputs(pads: [SetupFixture.dualSense, SetupFixture.xbox]))
        XCTAssertEqual(state.found?.title, "Found on this iPhone")
        XCTAssertEqual(state.found?.pads, [
            SetupPadRow(
                id: "pad-1",
                symbol: "gamecontroller",
                name: "DualSense",
                detail: "Plugged in · USB-C · 84%",
                use: "Use",
                pick: .detectedPad(id: "pad-1", family: .dualSense)
            ),
            SetupPadRow(
                id: "pad-2",
                symbol: "gamecontroller",
                name: "Xbox Wireless",
                detail: "Connected · Bluetooth",
                use: "Use",
                pick: .detectedPad(id: "pad-2", family: .xboxWireless)
            )
        ])
    }

    func testBluetoothPairingStepGuidesUserAndListsAttachedBluetoothPadsOnly() {
        let empty = bluetoothPairingStepState(SetupFixture.inputs())
        XCTAssertEqual(empty.title, "Bluetooth controller")
        XCTAssertEqual(empty.body, "Pair your controller in Settings › Bluetooth, then return here.")
        XCTAssertEqual(empty.waitingTitle, "Waiting for a Bluetooth controller…")
        XCTAssertEqual(empty.openSettingsTitle, "Open Settings")
        XCTAssertNil(empty.found)

        let withPads = bluetoothPairingStepState(SetupFixture.inputs(pads: [SetupFixture.dualSense, SetupFixture.xbox]))
        XCTAssertEqual(withPads.found?.title, "Found on this iPhone")
        XCTAssertEqual(withPads.found?.pads.map(\.id), ["pad-2"], "only Bluetooth pads appear in Bluetooth guidance step")

        let walk = SetupFixture.walk(.input, [.pickInput(.bluetooth)], localNetwork: .allowed)
        let chrome = setupChromeState(walk)
        XCTAssertEqual(chrome.subtitle, "Input · 1 of 3")
        XCTAssertTrue(chrome.showsBack)
    }

    // MARK: - The Local Network primer

    func testThePrimerExplainsTheQuestionBeforeIOSAsks() {
        let state = localNetworkStepState()
        XCTAssertEqual(state.title, "Let Dish find your PC")
        XCTAssertEqual(
            state.body,
            "Satellite announces itself on your Wi‑Fi. iOS asks before any app looks for devices on your network."
        )
        XCTAssertEqual(state.rows.map(\.title), ["Only this Wi‑Fi", "Nothing pairs without a PIN", "Yours to change later"])
        XCTAssertEqual(state.rows.map(\.body), [
            "Bonjour discovery, the way AirPlay finds a TV.",
            "Satellite shows a 4-digit PIN on your PC.",
            "Settings › Privacy & Security › Local Network"
        ])
        XCTAssertEqual(state.thisIPhone, "This iPhone")
        XCTAssertEqual(state.yourPC, "Your PC")
        XCTAssertEqual(state.primary, "Continue")
        XCTAssertEqual(state.byAddress, "Custom connection")
    }
}
