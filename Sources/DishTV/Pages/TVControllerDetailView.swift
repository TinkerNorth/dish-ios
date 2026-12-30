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
        let state = tvControllerDetailState(slotId: slotId, facts: controllersStore.controllersFacts, words: words)
        let pairedPcs = connectionsStore.pairedConnectionsWithoutLatency

        ScrollView {
            if let controller = state.controller {
                VStack(alignment: .leading, spacing: DishSpace.s12) {
                    destinationSection(controller, pcs: pairedPcs)
                    emulationSection(controller)
                    if !controller.features.isEmpty {
                        featuresSection(controller)
                    }
                    deadzoneSection(state: state)
                    forgetSection(controller)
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

    private func destinationSection(_ controller: ControllerFact, pcs: [ConnectionFact]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.destination)
            if pcs.isEmpty {
                Text(words.pairAPCToBind)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            } else {
                ForEach(pcs) { pc in
                    let isBound = controller.destination?.id == pc.id
                    Button { toggleDestination(pcId: pc.id, isBound: isBound) } label: {
                        destinationRowLabel(pc: pc, isBound: isBound)
                    }
                    .buttonStyle(TVRowButtonStyle())
                }
                if controller.destination != nil {
                    Button(words.unbind) { controllersStore.unbind(slotId: slotId) }
                        .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                }
            }
        }
        .focusSection()
    }

    private func emulationSection(_ controller: ControllerFact) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.type)
            HStack(spacing: DishSpace.s4) {
                ForEach(EmulatedPad.allCases, id: \.self) { pad in
                    Button(tvEmulatedPadLabel(pad, words: words)) {
                        controllersStore.setEmulatedType(slotId: slotId, pad)
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: controller.emulateAs == pad ? .filled : .subtle, compact: true))
                }
            }
        }
        .focusSection()
    }

    private func featuresSection(_ controller: ControllerFact) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.functions)
            ForEach(controller.features, id: \.feature) { item in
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

    private func destinationRowLabel(pc: ConnectionFact, isBound: Bool) -> some View {
        HStack {
            Text(tvConnectionRowName(pc))
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Spacer(minLength: 0)
            if isBound {
                Image(systemName: DishSymbol.check)
                    .foregroundStyle(DishTheme.primary)
            }
        }
    }

    private func featureRowLabel(_ item: ControllerFeatureFact) -> some View {
        HStack {
            Text(tvSwitchLabel(item.feature, words: words))
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Spacer(minLength: 0)
            Text(item.enabled ? words.capabilityActive : words.off)
                .font(DishFont.detail)
                .foregroundStyle(tvToggleStatusColor(item.enabled))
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

    private func forgetSection(_ controller: ControllerFact) -> some View {
        Button(words.forgetController) { confirmForget = true }
            .buttonStyle(TVActionButtonStyle(emphasis: .destructive))
            .disabled(controller.id == onScreenSlotId)
    }
}
