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

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var confirmForget = false

    private let words = L10n.app
    private let deadzoneSteps = [0, 5, 10, 15, 20, 25]

    package var body: some View {
        let controller = model.controllersFacts.controllers.first { $0.id == slotId }
        let pairedPcs = model.pairedConnectionsWithoutLatency
        let zones = model.controllersFacts.deadzones[slotId] ?? .defaults

        ScrollView {
            if let controller {
                VStack(alignment: .leading, spacing: DishSpace.s12) {
                    destinationSection(controller, pcs: pairedPcs)
                    emulationSection(controller)
                    if !controller.features.isEmpty {
                        featuresSection(controller)
                    }
                    deadzoneSection(zones)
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
        .navigationTitle(controller?.name ?? words.controller)
        .confirmationDialog(words.forgetControllerTitle, isPresented: $confirmForget, titleVisibility: .visible) {
            Button(words.forgetController, role: .destructive) {
                model.forgetController(slotId: slotId)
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
                    Button(action: { toggleDestination(pcId: pc.id, isBound: isBound) }) {
                        destinationRowLabel(pc: pc, isBound: isBound)
                    }
                    .buttonStyle(TVRowButtonStyle())
                }
                if controller.destination != nil {
                    Button(words.unbind) { model.unbind(slotId: slotId) }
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
                    Button(emulatedLabel(pad)) {
                        model.setEmulatedType(slotId: slotId, pad)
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
                Button(action: { model.setControllerFeature(slotId: slotId, item.feature, enabled: !item.enabled) }) {
                    featureRowLabel(item)
                }
                .buttonStyle(TVRowButtonStyle())
            }
        }
        .focusSection()
    }

    private func toggleDestination(pcId: String, isBound: Bool) {
        if isBound {
            model.unbind(slotId: slotId)
        } else {
            model.bind(slotId: slotId, to: pcId)
        }
    }

    private func destinationRowLabel(pc: ConnectionFact, isBound: Bool) -> some View {
        HStack {
            Text(pc.name.isEmpty ? pc.address : pc.name)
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
            Text(switchLabel(item.feature))
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Spacer(minLength: 0)
            Text(item.enabled ? words.capabilityActive : words.off)
                .font(DishFont.detail)
                .foregroundStyle(item.enabled ? DishTheme.primary : DishTheme.muted)
        }
    }

    private func deadzoneSection(_ zones: DeadzoneSetting) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s5) {
            TVSectionHeader(title: words.deadZones)
            HStack(spacing: DishSpace.s5) {
                Button {
                    let next = nextDeadzone(after: zones.stickPercent)
                    model.setStickDeadzone(percent: next, slotId: slotId)
                } label: {
                    Text([words.stickDeadZone, words.percent(zones.stickPercent)].joined(separator: lineSeparator))
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))

                Button {
                    let next = nextDeadzone(after: zones.triggerPercent)
                    model.setTriggerDeadzone(percent: next, slotId: slotId)
                } label: {
                    Text([words.triggerDeadZone, words.percent(zones.triggerPercent)].joined(separator: lineSeparator))
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))

                Button(words.resetToDefaults) {
                    model.resetDeadzones(slotId: slotId)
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

    private func nextDeadzone(after current: Int) -> Int {
        guard let idx = deadzoneSteps.firstIndex(where: { $0 >= current }) else { return 0 }
        return deadzoneSteps[(idx + 1) % deadzoneSteps.count]
    }

    private func emulatedLabel(_ pad: EmulatedPad) -> String {
        switch pad {
        case .xboxWireless: words.skinXbox
        case .dualShock4: words.skinPlayStation
        case .dualSense: words.skinDualSense
        case .dualSenseEdge: words.skinDualSense
        case .switchPro: words.skinSwitch
        }
    }

    private func switchLabel(_ feature: SlotSwitch) -> String {
        switch feature {
        case .motion: words.motionSectionTitle
        case .rumble: words.rumbleSectionTitle
        case .triggerEffects: words.adaptiveTriggers
        case .touchpad: words.clusterTouchpad
        case .lightbar: words.lightBarSectionTitle
        case .playerLeds: words.playerLeds
        }
    }
}
