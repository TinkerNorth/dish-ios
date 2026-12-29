// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Protocol 8 Active Viewers & Host Displays sheet (Admin Roster + Input Policy
/// controls + Panic Mute + Display Switcher).
struct StreamRosterSheet: View {
    let state: StreamRosterSheetState
    let switchDisplay: @MainActor (String) -> Void
    let updatePolicy: @MainActor (String, StreamInputPolicyDto) -> Void
    let kickViewer: @MainActor (String) -> Void
    let togglePanicMute: @MainActor () -> Void
    var leaveSelfStream: (@MainActor () -> Void)?
    var onRefresh: (@MainActor () -> Void)?
    var isLiveOverlay = false
    let dismiss: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            List {
                if !state.displays.isEmpty {
                    displaysSection
                }
                rosterSection
                if let leaveSelfStream {
                    Section {
                        RowButton(action: leaveSelfStream) {
                            Text(state.leaveStreamTitle)
                                .font(DishFont.body)
                                .foregroundStyle(DishTheme.error)
                        }
                    }
                    .listRowBackground(DishTheme.surface)
                }
                if state.isAdmin {
                    panicSection
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DishTheme.background)
            .navigationTitle(state.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(state.doneTitle, action: dismiss)
                }
            }
        }
        .preferredColorScheme(isLiveOverlay ? .dark : nil)
        .onAppear { onRefresh?() }
        .presentationDetents([.medium, .large])
    }

    private var displaysSection: some View {
        Section {
            ForEach(state.displays) { display in
                RowButton { switchDisplay(display.id) } label: {
                    HStack(spacing: DishSpace.s4) {
                        VStack(alignment: .leading, spacing: DishSpace.s1) {
                            Text(display.title)
                                .font(DishFont.body)
                                .foregroundStyle(DishTheme.onSurface)
                            Text(display.detail)
                                .font(DishFont.detail)
                                .foregroundStyle(DishTheme.muted)
                        }
                        Spacer()
                        if display.selected {
                            Image(systemName: DishSymbol.check)
                                .font(DishFont.headline)
                                .foregroundStyle(DishTheme.primary)
                        }
                    }
                }
            }
        } header: {
            SectionEyebrow(title: state.displaysTitle, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }

    private var rosterSection: some View {
        Section {
            ForEach(state.rows) { row in
                rosterRow(row)
            }
        } header: {
            SectionEyebrow(title: state.title, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
    }

    private func rosterRow(_ row: StreamRosterRowState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            HStack(spacing: DishSpace.s3) {
                VStack(alignment: .leading, spacing: DishSpace.s1) {
                    Text(row.deviceName)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.onSurface)
                    if !row.displayLabel.isEmpty {
                        Text(row.displayLabel)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                    }
                }
                Spacer()
                Chip(text: row.policyLabel, tone: row.policyBadgeTone)
            }
            if row.canEdit {
                HStack(spacing: DishSpace.s3) {
                    Menu {
                        ForEach(state.policyOptions) { option in
                            Button(option.title) { updatePolicy(row.id, option.value) }
                        }
                    } label: {
                        Text(row.policyLabel)
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.primary)
                    }
                    Spacer()
                    Button(row.kickTitle) { kickViewer(row.id) }
                        .buttonStyle(DishFixButtonStyle(tint: DishTheme.error))
                }
            }
        }
        .padding(.vertical, DishSpace.s1)
    }

    private var panicSection: some View {
        Section {
            RowButton(action: togglePanicMute) {
                Text(state.panicActionTitle)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.error)
            }
        }
        .listRowBackground(DishTheme.surface)
    }
}
