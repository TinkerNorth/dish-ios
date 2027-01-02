// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// The card at the head of a PC's page: the glyph, how the link stands,
/// and the satellite's version, protocol and address.
struct PcStatusState: Equatable {
    let symbol: String
    let line: String
    /// The error colour while the line words a failure.
    let lineColor: Color
    let mark: StatusMark
    let detail: String
}

/// One controller the PC carries, on its index.
struct CarriedControllerState: Equatable, Identifiable {
    let id: String
    let name: String
    let slot: String
    let editPage: Page
}

/// One controller eligible to be bound to this PC from `PcDetailPage`.
struct BindableControllerOption: Equatable, Identifiable {
    let id: String
    let name: String
    let page: Page
}

/// CARRYING: adaptive slot meter, bound controllers owned by this device,
/// privacy-isolated elsewhere count, `+ Bind a controller` candidates, or empty hint.
struct CarryingState: Equatable {
    let title: String
    let slotMeter: SlotMeterState?
    let elsewhereNote: String?
    let rows: [CarriedControllerState]
    /// Nil while something is bound.
    let empty: String?
    /// `+ Bind a controller` action title when at least one controller can bind to this PC.
    let bindTitle: String?
    let bindCandidates: [BindableControllerOption]
}

/// Compact live connection telemetry rendered by an isolated 1 Hz leaf on `PcDetailPage`.
struct PcTelemetryRowState: Equatable, Identifiable {
    let id: String
    let label: String
    let value: String
}

struct PcTelemetryState: Equatable {
    let title: String
    let rows: [PcTelemetryRowState]
}

/// WHAT CARRIES: each way, from the satellite's capabilities.
struct PcCarriesState: Equatable {
    let title: String
    let sends: CarryColumn
    let getsBack: CarryColumn
}

/// Security / TOFU trust state on a Satellite PC's detail page.
struct PcSecurityState: Equatable {
    let title: String
    let tone: MessageTone
    let headline: String
    let detail: String
}

/// Open mouse control row on a Satellite PC's detail page (P5, P17, P25, P27).
struct PcMouseActionState: Equatable {
    let title: String
    let detail: String?
    let disabled: Bool
    let accessibilityHint: String
}

/// Active Path B pairing code banner rendered inline on `PcDetailPage`
/// (including iPad split view) while pairing is in flight for this PC.
struct PcActivePairingState: Equatable {
    let title: String
    let code: String
    let status: String
    let statusColor: Color
    let waiting: Bool
    let showCodeTitle: String
    let cancelTitle: String
}

/// The page's actions besides Forget.
enum PcAction: Equatable {
    case editAddress
    case copyAddress
    case repair
    case cancelPairing
    case connect
    /// A PC that stopped responding: its session closes and opens again.
    case reconnect
    /// A PC being reached for: the reach stops.
    case cancel
    case disconnect
    case openMouse
    case wakePc, cancelWake, sleepPc
}

struct PcActionState: Equatable, Identifiable {
    let action: PcAction
    let title: String

    var id: PcAction {
        action
    }
}

/// Forget This PC, and the dialog that asks first.
struct ForgetPcState: Equatable {
    let button: String
    let title: String
    let message: String
    let confirm: String
    let cancel: String
}

/// A paired PC's page (D2, D-69, D-70, D-75, D-91, D-98, D-101) unified for Satellite and Moonlight.
struct PcDetailState: Equatable {
    let id: String
    let backendName: String?
    let status: PcStatusState
    /// Inline 4-digit Path B code banner while pairing is active for this PC.
    let activePairing: PcActivePairingState?
    /// True when online with no failure notice so `PcStatusCard` reads 1 Hz RTT directly.
    let showsLiveLatency: Bool
    /// D-91 `Screen and sound` section (Satellite PCs only).
    let screenAndSound: PcScreenSectionState?
    let mouseAction: PcMouseActionState?
    let power: PcPowerState?
    let advanced: PcAdvancedState
    let carrying: CarryingState
    /// Nil until the satellite was probed (or for Moonlight hosts).
    let carries: PcCarriesState?
    /// TOFU security state for Satellite PCs.
    let security: PcSecurityState?
    /// Muted note beside `Disconnect` when a Cast TV is showing this PC's screen.
    let disconnectNote: String?
    let actions: [PcActionState]
    let forget: ForgetPcState
}

