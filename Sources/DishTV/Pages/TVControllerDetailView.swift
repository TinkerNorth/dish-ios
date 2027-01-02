// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Detailed configuration for a TV-attached controller (`D-97`): destination
/// binding (1–4 slots + phone co-op), `Emulate as` picker, per-controller
/// feature toggles (DualSense adaptive triggers/haptics/touchpad/lightbar/gyro),
/// stick/trigger dead zones, and `Forget controller`.
package struct TVControllerDetailView: View {
    let slotId: String

    @Environment(ControllersStore.self) private var controllersStore
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(\.dismiss) private var dismiss

    @State private var confirmForget = false

    private let words = L10n.app

    package var body: some View {
        let state = tvControllerDetailState(
            slotId: slotId,
            facts: controllersStore.controllersFacts,
            pcs: connectionsStore.pairedConnectionsWithoutLatency,
            words: words
        )

        ScrollView {
            if state.controller != nil {
                VStack(alignment: .leading, spacing: DishSpace.s12) {
                    destinationSection(state)
                    emulationSection(state.emulations)
                    if !state.features.isEmpty {
                        featuresSection(state.features)
                    }
                    deadzoneSection(state: state)
                    forgetSection(canForget: state.canForget)
                }
                .tvOverscanSafeArea()
            } else {
                TVEmptyStateCard(
                    symbol: DishSymbol.controls,
                    title: words.controller,
                    bodyText: words.controllerNotFound
                )
                .tvOverscanSafeArea()
            }
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(state.title)
        .confirmationDialog(words.forgetControllerTitle, isPresented: $confirmForget, titleVisibility: .visible) {
            Button(words.forgetController, role: .destructive) {
                controllersStore.forgetController(slotId: slotId)
                dismiss()
            }
            Button(words.cancel, role: .cancel) {}
        } message: {
            Text(words.forgetControllerMessage)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.controllerDetail")
    }

    private func destinationSection(_ state: TVControllerDetailState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.destination)
            if let noDestinationsText = state.noDestinationsText {
                Text(noDestinationsText)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            } else {
                ForEach(state.destinations) { destination in
                    Button { toggleDestination(pcId: destination.id, isBound: destination.isBound) } label: {
                        destinationRowLabel(destination)
                    }
                    .buttonStyle(TVRowButtonStyle())
                }
                if state.canUnbind {
                    Button(words.unbind) { controllersStore.unbind(slotId: slotId) }
                        .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                }
            }
        }
        .focusSection()
    }

    private func emulationSection(_ emulations: [TVControllerDetailState.Emulation]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.type)
            HStack(spacing: DishSpace.s4) {
                ForEach(emulations) { emulation in
                    Button(emulation.label) {
                        controllersStore.setEmulatedType(slotId: slotId, emulation.pad)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: emulation.selected ? .filled : .subtle, compact: true))
                }
            }
        }
        .focusSection()
    }

    private func featuresSection(_ features: [TVControllerDetailState.Feature]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.functions)
            ForEach(features) { item in
                Button { controllersStore.setControllerFeature(slotId: slotId, item.feature, enabled: !item.enabled) } label: {
                    featureRowLabel(item)
                }
                .buttonStyle(TVRowButtonStyle())
            }
        }
        .focusSection()
    }

    private func toggleDestination(pcId: String, isBound: Bool) {
        if isBound {
            controllersStore.unbind(slotId: slotId)
        } else {
            controllersStore.bind(slotId: slotId, to: pcId)
        }
    }

    private func destinationRowLabel(_ destination: TVControllerDetailState.Destination) -> some View {
        HStack {
            Text(destination.name)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Spacer(minLength: 0)
            if destination.isBound {
                Image(systemName: DishSymbol.check)
                    .foregroundStyle(DishTheme.primary)
            }
        }
    }

    private func featureRowLabel(_ item: TVControllerDetailState.Feature) -> some View {
        HStack {
            Text(item.label)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Spacer(minLength: 0)
            Text(item.statusText)
                .font(DishFont.detail)
                .foregroundStyle(item.statusColor)
        }
    }

    private func deadzoneSection(state: TVControllerDetailState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.deadZones)
            HStack(spacing: DishSpace.s5) {
                Button {
                    controllersStore.setStickDeadzone(percent: tvNextDeadzone(after: state.zones.stickPercent), slotId: slotId)
                } label: {
                    Text(state.stickButtonLabel)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))

                Button {
                    controllersStore.setTriggerDeadzone(percent: tvNextDeadzone(after: state.zones.triggerPercent), slotId: slotId)
                } label: {
                    Text(state.triggerButtonLabel)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))

                Button(words.resetToDefaults) {
                    controllersStore.resetDeadzones(slotId: slotId)
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
            }
        }
        .focusSection()
    }

    private func forgetSection(canForget: Bool) -> some View {
        Button(words.forgetController) { confirmForget = true }
            .buttonStyle(TVActionButtonStyle(emphasis: .destructive))
            .disabled(!canForget)
    }
}
