// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation

/// Transport chosen inside the unified `Custom connection` sheet (D-83).
enum CustomConnectionTransport: String, Equatable, CaseIterable, Identifiable {
    case auto
    case satellite
    case moonlight

    var id: Self {
        self
    }
}

struct CustomTransportOption: Equatable, Identifiable {
    let transport: CustomConnectionTransport
    let title: String

    var id: CustomConnectionTransport {
        transport
    }
}

/// The unified `Custom connection` sheet supporting both Satellite and Moonlight host
/// over single `host[:port]` input (IPv4, DNS/mDNS, bracketed IPv6), with collapsed
/// Advanced UDP port for Satellite.
struct AddByAddressSheetState: Equatable {
    let title: String
    let transportLabel: String
    let transport: CustomConnectionTransport
    let transportOptions: [CustomTransportOption]
    let showsTransportPicker: Bool
    let showsUdpAdvanced: Bool
    let prompt: String
    let placeholder: String
    let footnote: String
    let advancedTitle: String
    let udpPortTitle: String
    let udpPortPlaceholder: String
    let connect: String
    let connectEnabled: Bool
    /// The spinner while the PC is being reached for.
    let connecting: Bool
    /// True once an already-paired or PIN-free custom connection completed and the sheet should dismiss.
    let completed: Bool
    /// The address Dish could not read, or the attempt's failure.
    let error: String?
    let cancel: String
    let done: String
}

/// What `Edit address` opens the sheet with: the saved address of the
/// connection `id`, on the transport that connection is of.
func editAddressPrefill(id: String, info: ConnectionAddressInfo) -> CustomConnectionPrefill {
    CustomConnectionPrefill(
        transport: info.kind == .moonlight ? .moonlight : .satellite,
        address: info.address,
        udpPort: info.udpPort,
        editingConnectionId: id
    )
}

/// `rejected` says the model refused the text as an address; `added` / `addedMoonlight`
/// reflect the live probe state and any attempt failure.
func addByAddressSheetState(
    transport: CustomConnectionTransport = .auto,
    draft: String,
    udpPortDraft: String = "",
    rejected: Bool,
    added: AddedByAddressFact?,
    addedMoonlight: AddedMoonlightByAddressFact? = nil,
    isEditing: Bool = false,
    words: L10n = .app
) -> AddByAddressSheetState {
    let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let checksUdp = transport == .satellite || transport == .auto
    let outcome = isEditing
        ? AddressAttemptOutcome(
            waiting: false,
            completed: false,
            error: rejected ? addressValidationText(draft: typed, udpPortDraft: checksUdp ? udpPortDraft : "", words: words) :
                nil
        )
        : addressAttemptOutcome(
            transport: transport,
            typed: typed,
            udpPortDraft: udpPortDraft,
            rejected: rejected,
            added: added,
            addedMoonlight: addedMoonlight,
            words: words
        )
    let defaultPort = transport == .moonlight ? String(MoonlightProtocol.httpPort) : String(defaultSatelliteClientPort)
    return AddByAddressSheetState(
        title: isEditing ? words.editAddress : words.customConnection,
        transportLabel: words.connectionType,
        transport: transport,
        transportOptions: [
            CustomTransportOption(transport: .auto, title: words.moonlightAuto),
            CustomTransportOption(transport: .satellite, title: words.setupSatellite),
            CustomTransportOption(transport: .moonlight, title: words.moonlightHost)
        ],
        showsTransportPicker: !isEditing,
        showsUdpAdvanced: checksUdp,
        prompt: words.enterHostAddressPrompt,
        placeholder: words.addressExample,
        footnote: words.dishUsesPort(defaultPort),
        advancedTitle: words.advanced,
        udpPortTitle: words.udpPort,
        udpPortPlaceholder: words.defaultPortPlaceholder,
        connect: isEditing ? words.saveAddress : words.connect,
        connectEnabled: !typed.isEmpty && !outcome.waiting,
        connecting: outcome.waiting,
        completed: outcome.completed,
        error: outcome.error,
        cancel: words.cancel,
        done: words.done
    )
}

