// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import XCTest
@testable import DishEngine

/// Narrow-fake suite covering every fact and intent on `DiagnosticsStore`.
@MainActor
final class DiagnosticsStoreTests: XCTestCase {

    func testDiagnosticsStoreExposesFactsReadoutsBenchReportsPasteboardAndPages() async throws {
        let pasteboard = RecordedPasteboard()
        let container = try makeCoordinatorTestContainer(
            defaults: TestDefaults.fresh(self),
            pasteboard: pasteboard
        )
        let store = container.diagnosticsStore

        XCTAssertEqual(store.hardwarePort, .usbC)
        XCTAssertEqual(store.localNetworkStatus, .unknown)
        XCTAssertEqual(store.diagnosticsFacts.events.map(\.kind), [.padAttached])
        XCTAssertEqual(store.controllerDbFacts.status.checksEnabled, true)
        XCTAssertNil(store.livePadRates(for: "missing"))
        XCTAssertNil(store.liveHostDiagnostics(for: "missing"))

        store.copyToPasteboard("diagnostic-text")
        XCTAssertEqual(pasteboard.copies, ["diagnostic-text"])

        XCTAssertFalse(store.benchFacts.controllers.isEmpty)
        store.runBenchTest(.rumbleWeak, slotId: "missing")
        store.answerBenchTest(slotId: "missing", worked: true)

        XCTAssertEqual(store.reportFacts.controllers.isEmpty, false)
        let draft = ReportDraft(category: .question, text: "hello", controllerId: nil)
        await store.previewReport(draft).value
        await store.continueReport(draft, mail: ReportMail(category: "Question", body: "Body")).value

        store.pageAppeared(.diagnostics)
        XCTAssertTrue(container.coordinators.discovery.visiblePages.contains(.diagnostics))
        store.pageDisappeared(.diagnostics)
        XCTAssertFalse(container.coordinators.discovery.visiblePages.contains(.diagnostics))
    }
}
