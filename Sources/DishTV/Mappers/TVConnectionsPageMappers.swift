// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Pure derived view state for `TVConnectionsView`.
package struct TVConnectionsPageState {
    package enum NetworkCard: Equatable {
        /// Dish has not asked for the local network yet.
        case primer
        case denied
    }

    package struct PairedRow: Identifiable {
        package let id: String
        package let name: String
        package let statusColor: Color
        package let summary: String
    }

    package struct FoundRow: Identifiable {
        package let id: String
        package let name: String
        package let detail: String
        package let actionTitle: String
    }

    package let networkCard: NetworkCard?
    package let showsPaired: Bool
    package let paired: [PairedRow]
    package let found: [FoundRow]
    package let scanning: Bool
    package let scanTitle: String
    package let foundDetail: String?
    /// What the found section says instead of rows.
    package let noFoundText: String?
}

package func tvConnectionsPageState(
    facts: ConnectionsFacts,
    deduplicated: [DeduplicatedHost],
    words: L10n = .app
) -> TVConnectionsPageState {
    let found = tvDeduplicatedFoundConnections(found: facts.found, deduplicated: deduplicated)
    let networkCard: TVConnectionsPageState.NetworkCard? = if !facts.localNetworkPrimed {
        .primer
    } else if facts.localNetwork == .denied {
        .denied
    } else {
        nil
    }
    let noFoundText: String? = if found.isEmpty {
        facts.scanning ? words.lookingForPCsOnYourNetwork : words.noNewPCsFound
    } else {
        nil
    }
    return TVConnectionsPageState(
        networkCard: networkCard,
        showsPaired: !facts.paired.isEmpty,
        paired: facts.paired.map { tvPairedConnectionRow($0, words: words) },
        found: found.map { tvFoundConnectionRow($0, words: words) },
        scanning: facts.scanning,
        scanTitle: facts.scanning ? words.searching : words.scanAgain,
        foundDetail: facts.scanning ? words.searching : nil,
        noFoundText: noFoundText
    )
}

private func tvPairedConnectionRow(_ pc: ConnectionFact, words: L10n) -> TVConnectionsPageState.PairedRow {
    let status = tvConnectionStatus(pc, words: words)
    return TVConnectionsPageState.PairedRow(
        id: pc.id,
        name: tvConnectionRowName(pc),
        statusColor: status.color,
        summary: [status.text, tvConnectionDetail(pc, words: words)].joined(separator: lineSeparator)
    )
}

private func tvFoundConnectionRow(_ pc: ConnectionFact, words: L10n) -> TVConnectionsPageState.FoundRow {
    let baseDetail = tvConnectionDetail(pc, words: words)
    let detail: String = if case .offline = pc.state {
        [words.offline, baseDetail].joined(separator: lineSeparator)
    } else {
        baseDetail
    }
    return TVConnectionsPageState.FoundRow(
        id: pc.id,
        name: tvConnectionRowName(pc),
        detail: detail,
        actionTitle: pc.activePairingPin != nil ? words.showCode : words.pair
    )
}

/// Pure helpers for `TVConnectionsView`, `TVControllerDetailView` and `TVAddPcSheet`.
package func tvDeduplicatedFoundConnections(
    found: [ConnectionFact],
    deduplicated: [DeduplicatedHost]
) -> [ConnectionFact] {
    let allowedIds = Set(deduplicated.map(\.id))
    let coveredIps = Set(deduplicated.map(\.ip))
    return found.filter { allowedIds.contains($0.id) || !coveredIps.contains($0.address) }
}

package func tvConnectionRowName(_ pc: ConnectionFact) -> String {
    pc.name.isEmpty ? pc.address : pc.name
}

package func tvAddPcValidationError(_ raw: String, words: L10n = .app) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard case let .invalid(reason) = parseHostAddress(trimmed) else { return nil }
    switch reason {
    case .unbracketedIPv6: return words.ipv6BracketsRequired
    case .invalidPort, .invalidUdpPort: return words.invalidPort
    case .empty, .invalidHost: return words.invalidAddress
    }
}

package func tvCanSubmitAddPc(probing: Bool, address: String) -> Bool {
    !probing && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}