private struct AddressAttemptOutcome {
    let waiting: Bool
    let completed: Bool
    let error: String?
}

private func addressAttemptOutcome(
    transport: CustomConnectionTransport,
    typed: String,
    udpPortDraft: String,
    rejected: Bool,
    added: AddedByAddressFact?,
    addedMoonlight: AddedMoonlightByAddressFact?,
    words: L10n
) -> AddressAttemptOutcome {
    let validationError: String? = rejected
        ? addressValidationText(draft: typed, udpPortDraft: transport == .satellite ? udpPortDraft : "", words: words)
        : nil
    let resolved = resolveTransportAttempt(
        transport: transport,
        typed: typed,
        added: added,
        addedMoonlight: addedMoonlight,
        words: words
    )
    let failure = validationError ?? resolved.failure
    let waiting = resolved.reaching && failure == nil
    let completed = !rejected && failure == nil && !waiting && resolved.completed
    return AddressAttemptOutcome(waiting: waiting, completed: completed, error: failure)
}

private func resolveTransportAttempt(
    transport: CustomConnectionTransport,
    typed: String,
    added: AddedByAddressFact?,
    addedMoonlight: AddedMoonlightByAddressFact?,
    words: L10n
) -> (failure: String?, reaching: Bool, completed: Bool) {
    let satFail = added?.failure.map { connectionFailureText($0, name: typed, words: words) }
    let mlFail = addedMoonlight?.notAnswered == true ? words.noMoonlightHostAnsweredAt(addedMoonlight?.address ?? typed) : nil
    switch transport {
    case .auto:
        return (
            satFail ?? mlFail,
            (added?.reaching ?? false) || (addedMoonlight?.connecting ?? false),
            (added?.completed ?? false) || (addedMoonlight?.completed ?? false)
        )
    case .satellite:
        return (satFail, added?.reaching ?? false, added?.completed ?? false)
    case .moonlight:
        return (mlFail, addedMoonlight?.connecting ?? false, addedMoonlight?.completed ?? false)
    }
}

private func addressValidationText(draft: String, udpPortDraft: String, words: L10n) -> String {
    switch parseHostAddress(draft, udpPortText: udpPortDraft) {
    case .invalid(.unbracketedIPv6): words.ipv6BracketsRequired
    case .invalid(.invalidPort), .invalid(.invalidUdpPort): words.invalidPort
    case .invalid(.empty), .invalid(.invalidHost), .valid: words.invalidAddress
    }
}

/// Every failure the pool can report, worded for the person; `name` is the
/// PC's name or address.
func connectionFailureText(_ failure: ConnectionFailure, name: String, words: L10n = .app) -> String {
    switch failure {
    case .identityChanged: words.identityChanged
    case .protocolMismatch: words.differentSatelliteVersion(name)
    case .dishUpdateRequired: words.dishUpdateRequired
    case .satelliteUpdateRequired: words.satelliteUpdateRequired
    case .approvalDeclined: words.operatorDeclined
    case .approvalTimedOut: words.codeExpired
    case .pairingWindowClosed: words.pairingWindowClosedFailure
    case let .pairingRateLimited(seconds):
        seconds > 0 ? words.pairingRateLimitedFailureWait(seconds) : words.pairingRateLimitedFailureMoment
    case .repairNeeded: words.repairNeeded
    case .unreachable: words.couldNotReach(name)
    case .noSharedKey: words.setupNeedsPairing
    case .sessionRefused, .badSessionMaterial, .sessionLinkFailed: words.linkWouldNotOpen
    case .controllerNotApplied: words.pcRefusedTheController
    case .noServersFound: words.noPCsFoundYet
    case .localNetworkDenied: words.cantSeeYourNetwork
    case .pairingRejected: words.pinNotAccepted(name)
    case .dataPathBlocked: words.noDataGetsThrough(name)
    case .sessionReplaced: words.anotherDeviceTookOver(name)
    case .serverBusy: words.pcIsBusy
    case .satelliteStopped: words.satelliteStopped
    case .disconnectedOnPC: words.disconnectedOnPC
    }
}
