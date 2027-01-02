// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Network
import Synchronization
import XCTest
@testable import DishEngine

/// The Bonjour browse's promise beyond what it found: the address it hands
/// back is the IPv4 one even when the host also answers over IPv6. The round
/// trip stands up a dual-stack host on this Mac's mDNS daemon and resolves it
/// through `BonjourScan`; a Mac whose daemon never confirms it skips.
final class BonjourScanTests: XCTestCase {

    func testTheResolvingConnectionAsksForIPv4Only() {
        let params = BonjourScan.resolveParameters()
        let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options
        XCTAssertEqual(ip?.version, .v4)
    }

    func testIpv4ExtractsRawOctetsAndDropsIpv6AndUnresolvedNames() throws {
        let ipv4 = try XCTUnwrap(IPv4Address("192.168.1.42"))
        XCTAssertEqual(BonjourScan.ipv4(from: .hostPort(host: .ipv4(ipv4), port: 9876)), "192.168.1.42")
        let ipv6 = try XCTUnwrap(IPv6Address("fe80::1"))
        XCTAssertNil(BonjourScan.ipv4(from: .hostPort(host: .ipv6(ipv6), port: 9876)))
        XCTAssertNil(BonjourScan.ipv4(from: .hostPort(host: .name("desk.local", nil), port: 9876)))
        XCTAssertNil(BonjourScan.ipv4(from: nil))
    }

    func testResolveServiceEndpointRegistersBeforeAnyCompletionAndCancelsWhenRefused() {
        let registered = Atomic<Bool>(false)
        let endpoint = NWEndpoint.service(name: "Desk", type: "_satellite._udp", domain: "local.", interface: nil)
        BonjourScan.resolveServiceEndpoint(
            endpoint,
            timeoutMs: 100,
            register: { _ in
                registered.store(true, ordering: .relaxed)
                return false
            },
            completion: { _, _ in }
        )
        XCTAssertTrue(registered.load(ordering: .relaxed), "register runs synchronously inside queue.sync before resolve settles")
    }

    func testADualStackHostIsHandedBackByItsIPv4Address() async throws {
        let host = try ProxiedDualStackHost()
        defer { host.stop() }
        guard await host.advertised(within: 5) else { throw XCTSkip("the mDNS daemon did not confirm the proxied host") }

        let outcome = await BonjourScan.discover(serviceType: host.serviceType, txtKeys: [], timeoutMs: 4000) { name, address, _ in
            (id: name, found: address)
        }

        if outcome.localNetworkDenied {
            throw XCTSkip("macOS refuses this process the local network")
        }
        XCTAssertEqual(
            outcome.found,
            [ProxiedDualStackHost.ipv4],
            "a resolver that takes whichever address answers first lands on \(ProxiedDualStackHost.ipv6) and is dropped"
        )
    }
}