enum PcDetailContent: Equatable {
    case pc(PcDetailState)
    /// The PC was forgotten while its page was open.
    case gone(message: String)
}

struct PcDetailPageState: Equatable {
    let title: String
    let content: PcDetailContent
}

/// The whole, for a test or a preview that holds one.
func pcDetailPageState(
    facts: ShellFacts,
    screen: HomePlayCardsFacts = HomePlayCardsFacts(),
    id: String,
    words: L10n = .app
) -> PcDetailPageState {
    pcDetailPageState(connections: facts.connectionsFacts, controllers: facts.controllers, screen: screen, id: id, words: words)
}

/// `controllers` name the pads the PC carries; `connections.now` words its last sighting.
func pcDetailPageState(
    connections: ConnectionsFacts,
    controllers: [ControllerFact],
    screen: HomePlayCardsFacts = HomePlayCardsFacts(),
    id: String,
    words: L10n = .app
) -> PcDetailPageState {
    pcDetailPageState(paired: connections.paired, now: connections.now, controllers: controllers, screen: screen, id: id, words: words)
}

/// Narrow overload taking only paired PCs and the minute clock so `PcDetailPage`
/// never subscribes to discovery, scanning, or reachability slices.
func pcDetailPageState(
    paired: [ConnectionFact],
    now: Date,
    controllers: [ControllerFact],
    screen: HomePlayCardsFacts = HomePlayCardsFacts(),
    activePairing: OpenPairing? = nil,
    deviceName: String = "",
    hasLearnedMac: Bool = false,
    waking: Bool = false,
    hasDualProtocolPeer: Bool = false,
    quickSettings: StreamQuickSettings = .defaults,
    sparseQuickSettings: SparseStreamSettings = .empty,
    inheritedQuickSettings: StreamQuickSettings = .defaults,
    displayMetrics: ScreenDisplayMetrics = ScreenDisplayMetrics(),
    capabilityGate: StreamCapabilityGate? = nil,
    id: String,
    words: L10n = .app
) -> PcDetailPageState {
    guard let pc = paired.first(where: { $0.id == id }) else {
        return PcDetailPageState(title: pageTitle(.pcDetail(id: id), words: words), content: .gone(message: words.pcNoLongerRemembered))
    }
    let screenFact = screen.pcs.first { $0.id == id }
    let pairingBanner = pcActivePairingState(activePairing, serverId: id, deviceName: deviceName, words: words)
    let resolvedGate = capabilityGate
        ?? screenFact.map { StreamCapabilityGate.resolve(display: displayMetrics, hostScreen: $0.hostScreenCapabilities) }
    let options = PcDetailOptions(
        hasLearnedMac: hasLearnedMac,
        waking: waking,
        hasDualProtocolPeer: hasDualProtocolPeer,
        quickSettings: quickSettings,
        sparseQuickSettings: sparseQuickSettings,
        inheritedQuickSettings: inheritedQuickSettings,
        displayMetrics: displayMetrics,
        capabilityGate: resolvedGate
    )
    return PcDetailPageState(
        title: connectionTitle(pc),
        content: .pc(pcDetailState(
            pc,
            controllers: controllers,
            screen: screenFact,
            activePairing: pairingBanner,
            options: options,
            now: now,
            words: words
        ))
    )
}

