// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation
import SwiftUI

/// A section of cards under its eyebrow.
struct DiagnosticsCardsState: Equatable, Sendable {
    let title: String
    let cards: DiagnosticsCards
}

/// A section of plain lines under its eyebrow.
struct DiagnosticsSectionState: Equatable, Sendable {
    let title: String
    let lines: [FactLine]
}

struct DiagnosticsEventLine: Equatable, Identifiable, Sendable {
    let id: Int
    let text: String
}

enum DiagnosticsEventsContent: Equatable, Sendable {
    case empty(String)
    case lines([DiagnosticsEventLine])
}

/// The recorder's section: the newest lines, newest first, and the note
/// under them.
struct DiagnosticsEventsState: Equatable, Sendable {
    let title: String
    let content: DiagnosticsEventsContent
    let note: String
}

/// Everything Diagnostics draws; the full 200-event transcript is generated
/// lazily on Copy or Share tap rather than rebuilt on every 1 s tick.
struct DiagnosticsPageState: Equatable, Sendable {
    let title: String
    let intro: String
    let app: DiagnosticsSectionState
    let hosts: DiagnosticsCardsState
    let pads: DiagnosticsCardsState
    /// Nil in a plain build, which counts no lock.
    let locks: DiagnosticsSectionState?
    let events: DiagnosticsEventsState
    let copy: String
    let copied: String
    let allEvents: [DiagnosticsEvent]
    let transcriptLocale: Locale
    let transcriptTimeZone: TimeZone
    let transcriptLanguage: String
    /// The two ways into the report.
    let reportProblem: String
    let askQuestion: String

    /// Full text transcript rendered lazily on Copy or Share tap.
    var transcript: String {
        renderTranscript(words: transcriptWords)
    }

    private var transcriptWords: L10n {
        if transcriptLanguage == L10n.app.databaseLocale {
            return .app
        }
        return L10n(catalog: StringCatalog(bundle: L10n.app.catalog.bundle, locale: Locale(identifier: transcriptLanguage)))
    }

    func renderTranscript(words: L10n = .app) -> String {
        let blocks: [String?] = [sectionText(app), cardsText(hosts), cardsText(pads), locks.map(sectionText)]
        let log = eventsTranscript(allEvents, locale: transcriptLocale, timeZone: transcriptTimeZone, words: words)
        return makeTranscript(blocks: blocks, log: log, events: events)
    }
}

/// Lazy `Transferable` wrapper for `ShareLink` so the 200-event Diagnostics
/// transcript string is built only when the user actually taps Share.
struct DiagnosticsTranscriptItem: Transferable, Sendable {
    let render: @Sendable () -> String

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { $0.render() })
    }
}

func diagnosticsPageState(
    facts: ShellFacts,
    appVersion: String,
    locale: Locale = .current,
    timeZone: TimeZone = .current,
    words: L10n = .app
) -> DiagnosticsPageState {
    diagnosticsPageState(
        diagnostics: facts.diagnosticsFacts,
        localNetwork: facts.localNetwork,
        port: facts.port,
        controllerDb: facts.controllerDb,
        appVersion: appVersion,
        locale: locale,
        timeZone: timeZone,
        words: words
    )
}

func diagnosticsPageState(
    diagnostics: DiagnosticsFacts,
    localNetwork: LocalNetworkStatus,
    port: DevicePort,
    controllerDb: ControllerDbFacts,
    appVersion: String,
    locale: Locale = .current,
    timeZone: TimeZone = .current,
    words: L10n = .app
) -> DiagnosticsPageState {
    DishSignpost.interval("Mapper.diagnosticsPageState") {
        let app = DiagnosticsSectionState(
            title: words.appName,
            lines: appLines(appVersion: appVersion, localNetwork: localNetwork, words: words)
                + controllerDbLines(controllerDb.status, locale: locale, timeZone: timeZone, words: words)
        )
        let hosts = DiagnosticsCardsState(
            title: words.connections,
            cards: cards(diagnostics.snapshot.hosts.map { hostCard($0, locale: locale, words: words) }, empty: words.noPCsForDiagnostics)
        )
        let pads = DiagnosticsCardsState(
            title: words.controllers,
            cards: cards(
                diagnostics.snapshot.pads.map { padCard($0, port: port, strings: controllerDb.strings, words: words) },
                empty: words.noControllersConnected
            )
        )
        let locks = diagnostics.snapshot.locks
            .map { DiagnosticsSectionState(title: words.lockStatistics, lines: lockLines($0, words: words)) }
        let events = eventsState(diagnostics.events, locale: locale, timeZone: timeZone, words: words)
        return DiagnosticsPageState(
            title: pageTitle(.diagnostics, words: words),
            intro: words.diagnosticsDetail,
            app: app,
            hosts: hosts,
            pads: pads,
            locks: locks,
            events: events,
            copy: words.copy,
            copied: words.copied,
            allEvents: diagnostics.events,
            transcriptLocale: locale,
            transcriptTimeZone: timeZone,
            transcriptLanguage: words.databaseLocale,
            reportProblem: words.reportAProblem,
            askQuestion: words.askAQuestion
        )
    }
}

private func cards(_ cards: [DiagnosticsCardState], empty: String) -> DiagnosticsCards {
    cards.isEmpty ? .empty(empty) : .cards(cards)
}

private func eventsState(_ events: [DiagnosticsEvent], locale: Locale, timeZone: TimeZone, words: L10n) -> DiagnosticsEventsState {
    let lines = recentEvents(events).map { event in
        DiagnosticsEventLine(id: event.id, text: eventLine(event, locale: locale, timeZone: timeZone, words: words))
    }
    return DiagnosticsEventsState(
        title: words.events,
        content: lines.isEmpty ? .empty(words.noEventsYet) : .lines(lines),
        note: words.eventsNote
    )
}

// MARK: - The transcript

/// The page as text, section by section with a blank line between, for the
/// pasteboard and the share sheet; the log goes whole, oldest first.
private func makeTranscript(blocks: [String?], log: String, events: DiagnosticsEventsState) -> String {
    let logText = log.isEmpty ? emptyEventsText(events) : log
    let eventsBlock = [events.title, logText].joined(separator: "\n")
    return (blocks.compactMap(\.self) + [eventsBlock]).joined(separator: "\n\n")
}

private func emptyEventsText(_ events: DiagnosticsEventsState) -> String {
    switch events.content {
    case let .empty(note): note
    case .lines: ""
    }
}

private func sectionText(_ section: DiagnosticsSectionState) -> String {
    ([section.title] + section.lines.map(lineText)).joined(separator: "\n")
}

private func cardsText(_ section: DiagnosticsCardsState) -> String {
    switch section.cards {
    case let .empty(note): [section.title, note].joined(separator: "\n")
    case let .cards(cards): ([section.title] + cards.map(cardText)).joined(separator: "\n")
    }
}

private func cardText(_ card: DiagnosticsCardState) -> String {
    let headline = ([card.title] + [card.chip].compactMap(\.self)).joined(separator: lineSeparator)
    return ([headline] + card.lines.map(lineText)).joined(separator: "\n")
}

private func lineText(_ line: FactLine) -> String {
    "\(line.key): \(line.value)"
}
