// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import DishTV
import SwiftUI
import XCTest

/// The Apple TV Controllers, Settings, Diagnostics, Support and Licenses
/// pages: the rows, labels and colours their mappers hand them.
final class TVSystemPageMappersTests: XCTestCase {

    private let words = L10n.app

    private func pad(
        _ id: String = "pad-1",
        connected: Bool = true,
        supported: Bool = true,
        boundTo destination: String? = nil,
        battery: Int? = nil,
        emulateAs: EmulatedPad = .xboxWireless,
        features: [ControllerFeatureFact] = []
    ) -> ControllerFact {
        ControllerFact(
            id: id,
            name: "Pad \(id)",
            link: .bluetooth,
            batteryPercent: battery,
            connected: connected,
            destination: destination.map { DestinationFact(id: "pc-1", name: $0, health: .online) },
            emulateAs: emulateAs,
            features: features,
            supported: supported
        )
    }

    private func pc(_ id: String, name: String) -> ConnectionFact {
        ConnectionFact(id: id, name: name, address: "192.168.1.50", kind: .satellite, state: .offline(lastSeen: nil))
    }

    private func detail(_ fact: ControllerFact, pcs: [ConnectionFact] = []) -> TVControllerDetailState {
        tvControllerDetailState(slotId: fact.id, facts: ControllersFacts(controllers: [fact]), pcs: pcs, words: words)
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
        let withDefaults = tvControllerDetailState(slotId: "pad-1", facts: facts, pcs: [], words: words)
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

        let tuned = tvControllerDetailState(slotId: "pad-2", facts: facts, pcs: [], words: words)
        XCTAssertEqual(tuned.zones, custom)
        XCTAssertEqual(tuned.stickButtonLabel, [words.stickDeadZone, words.percent(15)].joined(separator: lineSeparator))
        XCTAssertEqual(tuned.triggerButtonLabel, [words.triggerDeadZone, words.percent(20)].joined(separator: lineSeparator))

        let gone = tvControllerDetailState(slotId: "pad-9", facts: facts, pcs: [], words: words)
        XCTAssertNil(gone.controller)
        XCTAssertEqual(gone.title, words.controller)
        XCTAssertEqual(gone.zones, .defaults)
    }

    func testTheDetailPageListsThePairedPCsAndMarksTheOneThePadIsBoundTo() {
        let pcs = [pc("pc-1", name: "Den PC"), pc("pc-2", name: "")]
        let bound = detail(pad(boundTo: "Den PC"), pcs: pcs)
        XCTAssertEqual(bound.destinations.map(\.id), ["pc-1", "pc-2"])
        XCTAssertEqual(bound.destinations.map(\.name), ["Den PC", "192.168.1.50"])
        XCTAssertEqual(bound.destinations.map(\.isBound), [true, false])
        XCTAssertNil(bound.noDestinationsText)
        XCTAssertTrue(bound.canUnbind)

        let free = detail(pad(), pcs: pcs)
        XCTAssertEqual(free.destinations.map(\.isBound), [false, false])
        XCTAssertFalse(free.canUnbind, "nothing to unbind from")
    }

    func testWithNoPairedPCTheDetailPageSaysToPairOneAndOffersNoUnbind() {
        let none = detail(pad(boundTo: "Den PC"))
        XCTAssertEqual(none.destinations.map(\.id), [])
        XCTAssertEqual(none.noDestinationsText, words.pairAPCToBind)
        XCTAssertFalse(none.canUnbind, "the Unbind button stands under the list of PCs")
    }

    func testTheDetailPageOffersEveryEmulationAndMarksThePadsOwn() {
        let state = detail(pad(emulateAs: .dualSense))
        XCTAssertEqual(state.emulations.map(\.pad), EmulatedPad.allCases)
        XCTAssertEqual(state.emulations.filter(\.selected).map(\.pad), [.dualSense])
        XCTAssertEqual(state.emulations.map(\.label), EmulatedPad.allCases.map { tvEmulatedPadLabel($0, words: words) })
    }

    func testAFeatureRowSaysWhetherItIsOnInWordsAndColour() throws {
        let features = [ControllerFeatureFact(feature: .rumble, enabled: true), ControllerFeatureFact(feature: .motion, enabled: false)]
        let state = detail(pad(features: features))
        XCTAssertEqual(state.features.map(\.feature), [.rumble, .motion])
        let on = try XCTUnwrap(state.features.first)
        XCTAssertEqual(on.label, words.rumbleSectionTitle)
        XCTAssertTrue(on.enabled)
        XCTAssertEqual(on.statusText, words.capabilityActive)
        XCTAssertEqual(on.statusColor, DishTheme.primary)
        let off = try XCTUnwrap(state.features.last)
        XCTAssertFalse(off.enabled)
        XCTAssertEqual(off.statusText, words.off)
        XCTAssertEqual(off.statusColor, DishTheme.muted)
        XCTAssertEqual(detail(pad()).features.map(\.feature), [], "a pad without switches has no section to draw")
    }

