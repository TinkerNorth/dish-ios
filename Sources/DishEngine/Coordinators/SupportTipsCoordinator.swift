// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Layer-3 non-`@Observable` coordinator owning StoreKit Support Dish tip
/// shelf loading, purchase execution, and purchase restoration.
@MainActor
package final class SupportTipsCoordinator {
    let supportSource = StateSource<SupportFacts>(initial: .initial)
    private let tips: any TipStore

    package init(tips: any TipStore) {
        self.tips = tips
    }

    var supportFacts: SupportFacts {
        supportSource.state
    }

    @discardableResult
    func loadTips() -> Task<Void, Never> {
        Task { await fetchTips() }
    }

    @discardableResult
    func tip(_ tier: TipTier) -> Task<Void, Never> {
        guard !supportSource.state.busy else { return Task {} }
        setTipMoment(.buying(tier))
        return Task { await buyTip(tier) }
    }

    @discardableResult
    func restoreTips() -> Task<Void, Never> {
        guard !supportSource.state.busy else { return Task {} }
        setTipMoment(.restoring)
        return Task { await restorePurchases() }
    }

    private func fetchTips() async {
        let shelf: TipShelf
        do {
            shelf = try await tipShelf(tips.products())
        } catch {
            shelf = .unavailable
        }
        supportSource.updateState { $0.with(shelf: shelf) }
    }

    private func buyTip(_ tier: TipTier) async {
        let moment: TipMoment
        do {
            moment = try await tipMoment(after: tips.purchase(tier))
        } catch {
            moment = .failed
        }
        setTipMoment(moment)
    }

    private func restorePurchases() async {
        let moment: TipMoment
        do {
            let found = try await tips.restore()
            moment = found ? .thanked : .nothingToRestore
        } catch {
            moment = .failed
        }
        setTipMoment(moment)
    }

    private func setTipMoment(_ moment: TipMoment) {
        supportSource.updateState { $0.with(moment: moment) }
    }
}

func tipShelf(_ products: [TipProduct]) -> TipShelf {
    let ordered = TipTier.allCases.compactMap { tier in products.first { $0.tier == tier } }
    return ordered.isEmpty ? .unavailable : .ready(ordered)
}

func tipMoment(after purchase: TipPurchase) -> TipMoment {
    switch purchase {
    case .completed: .thanked
    case .cancelled: .idle
    case .pending: .pending
    }
}
