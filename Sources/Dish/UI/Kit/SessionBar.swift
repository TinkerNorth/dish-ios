// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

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
    var dimHint: HintState?
    var isCompactHeight = false

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @State private var multiExpanded = false
    @State private var controlsSheet = false

    private var showsInline: Bool {
        placement == .inline || isCompactHeight
    }

    var body: some View {
        Group {
            if showsInline {
                SessionBarInline(
                    state: state,
                    dim: dim,
                    reconnect: reconnect,
                    openMouse: openMouse,
                    dimHint: dimHint,
                    openControls: showControlsSheet
                )
            } else {
                expanded
            }
        }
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

    private func showControlsSheet() {
        controlsSheet = true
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
                    symbol: multiExpanded ? "chevron.up" : "chevron.down",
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
                            multiEntryRow(entry)
                        }
                    }
                    .padding(.top, DishSpace.s2)
                }
                .frame(maxHeight: isCompactHeight ? DishSize.sessionMultiMaxHeightCompact : DishSize.sessionMultiMaxHeight)
            }
        }
        .padding(.horizontal, DishSpace.s4)
    }

    private func multiEntryRow(_ entry: SessionBarEntryState) -> some View {
        HStack(spacing: DishSpace.s4) {
            StatusMarkView(mark: entry.mark)
            SessionBarTitles(pcName: entry.pcName, line: entry.line, lineFont: DishFont.monoDetail, lineColor: entry.lineColor)
            Spacer(minLength: DishSpace.s2)
            if let mouseTitle = entry.openMouseTitle, let openMouse {
                Button(mouseTitle) { openMouse(entry.id) }
                    .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
            }
            if let reconnectTitle = entry.reconnectTitle, let reconnectSession {
                Button(reconnectTitle) { reconnectSession(entry.id) }
                    .buttonStyle(DishFixButtonStyle(tint: DishTheme.error))
            }
        }
    }

    private func reconnectCapsule(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: DishSymbol.rescan).font(DishFont.headline)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .fixedSize()
    }
}

/// The interactive inline accessory: tappable status pill (opens full session controls)
/// paired with `44 pt` quick actions via `ViewThatFits`, never emitting inert plain text
/// and never drawing a mic chip (D-66, D-82).
private struct SessionBarInline: View {
    let state: SessionBarState
    let dim: () -> Void
    let reconnect: (() -> Void)?
    let openMouse: ((String) -> Void)?
    let dimHint: HintState?
    let openControls: () -> Void

    var body: some View {
        switch state {
        case let .streaming(_, _, shortLine, dimTitle, mouseTitle, connectionId):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DishSpace.s2) {
                    inlineStatusPill(
                        label: shortLine,
                        color: DishTheme.onSurface,
                        dotColor: DishTheme.success,
                        spinning: false
                    )
                    if let mouseTitle, let openMouse {
                        SessionRoundButton(
                            title: mouseTitle,
                            symbol: DishSymbol.mouse,
                            tint: DishTheme.onPrimaryFill,
                            fill: DishTheme.primaryFill
                        ) { openMouse(connectionId) }
                    }
                    SessionRoundButton(
                        title: dimTitle,
                        symbol: "moon.fill",
                        tint: DishTheme.onSurface,
                        fill: DishTheme.surfaceDim,
                        action: dim
                    )
                    .hint(dimHint)
                }
                HStack(spacing: DishSpace.s2) {
                    inlineStatusPill(
                        label: shortLine,
                        color: DishTheme.onSurface,
                        dotColor: DishTheme.success,
                        spinning: false
                    )
                    if let mouseTitle, let openMouse {
                        SessionRoundButton(
                            title: mouseTitle,
                            symbol: DishSymbol.mouse,
                            tint: DishTheme.onPrimaryFill,
                            fill: DishTheme.primaryFill
                        ) { openMouse(connectionId) }
                    } else {
                        SessionRoundButton(
                            title: dimTitle,
                            symbol: "moon.fill",
                            tint: DishTheme.onSurface,
                            fill: DishTheme.surfaceDim,
                            action: dim
                        )
                        .hint(dimHint)
                    }
                }
                inlineStatusPill(
                    label: shortLine,
                    color: DishTheme.onSurface,
                    dotColor: DishTheme.success,
                    spinning: false
                )
            }
            .padding(.horizontal, DishSpace.s2)
        case let .problem(_, line, reconnectTitle, _):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DishSpace.s2) {
                    inlineStatusPill(label: line, color: DishTheme.error, dotColor: DishTheme.error, spinning: false)
                    if let reconnect {
                        SessionRoundButton(
                            title: reconnectTitle,
                            symbol: DishSymbol.rescan,
                            tint: DishTheme.onPrimary,
                            fill: DishTheme.primary,
                            action: reconnect
                        )
                    }
                }
                inlineStatusPill(label: line, color: DishTheme.error, dotColor: DishTheme.error, spinning: false)
            }
            .padding(.horizontal, DishSpace.s2)
        case let .reconnecting(_, line):
            inlineStatusPill(label: line, color: DishTheme.muted, dotColor: nil, spinning: true)
                .padding(.horizontal, DishSpace.s2)
        case let .multi(multi):
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DishSpace.s2) {
                    inlineStatusPill(
                        label: multi.shortLine,
                        color: multi.lineColor,
                        dotColor: multi.hasProblems ? DishTheme.error : DishTheme.success,
                        spinning: false
                    )
                    if let reconnectAll = multi.reconnectAllTitle, let reconnect {
                        SessionRoundButton(
                            title: reconnectAll,
                            symbol: DishSymbol.rescan,
                            tint: DishTheme.onPrimary,
                            fill: DishTheme.primary,
                            action: reconnect
                        )
                    } else {
                        SessionRoundButton(
                            title: multi.dimTitle,
                            symbol: "moon.fill",
                            tint: DishTheme.onSurface,
                            fill: DishTheme.surfaceDim,
                            action: dim
                        )
                        .hint(dimHint)
                    }
                }
                inlineStatusPill(
                    label: multi.shortLine,
                    color: multi.lineColor,
                    dotColor: multi.hasProblems ? DishTheme.error : DishTheme.success,
                    spinning: false
                )
            }
            .padding(.horizontal, DishSpace.s2)
        }
    }

    private func inlineStatusPill(label: String, color: Color, dotColor: Color?, spinning: Bool) -> some View {
        Button(action: openControls) {
            HStack(spacing: DishSpace.s3) {
                if spinning {
                    ProgressView().controlSize(.mini)
                } else if let dotColor {
                    StatusDot(color: dotColor)
                }
                Text(label)
                    .font(DishFont.monoDetail)
                    .foregroundStyle(color)
                    .lineLimit(1)
            }
            .padding(.horizontal, DishSpace.s4)
            .frame(minHeight: DishSize.sessionButton)
        }
        .buttonStyle(SessionInlinePillStyle())
        .accessibilityHint(Text(L10n.app.openSessionControls))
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
