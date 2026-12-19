// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Interactive capsule style for the compact/inline `SessionBar` status trigger (D-82):
/// lets iOS 26's `.tabViewBottomAccessory` Liquid Glass shine through while keeping press
/// wash, hover highlight, and an `outlineStrong` border under Increase Contrast.
struct SessionInlinePillStyle: ButtonStyle {
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                if contrast == .increased {
                    Capsule().strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
                }
            }
            .overlay(Capsule().fill(DishTheme.pressWash).opacity(layerOpacity(shown: configuration.isPressed)))
            .scaleEffect(pressedScale(pressed: configuration.isPressed))
            .animation(pressAnimation(pressed: configuration.isPressed), value: configuration.isPressed)
            .contentShape(Capsule())
            .hoverEffect(.highlight)
    }
}

/// Interactive session controls sheet opened from the compact/inline pill (D-82, zero mic chip).
struct SessionControlsSheet: View {
    let state: SessionBarState
    let dim: () -> Void
    let reconnect: (() -> Void)?
    let reconnectSession: ((String) -> Void)?
    let openMouse: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                switch state {
                case let .streaming(pcName, line, _, dimTitle, mouseTitle, connectionId):
                    streamingSections(pcName: pcName, line: line, dimTitle: dimTitle, mouseTitle: mouseTitle, connectionId: connectionId)
                case let .problem(pcName, line, reconnectTitle, connectionId):
                    problemSections(pcName: pcName, line: line, reconnectTitle: reconnectTitle, connectionId: connectionId)
                case let .reconnecting(pcName, line):
                    Section {
                        HStack(spacing: DishSpace.s4) {
                            ProgressView()
                            SessionBarTitles(pcName: pcName, line: line, lineFont: DishFont.detail, lineColor: DishTheme.muted)
                        }
                    }
                    .listRowBackground(DishTheme.surface)
                case let .multi(multi):
                    multiSections(multi)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DishTheme.background)
            .navigationTitle(L10n.app.openSessionControls)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.app.done) { dismiss() }
                        .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    @ViewBuilder
    private func streamingSections(
        pcName: String,
        line: String,
        dimTitle: String,
        mouseTitle: String?,
        connectionId: String
    ) -> some View {
        Section {
            SessionBarTitles(pcName: pcName, line: line, lineFont: DishFont.monoDetail, lineColor: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
        Section {
            if let mouseTitle, let openMouse {
                Button {
                    dismiss()
                    openMouse(connectionId)
                } label: {
                    Label(mouseTitle, systemImage: DishSymbol.mouse)
                }
                .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                .listRowBackground(EmptyView())
            }
            Button {
                dismiss()
                dim()
            } label: {
                Label(dimTitle, systemImage: "moon.fill")
            }
            .buttonStyle(DishCardActionStyle(emphasis: .tonal))
            .listRowBackground(EmptyView())
        }
    }

    @ViewBuilder
    private func problemSections(
        pcName: String,
        line: String,
        reconnectTitle: String,
        connectionId: String
    ) -> some View {
        Section {
            SessionBarTitles(pcName: pcName, line: line, lineFont: DishFont.detail, lineColor: DishTheme.error)
        }
        .listRowBackground(DishTheme.surface)
        Section {
            if let reconnectSession {
                Button {
                    dismiss()
                    reconnectSession(connectionId)
                } label: {
                    Label(reconnectTitle, systemImage: DishSymbol.rescan)
                }
                .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                .listRowBackground(EmptyView())
            } else if let reconnect {
                Button {
                    dismiss()
                    reconnect()
                } label: {
                    Label(reconnectTitle, systemImage: DishSymbol.rescan)
                }
                .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                .listRowBackground(EmptyView())
            }
        }
    }

    @ViewBuilder
    private func multiSections(_ multi: MultiSessionBarState) -> some View {
        Section {
            SessionBarTitles(pcName: multi.title, line: multi.line, lineFont: DishFont.monoDetail, lineColor: multi.lineColor)
            ForEach(multi.entries) { entry in
                HStack(spacing: DishSpace.s4) {
                    StatusMarkView(mark: entry.mark)
                    SessionBarTitles(pcName: entry.pcName, line: entry.line, lineFont: DishFont.monoDetail, lineColor: entry.lineColor)
                    Spacer(minLength: DishSpace.s2)
                    if let mouseTitle = entry.openMouseTitle, let openMouse {
                        Button(mouseTitle) {
                            dismiss()
                            openMouse(entry.id)
                        }
                        .buttonStyle(DishFixButtonStyle(tint: DishTheme.primary))
                    }
                    if let reconnectTitle = entry.reconnectTitle, let reconnectSession {
                        Button(reconnectTitle) {
                            dismiss()
                            reconnectSession(entry.id)
                        }
                        .buttonStyle(DishFixButtonStyle(tint: DishTheme.error))
                    }
                }
            }
        }
        .listRowBackground(DishTheme.surface)
        Section {
            if let reconnectAll = multi.reconnectAllTitle, let reconnect {
                Button {
                    dismiss()
                    reconnect()
                } label: {
                    Label(reconnectAll, systemImage: DishSymbol.rescan)
                }
                .buttonStyle(DishCardActionStyle(emphasis: .prominent))
                .listRowBackground(EmptyView())
            }
            Button {
                dismiss()
                dim()
            } label: {
                Label(multi.dimTitle, systemImage: "moon.fill")
            }
            .buttonStyle(DishCardActionStyle(emphasis: .tonal))
            .listRowBackground(EmptyView())
        }
    }
}
