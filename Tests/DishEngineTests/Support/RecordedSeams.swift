// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
@testable import DishEngine

/// A pasteboard that keeps what it was asked to copy, for the tests.
@MainActor
final class RecordedPasteboard: Pasteboard {
    private(set) var copies: [String] = []

    init() {}

    func copy(_ text: String) {
        copies.append(text)
    }
}

/// A mailer that keeps what it was asked to open, for the tests.
@MainActor
final class RecordedDiagnosticsMailer: DiagnosticsMailer {
    private(set) var mails: [DiagnosticsMail] = []

    init() {}

    func compose(_ mail: DiagnosticsMail) {
        mails.append(mail)
    }
}

/// An access for the tests: it counts what it was asked for and
/// knows nothing, so the status stays unknown.
@MainActor
final class RecordedLocalNetworkAccess: LocalNetworkAccess {
    let status = LocalNetworkStatus.unknown
    private(set) var asks = 0
    private(set) var scans = 0

    init() {}

    func ask() {
        asks += 1
    }

    func scan() {
        scans += 1
    }
}

/// A Local Network seam whose status a test sets.
@MainActor
final class AnsweredLocalNetworkAccess: LocalNetworkAccess {
    var status: LocalNetworkStatus
    private(set) var asks = 0
    private(set) var scans = 0

    init(status: LocalNetworkStatus) {
        self.status = status
    }

    func ask() {
        asks += 1
    }

    func scan() {
        scans += 1
    }
}

/// A device whose conditions a test chose.
@MainActor
final class FixedDeviceConditions: DeviceConditions {
    let thermal: BundleThermal?
    let lowPowerMode: Bool?

    init(thermal: BundleThermal?, lowPowerMode: Bool?) {
        self.thermal = thermal
        self.lowPowerMode = lowPowerMode
    }
}

/// The App Store as the tests have it: it answers as it was told and counts
/// what it was asked.
@MainActor
final class RecordedTipStore: TipStore {
    private let shelf: Result<[TipProduct], TipStoreError>
    private let purchaseResult: Result<TipPurchase, TipStoreError>
    private let restoreResult: Result<Bool, TipStoreError>
    private(set) var loads = 0
    private(set) var purchases: [TipTier] = []
    private(set) var restores = 0

    init(
        shelf: Result<[TipProduct], TipStoreError>,
        purchase: Result<TipPurchase, TipStoreError> = .success(.completed),
        restore: Result<Bool, TipStoreError> = .success(false)
    ) {
        self.shelf = shelf
        purchaseResult = purchase
        restoreResult = restore
    }

    func products() async throws -> [TipProduct] {
        loads += 1
        return try shelf.get()
    }

    func purchase(_ tier: TipTier) async throws -> TipPurchase {
        purchases.append(tier)
        return try purchaseResult.get()
    }

    func restore() async throws -> Bool {
        restores += 1
        return try restoreResult.get()
    }
}
