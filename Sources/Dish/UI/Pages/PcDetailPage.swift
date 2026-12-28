// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// What a PC page's buttons do: Re-pair opens the sheet, Connect/Disconnect
/// move the session, Open mouse starts Protocol v5 pointer control, Forget
/// drops the PC and pops the page.
struct PcActions {
    let act: @MainActor (PcAction) -> Void
    let actScreen: @MainActor (PcScreenAction) -> Void
    let open: @MainActor (Page) -> Void
    let forget: @MainActor () -> Void
    var updateQuickSettings: @MainActor (@escaping (inout StreamQuickSettings) -> Void) -> Void = { _ in }
    var resetQuickSettings: @MainActor () -> Void = {}

    @MainActor static let preview = PcActions(act: { _ in }, actScreen: { _ in }, open: { _ in }, forget: {})
}

/// Connections › a paired PC (D2, D-69, D-70, D-75, D-91): unified Satellite + Moonlight
/// detail with Screen and sound, SlotMeterView, privacy-isolated elsewhere count,
/// Protocol v5 Open mouse, TOFU security state, receiver capabilities, and Forget dialog.
struct PcDetailPage: View {
    let id: String

    @Environment(AppModel.self) private var model
    @Environment(NavigationStore.self) private var navigation

    var body: some View {
        PcDetailPageBody(
            state: pcDetailPageState(
                paired: model.pairedConnectionsWithoutLatency,
                now: model.clockNow,
                controllers: model.controllersFacts.controllers,
                screen: model.screenPlayFacts,
                activePairing: model.activePairing(for: id),
                deviceName: model.preferencesFacts.deviceName,
                hasLearnedMac: model.pcHasLearnedMac(for: id),
                waking: model.isWakingPc(id),
                quickSettings: model.quickSettings(for: id),
                sparseQuickSettings: model.perPcSparseSettings(for: id),
                inheritedQuickSettings: model.globalStreamDefaults,
                displayMetrics: model.displayMetrics,
                capabilityGate: model.streamCapabilityGate(for: id),
                id: id
            ),
            actions: PcActions(
                act: act,
                actScreen: actScreen,
                open: openPage,
                forget: forget,
                updateQuickSettings: { model.updateQuickSettings(for: id, $0) },
                resetQuickSettings: { model.resetQuickSettings(for: id) }
            ),
            liveStatus: { pc in
                PcLiveOnlineStatusLabel(connectionId: pc.id, font: DishFont.headline, color: pc.status.lineColor)
            },
            liveTelemetry: { pc in
                PcLiveTelemetryObserver(connectionId: pc.id, backendName: pc.backendName)
            }
        )
        .onAppear { enterDetail() }
        .onDisappear { leaveDetail() }
    }

    private func enterDetail() {
        model.pageAppeared(.pcDetail)
        model.startScreenTargetsPolling(for: id)
    }

    private func leaveDetail() {
        model.pageDisappeared(.pcDetail)
        model.stopScreenTargetsPolling(for: id)
        model.clearPendingPlayTiles()
    }

    private func openPage(_ page: Page) {
        navigation.send(.push(page))
    }

    private func actScreen(_ action: PcScreenAction) {
        switch action {
        case let .playApp(appId, cardStaysInView):
            model.pressPlayAppTile(appId: appId, on: id, cardStaysInView: cardStaysInView)
        case let .closeApp(appId):
            model.closeScreenApp(appId, on: id)
        case let .forceCloseApp(appId):
            model.forceCloseScreenApp(appId, on: id)
        case let .setVideoTarget(target):
            model.setScreenVideoTarget(target, on: id)
        case .setSoundWithScreen:
            model.setScreenSoundWithPicture(on: id)
        case .setSoundHere:
            model.setScreenSoundHere(true, on: id)
        case .setSoundOff:
            model.setScreenSoundOff(on: id)
        }
    }