private func pcActivePairingState(
    _ pairing: OpenPairing?,
    serverId: String,
    deviceName: String,
    words: L10n
) -> PcActivePairingState? {
    guard let pairing, pairing.server.id == serverId,
          let request = pairRequestState(
              pairing.attempt,
              name: serverTitle(pairing.server),
              deviceName: deviceName,
              timeoutMs: pairing.requestTimeoutMs,
              words: words
          ) else { return nil }
    return PcActivePairingState(
        title: request.title,
        code: request.code,
        status: request.status,
        statusColor: request.statusColor,
        waiting: request.waiting,
        showCodeTitle: words.showCode,
        cancelTitle: words.cancel
    )
}

private func pcDetailState(
    _ pc: ConnectionFact,
    controllers: [ControllerFact],
    screen: PcScreenFact?,
    activePairing: PcActivePairingState?,
    options: PcDetailOptions,
    now: Date,
    words: L10n
) -> PcDetailState {
    let castInfo = castTargetInfo(for: screen)
    let disconnectNote = castInfo.map { words.theScreenStaysOn($0.name) }
    let forgetCastTarget = castInfo.flatMap { $0.sentBySelf ? $0.name : nil }
    let powerState = pcPowerState(pc: pc, hasLearnedMac: options.hasLearnedMac, waking: options.waking, words: words)
    let advancedState = PcAdvancedState(
        title: words.advanced,
        libraryTitle: words.libraryTitle,
        libraryPage: .gameLibrary(pcId: pc.id),
        showProtocolPicker: options.hasDualProtocolPeer,
        quickSettings: streamQuickSettingsState(
            current: options.quickSettings,
            display: options.displayMetrics,
            capabilities: options.capabilityGate,
            sparseOverrides: options.sparseQuickSettings,
            inherited: options.inheritedQuickSettings,
            isSatellite: pc.kind == .satellite,
            words: words
        )
    )
    return PcDetailState(
        id: pc.id,
        backendName: pc.backendName,
        status: PcStatusState(
            symbol: connectionSymbol(pc.kind),
            line: statusLine(pc, now: now, words: words),
            lineColor: connectionLineColor(pc),
            mark: connectionMark(pc),
            detail: statusDetail(pc, words: words)
        ),
        activePairing: activePairing,
        showsLiveLatency: pcShowsLiveLatency(pc),
        screenAndSound: pcScreenSectionState(pc: pc, screen: screen, words: words),
        mouseAction: pcMouseAction(pc, words: words),
        power: powerState,
        advanced: advancedState,
        carrying: carrying(pc, controllers: controllers, words: words),
        carries: pc.features.map { carries($0, protocolVersion: pc.protocolVersion, words: words) },
        security: pcSecurity(pc, words: words),
        disconnectNote: disconnectNote,
        actions: pcActions(pc, words: words),
        forget: forgetState(bound: pc.boundControllerIds.count, castTargetSentBySelf: forgetCastTarget, words: words)
    )
}

private func pcMouseAction(_ pc: ConnectionFact, words: L10n) -> PcMouseActionState? {
    guard pc.kind == .satellite else { return nil }
    let reason = pcOpenMouseDisabledReason(pc, words: words)
    return PcMouseActionState(
        title: words.openMouse,
        detail: reason ?? words.pointerReady,
        disabled: reason != nil,
        accessibilityHint: reason.map { words.disabledReasonHint(connectionTitle(pc), $0) } ?? ""
    )
}

private func pcSecurity(_ pc: ConnectionFact, words: L10n) -> PcSecurityState? {
    guard pc.kind == .satellite else { return nil }
    if pc.notice == .identityChanged {
        return PcSecurityState(
            title: words.securityTrustSection,
            tone: .error,
            headline: words.identityChanged,
            detail: words.tofuMismatchDetail
        )
    }
    return PcSecurityState(
        title: words.securityTrustSection,
        tone: .info,
        headline: words.tofuPinnedTitle,
        detail: words.tofuPinnedDetail
    )
}

