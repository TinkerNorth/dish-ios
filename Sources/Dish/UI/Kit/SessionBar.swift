// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import SwiftUI

/// The session accessory (S0–S8, zero mic chip): single PC with Open mouse +
/// Dim, problem with Reconnect, reconnecting spinner, or multi-PC collapsed
/// summary with in-place expandable per-PC list and grouped Reconnect N PCs.
struct SessionBar: View {
    let state: SessionBarState
    let dim: () -> Void
    let reconnect: (() -> Void)?
    var reconnectSession: ((String) -> Void)?
    var openMouse: ((String) -> Void)?
    var openControlsSheet: (() -> Void)?
    var dimHint: HintState?
    var isCompactHeight = false

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var multiExpanded = false
    @State private var controlsSheet = false
    @State private var collapsed = false

    private var compact: Bool {
        showsInline || collapsed
    }

    private var showsInline: Bool {
        placement == .inline || isCompactHeight
    }

    var body: some View {
        let controls = SessionQuickControls(state)
        HStack(spacing: DishSpace.s2) {
            if compact {
                compactActions(controls)
            } else {
                expanded
            }
            SessionRoundButton(
                title: compact ? L10n.app.expandSessionControls : L10n.app.collapseSessionControls,
                symbol: compact ? "chevron.up" : "chevron.down",
                tint: DishTheme.onSurface,
                fill: DishTheme.surfaceDim,
                action: toggleCompact
            )
            .accessibilityValue(Text(controls.summary))
        }
        .padding(.horizontal, DishSpace.s2)
        .sheet(isPresented: $controlsSheet) {
            SessionControlsSheet(
                state: state,
                dim: dim,
                reconnect: reconnect,
                reconnectSession: reconnectSession,
                openMouse: openMouse
            )
            .presentationDetents([.medium])
        }
        .onChange(of: showsInline) { _, inline in
            if inline {
                multiExpanded = false
            }
        }
    }

    private func toggleCompact() {
        multiExpanded = false
        if showsInline {
            if let openControlsSheet {
                openControlsSheet()
            } else {
                controlsSheet = true
            }
        } else {
            collapsed.toggle()
        }
    }

    @ViewBuilder
    private func compactActions(_ controls: SessionQuickControls) -> some View {
        if let mouse = controls.mouse, let openMouse {
            SessionRoundButton(
                title: mouse.title,
                symbol: DishSymbol.mouse,
                tint: DishTheme.onPrimaryFill,
                fill: DishTheme.primaryFill
            ) { openMouse(mouse.id) }
                .accessibilityValue(Text(controls.summary))
        }
        if let title = controls.reconnectTitle {
            if let id = controls.reconnectId, let reconnectSession {
                reconnectButton(title) { reconnectSession(id) }
                    .accessibilityValue(Text(controls.summary))
            } else if let reconnect {
                reconnectButton(title, action: reconnect)
            }
        }
        if let title = controls.dimTitle {
            SessionRoundButton(title: title, symbol: "moon.fill", tint: DishTheme.onSurface, fill: DishTheme.surfaceDim, action: dim)
        }
    }

    private func reconnectButton(_ title: String, action: @escaping () -> Void) -> some View {
        SessionRoundButton(
            title: title,
            symbol: DishSymbol.rescan,
            tint: DishTheme.onPrimary,
            fill: DishTheme.primary,
            action: action
        )
    }

    @ViewBuilder private var expanded: some View {
        switch state {
        case let .streaming(pcName, line, _, dimTitle, mouseTitle, connectionId):
            HStack(spacing: DishSpace.s4) {
                RowGlyph(symbol: satelliteSymbol)
                SessionBarTitles(pcName: pcName, line: line, lineFont: DishFont.monoDetail, lineColor: DishTheme.muted)
                Spacer(minLength: DishSpace.s2)
                if let mouseTitle, let openMouse {
                    SessionRoundButton(
                        title: mouseTitle,
                        symbol: DishSymbol.mouse,
                        tint: DishTheme.onPrimaryFill,
                        fill: DishTheme.primaryFill
                    ) { openMouse(connectionId) }
                        .accessibilityValue(Text(pcName))
                }
                SessionRoundButton(title: dimTitle, symbol: "moon.fill", tint: DishTheme.onSurface, fill: DishTheme.surfaceDim, action: dim)
                    .hint(dimHint)
            }
            .padding(.horizontal, DishSpace.s4)
        case let .problem(pcName, line, reconnectTitle, connectionId):
            HStack(spacing: DishSpace.s6) {
                RowGlyph(symbol: DishSymbol.warning, tint: DishTheme.error, fill: DishTheme.errorDim)
                SessionBarTitles(pcName: pcName, line: line, lineFont: DishFont.detail, lineColor: DishTheme.error)
                Spacer(minLength: DishSpace.s4)
                if let reconnectSession {
                    reconnectCapsule(title: reconnectTitle) { reconnectSession(connectionId) }
                } else if let reconnect {
                    reconnectCapsule(title: reconnectTitle, action: reconnect)
                }
            }
            .padding(.horizontal, DishSpace.s4)
        case let .reconnecting(pcName, line):
            HStack(spacing: DishSpace.s6) {
                RowGlyph(symbol: satelliteSymbol)
                SessionBarTitles(pcName: pcName, line: line, lineFont: DishFont.detail, lineColor: DishTheme.muted)
                Spacer(minLength: DishSpace.s4)
                ProgressView()
            }
            .padding(.horizontal, DishSpace.s4)
        case let .multi(multi):
            multiBar(multi)
        }
    }

