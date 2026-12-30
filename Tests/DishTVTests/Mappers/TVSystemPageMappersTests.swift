// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import SwiftUI
import XCTest

/// The Apple TV Controllers, Settings, Diagnostics and Licenses pages: the
/// rows, labels and colours their mappers hand them.
final class TVSystemPageMappersTests: XCTestCase {

    private let words = L10n.app

    private func pad(
        _ id: String = "pad-1",
        connected: Bool = true,
        supported: Bool = true,
        boundTo destination: String? = nil,
        battery: Int? = nil,
        emulateAs: EmulatedPad = .xboxWireless
    ) -> ControllerFact {
        ControllerFact(
            id: id,
            name: "Pad \(id)",
            link: .bluetooth,
            batteryPercent: battery,
            connected: connected,
            destination: destination.map { DestinationFact(id: "pc-1", name: $0, health: .online) },
            emulateAs: emulateAs,
            supported: supported
        )
    }

    // MARK: - Controllers

    func testAControllerRowSaysWhereThePadStandsThenWhatItPlaysAs() {
        func summary(_ fact: ControllerFact) -> String? {
            tvControllerRows(controllers: [fact], words: words).first?.summary
        }
        let xbox = words.skinXbox
        XCTAssertEqual(summary(pad(connected: false, boundTo: "Den PC")), [words.notConnected, xbox].joined(separator: lineSeparator))
        XCTAssertEqual(summary(pad(supported: false, boundTo: "Den PC")), [words.notSupported, xbox].joined(separator: lineSeparator))
        XCTAssertEqual(summary(pad(boundTo: "Den PC")), [words.streamingTo("Den PC"), xbox].joined(separator: lineSeparator))
        XCTAssertEqual(summary(pad()), [words.notBound, xbox].joined(separator: lineSeparator))
    }

    func testAControllerRowDimsADisconnectedPadAndShowsABatteryOnlyWhenThereIsOne() throws {
        let rows = tvControllerRows(controllers: [pad("on", battery: 85), pad("off", connected: false), pad(onScreenSlotId)], words: words)
        XCTAssertEqual(rows.map(\.id), ["on", "off"], "the on-screen controller is not a physical pad")
        let connected = try XCTUnwrap(rows.first)
        XCTAssertEqual(connected.name, "Pad on")
        XCTAssertEqual(connected.iconColor, DishTheme.primary)
        XCTAssertEqual(connected.detailColor, DishTheme.muted)
        XCTAssertEqual(connected.batteryText, words.batteryPercent(85))
        let away = try XCTUnwrap(rows.last)
        XCTAssertEqual(away.iconColor, DishTheme.muted)
        XCTAssertEqual(away.detailColor, DishTheme.disabled)
        XCTAssertNil(away.batteryText)
    }

    func testEveryEmulatedPadHasItsLabel() {
        let labels: [EmulatedPad: String] = [
            .xboxWireless: words.skinXbox,
            .dualShock4: words.skinPlayStation,
            .dualSense: words.skinDualSense,
            .dualSenseEdge: words.skinDualSense,
            .switchPro: words.skinSwitch
        ]
        XCTAssertEqual(Set(labels.keys), Set(EmulatedPad.allCases))
        for (emulated, label) in labels {
            XCTAssertEqual(tvEmulatedPadLabel(emulated, words: words), label)
        }
    }

    func testTheDetailPageTitlesThePadAndLabelsItsDeadZones() {
        let custom = DeadzoneSetting(stickPercent: 15, triggerPercent: 20)
        let facts = ControllersFacts(controllers: [pad("pad-1"), pad("pad-2")], deadzones: ["pad-2": custom])
        let withDefaults = tvControllerDetailState(slotId: "pad-1", facts: facts, words: words)
        XCTAssertEqual(withDefaults.controller?.id, "pad-1")
        XCTAssertEqual(withDefaults.title, "Pad pad-1")
        XCTAssertEqual(withDefaults.zones, .defaults)
        XCTAssertEqual(
            withDefaults.stickButtonLabel,
            [words.stickDeadZone, words.percent(DeadzoneSetting.defaults.stickPercent)].joined(separator: lineSeparator)
        )
        XCTAssertEqual(
            withDefaults.triggerButtonLabel,
            [words.triggerDeadZone, words.percent(DeadzoneSetting.defaults.triggerPercent)].joined(separator: lineSeparator)
        )

        let tuned = tvControllerDetailState(slotId: "pad-2", facts: facts, words: words)
        XCTAssertEqual(tuned.zones, custom)
        XCTAssertEqual(tuned.stickButtonLabel, [words.stickDeadZone, words.percent(15)].joined(separator: lineSeparator))
        XCTAssertEqual(tuned.triggerButtonLabel, [words.triggerDeadZone, words.percent(20)].joined(separator: lineSeparator))

        let gone = tvControllerDetailState(slotId: "pad-9", facts: facts, words: words)
        XCTAssertNil(gone.controller)
        XCTAssertEqual(gone.title, words.controller)
        XCTAssertEqual(gone.zones, .defaults)
    }

    func testTheDeadZoneStepsUpInFivesAndWrapsToZero() {
        XCTAssertEqual([0, 5, 10, 15, 20].map(tvNextDeadzone), [5, 10, 15, 20, 25])
        XCTAssertEqual(tvNextDeadzone(after: 25), 0)
        XCTAssertEqual(tvNextDeadzone(after: 7), 15, "a value between two steps counts as the step above it")
        XCTAssertEqual(tvNextDeadzone(after: 30), 0, "a value past the last step starts over")
    }