    private func act(_ action: PcAction) {
        switch action {
        case .editAddress: openEditAddress()
        case .copyAddress: copyAddress()
        case .repair: navigation.send(.openSheet(.pair(serverId: id)))
        case .cancelPairing: model.cancelPairing(id)
        case .connect: model.connect(id)
        case .reconnect: model.reconnect(id)
        case .cancel: model.disconnect(id)
        case .disconnect: model.disconnect(id)
        case .openMouse:
            model.openMouse(for: id)
            navigation.send(.openPlay(.mouse))
        case .wakePc:
            model.wakePc(id)
        case .sleepPc:
            model.sleepPc(id)
        }
    }

    private func copyAddress() {
        guard let address = model.connectionAddressInfo(id: id)?.address else { return }
        model.copyToPasteboard(address)
    }

    private func openEditAddress() {
        guard let info = model.connectionAddressInfo(id: id) else { return }
        let transport: CustomConnectionTransport = info.kind == .moonlight ? .moonlight : .satellite
        let prefill = CustomConnectionPrefill(
            transport: transport,
            address: info.address,
            udpPort: info.udpPort,
            editingConnectionId: id
        )
        navigation.send(.openSheet(.addByAddressPrefilled(prefill)))
    }

    /// The page pops before the PC goes, so it never reads gone.
    private func forget() {
        navigation.send(.pop)
        model.forget(id)
    }
}

struct PcDetailPageBody<LiveStatus: View, LiveTelemetry: View>: View {
    let state: PcDetailPageState
    let actions: PcActions
    @ViewBuilder let liveStatus: (PcDetailState) -> LiveStatus
    @ViewBuilder let liveTelemetry: (PcDetailState) -> LiveTelemetry

