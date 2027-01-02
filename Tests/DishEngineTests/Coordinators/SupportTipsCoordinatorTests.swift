// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import XCTest
@testable import DishEngine

/// Support Dish: the shelf the App Store sells, a tip and its outcomes, and
/// Restore, through the recorded store.
@MainActor
final class SupportTipsCoordinatorTests: XCTestCase {

    private static let shelf = [
        TipProduct(tier: .large, displayPrice: "$9.99"),
        TipProduct(tier: .small, displayPrice: "$0.99"),
        TipProduct(tier: .medium, displayPrice: "$4.99")
    ]

    private static let smallestFirst = [
        TipProduct(tier: .small, displayPrice: "$0.99"),
        TipProduct(tier: .medium, displayPrice: "$4.99"),
        TipProduct(tier: .large, displayPrice: "$9.99")
    ]

    private func makeContainer(_ tips: RecordedTipStore) throws -> AppContainer {
        try makeIsolatedContainer(defaults: TestDefaults.fresh(self), tips: tips)
    }

    private func loaded(_ tips: RecordedTipStore) async throws -> AppContainer {
        let container = try makeContainer(tips)
        await container.settingsStore.loadTips().value
        return container
    }

    func testTheShelfIsLoadingUntilTheStoreAnswers() throws {
        let container = try makeContainer(RecordedTipStore(shelf: .success(Self.shelf)))
        XCTAssertEqual(container.shellFacts.support, SupportFacts(shelf: .loading, moment: .idle))
    }

    func testLoadingPutsTheTipsOnTheShelfSmallestFirstWithTheStoresOwnPrices() async throws {
        let tips = RecordedTipStore(shelf: .success(Self.shelf))
        let container = try await loaded(tips)
        XCTAssertEqual(container.shellFacts.support.shelf, .ready(Self.smallestFirst))
        XCTAssertEqual(tips.loads, 1)
    }

    func testAStoreThatFailsOrSellsNothingLeavesTheShelfUnavailable() async throws {
        let failing = try await loaded(RecordedTipStore(shelf: .failure(.unavailable)))
        XCTAssertEqual(failing.shellFacts.support.shelf, .unavailable)
        let empty = try await loaded(RecordedTipStore(shelf: .success([])))
        XCTAssertEqual(empty.shellFacts.support.shelf, .unavailable)
    }

    func testTheSupportPageAppearingLoadsTheShelf() async throws {
        let tips = RecordedTipStore(shelf: .success(Self.shelf))
        let container = try makeContainer(tips)
        await container.settingsStore.pageAppeared(.support)?.value
        XCTAssertEqual(tips.loads, 1)
        XCTAssertEqual(container.shellFacts.support.shelf, .ready(Self.smallestFirst))
    }

    func testACompletedTipSaysThankYou() async throws {
        let tips = RecordedTipStore(shelf: .success(Self.shelf), purchase: .success(.completed))
        let container = try await loaded(tips)
        await container.settingsStore.tip(.medium).value
        XCTAssertEqual(tips.purchases, [.medium])
        XCTAssertEqual(container.shellFacts.support.moment, .thanked)
    }

    func testACancelledTipLeavesThePageAsItWas() async throws {
        let container = try await loaded(RecordedTipStore(shelf: .success(Self.shelf), purchase: .success(.cancelled)))
        await container.settingsStore.tip(.small).value
        XCTAssertEqual(container.shellFacts.support.moment, .idle)
    }

    func testATipWaitingForApprovalIsPending() async throws {
        let container = try await loaded(RecordedTipStore(shelf: .success(Self.shelf), purchase: .success(.pending)))
        await container.settingsStore.tip(.large).value
        XCTAssertEqual(container.shellFacts.support.moment, .pending)
    }

    func testATipTheStoreRefusesIsAFailure() async throws {
        let container = try await loaded(RecordedTipStore(shelf: .success(Self.shelf), purchase: .failure(.failed)))
        await container.settingsStore.tip(.small).value
        XCTAssertEqual(container.shellFacts.support.moment, .failed)
    }

    func testATipIsBuyingWhileTheStoreIsAsked() async throws {
        let container = try await loaded(RecordedTipStore(shelf: .success(Self.shelf)))
        let task = container.settingsStore.tip(.medium)
        XCTAssertEqual(container.shellFacts.support.moment, .buying(.medium))
        await task.value
    }

    func testASecondTipWhileOneIsBuyingIsIgnored() async throws {
        let tips = RecordedTipStore(shelf: .success(Self.shelf), purchase: .success(.completed))
        let container = try await loaded(tips)
        let first = container.settingsStore.tip(.small)
        let second = container.settingsStore.tip(.large)
        await first.value
        await second.value
        XCTAssertEqual(tips.purchases, [.small])
    }

    func testRestoringAnUnfinishedTipSaysThankYou() async throws {
        let tips = RecordedTipStore(shelf: .success(Self.shelf), restore: .success(true))
        let container = try await loaded(tips)
        let task = container.settingsStore.restoreTips()
        XCTAssertEqual(container.shellFacts.support.moment, .restoring)
        await task.value
        XCTAssertEqual(tips.restores, 1)
        XCTAssertEqual(container.shellFacts.support.moment, .thanked)
    }

    func testRestoringWithNothingToFinishSaysSo() async throws {
        let container = try await loaded(RecordedTipStore(shelf: .success(Self.shelf), restore: .success(false)))
        await container.settingsStore.restoreTips().value
        XCTAssertEqual(container.shellFacts.support.moment, .nothingToRestore)
    }

    func testARestoreTheStoreRefusesIsAFailure() async throws {
        let container = try await loaded(RecordedTipStore(shelf: .success(Self.shelf), restore: .failure(.failed)))
        await container.settingsStore.restoreTips().value
        XCTAssertEqual(container.shellFacts.support.moment, .failed)
    }

    func testDirectCoordinatorShelfAndMomentHelpersMatchStoreProjection() async {
        let coordinator = SupportTipsCoordinator(tips: RecordedTipStore(shelf: .success(Self.shelf)))
        XCTAssertEqual(coordinator.supportFacts, coordinator.supportSource.state)
        await coordinator.loadTips().value
        XCTAssertEqual(coordinator.supportFacts.shelf, tipShelf(Self.shelf))
        XCTAssertEqual(tipMoment(after: .completed), .thanked)
        XCTAssertEqual(tipMoment(after: .cancelled), .idle)
        XCTAssertEqual(tipMoment(after: .pending), .pending)
    }
}
