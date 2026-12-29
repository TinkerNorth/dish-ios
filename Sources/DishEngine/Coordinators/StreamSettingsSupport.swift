// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Bundled per-PC stream settings facts projected for `PcDetailPage` and `TVConnectionDetailView`.
package struct PcStreamSettingsFacts: Equatable {
    package let current: StreamQuickSettings
    package let sparse: SparseStreamSettings
    package let inherited: StreamQuickSettings
    package let display: ScreenDisplayMetrics
    package let capabilityGate: StreamCapabilityGate

    package init(
        current: StreamQuickSettings = .defaults,
        sparse: SparseStreamSettings = .empty,
        inherited: StreamQuickSettings = .defaults,
        display: ScreenDisplayMetrics = ScreenDisplayMetrics(),
        capabilityGate: StreamCapabilityGate = StreamCapabilityGate.resolve(display: ScreenDisplayMetrics())
    ) {
        self.current = current
        self.sparse = sparse
        self.inherited = inherited
        self.display = display
        self.capabilityGate = capabilityGate
    }
}

@MainActor
func classifyActiveStreamDiagnosticFix(
    for fact: PcScreenFact,
    screen: ScreenSessionManager
) -> StreamDiagnosticFix? {
    let liveStats = screen.telemetry.rawStats(for: fact.id)
    let diag = screen.diagnosticTrackers(for: fact.id, lossPercent: liveStats.lossPercent)
    let inputs = StreamDiagnosticInputs(
        streamStartedSecondsAgo: diag.startedSecondsAgo,
        packetsReceived: liveStats.hasPicture ? 1 : 0,
        mediaPort: fact.state?.stream?.port ?? ProtocolConstants.defaultScreenPort,
        videoBlocked: fact.stats.videoBlocked,
        lossPercent: liveStats.lossPercent,
        highLossDurationSeconds: diag.highLossDurationSeconds,
        consecutiveDecodeFailures: diag.consecutiveDecodeFailures,
        activeCodec: liveStats.codec ?? fact.state?.stream?.video?.codec ?? "HEVC"
    )
    return StreamDiagnosticClassifier.classify(inputs)
}
