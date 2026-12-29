// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization

/// Focused Satellite control-plane REST client covering `/api/connections`,
/// `/controllers`, `/pair`, `/catalog`, `/server/capabilities`, `/diagnostics`,
/// and `/api/host` power routes.
package final class SatelliteControlHTTPClient: Sendable {
    private let transport: SatelliteHTTPTransport
    /// Lock-free form-factor code (`0 = phone`, `1 = tablet`, `2 = tv`).
    private let formFactorCode = Atomic<Int>(SatelliteControlHTTPClient.initialFormFactorCode)

    package init(transport: SatelliteHTTPTransport) {
        self.transport = transport
    }

    package convenience init(pinVerifier: @escaping PinVerifier) {
        self.init(transport: SatelliteHTTPTransport(pinVerifier: pinVerifier))
    }

    package func setClientFormFactor(_ formFactor: String) {
        let code = switch formFactor {
        case "tablet": 1
        case "tv": 2
        default: 0
        }
        formFactorCode.store(code, ordering: .relaxed)
    }

    package var currentClientFormFactor: String {
        switch formFactorCode.load(ordering: .relaxed) {
        case 1: "tablet"
        case 2: "tv"
        default: "phone"
        }
    }

    private struct PutSessionBody: Encodable {
        let deviceId: String
        let deviceName: String
        let protocolVersion: Int
        let hmacProof: String
        let clientPlatform: String
        let clientFormFactor: String
        let controllers: [ControllerDescriptor]
        let hostFeatures: HostFeaturesBody

        struct HostFeaturesBody: Encodable {
            let mouseControl: Bool
            let screen: Bool?

            private enum CodingKeys: String, CodingKey { case mouseControl, screen }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(mouseControl, forKey: .mouseControl)
                if let screen {
                    try container.encode(screen, forKey: .screen)
                }
            }
        }
    }

    package func putSession(
        ip: String,
        port: Int,
        deviceId: String,
        deviceName: String,
        hmacProof: String,
        controllers: [ControllerDescriptor],
        protocolVersion: Int = ProtocolConstants.protocolVersion,
        mouseControl: Bool = false,
        requestScreen: Bool = false
    ) async -> SessionResponse {
        let body = try? JSONEncoder().encode(PutSessionBody(
            deviceId: deviceId,
            deviceName: deviceName,
            protocolVersion: protocolVersion,
            hmacProof: hmacProof,
            clientPlatform: Self.defaultClientPlatform,
            clientFormFactor: currentClientFormFactor,
            controllers: controllers,
            hostFeatures: PutSessionBody.HostFeaturesBody(mouseControl: mouseControl, screen: requestScreen ? true : nil)
        ))
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/connections",
            ip: ip,
            port: port,
            method: "PUT",
            body: body,
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return stamp(transport.decode(SessionResponse.self, from: raw), raw)
    }

    package func getSession(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String
    ) async -> SessionViewDto {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/connections/\(connectionId)",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return stamp(transport.decode(SessionViewDto.self, from: raw), raw)
    }

    @discardableResult
    package func deleteSession(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String
    ) async -> RestReply {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/connections/\(connectionId)",
            ip: ip,
            port: port,
            method: "DELETE",
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return transport.ack(raw)
    }

    package func putController(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String,
        descriptor: ControllerDescriptor
    ) async -> ControllerPutResponse {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/connections/\(connectionId)/controllers/\(descriptor.ctrlIdx)",
            ip: ip,
            port: port,
            method: "PUT",
            body: try? JSONEncoder().encode(descriptor),
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return stamp(transport.decode(ControllerPutResponse.self, from: raw), raw)
    }

    package func deleteController(
        ip: String,
        port: Int,
        connectionId: String,
        ctrlIdx: Int,
        deviceId: String,
        hmacProof: String
    ) async -> ControllerPutResponse {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/connections/\(connectionId)/controllers/\(ctrlIdx)",
            ip: ip,
            port: port,
            method: "DELETE",
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return stamp(transport.decode(ControllerPutResponse.self, from: raw), raw)
    }

    @discardableResult
    package func unpair(ip: String, port: Int, deviceId: String, hmacProof: String) async -> RestReply {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/pair",
            ip: ip,
            port: port,
            method: "DELETE",
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return transport.ack(raw)
    }

    package func getCatalog(ip: String, port: Int) async -> CatalogDTO {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/catalog",
            ip: ip,
            port: port,
            method: "GET"
        ))
        return transport.decode(CatalogDTO.self, from: raw) ?? CatalogDTO()
    }

    package func getCapabilities(ip: String, port: Int) async -> ServerCapabilitiesDTO {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/server/capabilities",
            ip: ip,
            port: port,
            method: "GET"
        ))
        var out = transport.decode(ServerCapabilitiesDTO.self, from: raw) ?? ServerCapabilitiesDTO()
        out.reachable = raw.reachable && !raw.body.isEmpty
        return out
    }

    package func getConnectionDiagnostics(
        ip: String,
        port: Int,
        connectionId: String,
        deviceId: String,
        hmacProof: String,
        timeout: TimeInterval
    ) async -> SnapshotReply {
        await transport.performWithTimeout(
            path: "/api/connections/\(connectionId)/diagnostics",
            ip: ip,
            port: port,
            deviceId: deviceId,
            hmacProof: hmacProof,
            timeout: timeout
        )
    }

    package func getHostInfo(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> HostInfoDto {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/host",
            ip: ip,
            port: port,
            method: "GET",
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        var out = transport.decode(HostInfoDto.self, from: raw) ?? HostInfoDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    package func postHostSleep(
        ip: String,
        port: Int,
        deviceId: String,
        hmacProof: String
    ) async -> Bool {
        let raw = await transport.perform(SatelliteRouteSpec(
            path: "/api/host/sleep",
            ip: ip,
            port: port,
            method: "POST",
            body: Data("{}".utf8),
            deviceId: deviceId,
            hmacProof: hmacProof
        ))
        return (200 ... 299).contains(raw.status)
    }

    private static var defaultClientPlatform: String {
        #if os(tvOS)
        "tvos"
        #else
        "ios"
        #endif
    }

    private static var initialFormFactorCode: Int {
        #if os(tvOS)
        2
        #else
        0
        #endif
    }

    private func stamp(_ decoded: SessionResponse?, _ raw: HTTPRawReply) -> SessionResponse {
        var out = decoded ?? SessionResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    private func stamp(_ decoded: SessionViewDto?, _ raw: HTTPRawReply) -> SessionViewDto {
        var out = decoded ?? SessionViewDto()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }

    private func stamp(_ decoded: ControllerPutResponse?, _ raw: HTTPRawReply) -> ControllerPutResponse {
        var out = decoded ?? ControllerPutResponse()
        out.httpStatus = raw.status
        out.reachable = raw.reachable
        return out
    }
}
