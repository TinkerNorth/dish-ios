// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import AppIntents
import DishEngine
import DishSharedUI

/// Stop streaming: disconnects all active controller sessions without leaving
/// Siri or the Shortcuts app.
public struct StopStreamingIntent: AppIntent {
    public static let title: LocalizedStringResource = "Stop streaming"
    public static let description = IntentDescription("Disconnects all active controller sessions.")
    public static let supportedModes: IntentModes = .background

    @Dependency private var router: IntentRouter

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let disconnected = router.stopStreaming()
        let spoken = stopStreamingDialog(disconnected: disconnected)
        return .result(dialog: IntentDialog("\(spoken)"))
    }
}

/// Check streaming status: speaks which PCs Dish is streaming to right now.
public struct CheckStreamingStatusIntent: AppIntent {
    public static let title: LocalizedStringResource = "Check streaming status"
    public static let description = IntentDescription("Reports which PCs Dish is streaming to right now.")
    public static let supportedModes: IntentModes = .background

    @Dependency private var router: IntentRouter

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let spoken = streamingStatusDialog(sessions: router.sessions)
        return .result(dialog: IntentDialog("\(spoken)"))
    }
}

/// Dynamic spoken response for `StopStreamingIntent`, localized through `L10n`.
func stopStreamingDialog(disconnected: Int, words: L10n = .app) -> String {
    disconnected > 0 ? words.intentStoppedStreaming : words.intentNothingStreaming
}

/// Dynamic spoken response for `CheckStreamingStatusIntent`, localized through `L10n`.
func streamingStatusDialog(sessions: [SessionFact], words: L10n = .app) -> String {
    guard !sessions.isEmpty else { return words.intentNotStreaming }
    if sessions.count == 1, let only = sessions.first {
        return singleSessionDialog(only, words: words)
    }
    return multiSessionDialog(sessions, words: words)
}

private func singleSessionDialog(_ session: SessionFact, words: L10n) -> String {
    switch session.phase {
    case .streaming:
        if session.pads > 0 {
            return words.intentStreamingToOne(session.pcName, words.padCount(session.pads))
        }
        return words.intentConnectedToOne(session.pcName)
    case .reconnecting:
        return words.intentReconnectingTo(session.pcName)
    case .stoppedResponding, .failed:
        return words.intentLostContactWith(session.pcName)
    }
}

private func multiSessionDialog(_ sessions: [SessionFact], words: L10n) -> String {
    let streaming = sessions.count(where: { $0.phase == .streaming })
    let troubled = sessions.count(where: { isTroubledPhase($0.phase) })
    if troubled == 0 {
        return words.intentStreamingToPCs(streaming > 0 ? streaming : sessions.count)
    }
    if streaming == 0 {
        return words.intentLostContactWithPCs(troubled)
    }
    return [words.intentStreamingToPCs(streaming), words.intentLostContactWithPCs(troubled)].joined(separator: " ")
}

private func isTroubledPhase(_ phase: SessionPhase) -> Bool {
    switch phase {
    case .stoppedResponding, .failed: true
    case .streaming, .reconnecting: false
    }
}
