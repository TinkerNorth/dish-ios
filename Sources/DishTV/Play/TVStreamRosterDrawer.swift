// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// 380 pt right-side Apple TV drawer for Protocol 8 Active Viewers, Input Policy
/// controls, Panic Mute, and Host Display Switcher (`D-106`).
struct TVStreamRosterDrawer: View {
    let pcId: String
    let facts: MultiStreamFacts
    let onSwitchDisplay: @MainActor (String) -> Void
    let onUpdatePolicy: @MainActor (String, StreamInputPolicyDto) -> Void
    let onKickViewer: @MainActor (String) -> Void
    let onTogglePanicMute: @MainActor () -> Void
    var onLeaveSelfStream: (@MainActor () -> Void)?
    var onRefreshRoster: (@MainActor () -> Void)?
    let onClose: @MainActor () -> Void

    private let words = L10n.app

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            Text(words.streamRosterTitle)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            ScrollView {
                VStack(alignment: .leading, spacing: DishSpace.s5) {
                    if !facts.displays.isEmpty {
                        displaysGroup
                    }
                    rosterGroup
                    if let onLeaveSelfStream {
                        Button(words.leaveStreamAction, action: onLeaveSelfStream)
                            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                            .accessibilityIdentifier("tv.roster.leaveStream")
                    }
                    if facts.isAdmin {
                        Button(
                            facts.panicMuted ? words.unmuteGuestsAction : words.panicMuteGuestsAction,
                            action: onTogglePanicMute
                        )
                        .buttonStyle(TVActionButtonStyle(emphasis: facts.panicMuted ? .filled : .destructive, compact: true))
                        .accessibilityIdentifier("tv.roster.panicMute")
                    }
                }
                .padding(.vertical, DishSpace.s2)
            }
            Button(words.done, action: onClose)
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .accessibilityIdentifier("tv.roster.done")
        }
        .padding(DishSpace.s8)
        .frame(width: TVMetrics.drawerWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surfaceFloating)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .strokeBorder(DishTheme.outlineStrong, lineWidth: DishSize.contrastStroke)
        )
        .focusSection()
        .onAppear { onRefreshRoster?() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.streamRosterDrawer")
    }

    private var displaysGroup: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Text(words.displaysSectionTitle)
                .font(DishFont.eyebrow)
                .foregroundStyle(DishTheme.muted)
            let myDisplayId = facts.roster.first(where: \.isSelf)?.displayId
            ForEach(facts.displays) { display in
                let selected = display.id == myDisplayId
                Button { onSwitchDisplay(display.id) } label: {
                    HStack(spacing: DishSpace.s3) {
                        Text(display.name.isEmpty ? words.virtualDisplay : display.name)
                            .font(DishFont.subheadline)
                            .foregroundStyle(DishTheme.onSurface)
                        Spacer(minLength: DishSpace.s2)
                        if selected {
                            Image(systemName: DishSymbol.check)
                                .foregroundStyle(DishTheme.primary)
                        }
                    }
                }
                .buttonStyle(TVRowButtonStyle())
            }
        }
    }

    private var rosterGroup: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            ForEach(facts.roster) { entry in
                VStack(alignment: .leading, spacing: DishSpace.s3) {
                    HStack(spacing: DishSpace.s3) {
                        Text(entry.deviceName.isEmpty ? entry.deviceId : entry.deviceName)
                            .font(DishFont.subheadline.weight(.semibold))
                            .foregroundStyle(DishTheme.onSurface)
                        Spacer(minLength: DishSpace.s2)
                        Text(policyLabel(entry.inputPolicy, pending: entry.pendingApproval))
                            .font(DishFont.detail)
                            .foregroundStyle(DishTheme.muted)
                    }
                    if facts.isAdmin, !entry.isSelf {
                        HStack(spacing: DishSpace.s2) {
                            ForEach(StreamInputPolicyDto.allCases, id: \.self) { policy in
                                Button(policyLabel(policy, pending: false)) {
                                    onUpdatePolicy(entry.streamId, policy)
                                }
                                .buttonStyle(TVActionButtonStyle(
                                    emphasis: entry.inputPolicy == policy ? .filled : .subtle,
                                    compact: true
                                ))
                            }
                        }
                        Button(words.kickViewerAction) { onKickViewer(entry.streamId) }
                            .buttonStyle(TVActionButtonStyle(emphasis: .destructive, compact: true))
                    }
                }
                .padding(DishSpace.s4)
                .background(
                    RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                        .fill(DishTheme.surfaceDim)
                )
            }
        }
    }

    private func policyLabel(_ policy: StreamInputPolicyDto, pending: Bool) -> String {
        if pending {
            return words.inputPolicyPendingApproval
        }
        switch policy {
        case .interactive: return words.inputPolicyInteractive
        case .gamepadOnly: return words.inputPolicyGamepadOnly
        case .viewOnly: return words.inputPolicyViewOnly
        }
    }
}