    func testEverySwitchHasItsLabelAndAToggleItsColour() {
        let labels: [SlotSwitch: String] = [
            .motion: words.motionSectionTitle,
            .rumble: words.rumbleSectionTitle,
            .triggerEffects: words.adaptiveTriggers,
            .touchpad: words.clusterTouchpad,
            .lightbar: words.lightBarSectionTitle,
            .playerLeds: words.playerLeds
        ]
        XCTAssertEqual(Set(labels.keys), Set(SlotSwitch.allCases))
        for (feature, label) in labels {
            XCTAssertEqual(tvSwitchLabel(feature, words: words), label)
        }
        XCTAssertEqual(tvToggleStatusColor(true), DishTheme.primary)
        XCTAssertEqual(tvToggleStatusColor(false), DishTheme.muted)
    }

    // MARK: - Settings, Diagnostics and Licenses

    func testAnUnnamedAppleTVIsShownAsAppleTV() {
        XCTAssertEqual(tvDisplayedAppleTVName("", words: words), words.appleTV)
        XCTAssertEqual(tvDisplayedAppleTVName("Den Apple TV", words: words), "Den Apple TV")
    }

    func testALatencyIsWordedAndAMissingOneIsNotAvailable() {
        XCTAssertEqual(tvCalibratedLatencyText(12, words: words), words.latency(12))
        XCTAssertEqual(tvCalibratedLatencyText(nil, words: words), words.notAvailable)
    }

    func testEveryLocalNetworkAnswerHasItsWords() {
        XCTAssertEqual(tvLocalNetworkStatusText(.allowed, words: words), words.localNetworkAllowed)
        XCTAssertEqual(tvLocalNetworkStatusText(.denied, words: words), words.localNetworkDenied)
        XCTAssertEqual(tvLocalNetworkStatusText(.unknown, words: words), words.localNetworkNotAsked)
    }

    func testEveryDiagnosticsEventIsSummarisedForItsSubject() {
        func summary(_ kind: DiagnosticsEventKind, subject: DiagnosticsSubject = "Den PC") -> String {
            let event = DiagnosticsEvent(atMs: 0, kind: kind, subject: subject, from: .ready, to: .connected, host: "Den PC")
            return tvDiagnosticsEventSummary(event, words: words)
        }
        let ready = String(describing: LinkState.ready)
        let connected = String(describing: LinkState.connected)
        XCTAssertEqual(summary(.linkAppeared), words.eventLinkAppeared("Den PC", connected))
        XCTAssertEqual(summary(.linkChanged), words.eventLinkChanged("Den PC", ready, connected))
        XCTAssertEqual(summary(.linkRemoved), words.eventLinkRemoved("Den PC"))
        XCTAssertEqual(summary(.padAttached, subject: "DualSense"), words.eventPadAttached("DualSense"))
        XCTAssertEqual(summary(.padDetached, subject: "DualSense"), words.eventPadDetached("DualSense"))
        XCTAssertEqual(summary(.padBound, subject: "DualSense"), words.eventPadBound("DualSense", "Den PC"))
        XCTAssertEqual(summary(.padUnbound, subject: "DualSense"), words.eventPadUnbound("DualSense", "Den PC"))
        XCTAssertEqual(
            summary(.padBound, subject: .onScreenGamepad),
            words.eventPadBound(words.onScreenController, "Den PC"),
            "the on-screen controller is named in the person's language"
        )
    }

    func testTheLicenseNoticeFallsBackWhenTheManifestCannotBeRead() {
        XCTAssertEqual(tvLicenseNoticeText("MIT ...", words: words), "MIT ...")
        XCTAssertEqual(tvLicenseNoticeText(nil, words: words), words.licenseManifestUnreadable)
    }

    func testTheFirstTelemetryLineIsTheBrightOne() {
        XCTAssertEqual(tvTelemetryLineColor(index: 0), DishTheme.telemetryHudText)
        XCTAssertEqual(tvTelemetryLineColor(index: 1), DishTheme.telemetryHudMuted)
        XCTAssertEqual(tvTelemetryLineColor(index: 5), DishTheme.telemetryHudMuted)
    }

    // MARK: - Multi-stream join drawer helpers

    func testTheJoinDrawerNamesThePCItIsFor() {
        let pcs = [PcScreenFact(id: "pc-1", pcName: "Den PC"), PcScreenFact(id: "pc-2", pcName: "Office PC")]
        XCTAssertEqual(tvMultiStreamPcName(pcs: pcs, pcId: "pc-2"), "Office PC")
        XCTAssertEqual(tvMultiStreamPcName(pcs: pcs, pcId: "pc-9"), "", "an unknown PC leaves the title without a name")
    }

    func testAnOptionThatCannotBeTakenIsDrawnDisabled() {
        XCTAssertEqual(tvMultiStreamEnabledTint(true), DishTheme.primary)
        XCTAssertEqual(tvMultiStreamEnabledTint(false), DishTheme.disabled)
        XCTAssertEqual(tvMultiStreamEnabledTextColor(true), DishTheme.onSurface)
        XCTAssertEqual(tvMultiStreamEnabledTextColor(false), DishTheme.disabled)
    }

    func testTakeOverKeepsItsOwnTitleAndFallsBackToTheGeneralAction() {
        XCTAssertEqual(tvMultiStreamTakeOverActionTitle("Take over Den PC", words: words), "Take over Den PC")
        XCTAssertEqual(tvMultiStreamTakeOverActionTitle(nil, words: words), words.takeOverScreenAction)
    }
}
