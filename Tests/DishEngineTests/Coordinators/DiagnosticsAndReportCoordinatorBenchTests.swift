// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// The bench's intents and facts: every listed controller carries what its
/// path reaches, a test runs only where its path carries it and whatever the
/// pad's switches say, and the answer is kept for the support file.
@MainActor
final class DiagnosticsAndReportCoordinatorBenchTests: XCTestCase {

    private let dualSense = ControllerSlot(
        id: "gc:Sony:DualSense",
        name: "DualSense Wireless Controller",
        capabilities: ControllerCapabilities(
            hasRumble: true,
            hasLightbar: true,
            hasTriggerEffects: true,
            hasPlayerLeds: true,
            motors: [.strongMotor, .weakMotor]
        ),
        family: .dualSense
    )

    private let xbox = ControllerSlot(
        id: "gc:Microsoft:Xbox",
        name: "Xbox Wireless Controller",
        capabilities: ControllerCapabilities(hasRumble: true, motors: [.strongMotor, .weakMotor, .leftTriggerMotor, .rightTriggerMotor]),
        family: .xbox
    )

    private let remote = ControllerSlot(id: "gc:Apple:Remote", name: "Siri Remote", readable: false)

    @MainActor
    private struct Rig {
        let container: AppContainer
        let source: FakeControllerSource
        let ticker: ManualTicker
        let clock: ManualBenchClock

        /// The uptime moves to `ms` and the bench ticks once.
        func tick(at ms: Int64) {
            clock.uptime = ms
            ticker.fire()
            source.feedback.queue.sync {}
        }
    }

    private func rig(_ slots: [ControllerSlot], phoneHaptics: Bool = false) throws -> Rig {
        let source = FakeControllerSource(slots: slots)
        let ticker = ManualTicker()
        let clock = ManualBenchClock()
        var seams = AppContainerSeams()
        seams.benchTicker = ticker
        seams.benchClock = clock
        seams.phoneHaptics = phoneHaptics
        let container = try makeIsolatedContainer(
            defaults: TestDefaults.fresh(self),
            controllerSource: source,
            seams: seams
        )
        return Rig(container: container, source: source, ticker: ticker, clock: clock)
    }

    /// The container's own bench ticker, over the bench's manual clocks.
    @MainActor
    private struct ScrollingRig {
        let container: AppContainer
        let source: FakeControllerSource
        let clock: ManualBenchClock
    }

    private func scrollingRig(_ slots: [ControllerSlot]) throws -> ScrollingRig {
        let source = FakeControllerSource(slots: slots)
        let clock = ManualBenchClock()
        var seams = AppContainerSeams()
        seams.benchClock = clock
        let container = try makeIsolatedContainer(defaults: TestDefaults.fresh(self), controllerSource: source, seams: seams)
        return ScrollingRig(container: container, source: source, clock: clock)
    }

    /// Runs the main run loop as UIKit does while a finger drags a list,
    /// until `predicate` holds or a second passes. UIKit makes its tracking
    /// mode one of the common modes as the app launches; the package's test
    /// bundle runs without an app, so the helper makes it one.
    private func scroll(until predicate: () -> Bool) {
        let tracking = CFRunLoopMode(RunLoop.Mode.tracking.rawValue as CFString)
        CFRunLoopAddCommonMode(CFRunLoopGetMain(), tracking)
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline, !predicate() {
            RunLoop.main.run(mode: .tracking, before: Date().addingTimeInterval(0.01))
        }
    }

    // MARK: - What each controller's path reaches

    func testEveryListedControllerCarriesWhatItsPathReaches() throws {
        let rig = try rig([dualSense, xbox, remote])
        XCTAssertEqual(rig.container.diagnosticsStore.benchFacts.reach, [
            dualSense.id: [.strongMotor, .weakMotor, .lightbar, .playerLeds, .adaptiveTriggers, .sticks],
            xbox.id: [.strongMotor, .weakMotor, .leftTriggerMotor, .rightTriggerMotor, .sticks],
            remote.id: [],
            onScreenSlotId: []
        ])
        XCTAssertEqual(rig.container.diagnosticsStore.benchFacts.controllers.map(\.id), [dualSense.id, xbox.id, remote.id, onScreenSlotId])
    }

    func testTheOnScreenControllerReachesThePhonesHapticsWhereThePhoneHasThem() throws {
        let rig = try rig([], phoneHaptics: true)
        XCTAssertEqual(rig.container.diagnosticsStore.benchFacts.reach[onScreenSlotId], [.oneActuator])
    }

    // MARK: - Offered only where it can land

    func testATestThePathCannotCarryIsNotRun() throws {
        let rig = try rig([xbox, remote])
        rig.container.diagnosticsStore.runBenchTest(.lightbarCycle, slotId: xbox.id)
        rig.container.diagnosticsStore.runBenchTest(.rumbleBoth, slotId: remote.id)
        rig.container.diagnosticsStore.runBenchTest(.rumbleWeak, slotId: "gc:nobody")
        rig.source.feedback.queue.sync {}
        XCTAssertEqual(rig.container.diagnosticsStore.benchFacts.bench.running, [:])
        XCTAssertEqual(rig.source.actuators.actuations, [])
        XCTAssertFalse(rig.ticker.running)
    }