    func testEveryPadCanBeForgottenButTheOnScreenOne() {
        XCTAssertTrue(detail(pad()).canForget)
        XCTAssertFalse(detail(pad(onScreenSlotId)).canForget)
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

    func testSelectOnTheLightBarRowSwitchesItOffAndBackToFollowingTheGame() {
        XCTAssertEqual(tvToggledLightbarMode(ForwardingFlags(lightbar: true)), .off)
        XCTAssertEqual(tvToggledLightbarMode(ForwardingFlags(lightbar: false)), .followGame)
    }

    func testSteamBluetoothIsOffOnlyWhenTheStatusIsOff() {
        XCTAssertFalse(tvSteamBluetoothEnabled(.off))
        for active: SteamBluetoothStatus in [.waiting, .on, .bluetoothOff, .unsupported, .refused, .restricted] {
            XCTAssertTrue(tvSteamBluetoothEnabled(active), "\(active) means the user opted in")
        }
    }

    func testTelemetryModeOptionsMarkOnlyTheCurrentModeSelected() {
        for current: TelemetryHudMode in [.off, .compact, .full] {
            let options = tvTelemetryModeOptions(current: current, words: words)
            XCTAssertEqual(options.map(\.mode), [.off, .compact, .full])
            XCTAssertEqual(options.map(\.title), [words.off, words.telemetryCompact, words.telemetryFull])
            XCTAssertEqual(options.filter(\.selected).map(\.mode), [current])
        }
    }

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

    func testTheDiagnosticsPageListsEachPCWithItsPipelineOrSaysThereIsNone() throws {
        let none = tvDiagnosticsPcsState(pcs: [], words: words)
        XCTAssertEqual(none.rows.map(\.id), [])
        XCTAssertEqual(none.emptyText, words.noPCsForDiagnostics)

        let den = PcScreenFact(id: "pc-1", pcName: "Den PC")
        let listed = tvDiagnosticsPcsState(pcs: [den, PcScreenFact(id: "pc-2", pcName: "Office PC")], words: words)
        XCTAssertNil(listed.emptyText)
        XCTAssertEqual(listed.rows.map(\.id), ["pc-1", "pc-2"])
        let row = try XCTUnwrap(listed.rows.first)
        XCTAssertEqual(row.name, "Den PC")
        XCTAssertEqual(row.pipeline, tvHostPipelineSummary(screen: den, words: words))
        XCTAssertEqual(row.screen, den, "the fix of a row is asked for with its own PC")
    }

    // MARK: - Support

    private func support(_ shelf: TipShelf = .loading, _ moment: TipMoment = .idle) -> TVSupportPageState {
        tvSupportPageState(support: SupportFacts(shelf: shelf, moment: moment), words: words)
    }

    func testTheShelfIsLoadingUnavailableOrTheTipsWithTheStoresPrices() {
        guard case .loading = support().shelf else {
            return XCTFail("a shelf not yet answered is loading")
        }
        guard case let .unavailable(message, retry) = support(.unavailable).shelf else {
            return XCTFail("a shelf the App Store could not fill is unavailable")
        }
        XCTAssertEqual(message, words.tipsUnavailable)
        XCTAssertEqual(retry, words.tryAgain)

        let products = [TipProduct(tier: .small, displayPrice: "$0.99"), TipProduct(tier: .large, displayPrice: "$9.99")]
        guard case let .tips(tips) = support(.ready(products)).shelf else {
            return XCTFail("a filled shelf lists its tips")
        }
        XCTAssertEqual(tips.map(\.tier), [.small, .large])
        XCTAssertEqual(tips.map(\.title), [words.smallTip, words.largeTip])
        XCTAssertEqual(tips.map(\.price), ["$0.99", "$9.99"])
        guard case let .tips(medium) = support(.ready([TipProduct(tier: .medium, displayPrice: "$4.99")])).shelf else {
            return XCTFail("a filled shelf lists its tips")
        }
        XCTAssertEqual(medium.map(\.title), [words.mediumTip])
    }

    func testEveryOutcomeOfATipHasItsNoticeAndAWaitHasNone() {
        for quiet in [TipMoment.idle, .buying(.small), .restoring] {
            XCTAssertNil(support(.loading, quiet).notice)
        }
        let notes: [(TipMoment, String, Font, Color)] = [
            (.thanked, paragraph(words.thankYou, words.thankYouBody), DishFont.headline, DishTheme.success),
            (.pending, words.tipPending, DishFont.detail, DishTheme.muted),
            (.failed, words.tipFailed, DishFont.detail, DishTheme.error),
            (.nothingToRestore, words.nothingToRestore, DishFont.detail, DishTheme.muted)
        ]
        for (moment, text, font, color) in notes {
            let notice = support(.loading, moment).notice
            XCTAssertEqual(notice?.text, text)
            XCTAssertEqual(notice?.font, font)
            XCTAssertEqual(notice?.color, color)
        }
    }

    func testThePageIsBusyWhileTheAppStoreIsAsked() {
        XCTAssertFalse(support().busy)
        XCTAssertTrue(support(.loading, .buying(.medium)).busy)
        XCTAssertTrue(support(.loading, .restoring).busy)
        XCTAssertFalse(support(.loading, .thanked).busy)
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