/// Why the last attempt failed, else "Online · 4 ms", that the PC stopped
/// responding, that it is being reached for, when it was last seen, or
/// that it wants a PIN; the pads it carries have their own section.
private func statusLine(_ pc: ConnectionFact, now: Date, words: L10n) -> String {
    guard pc.notice == nil, !pc.backendUnavailable else { return connectionLine(pc, now: now, words: words) }
    switch pc.state {
    case let .online(latencyMs, _): return [words.online, words.latency(latencyMs)].joined(separator: lineSeparator)
    case .unsteady: return words.stoppedResponding
    case .connecting: return words.connecting
    case .offline: return connectionLine(pc, now: now, words: words)
    case .needsPairing:
        switch pc.record {
        case .refused: return dotted(words.setupNeedsPairing, words.thePcForgotThisDevice)
        case .unpaired: return words.notPairedYet
        case .paired: return words.setupNeedsPairing
        }
    }
}

/// "Satellite 2.5.0 · Protocol 5 · 192.168.1.24" or "Moonlight host · 192.168.1.24".
private func statusDetail(_ pc: ConnectionFact, words: L10n) -> String {
    if pc.kind == .moonlight {
        return [words.moonlightHost, pc.address].joined(separator: lineSeparator)
    }
    let version = [pc.satelliteVersion.map(words.satelliteVersion)].compactMap(\.self)
    let protocolVersion = [pc.protocolVersion.map(words.protocolVersion)].compactMap(\.self)
    let backend = [pc.backendName].compactMap(\.self)
    return (version + protocolVersion + backend + [pc.address]).joined(separator: lineSeparator)
}

/// Maps live 1 Hz host diagnostics into compact telemetry rows for `PcDetailPage`;
/// returns nil while the connection has no live session.
func pcLiveTelemetryState(
    host: HostDiagnostics?,
    backendName: String?,
    locale: Locale = .current,
    words: L10n = .app
) -> PcTelemetryState? {
    guard let host else { return nil }
    if let moonlight = host.moonlight {
        guard moonlight.phase == .streaming else { return nil }
        var rows: [PcTelemetryRowState] = []
        if let rtt = moonlight.controlRoundTripMs {
            rows.append(PcTelemetryRowState(id: "rtt", label: words.controlRoundTrip, value: words.latency(Int(clamping: rtt))))
        }
        if let app = moonlight.appName, !app.isEmpty {
            rows.append(PcTelemetryRowState(id: "app", label: words.runningApp, value: app))
        }
        guard !rows.isEmpty else { return nil }
        return PcTelemetryState(title: words.telemetry, rows: rows)
    }
    guard host.facts.live else { return nil }
    var rows: [PcTelemetryRowState] = []
    rows.append(PcTelemetryRowState(
        id: "rtt",
        label: words.roundTrip,
        value: roundTripText(host.facts.latency, locale: locale, words: words)
    ))
    rows.append(PcTelemetryRowState(id: "proto", label: words.protocolKey, value: protocolText(host.facts, words: words)))
    if let backendValue = pcTelemetryBackendValue(facts: host.facts, backendName: backendName, words: words) {
        rows.append(PcTelemetryRowState(id: "backend", label: words.virtualControllers, value: backendValue))
    }
    rows.append(PcTelemetryRowState(id: "sent", label: words.sent, value: countText(host.counters.sent, locale: locale)))
    rows.append(PcTelemetryRowState(id: "recv", label: words.received, value: countText(host.counters.received, locale: locale)))
    if host.counters.dropped > 0 {
        rows.append(PcTelemetryRowState(id: "drop", label: words.dropped, value: countText(host.counters.dropped, locale: locale)))
    }
    return PcTelemetryState(title: words.telemetry, rows: rows)
}

