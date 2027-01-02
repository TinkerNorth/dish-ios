// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Normalized candidate PC endpoint discovered from mDNS (`_satellite._udp`,
/// `_punktfunk._udp`, `_nvstream._tcp`) or manual host probe (D-98).
package struct DiscoveredHostCandidate: Equatable, Sendable {
    package let id: String
    package let name: String
    package let ip: String
    package let macAddress: String?
    package let protocolKind: HostProtocolKind
    package let softwareKind: HostSoftwareKind
    package let paired: Bool
    package let preferredOverride: HostProtocolKind?

    package init(
        id: String,
        name: String,
        ip: String,
        macAddress: String? = nil,
        protocolKind: HostProtocolKind,
        softwareKind: HostSoftwareKind,
        paired: Bool = false,
        preferredOverride: HostProtocolKind? = nil
    ) {
        self.id = id
        self.name = name
        self.ip = ip
        self.macAddress = macAddress
        self.protocolKind = protocolKind
        self.softwareKind = softwareKind
        self.paired = paired
        self.preferredOverride = preferredOverride
    }
}

/// Deduplicated PC record merging Satellite, Punktfunk, and Moonlight/Apollo/
/// Vibepollo/Sunshine/Wolf advertisements for the same physical machine into
/// ONE PC card with an active protocol and quiet `Advanced › Protocol` choices.
package struct DeduplicatedHost: Equatable, Sendable, Identifiable {
    package let id: String
    package let name: String
    package let ip: String
    package let normalizedMac: String?
    package let activeProtocol: HostProtocolKind
    package let activeSoftware: HostSoftwareKind
    package let activeId: String
    package let availableProtocols: [HostProtocolKind]
    package let candidates: [DiscoveredHostCandidate]
    package let isPaired: Bool

    package init(
        id: String,
        name: String,
        ip: String,
        normalizedMac: String?,
        activeProtocol: HostProtocolKind,
        activeSoftware: HostSoftwareKind,
        activeId: String,
        availableProtocols: [HostProtocolKind],
        candidates: [DiscoveredHostCandidate],
        isPaired: Bool
    ) {
        self.id = id
        self.name = name
        self.ip = ip
        self.normalizedMac = normalizedMac
        self.activeProtocol = activeProtocol
        self.activeSoftware = activeSoftware
        self.activeId = activeId
        self.availableProtocols = availableProtocols
        self.candidates = candidates
        self.isPaired = isPaired
    }
}

/// Normalizes a MAC address (`AA:BB:CC:DD:EE:FF`, `aa-bb-cc-dd-ee-ff`, or
/// `aabbccddeeff`) into uppercase colon-separated `AA:BB:CC:DD:EE:FF`.
/// Rejects mixed separators, trailing garbage, all-zero, and broadcast MACs.
package func normalizeMacAddress(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let macPattern = #/^(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$|^(?:[0-9A-Fa-f]{2}-){5}[0-9A-Fa-f]{2}$|^[0-9A-Fa-f]{12}$/#
    guard trimmed.wholeMatch(of: macPattern) != nil else { return nil }
    let hex = trimmed.uppercased().filter(\.isHexDigit)
    guard hex != "000000000000", hex != "FFFFFFFFFFFF" else { return nil }
    var parts: [String] = []
    parts.reserveCapacity(6)
    var idx = hex.startIndex
    for _ in 0 ..< 6 {
        let next = hex.index(idx, offsetBy: 2)
        parts.append(String(hex[idx ..< next]))
        idx = next
    }
    return parts.joined(separator: ":")
}

/// Pure LAN IPv4 / normalized MAC host deduplication reducer (D-98).
///
/// Groups multi-protocol advertisements belonging to the same PC (matching on
/// normalized MAC when present, or matching LAN IPv4 address) into a single
/// `DeduplicatedHost`, picking the active protocol by:
/// 1. Explicit per-PC user override (`preferredOverride`)
/// 2. Already-paired protocol
/// 3. Satellite > Punktfunk > Apollo/Vibepollo > Sunshine/Wolf/GameStream.
package func deduplicateDiscoveredHosts(_ candidates: [DiscoveredHostCandidate]) -> [DeduplicatedHost] {
    var groups: [[DiscoveredHostCandidate]] = []
    for candidate in candidates {
        let normMac = normalizeMacAddress(candidate.macAddress)
        let normIp = candidate.ip.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let idx = groups.firstIndex(where: { groupMatches($0, ip: normIp, mac: normMac) }) {
            groups[idx].append(candidate)
        } else {
            groups.append([candidate])
        }
    }
    return groups.compactMap(buildDeduplicatedHost)
}

private func groupMatches(_ group: [DiscoveredHostCandidate], ip: String, mac: String?) -> Bool {
    for member in group {
        if let mac, let memberMac = normalizeMacAddress(member.macAddress), mac == memberMac {
            return true
        }
        let memberIp = member.ip.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !ip.isEmpty, !memberIp.isEmpty, ip == memberIp {
            return true
        }
    }
    return false
}

private func buildDeduplicatedHost(_ group: [DiscoveredHostCandidate]) -> DeduplicatedHost? {
    guard !group.isEmpty else { return nil }
    let overrideProto = group.compactMap(\.preferredOverride).first
    let sorted = group.sorted { lhs, rhs in
        candidateRank(lhs, override: overrideProto) < candidateRank(rhs, override: overrideProto)
    }
    guard let winner = sorted.first else { return nil }
    let mac = group.compactMap { normalizeMacAddress($0.macAddress) }.first
    let bestName = group.first(where: { !$0.name.isEmpty && $0.name != $0.ip })?.name ?? winner.name
    var seenProtos: Set<HostProtocolKind> = []
    var protos: [HostProtocolKind] = []
    for item in sorted where seenProtos.insert(item.protocolKind).inserted {
        protos.append(item.protocolKind)
    }
    return DeduplicatedHost(
        id: winner.id,
        name: bestName.isEmpty ? winner.ip : bestName,
        ip: winner.ip,
        normalizedMac: mac,
        activeProtocol: winner.protocolKind,
        activeSoftware: winner.softwareKind,
        activeId: winner.id,
        availableProtocols: protos,
        candidates: sorted,
        isPaired: group.contains(where: \.paired)
    )
}

private func candidateRank(_ candidate: DiscoveredHostCandidate, override: HostProtocolKind?) -> (Int, Int, Int, Int) {
    let overrideScore = (override != nil && candidate.protocolKind == override) ? 0 : 1
    let pairedScore = candidate.paired ? 0 : 1
    let protoScore = candidate.protocolKind.defaultPriority
    let softwareScore = switch candidate.softwareKind {
    case .satellite: 0
    case .punktfunk: 1
    case .apollo: 2
    case .vibepollo: 3
    case .sunshine: 4
    case .wolf: 5
    case .gamestream: 6
    }
    return (overrideScore, pairedScore, protoScore, softwareScore)
}
