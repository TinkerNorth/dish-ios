// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Layer-3 non-`@Observable` coordinator owning the Setup Cover wizard state
/// machine, Local Network primer observation, Bluetooth pairing baseline detection,
/// and review-step binding handoff.
@MainActor
package final class SetupWizardCoordinator {
    let setupSource = StateSource<SetupState?>(initial: nil)

    private let onboarding: OnboardingPreferenceStore
    private let localNetwork: any LocalNetworkAccess
    private let pads: ControllerStack
    private let network: NetworkStack
    private var bluetoothBaselineIds: Set<String>?
    private var hooks = Hooks()

    struct Hooks {
        var onSyncDiscovery: (@MainActor () -> Void)?
        var onAdoptOnScreen: (@MainActor (SetupDraft) -> Void)?
        var onSetEmulatedType: (@MainActor (String, EmulatedPad) -> Void)?
        var onBind: (@MainActor (String, String) -> Void)?
        var onCustomHostResolvedId: (@MainActor () -> String?)?
        var onClearPendingCustomSetup: (@MainActor () -> Void)?
    }

    package init(
        onboarding: OnboardingPreferenceStore,
        localNetwork: any LocalNetworkAccess,
        pads: ControllerStack,
        network: NetworkStack
    ) {
        self.onboarding = onboarding
        self.localNetwork = localNetwork
        self.pads = pads
        self.network = network
    }

    func wire(_ configure: (inout Hooks) -> Void) {
        configure(&hooks)
    }

    var setup: SetupState? {
        setupSource.state
    }

    var isOnDestinationStep: Bool {
        setup?.step == .localNetworkPrimer || setup?.step == .pickPC
    }

    func startSetup(_ start: SetupStart) {
        let opened = setup ?? SetupState(start: start)
        apply(.begin(at: start), to: opened)
        hooks.onSyncDiscovery?()
    }

    func endSetup() {
        bluetoothBaselineIds = nil
        hooks.onClearPendingCustomSetup?()
        setupSource.setState(nil)
        hooks.onSyncDiscovery?()
    }

    func advanceFromCustomConnection(id: String, kind: ConnectionKind) {
        hooks.onClearPendingCustomSetup?()
        guard isOnDestinationStep else { return }
        switch kind {
        case .satellite, .bluetooth: pickSetupDestination(.satellite(id: id))
        case .moonlight: pickSetupDestination(.moonlightHost(id: id))
        }
    }

    func setupNext() {
        applyToWalk(.next)
    }

    func setupBack() {
        applyToWalk(.back)
    }

    func setupSkip() {
        applyToWalk(.skip)
    }

    func pickSetupInput(_ kind: InputKind) {
        applyToWalk(.pickInput(kind))
    }

    func answerLocalNetwork(allowed: Bool) {
        applyToWalk(.localNetworkAnswered(allowed: allowed))
    }

    func pickSetupDestination(_ pick: DestinationPick) {
        applyToWalk(.pickDestination(pick))
    }

    func setSetupEmulateAs(_ pad: EmulatedPad) {
        applyToWalk(.setEmulateAs(pad))
    }

    func setSetupMotion(_ on: Bool) {
        applyToWalk(.setMotion(on))
    }

    func bindSetup() {
        applyToWalk(.bind)
    }

    func checkBluetoothControllerAttached() {
        guard setup?.step == .bluetoothPairing, let baseline = bluetoothBaselineIds,
              let newPad = pads.slots.first(where: { $0.link == .bluetooth && !baseline.contains($0.id) }) else { return }
        bluetoothBaselineIds = nil
        pickSetupInput(.detectedPad(id: newPad.id, family: newPad.family.emulatedPad))
    }

    private func applyToWalk(_ event: SetupEvent) {
        guard let walk = setup else { return }
        apply(event, to: walk)
    }

    private func apply(_ event: SetupEvent, to walk: SetupState) {
        let previousStep = walk.step
        let step = reduceSetup(walk, event, localNetwork: localNetwork.status)
        setupSource.setState(step.state)
        syncBluetoothListener(previousStep: previousStep, currentStep: step.state.step)
        step.effects.forEach(run)
        hooks.onSyncDiscovery?()
    }

    private func syncBluetoothListener(previousStep: SetupStep, currentStep: SetupStep) {
        if currentStep == .bluetoothPairing, previousStep != .bluetoothPairing {
            bluetoothBaselineIds = Set(pads.slots.filter { $0.link == .bluetooth }.map(\.id))
        } else if currentStep != .bluetoothPairing {
            bluetoothBaselineIds = nil
        }
    }

    private func run(_ effect: SetupEffect) {
        switch effect {
        case .askLocalNetwork: askLocalNetwork()
        case .scan: scanAfterPrimer()
        case let .bind(draft):
            hooks.onAdoptOnScreen?(draft)
            bindDraft(draft)
        case .ended: break
        }
    }

    private func askLocalNetwork() {
        onboarding.markLocalNetworkPrimed()
        localNetwork.ask()
        network.wifi.autoReconnectAll()
        awaitLocalNetworkAnswer()
        hooks.onSyncDiscovery?()
    }

    private func scanAfterPrimer() {
        onboarding.markLocalNetworkPrimed()
        localNetwork.scan()
        network.moonlight.startDiscovery()
        hooks.onSyncDiscovery?()
    }

    private func awaitLocalNetworkAnswer() {
        withObservationTracking {
            _ = localNetwork.status
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.localNetworkAnswered() }
        }
    }

    private func localNetworkAnswered() {
        switch localNetwork.status {
        case .unknown: awaitLocalNetworkAnswer()
        case .allowed: answerLocalNetwork(allowed: true)
        case .denied: answerLocalNetwork(allowed: false)
        }
    }

    private func bindDraft(_ draft: SetupDraft) {
        guard let slotId = draftSlotId(draft.input), let connectionId = draftConnectionId(draft.destination) else { return }
        hooks.onSetEmulatedType?(slotId, draft.emulateAs)
        pads.switches.set(.motion, draft.motion, for: slotId)
        hooks.onBind?(slotId, connectionId)
    }

    private func draftSlotId(_ input: InputKind?) -> String? {
        switch input {
        case let .detectedPad(id, _): id
        case .onScreen: onScreenSlotId
        case .wired, .bluetooth, nil: nil
        }
    }

    private func draftConnectionId(_ destination: DestinationPick?) -> String? {
        switch destination {
        case let .satellite(id): id
        case let .moonlightHost(id): id
        case .byAddress: hooks.onCustomHostResolvedId?()
        case nil: nil
        }
    }
}
