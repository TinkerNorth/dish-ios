// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

/// Injectable Wake-on-LAN sender seam keeping sockets out of pure coordinators.
package protocol WakePacketSending: Sendable {
    func wakeAndWait(
        macAddress: String,
        lastKnownIp: String?,
        isAwake: @escaping @Sendable () async -> Bool
    ) async -> Bool
}

package struct LiveWakePacketSender: WakePacketSending, Sendable {
    package init() {}

    package func wakeAndWait(
        macAddress: String,
        lastKnownIp: String?,
        isAwake: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        await WakeOnLan.wakeAndWait(macAddress: macAddress, lastKnownIp: lastKnownIp, isAwake: isAwake)
    }
}

/// Inert Wake-on-LAN sender for headless tests and previews; never opens sockets.
package struct InertWakePacketSender: WakePacketSending, Sendable {
    package init() {}

    package func wakeAndWait(
        macAddress _: String,
        lastKnownIp _: String?,
        isAwake _: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        false
    }
}

/// Zero-config Wake-on-LAN (`D-101`): builds canonical 102-byte magic packets
/// (6 × `0xFF` + 16 × 6-byte MAC) and broadcasts over UDP ports 9 and 7 to
/// both `255.255.255.255` and the PC's `/24` subnet broadcast address.
package enum WakeOnLan {
    package static let magicPacketBytes = 102
    package static let defaultPorts: [UInt16] = [9, 7]
    package static let wakeAndPlayTimeoutSeconds: TimeInterval = 35.0
    package static let wakePollIntervalNs: UInt64 = 1_000_000_000

    /// Builds a 102-byte Wake-on-LAN magic packet from any valid MAC format
    /// (`AA:BB:CC:DD:EE:FF`, `aa-bb-cc-dd-ee-ff`, or `aabbccddeeff`).
    package static func magicPacket(macAddress: String) -> Data? {
        guard let normalized = normalizeMacAddress(macAddress) else { return nil }
        let octets = normalized.split(separator: ":").compactMap { UInt8($0, radix: 16) }
        guard octets.count == 6 else { return nil }
        var packet = Data(capacity: magicPacketBytes)
        packet.append(contentsOf: repeatElement(UInt8(0xFF), count: 6))
        for _ in 0 ..< 16 {
            packet.append(contentsOf: octets)
        }
        return packet
    }

    /// Computes broadcast destination IPv4s (`255.255.255.255` + directed `/24`
    /// broadcast if `lastKnownIp` is an IPv4 literal).
    package static func broadcastTargets(lastKnownIp: String?) -> [String] {
        var targets = ["255.255.255.255"]
        if let ip = lastKnownIp {
            let parts = ip.split(separator: ".")
            if parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) {
                let subnet = "\(parts[0]).\(parts[1]).\(parts[2]).255"
                if !targets.contains(subnet) {
                    targets.append(subnet)
                }
            }
        }
        return targets
    }

    /// Sends the WoL magic packet on UDP ports 9 and 7 across all broadcast
    /// targets. Runs off the main actor; returns true if at least one datagram
    /// was accepted by the kernel.
    @discardableResult
    package static func send(macAddress: String, lastKnownIp: String? = nil) -> Bool {
        guard let packet = magicPacket(macAddress: macAddress) else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var broadcast: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, socklen_t(MemoryLayout<Int32>.size))
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var sentAny = false
        for ip in broadcastTargets(lastKnownIp: lastKnownIp) {
            for port in defaultPorts {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                guard ip.withCString({ Darwin.inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else { continue }
                let sent: Int = packet.withUnsafeBytes { raw in
                    withUnsafePointer(to: &addr) { addrPtr in
                        addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            Darwin.sendto(fd, raw.baseAddress, raw.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                if sent == packet.count {
                    sentAny = true
                }
            }
        }
        return sentAny
    }

    /// Sends WoL magic packets and polls `isAwake` for up to `timeoutSeconds`
    /// (default 35 s for D-101 Wake-and-Play), returning true as soon as the PC
    /// comes online.
    package static func wakeAndWait(
        macAddress: String,
        lastKnownIp: String? = nil,
        timeoutSeconds: TimeInterval = wakeAndPlayTimeoutSeconds,
        pollIntervalNs: UInt64 = wakePollIntervalNs,
        nowNs: @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        sendMagic: @Sendable (String, String?) -> Bool = { WakeOnLan.send(macAddress: $0, lastKnownIp: $1) },
        isAwake: @Sendable () async -> Bool
    ) async -> Bool {
        guard sendMagic(macAddress, lastKnownIp) else { return false }
        let deadlineNs = nowNs() &+ UInt64(max(timeoutSeconds, 0.1) * 1_000_000_000)
        var resendCounter = 0
        while !Task.isCancelled {
            if await isAwake() {
                return true
            }
            let now = nowNs()
            if now >= deadlineNs {
                return false
            }
            let remaining = deadlineNs - now
            try? await Task.sleep(nanoseconds: min(pollIntervalNs, remaining))
            if nowNs() >= deadlineNs {
                return false
            }
            resendCounter += 1
            if resendCounter % 5 == 0 {
                _ = sendMagic(macAddress, lastKnownIp)
            }
        }
        return false
    }
}
