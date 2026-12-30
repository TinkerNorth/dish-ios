// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The setup cover: the model's walk, one step at a time, under the system
/// toolbar's Back, title, step and Skip, and the sheets Pick your PC opens
/// over it, in a readable column on an iPad. Skip and Bind end the walk in
/// the model and lower the cover through the navigation, landing on
/// Controllers.
struct SetupCover: View {
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window

    var body: some View {
        let inputs = setupInputs(controllers: controllersStore.controllersFacts, connections: connectionsStore.connectionsFacts)
        let cover = setupCoverState(setup: controllersStore.setup, inputs: inputs, width: window.width, widthClass: window.widthClass)
        if let cover {
            NavigationStack(path: pathBinding(current: cover.navigationPath)) {
                stepChrome(
                    stepState: setupStepState(for: cover.rootStep, draft: cover.draft, inputs: inputs),
                    cover: cover
                )
                .navigationDestination(for: SetupStep.self) { pushedStep in
                    stepChrome(
                        stepState: setupStepState(for: pushedStep, draft: cover.draft, inputs: inputs),
                        cover: cover
                    )
                }
            }
            .sheet(item: navigation.setupSheet) { ShellSheet(sheet: $0) }
            .modifier(DirtyLeaveGuardModifier(host: .setup))
            .dimLayer()
        }
    }

    private func pathBinding(current: [SetupStep]) -> Binding<[SetupStep]> {
        Binding(
            get: { current },
            set: { next in
                if next.count < current.count {
                    controllersStore.setupBack()
                }
            }
        )
    }

    private func stepChrome(stepState: SetupStepState, cover: SetupCoverState) -> some View {
        step(stepState)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: cover.column)
            .frame(maxWidth: .infinity)
            .background(DishTheme.background)
            .modifier(SetupTitles(title: cover.chrome.title, subtitle: cover.chrome.subtitle))
            .toolbar { toolbar(cover.chrome) }
    }

    @ViewBuilder
    private func step(_ step: SetupStepState) -> some View {
        switch step {
        case let .welcome(state): WelcomeStep(state: state)
        case let .input(state): InputStep(state: state)
        case let .bluetoothPairing(state): BluetoothPairingStep(state: state)
        case let .localNetwork(state): LocalNetworkStep(state: state)
        case let .pickPC(state): PickPCStep(state: state)
        case let .review(state): ReviewStep(state: state, bind: bind)
        }
    }

    @ToolbarContentBuilder
    private func toolbar(_ chrome: SetupChromeState) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(chrome.skip, action: skip)
        }
    }

    private func skip() {
        controllersStore.setupSkip()
        navigation.send(.setupEnded(.skipped))
    }

    private func bind() {
        controllersStore.bindSetup()
        navigation.send(.setupEnded(.bound))
    }
}

/// The inline title and the step under it; the welcome has neither.
private struct SetupTitles: ViewModifier {
    let title: String?
    let subtitle: String?

    func body(content: Content) -> some View {
        if let title, let subtitle {
            content
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
                .navigationBarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}

#Preview("Welcome") {
    SetupCover()
        .dishStores(PreviewSetup.container(at: .welcome))
        .environment(PreviewSetup.navigation())
}

#Preview("Input") {
    SetupCover()
        .dishStores(PreviewSetup.container(at: .input))
        .environment(PreviewSetup.navigation())
}

#Preview("Local Network") {
    SetupCover()
        .dishStores(PreviewSetup.container(at: .localNetworkPrimer))
        .environment(PreviewSetup.navigation())
}

#Preview("Pick your PC") {
    SetupCover()
        .dishStores(PreviewSetup.container(at: .pickPC))
        .environment(PreviewSetup.navigation())
}

#Preview("Review") {
    SetupCover()
        .dishStores(PreviewSetup.container(at: .review))
        .environment(PreviewSetup.navigation())
}

#Preview("Welcome, iPad on its side", traits: .landscapeLeft) {
    SetupCover()
        .dishStores(PreviewSetup.container(at: .welcome))
        .environment(PreviewSetup.navigation())
        .environment(\.windowFacts, PreviewWindow.iPadOnItsSide)
}

#Preview("Input, iPad upright", traits: .portrait) {
    SetupCover()
        .dishStores(PreviewSetup.container(at: .input))
        .environment(PreviewSetup.navigation())
        .environment(\.windowFacts, PreviewWindow.iPadUpright)
}
