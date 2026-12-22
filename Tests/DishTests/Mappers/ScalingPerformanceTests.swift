// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation
import XCTest
@testable import Dish

/// Scaling and deferred-persistence performance guards for the UI projection layer.
@MainActor
final class ScalingPerformanceTests: XCTestCase {

    func testPadArrangeDraftDefersPersistenceUntilDragAndSliderEnd() throws {
        let suiteName = "com.tinkernorth.dish.tests.scaling.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = PadArrangeStore(defaults: defaults)
        var draft = PadArrangeDraft()
        let base = store.arrangement(skin: .xbox, orientation: .landscape).layout(for: .leftStick)
        var writes = 0

        for step in 1 ... 120 {
            let finger = Finger(
                id: 1,
                location: CGPoint(x: Double(step), y: Double(step) * 0.5),
                origin: .zero,
                landedAt: 0
            )
            let commit = draft.handleDrag(cluster: .leftStick, lead: finger, committed: base)
            XCTAssertNil(commit, "120 Hz drag frame \(step) must stay in local draft without persisting")
        }
        XCTAssertEqual(writes, 0)
        XCTAssertNil(defaults.data(forKey: "pad_arrange_layouts_v1"))

        if let pending = draft.handleDrag(cluster: .leftStick, lead: nil, committed: base) {
            writes += 1
            store.update(skin: .xbox, orientation: .landscape, cluster: pending.cluster) { $0 = pending.layout }
        }
        XCTAssertEqual(writes, 1, "lifting the finger persists exactly once")
        XCTAssertEqual(store.arrangement(skin: .xbox, orientation: .landscape).layout(for: .leftStick).offsetX, 120)

        let afterDrag = store.arrangement(skin: .xbox, orientation: .landscape).layout(for: .leftStick)
        for step in 1 ... 60 {
            draft.updateScale(cluster: .leftStick, scale: 0.8 + Double(step) * 0.005, committed: afterDrag)
        }
        XCTAssertEqual(writes, 1, "60 Hz slider movement must not persist until editing finishes")
        if let pending = draft.commit() {
            writes += 1
            store.update(skin: .xbox, orientation: .landscape, cluster: pending.cluster) { $0 = pending.layout }
        }
        XCTAssertEqual(writes, 2)
        XCTAssertEqual(store.arrangement(skin: .xbox, orientation: .landscape).layout(for: .leftStick).scale, 1.1, accuracy: 0.001)
    }

    func testHundredPCsAndHundredControllersMapWithinBudget() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let paired = Self.makeConnections(count: 80, paired: true, now: now)
        let found = Self.makeConnections(count: 20, paired: false, now: now)
        let controllers = Self.makeControllers(count: 100)
        let controllersFacts = ControllersFacts(controllers: controllers, attachedPads: [], apply: nil, deadzones: [:], port: .usbC)
        let connectionsFacts = ConnectionsFacts(
            paired: paired,
            found: found,
            scanning: false,
            localNetwork: .allowed,
            localNetworkPrimed: true,
            now: now,
            addedByAddress: nil
        )

        let ipad = WindowFacts(width: .regular, height: .regular, shape: .landscape, widthPoints: 1194, heightPoints: 834)
        let started = ContinuousClock.now
        let home = homePageState(controllers: controllersFacts, connections: connectionsFacts, window: ipad)
        let connections = connectionsPageState(facts: connectionsFacts, settingsURL: nil)
        let controllersPage = controllersPageState(controllers: controllers, paired: paired, port: .usbC)
        let elapsed = ContinuousClock.now - started

        XCTAssertEqual(home.bindingCards.count, 34)
        XCTAssertEqual(home.controllerCards.count, 66)
        XCTAssertEqual(home.connectionCards.count, 80)
        XCTAssertEqual(controllersPage.cards.count, 100)
        if case let .list(list) = connections.content {
            XCTAssertEqual(list.paired?.cards.count, 80)
            XCTAssertEqual(list.found?.cards.count, 20)
        }
        XCTAssertLessThan(elapsed, .milliseconds(500), "mapping 100 PCs + 100 controllers across 3 tabs must stay fast")
    }

    private static func makeConnections(count: Int, paired: Bool, now: Date) -> [ConnectionFact] {
        (0 ..< count).map { index in
            let state: ConnectionState = if !paired {
                .needsPairing
            } else if index % 2 == 0 {
                .online(latencyMs: 4, controllers: index % 4)
            } else {
                .offline(lastSeen: now.addingTimeInterval(-Double(index + 1) * 3600))
            }
            return ConnectionFact(
                id: paired ? "paired-\(index)" : "found-\(index)",
                name: "PC \(index)",
                address: "192.168.1.\((index % 250) + 1)",
                kind: index % 5 == 0 ? .moonlight : .satellite,
                state: state,
                satelliteVersion: "2.5.0",
                protocolVersion: 5
            )
        }
    }

    private static func makeControllers(count: Int) -> [ControllerFact] {
        (0 ..< count).map { index in
            ControllerFact(
                id: "pad-\(index)",
                name: "Controller \(index)",
                link: index % 2 == 0 ? .bluetooth : .usbC,
                batteryPercent: 50 + (index % 50),
                destination: index % 3 == 0 ? DestinationFact(id: "paired-0", name: "PC 0", health: .online) : nil,
                emulateAs: index % 2 == 0 ? .dualSense : .xboxWireless
            )
        }
    }
}