private func pcTelemetryBackendValue(facts: HostSessionFacts, backendName: String?, words: L10n) -> String? {
    let unavailable = isSatelliteBackendUnavailable(
        capabilitiesBackendAvailable: facts.capabilitiesBackendAvailable,
        ackBackendAvailable: facts.backendAvailable,
        ackActiveControllers: facts.activeControllers
    )
    let named = backendName.flatMap { $0.isEmpty ? nil : $0 }
    if unavailable {
        return named.map { dotted($0, words.unavailable) } ?? words.unavailable
    }
    return named
}

/// Each bound controller by the name its row carries, on its index; dynamically
/// capped by `pc.maxControllers` (up to 16 on Satellite, 4 on Moonlight) and
/// showing privacy-isolated `otherSlots` ("Y used elsewhere"), plus `+ Bind a controller`.
private func carrying(_ pc: ConnectionFact, controllers: [ControllerFact], words: L10n) -> CarryingState {
    let rows = pc.boundControllerIds.enumerated().map { index, slotId in
        CarriedControllerState(
            id: slotId,
            name: carriedName(slotId, controllers: controllers, words: words),
            slot: words.slot(index + 1),
            editPage: .editBinding(controllerId: slotId, preselectedPcId: nil)
        )
    }
    let limit = max(pc.maxControllers, 1)
    let elsewhere = max(0, pc.otherSlots)
    let totalUsed = rows.count + elsewhere
    let headerCount = elsewhere > 0
        ? words.slotsBreakdown(totalUsed, limit, rows.count, elsewhere)
        : words.countOf(rows.count, limit)
    let title = [words.carrying, headerCount].joined(separator: lineSeparator)
    let hasRoom = totalUsed < limit
    let canBindHere = pc.state != .needsPairing && hasRoom
    let candidates: [BindableControllerOption] = canBindHere
        ? controllers
        .filter { $0.supported && $0.connected && !pc.boundControllerIds.contains($0.id) }
        .map { controller in
            BindableControllerOption(
                id: controller.id,
                name: controllerCardName(controller, words: words),
                page: .editBinding(controllerId: controller.id, preselectedPcId: pc.id)
            )
        }
        : []
    return CarryingState(
        title: title,
        slotMeter: pcSlotMeter(pc, words: words),
        elsewhereNote: elsewhere > 0 ? words.usedElsewhere(elsewhere) : nil,
        rows: rows,
        empty: rows.isEmpty && elsewhere == 0 ? words.nothingBoundYet : nil,
        bindTitle: candidates.isEmpty ? nil : words.bindAController,
        bindCandidates: candidates
    )
}

private func carriedName(_ slotId: String, controllers: [ControllerFact], words: L10n) -> String {
    guard let controller = controllers.first(where: { $0.id == slotId }) else { return words.controller }
    return controllerName(controller, words: words)
}

/// Buttons, sticks, the touchpad and the battery always go; motion while
/// the satellite's motion backend is up; back buttons on protocol 4+.
/// Rumble, trigger effects and light bar come back while feedback is up;
/// iOS never routes controller microphone or speaker.
private func carries(_ features: SatelliteFeaturesFact, protocolVersion: Int?, words: L10n) -> PcCarriesState {
    let speaksV4 = protocolVersion.map { $0 >= 4 } ?? true
    return PcCarriesState(
        title: words.whatCarries,
        sends: CarryColumn(title: words.sendsToPC, rows: [
            carryRow(words.buttonsSticks, carried: true),
            carryRow(words.setupMotion, carried: features.motion),
            carryRow(words.carriesTouchpad, carried: true),
            carryRow(words.extendedButtons, carried: speaksV4),
            carryRow(words.carriesBattery, carried: true)
        ]),
        getsBack: CarryColumn(title: words.getsBack, rows: [
            carryRow(words.carriesRumble, carried: features.rumble),
            carryRow(words.triggerEffects, carried: features.rumble),
            carryRow(words.lightBar, carried: features.rumble),
            carryRow(words.carriesSpeaker, carried: false)
        ])
    )
}
