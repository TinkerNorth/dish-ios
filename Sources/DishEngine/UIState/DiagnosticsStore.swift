// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Thin Layer-4 `@Observable` UI store exposing Diagnostics, Bench, Support
/// Report, isolated 1 Hz pad/host readouts, and page-visibility lifecycle hooks
/// (`ERR-R4-17`: 2 flat refs).
@MainActor
@Observable
package final class DiagnosticsStore {
    @ObservationIgnored private let diagnostics: DiagnosticsAndReportCoordinator
    @ObservationIgnored private let lifecycle: AppLifecycleCoordinator

    init(
        diagnostics: DiagnosticsAndReportCoordinator,
        lifecycle: AppLifecycleCoordinator
    ) {
        self.diagnostics = diagnostics
        self.lifecycle = lifecycle
    }

    package var diagnosticsFacts: DiagnosticsFacts {
        diagnostics.diagnosticsFacts
    }

    package var benchFacts: BenchFacts {
        diagnostics.benchFacts
    }

    package var reportFacts: ReportFacts {
        diagnostics.reportFacts
    }

    package var localNetworkStatus: LocalNetworkStatus {
        diagnostics.localNetworkStatus
    }

    package var hardwarePort: DevicePort {
        diagnostics.hardwarePort
    }

    package var controllerDbFacts: ControllerDbFacts {
        diagnostics.controllerDbFacts
    }

    package func livePadRates(for slotId: String) -> PadRates? {
        diagnostics.livePadRates(for: slotId)
    }

    package func liveHostDiagnostics(for connectionId: String) -> HostDiagnostics? {
        diagnostics.liveHostDiagnostics(for: connectionId)
    }

    package func copyToPasteboard(_ text: String) {
        diagnostics.copyToPasteboard(text)
    }

    package func runBenchTest(_ test: BenchTest, slotId: String) {
        diagnostics.runBenchTest(test, slotId: slotId)
    }

    package func answerBenchTest(slotId: String, worked: Bool) {
        diagnostics.answerBenchTest(slotId: slotId, worked: worked)
    }

    @discardableResult
    package func previewReport(_ draft: ReportDraft) -> Task<Void, Never> {
        diagnostics.previewReport(draft)
    }

    @discardableResult
    package func continueReport(_ draft: ReportDraft, mail: ReportMail) -> Task<Void, Never> {
        diagnostics.continueReport(draft, mail: mail)
    }

    @discardableResult
    package func pageAppeared(_ page: ShownPage) -> Task<Void, Never>? {
        lifecycle.pageAppeared(page)
    }

    package func pageDisappeared(_ page: ShownPage) {
        lifecycle.pageDisappeared(page)
    }
}