    func testATestRunsWhateverThePadsSwitchesSay() throws {
        let rig = try rig([xbox])
        rig.container.controllersStore.setControllerFeature(slotId: xbox.id, .rumble, enabled: false)
        rig.container.controllersStore.setRumbleForwarded(false)
        rig.container.diagnosticsStore.runBenchTest(.triggerRumbleRight, slotId: xbox.id)
        rig.source.feedback.queue.sync {}
        XCTAssertEqual(rig.source.actuators.actuations, [.triggerRumble(xbox.id, left: 0, right: 48000, durationMs: 400)])
        XCTAssertEqual(rig.container.diagnosticsStore.benchFacts.bench.running, [xbox.id: .triggerRumbleRight])
    }

    func testTheOnScreenControllersBuzzRunsOnThePhone() throws {
        let rig = try rig([], phoneHaptics: true)
        rig.container.diagnosticsStore.runBenchTest(.rumbleBoth, slotId: onScreenSlotId)
        rig.source.feedback.queue.sync {}
        XCTAssertEqual(rig.source.actuators.actuations, [.rumble(onScreenSlotId, strong: 48000, weak: 48000, durationMs: 400)])
    }

    // MARK: - Keeping time

    func testATestsStepsAndItsEndKeepTimeWhileThePageScrolls() throws {
        let rig = try scrollingRig([dualSense])
        rig.container.diagnosticsStore.runBenchTest(.lightbarCycle, slotId: dualSense.id)
        rig.clock.uptime = 1400
        let green = RecordingActuators.Actuation.lightbar(dualSense.id, red: 0, green: 0xFF, blue: 0)
        scroll { rig.source.actuators.actuations.contains(green) }
        XCTAssertTrue(rig.source.actuators.actuations.contains(green), "green lands mid-scroll")
        rig.clock.uptime = 2200
        scroll { rig.container.diagnosticsStore.benchFacts.bench.asking[dualSense.id] != nil }
        XCTAssertEqual(rig.container.diagnosticsStore.benchFacts.bench.running, [:], "the cycle ends mid-scroll")
        XCTAssertEqual(
            rig.container.diagnosticsStore.benchFacts.bench.asking[dualSense.id]?.test,
            .lightbarCycle,
            "Did it work? is asked mid-scroll"
        )
    }

    // MARK: - Every way a test ends lets its surface go

    /// The pad's queue is kept by its slot, so a pad that leaves mid-test
    /// and comes back is let go as the test runs out, and the game's next
    /// colour reaches it.
    func testAPadThatLeavesMidTestIsLetGoAndTheGamesNextWriteReachesItWhenItReturns() throws {
        let rig = try rig([dualSense])
        rig.container.diagnosticsStore.runBenchTest(.lightbarCycle, slotId: dualSense.id)
        rig.source.slots = []
        rig.tick(at: 2200)
        XCTAssertEqual(rig.container.diagnosticsStore.benchFacts.bench.running, [:])
        XCTAssertFalse(rig.ticker.running)
        rig.source.slots = [dualSense]
        rig.source.feedback.pad(for: dualSense.id).post(lightbarRed: 1, green: 2, blue: 3)
        rig.source.feedback.queue.sync {}
        XCTAssertEqual(rig.source.actuators.actuations.last, .lightbar(dualSense.id, red: 1, green: 2, blue: 3))
    }

    /// Nothing ends a test early: the page closing, the app going to the
    /// background and a host connecting or leaving reach no intent of the
    /// bench. However late its ticks come back, the test ends on the first
    /// one, puts back what a host sent meanwhile and lets go.
    func testATestWhoseTicksStoppedEndsOnTheFirstTickBackPutsBackTheHostsWriteAndLetsGo() throws {
        let rig = try rig([dualSense])
        rig.container.diagnosticsStore.runBenchTest(.playerLedsCycle, slotId: dualSense.id)
        rig.source.feedback.pad(for: dualSense.id).post(player: 3)
        rig.tick(at: 600_000)
        XCTAssertEqual(rig.container.diagnosticsStore.benchFacts.bench.asking[dualSense.id]?.test, .playerLedsCycle)
        XCTAssertEqual(rig.source.actuators.actuations.last, .playerLeds(dualSense.id, player: 3), "the host's player goes back")
        rig.source.feedback.pad(for: dualSense.id).post(player: 2)
        rig.source.feedback.queue.sync {}
        XCTAssertEqual(rig.source.actuators.actuations.last, .playerLeds(dualSense.id, player: 2), "and its next one lands")
    }

    // MARK: - One answer per run

    func testTheAnswerToAFinishedTestIsKeptAsItsOutcome() throws {
        let rig = try rig([dualSense])
        rig.container.diagnosticsStore.runBenchTest(.triggerPulse, slotId: dualSense.id)
        rig.clock.wall = 1_763_585_990_000
        rig.tick(at: 3000)
        XCTAssertEqual(
            rig.container.diagnosticsStore.benchFacts.bench.asking[dualSense.id],
            BenchQuestion(test: .triggerPulse, endedAtMs: 1_763_585_990_000)
        )
        rig.container.diagnosticsStore.answerBenchTest(slotId: dualSense.id, worked: true)
        XCTAssertEqual(rig.container.diagnosticsStore.benchFacts.bench.answers[dualSense.id], [
            BenchOutcome(test: .triggerPulse, result: .worked, atMs: 1_763_585_990_000)
        ])
    }
}
