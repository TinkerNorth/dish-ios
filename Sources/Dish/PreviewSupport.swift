// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// The windows the previews are drawn in, as the scene's reader would see
/// them: a preview names the device it stands for, whatever the canvas is.
enum PreviewWindow {
    static let phoneOnItsSide = WindowFacts(width: .compact, height: .compact, shape: .landscape)
    static let iPadOnItsSide = WindowFacts(width: .regular, height: .regular, shape: .landscape)
    static let iPadUpright = WindowFacts(width: .regular, height: .regular, shape: .portrait)
}

/// What the setup previews are drawn over: the boards' pads and PCs, and a
/// model walked to a step. Previews only; the app builds its own in the scene.
@MainActor
enum PreviewSetup {
    static let nothingSeen = SetupInputs(detectedPads: [], found: [], scanning: false, localNetwork: .unknown)

    /// The previews' own defaults, so a preview never writes the app's.
    private static let defaults = UserDefaults.isolated(suite: "com.tinkernorth.dish.ios.previews")

    /// A container with no walk and the stores' defaults.
    static func emptyContainer() -> AppContainer {
        AppContainer(
            defaults: defaults,
            keyStore: InMemoryKeyStore(),
            pins: CertPins(file: nil),
            networkOptions: .isolated,
            tips: PreviewTipStore(),
            controllerSource: InertControllerSource()
        )
    }

    @MainActor
    private final class PreviewTipStore: TipStore {
        func products() async throws -> [TipProduct] {
            []
        }

        func purchase(_: TipTier) async throws -> TipPurchase {
            .cancelled
        }

        func restore() async throws -> Bool {
            false
        }
    }

    static let padsAndPCs = SetupInputs(
        detectedPads: [
            SetupPadInput(id: "pad-1", name: "DualSense", link: .usbC, batteryPercent: 84, family: .dualSense)
        ],
        found: [
            SetupPCInput(id: "lr", name: "Living Room PC", address: "192.168.1.24", kind: .satellite, paired: true),
            SetupPCInput(id: "office", name: "Office PC", address: "192.168.1.31", kind: .satellite, paired: false)
        ],
        scanning: true,
        localNetwork: .allowed
    )

    static let refused = SetupInputs(detectedPads: [], found: [], scanning: false, localNetwork: .denied)

    /// A Lightning iPhone with nothing seen, for the note under the choices.
    static let lightning = SetupInputs(detectedPads: [], found: [], scanning: false, localNetwork: .unknown, port: .lightning)

    static let reviewDraft = SetupDraft(
        input: .detectedPad(id: "pad-1", family: .dualSense),
        destination: .satellite(id: "lr"),
        emulateAs: .dualSense,
        motion: true
    )

    /// A navigation whose setup hooks do nothing.
    static func navigation() -> NavigationStore {
        let onboarding = OnboardingPreferenceStore(defaults: defaults)
        return NavigationStore(onboarding: onboarding, startSetup: ignoreEntry, endSetup: ignoreEnd)
    }

    /// A navigation on the tabs, the welcome seen, so a shell preview opens
    /// on Controllers.
    static func tabsNavigation() -> NavigationStore {
        let onboarding = OnboardingPreferenceStore(defaults: defaults)
        onboarding.markWelcomeComplete()
        return NavigationStore(onboarding: onboarding, startSetup: ignoreEntry, endSetup: ignoreEnd)
    }

    private static func ignoreEntry(_ entry: SetupEntry) {}

    private static func ignoreEnd() {}

    /// A container whose walk stands on `step`, reached through its intents.
    static func container(at step: SetupStep) -> AppContainer {
        let container = emptyContainer()
        container.controllersStore.startSetup(start(for: step))
        events(to: step).forEach { $0(container.controllersStore) }
        return container
    }

    private static func start(for step: SetupStep) -> SetupStart {
        switch step {
        case .welcome: .welcome
        case .input, .bluetoothPairing, .localNetworkPrimer, .pickPC, .review: .input
        }
    }

    private static func events(to step: SetupStep) -> [(ControllersStore) -> Void] {
        switch step {
        case .welcome, .input: []
        case .bluetoothPairing: [pickBluetooth]
        case .localNetworkPrimer: [pickWired]
        case .pickPC: [pickWired, allow]
        case .review: [pickWired, addByAddress]
        }
    }

    private static func pickBluetooth(_ store: ControllersStore) {
        store.pickSetupInput(.bluetooth)
    }

    private static func pickWired(_ store: ControllersStore) {
        store.pickSetupInput(.wired)
    }

    private static func allow(_ store: ControllersStore) {
        store.answerLocalNetwork(allowed: true)
    }

    private static func addByAddress(_ store: ControllersStore) {
        store.pickSetupDestination(.satellite(id: "lr"))
    }
}