    private func multiBar(_ multi: MultiSessionBarState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack(spacing: DishSpace.s4) {
                RowGlyph(
                    symbol: multi.hasProblems ? DishSymbol.warning : satelliteSymbol,
                    tint: multi.hasProblems ? DishTheme.error : DishTheme.brandGlyph,
                    fill: multi.hasProblems ? DishTheme.errorDim : DishTheme.surfaceDim
                )
                SessionBarTitles(pcName: multi.title, line: multi.line, lineFont: DishFont.monoDetail, lineColor: multi.lineColor)
                Spacer(minLength: DishSpace.s2)
                if let reconnectAll = multi.reconnectAllTitle, let reconnect {
                    reconnectCapsule(title: reconnectAll, action: reconnect)
                }
                SessionRoundButton(
                    title: multiExpanded ? multi.collapseTitle : multi.expandTitle,
                    symbol: multiExpanded ? "xmark" : "list.bullet",
                    tint: DishTheme.onSurface,
                    fill: DishTheme.surfaceDim
                ) { multiExpanded.toggle() }
                SessionRoundButton(
                    title: multi.dimTitle,
                    symbol: "moon.fill",
                    tint: DishTheme.onSurface,
                    fill: DishTheme.surfaceDim,
                    action: dim
                )
                .hint(dimHint)
            }
            if multiExpanded {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: DishSpace.s3) {
                        ForEach(multi.entries) { entry in
                            SessionEntryRow(entry: entry, openMouse: openMouse, reconnectSession: reconnectSession)
                        }
                    }
                    .padding(.top, DishSpace.s2)
                }
                .frame(maxHeight: isCompactHeight ? DishSize.sessionMultiMaxHeightCompact : DishSize.sessionMultiMaxHeight)
            }
        }
        .padding(.horizontal, DishSpace.s4)
    }

    private func reconnectCapsule(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                Label(title, systemImage: DishSymbol.rescan).font(DishFont.headline)
                Image(systemName: DishSymbol.rescan)
            }
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .accessibilityLabel(Text(title))
    }
}

/// Named targets remain available in the expanded accessory and the inline controls sheet.
struct SessionEntryRow: View {
    let entry: SessionBarEntryState
    let openMouse: ((String) -> Void)?
    let reconnectSession: ((String) -> Void)?
    var close: (() -> Void)?

    var body: some View {
        HStack(spacing: DishSpace.s4) {
            StatusMarkView(mark: entry.mark)
            SessionBarTitles(pcName: entry.pcName, line: entry.line, lineFont: DishFont.monoDetail, lineColor: entry.lineColor)
            Spacer(minLength: DishSpace.s2)
            if let mouseTitle = entry.openMouseTitle, let openMouse {
                Button(mouseTitle) { perform(openMouse) }
                    .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
                    .accessibilityValue(Text(entry.pcName))
            }
            if let reconnectTitle = entry.reconnectTitle, let reconnectSession {
                Button(reconnectTitle) { perform(reconnectSession) }
                    .buttonStyle(DishFixButtonStyle(tint: DishTheme.error))
                    .accessibilityValue(Text(entry.pcName))
            }
        }
    }

    private func perform(_ action: (String) -> Void) {
        close?()
        action(entry.id)
    }
}

/// The PC's name over the status line.
struct SessionBarTitles: View {
    let pcName: String
    let line: String
    let lineFont: Font
    let lineColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s1) {
            Text(pcName).font(DishFont.headline).foregroundStyle(DishTheme.onSurface)
            Text(line).font(lineFont).foregroundStyle(lineColor)
        }
        .lineLimit(1)
    }
}

/// Dim, Open mouse and Expand: a glyph in a filled circle, named for VoiceOver.
private struct SessionRoundButton: View {
    let title: String
    let symbol: String
    let tint: Color
    let fill: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .frame(width: DishSize.sessionButtonSymbol, height: DishSize.sessionButtonSymbol)
                .foregroundStyle(tint)
                .frame(width: DishSize.sessionButton, height: DishSize.sessionButton)
                .background(Circle().fill(fill))
        }
        .buttonStyle(.round)
        .accessibilityLabel(Text(title))
    }
}

/// A tab bar with one empty tab, to host the accessory in a preview.
private struct SessionBarPreview: View {
    let state: SessionBarState

    var body: some View {
        TabView {
            SwiftUI.Tab(tabTitle(.home), systemImage: tabSymbol(.home)) {
                DishTheme.background.ignoresSafeArea()
            }
        }
        .tabViewBottomAccessory {
            SessionBar(state: state, dim: {}, reconnect: {}, reconnectSession: { _ in }, openMouse: { _ in })
        }
    }
}

private let previewWords = L10n.app

#Preview("Streaming") {
    SessionBarPreview(state: .streaming(
        pcName: "Living Room PC",
        line: [previewWords.streaming, previewWords.padCount(3), previewWords.latency(4)].joined(separator: lineSeparator),
        shortLine: [previewWords.padCount(3), previewWords.latency(4)].joined(separator: lineSeparator),
        dim: previewWords.dim,
        openMouse: previewWords.openMouse,
        connectionId: "lr"
    ))
}

#Preview("Stopped responding") {
    SessionBarPreview(state: .problem(
        pcName: "Living Room PC",
        line: previewWords.stoppedResponding,
        reconnect: previewWords.reconnect,
        connectionId: "lr"
    ))
}