    var body: some View {
        List {
            switch state.content {
            case let .pc(pc):
                PcSections(state: pc, actions: actions, liveStatus: liveStatus, liveTelemetry: liveTelemetry)
            case let .gone(message):
                ContentUnavailableView(state.title, systemImage: satelliteSymbol, description: Text(message))
                    .listRowBackground(EmptyView())
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .readingColumn()
        .navigationTitle(state.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension PcDetailPageBody where LiveStatus == Text, LiveTelemetry == EmptyView {
    init(state: PcDetailPageState, actions: PcActions) {
        self.init(
            state: state,
            actions: actions,
            liveStatus: { pc in
                Text(pc.status.line).font(DishFont.headline).foregroundStyle(pc.status.lineColor)
            },
            liveTelemetry: { _ in EmptyView() }
        )
    }
}

private struct PcSections<LiveStatus: View, LiveTelemetry: View>: View {
    let state: PcDetailState
    let actions: PcActions
    @ViewBuilder let liveStatus: (PcDetailState) -> LiveStatus
    @ViewBuilder let liveTelemetry: (PcDetailState) -> LiveTelemetry

    @State private var forgetAsked = false
    @State private var advancedExpanded = false
    @State private var quickSettingsOpen = false

    var body: some View {
        Section {
            PcStatusCard(state: state.status, showsLiveLatency: state.showsLiveLatency) {
                liveStatus(state)
            }
        }
        .listRowBackground(DishTheme.surface)
        if let activePairing = state.activePairing {
            Section {
                PcActivePairingBanner(
                    state: activePairing,
                    showCode: { actions.act(.repair) },
                    cancel: { actions.act(.cancelPairing) }
                )
            }
            .listRowBackground(DishTheme.surface)
        }
        if let screenAndSound = state.screenAndSound {
            PcScreenSectionView(state: screenAndSound, act: actions.actScreen) { picture in
                PcLivePictureStatsObserver(pcId: state.id, fallback: picture.value)
            }
        }
        if let mouse = state.mouseAction {
            Section {
                PcMouseActionRow(state: mouse) { actions.act(.openMouse) }
            }
            .listRowBackground(DishTheme.surface)
        }
        if let power = state.power {
            Section {
                if let wakeTitle = power.wakeTitle {
                    RowButton { actions.act(.wakePc) } label: {
                        Label(wakeTitle, systemImage: DishSymbol.wake)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.primary)
                    }
                    .disabled(power.waking)
                }
                if let sleepTitle = power.sleepTitle {
                    RowButton { actions.act(.sleepPc) } label: {
                        Label(sleepTitle, systemImage: DishSymbol.sleep)
                            .font(DishFont.body)
                            .foregroundStyle(DishTheme.primary)
                    }
                }
            }
            .listRowBackground(DishTheme.surface)
        }
        Section {
            if let meter = state.carrying.slotMeter {
                SlotMeterView(state: meter)
                    .padding(.vertical, DishSpace.s2)
            }
            if let empty = state.carrying.empty {
                Text(empty).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
            ForEach(state.carrying.rows) { row in
                carriedRow(row)
            }
            if let elsewhere = state.carrying.elsewhereNote {
                Text(elsewhere).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
            if let bindTitle = state.carrying.bindTitle {
                bindControllerRow(title: bindTitle, candidates: state.carrying.bindCandidates)
            }
        } header: {
            SectionEyebrow(title: state.carrying.title, color: DishTheme.muted)
        }
        .listRowBackground(DishTheme.surface)
        liveTelemetry(state)
        if let carries = state.carries {
            Section {
                CarryColumnsView(sends: carries.sends, getsBack: carries.getsBack)
            } header: {
                SectionEyebrow(title: carries.title, color: DishTheme.muted)
            }
            .listRowBackground(DishTheme.surface)
        }
        if let security = state.security {
            Section {
                ErrorBanner(tone: security.tone, title: security.headline, detail: security.detail)
                    .listRowInsets(EdgeInsets())
            } header: {
                SectionEyebrow(title: security.title, color: DishTheme.muted)
            }
            .listRowBackground(EmptyView())
        }
        Section {
            RowButton { actions.open(state.advanced.libraryPage) } label: {
                HStack(spacing: DishSpace.s4) {
                    Label(state.advanced.libraryTitle, systemImage: DishSymbol.library)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.onSurface)
                    Spacer()
                    Image(systemName: DishSymbol.disclosure)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
            RowButton { quickSettingsOpen = true } label: {
                HStack(spacing: DishSpace.s4) {
                    Label(state.advanced.quickSettings.title, systemImage: DishSymbol.quality)
                        .font(DishFont.body)
                        .foregroundStyle(DishTheme.onSurface)
                    Spacer()
                    Image(systemName: DishSymbol.disclosure)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
            DisclosureGroup(state.advanced.title, isExpanded: $advancedExpanded) {
                Picker(state.advanced.quickSettings.protocolLabel, selection: protocolBinding) {
                    ForEach(state.advanced.quickSettings.protocols) { option in
                        Text(option.title).tag(option.value)
                    }
                }
                .foregroundStyle(DishTheme.onSurface)
            }
            .foregroundStyle(DishTheme.onSurface)
        }
        .listRowBackground(DishTheme.surface)
        .sheet(isPresented: $quickSettingsOpen) {
            StreamQuickSettingsSheet(
                state: state.advanced.quickSettings,
                update: actions.updateQuickSettings,
                reset: actions.resetQuickSettings,
                dismiss: { quickSettingsOpen = false }
            )
        }
        Section {
            ForEach(state.actions) { action in
                RowButton { actions.act(action.action) } label: {
                    actionRowLabel(action)
                }
            }
            RowButton(action: askForget) {
                Text(state.forget.button).font(DishFont.body).foregroundStyle(DishTheme.error)
            }
            .modifier(ForgetDialog(state: state.forget, isPresented: $forgetAsked, forget: actions.forget))
        }
        .listRowBackground(DishTheme.surface)
    }

    @ViewBuilder
    private func actionRowLabel(_ action: PcActionState) -> some View {
        if action.action == .disconnect, let note = state.disconnectNote {
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                Text(action.title).font(DishFont.body).foregroundStyle(DishTheme.primary)
                Text(note).font(DishFont.detail).foregroundStyle(DishTheme.muted)
            }
        } else {
            Text(action.title).font(DishFont.body).foregroundStyle(DishTheme.primary)
        }
    }

    private func carriedRow(_ row: CarriedControllerState) -> some View {
        RowButton { actions.open(row.editPage) } label: {
            HStack(spacing: DishSpace.s3) {
                Text(row.name).font(DishFont.body).foregroundStyle(DishTheme.onSurface)
                Spacer()
                Text(row.slot).font(DishFont.monoDetail).foregroundStyle(DishTheme.muted)
                Image(systemName: DishSymbol.disclosure)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
    }

    @ViewBuilder
    private func bindControllerRow(title: String, candidates: [BindableControllerOption]) -> some View {
        if candidates.count == 1, let only = candidates.first {
            RowButton { actions.open(only.page) } label: {
                Label(title, systemImage: DishSymbol.add)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.primary)
            }
        } else {
            Menu {
                ForEach(candidates) { option in
                    Button(option.name) { actions.open(option.page) }
                }
            } label: {
                Label(title, systemImage: DishSymbol.add)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func askForget() {
        forgetAsked = true
    }

    private var protocolBinding: Binding<HostProtocolKind?> {
        Binding(
            get: { state.advanced.quickSettings.current.preferredProtocol },
            set: { next in actions.updateQuickSettings { $0.preferredProtocol = next } }
        )
    }
}

private struct PcMouseActionRow: View {
    let state: PcMouseActionState
    let open: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Button(action: open) {
                Label(state.title, systemImage: DishSymbol.mouse)
            }
            .buttonStyle(DishCardActionStyle(emphasis: .tonal))
            .disabled(state.disabled)
            .accessibilityHint(Text(state.accessibilityHint))
            if let detail = state.detail {
                Text(detail)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
            }
        }
        .padding(.vertical, DishSpace.s2)
    }
}

/// Isolated 2 Hz leaf observer for `PcDetailPage`'s `Picture` figures row so
/// numeric stream telemetry ticks never invalidate `PcDetailPage`.
private struct PcLivePictureStatsObserver: View {
    let pcId: String
    let fallback: String

    @Environment(AppModel.self) private var model

    var body: some View {
        Text(pcLivePictureStatsText(stats: model.livePictureTelemetry(for: pcId), fallback: fallback))
            .font(DishFont.numeric)
            .foregroundStyle(DishTheme.muted)
    }
}

private struct PcActivePairingBanner: View {
    let state: PcActivePairingState
    let showCode: @MainActor () -> Void
    let cancel: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            HStack(alignment: .center, spacing: DishSpace.s6) {
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    Text(state.title)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.onSurface)
                    HStack(spacing: DishSpace.s3) {
                        if state.waiting {
                            ProgressView().controlSize(.small)
                        }
                        Text(state.status)
                            .font(DishFont.detail)
                            .foregroundStyle(state.statusColor)
                    }
                }
                Spacer(minLength: DishSpace.s4)
                Text(state.code)
                    .font(DishFont.clientPin)
                    .monospacedDigit()
                    .tracking(DishSize.clientPinTracking)
                    .foregroundStyle(DishTheme.primary)
                    .fixedSize()
                    .accessibilityIdentifier("pcDetail.activePairingPin")
            }
            HStack(spacing: DishSpace.s4) {
                Button(state.showCodeTitle, action: showCode)
                    .buttonStyle(DishCardActionStyle(emphasis: .tonal))
                Button(state.cancelTitle, action: cancel)
                    .buttonStyle(DishCardActionStyle(emphasis: .tonal))
            }
        }
        .padding(.vertical, DishSpace.s2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pcDetail.activePairingBanner")
    }
}

private struct PcStatusCard<LiveStatus: View>: View {
    let state: PcStatusState
    let showsLiveLatency: Bool
    @ViewBuilder let liveStatus: () -> LiveStatus

    var body: some View {
        HStack(spacing: DishSpace.s6) {
            RowGlyph(symbol: state.symbol)
            VStack(alignment: .leading, spacing: DishSpace.s1) {
                HStack(spacing: DishSpace.s3) {
                    StatusMarkView(mark: state.mark)
                    if showsLiveLatency {
                        liveStatus()
                    } else {
                        Text(state.line).font(DishFont.headline).foregroundStyle(state.lineColor)
                    }
                }
                Text(state.detail).font(DishFont.monoDetail).foregroundStyle(DishTheme.muted)
            }
        }
        .padding(.vertical, DishSpace.s4)
        .accessibilityElement(children: .combine)
    }
}
