// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import Foundation

/// The Add a PC by address sheet: unified host[:port] field (IPv4, DNS/mDNS,
/// bracketed IPv6) with bare-IPv6 guidance and collapsed Advanced UDP port.
struct AddByAddressSheetState: Equatable {
    let title: String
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
    /// The address Dish could not read, or the attempt's failure.
    let error: String?
    let cancel: String
    let done: String
}

/// `rejected` says the model refused the text as an address; `added` is
/// the PC the sheet sent for, whether the pool reaches for it now and why
/// its attempt failed when it did.
func addByAddressSheetState(
    draft: String,
    udpPortDraft: String = "",
    rejected: Bool,
    added: AddedByAddressFact?,
    words: L10n = .app
) -> AddByAddressSheetState {
    let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let validationError: String? = if rejected {
        addressValidationText(draft: typed, udpPortDraft: udpPortDraft, words: words)
    } else {
        nil
    }
    let failure = validationError ?? added?.failure.map { connectionFailureText($0, name: typed, words: words) }
    let reaching = added?.reaching ?? false
    let waiting = reaching && failure == nil
    return AddByAddressSheetState(
        title: words.addAPCByAddress,
        prompt: words.enterHostAddressPrompt,
        placeholder: words.addressExample,
        footnote: words.dishUsesPort(String(defaultSatelliteUdpPort)),
        advancedTitle: words.advanced,
        udpPortTitle: words.udpPort,
        udpPortPlaceholder: words.defaultPortPlaceholder,
        connect: words.connect,
        connectEnabled: !typed.isEmpty && !waiting,
        connecting: waiting,
        error: failure,
        cancel: words.cancel,
        done: words.done
    )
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
