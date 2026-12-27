// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// What the 100% immediate-apply hardware `ControllerPage` does:
/// navigate to `EditBindingPage`, set per-controller feature switches & Light bar,
/// configure On-screen skin & PadArrange, tune dead zones & bench, rename, and forget offline pads.
struct ControllerActions {
    let openEditBinding: @MainActor (Page) -> Void
    let setFeature: @MainActor (SlotSwitch, Bool) -> Void
    let setLightbar: @MainActor (LightbarMode) -> Void
    let setTrackpads: @MainActor (TouchpadPick) -> Void
    let setPadSkin: @MainActor (PadSkin) -> Void
    let openArrange: @MainActor () -> Void
    let openDeadZones: @MainActor () -> Void
    let openBench: @MainActor () -> Void
    let rename: @MainActor (String) -> Void
    let forgetController: @MainActor () -> Void

    @MainActor static let preview = ControllerActions(
        openEditBinding: { _ in },
        setFeature: { _, _ in },
        setLightbar: { _ in },
        setTrackpads: { _ in },
        setPadSkin: { _ in },
        openArrange: {},
        openDeadZones: {},
        openBench: {},
        rename: { _ in },
        forgetController: {}
    )
}

/// Dedicated 100% Immediate-Apply Hardware Detail page (`Page.controller(id:)`, D-88):
/// zero Save/Apply button, zero draft footer, zero `N-14` leave guard.
struct ControllerPage: View {
    let id: String

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.windowFacts) private var window
    @State private var arranging = false

    var body: some View {
        ControllerPageBody(
            state: currentPageState,
            actions: pageActions,
            liveTelemetry: { ControllerLiveTelemetryObserver(slotId: id) }
        )
        .onAppear { model.pageAppeared(.controller) }
        .onDisappear { model.pageDisappeared(.controller) }
        .fullScreenCover(isPresented: $arranging) { arrangeCover }
    }

    private var currentPageState: ControllerPageState {
        controllerPageState(
            controllers: model.controllersFacts.controllers,
            apply: model.controllersFacts.apply,
            port: model.controllersFacts.port,
            forwarding: model.forwardingFacts,
            strings: model.controllerDbFacts.strings,
            onScreenPreferences: model.onScreenPadPreferences,
            id: id
        )
    }

    private var pageActions: ControllerActions {
        ControllerActions(
            openEditBinding: openEditBinding,
            setFeature: setFeature,
            setLightbar: setLightbar,
            setTrackpads: setTrackpads,
            setPadSkin: setPadSkin,
            openArrange: openArrange,
            openDeadZones: openDeadZones,
            openBench: openBench,
            rename: rename,
            forgetController: forgetController
        )
    }

    private var arrangeCover: some View {
        let orientation: PadArrangeOrientation = window.isCompactHeight ? .landscape : .upright
        let arrangeState = onScreenPadArrangeState(preferences: model.onScreenPadPreferences, orientation: orientation)
        return PadArrangeView(
            state: arrangeState,
            selectSkin: model.setPadSkin,
            updateCluster: { cluster, layout in updatePadCluster(arrangeState, cluster: cluster, layout: layout) },
            reset: { model.resetPadArrange(skin: arrangeState.skin, orientation: arrangeState.orientation) },
            done: closeArrange
        )
    }

    private func updatePadCluster(_ arrange: PadArrangeState, cluster: PadCluster, layout: PadClusterLayout) {
        model.updatePadCluster(
            skin: arrange.skin,
            orientation: arrange.orientation,
            cluster: cluster,
            offsetX: layout.offsetX,
            offsetY: layout.offsetY,
            scale: layout.scale,
            visible: layout.visible
        )
    }

    private func openEditBinding(_ page: Page) {
        let path = navigation.state.path(of: navigation.state.tab)
        if path.count >= 2,
           path.last == .controller(id: id),
           isGuardedEditBinding(path[path.count - 2], controllerId: id)
        {
            navigation.send(.pop)
            return
        }
        navigation.send(.push(page))
    }

    private func setFeature(_ feature: SlotSwitch, _ enabled: Bool) {
        model.setControllerFeature(slotId: id, feature, enabled: enabled)
    }

    private func setLightbar(_ mode: LightbarMode) {
        model.setControllerFeature(slotId: id, .lightbar, enabled: mode == .followGame)
    }

    private func setTrackpads(_ pick: TouchpadPick) {
        model.setTrackpadPick(slotId: id, pick)
    }

    private func setPadSkin(_ skin: PadSkin) {
        model.setPadSkin(skin)
    }

    private func openArrange() {
        arranging = true
    }

    private func closeArrange() {
        arranging = false
    }

    private func openDeadZones() {
        navigation.send(.push(.deadZones(id: id)))
    }

    private func openBench() {
        navigation.send(.push(.bench(id: id)))
    }

    private func rename(_ name: String) {
        model.setControllerName(name, for: id)
    }

    private func forgetController() {
        model.forgetController(slotId: id)
        navigation.send(.pop)
    }
}

struct ControllerPageBody<LiveTelemetry: View>: View {
    let state: ControllerPageState
    let actions: ControllerActions
    @ViewBuilder let liveTelemetry: () -> LiveTelemetry

    var body: some View {
        List {
            switch state.content {
            case let .pad(pad):
                ControllerPadSections(state: pad, actions: actions, liveTelemetry: liveTelemetry)
            case let .gone(message):
                ContentUnavailableView(state.title, systemImage: "gamecontroller", description: Text(message))
                    .listRowBackground(EmptyView())
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .readingColumn()
        .navigationTitle(state.title)
        .navigationSubtitle(state.subtitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension ControllerPageBody where LiveTelemetry == EmptyView {
    init(state: ControllerPageState, actions: ControllerActions) {
        self.init(state: state, actions: actions, liveTelemetry: { EmptyView() })
    }
}

/// Leaf observer scoping 1 Hz `diagnosticsFacts` telemetry strictly to `TELEMETRY`.
private struct ControllerLiveTelemetryObserver: View {
    let slotId: String

    @Environment(AppModel.self) private var model

    var body: some View {
        if let telemetry = telemetryState(
            forId: slotId,
            controllers: model.controllersFacts.controllers,
            readings: model.diagnosticsFacts.snapshot.pads
        ) {
            ControllerTelemetrySection(state: telemetry)
        }
    }
}

#Preview("DualSense, bound") {
    let features = SlotSwitch.allCases.map { ControllerFeatureFact(feature: $0, enabled: $0 != .lightbar) }
    let pad = ControllerFact(
        id: "pad",
        name: "DualSense",
        link: .usbC,
        batteryPercent: 84,
        destination: DestinationFact(name: "Living Room PC", health: .online),
        family: .dualSense,
        emulateAs: .dualSense,
        features: features
    )
    NavigationStack {
        ControllerPageBody(state: controllerPageState(controllers: [pad], id: "pad"), actions: .preview)
    }
}
