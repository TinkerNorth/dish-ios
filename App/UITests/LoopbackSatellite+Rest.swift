// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
import Network
import Security

/// TLS 1.3 REST listener and Protocol 6 JSON routes for `LoopbackSatellite`.
extension LoopbackSatellite {

    func startTlsRestListener() throws -> UInt16 {
        let secIdentity = try LoopbackTlsIdentity.importTestIdentity()
        guard let identityRef = sec_identity_create(secIdentity) else {
            throw NSError(domain: "LoopbackSatellite", code: 1)
        }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identityRef)
        let params = NWParameters(tls: tls)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] conn in
            self?.acceptRestConnection(conn)
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                ready.signal()
            } else if case .failed = state {
                ready.signal()
            }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 10)
        guard let port = listener.port?.rawValue else {
            listener.cancel()
            throw NSError(domain: "LoopbackSatellite", code: 2)
        }
        restListener = listener
        return port
    }

    private func acceptRestConnection(_ conn: NWConnection) {
        lock.lock()
        restConnections.append(conn)
        lock.unlock()
        conn.start(queue: queue)
        receiveHttp(on: conn, buffer: Data())
    }

    private func receiveHttp(on conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            var next = buffer
            if let chunk {
                next.append(chunk)
            }
            while let (request, consumed) = LoopbackHttp.parse(next) {
                next.removeFirst(consumed)
                let reply = route(request)
                conn.send(content: reply, completion: .contentProcessed { _ in })
            }
            if isComplete || error != nil {
                conn.cancel()
            } else {
                receiveHttp(on: conn, buffer: next)
            }
        }
    }

    private func route(_ req: LoopbackHttp.Request) -> Data {
        switch (req.method, req.path) {
        case ("POST", "/api/pair"):
            return handlePair(req)
        case ("GET", "/api/pair/status"):
            return handlePairStatus()
        case ("PUT", "/api/connections"):
            return handlePutConnection(req)
        case ("GET", "/api/server/capabilities"):
            return handleCapabilities()
        case ("GET", "/api/catalog"):
            return LoopbackHttp.json(200, #"{"controllerTypes":[{"type":0,"name":"Xbox 360"}]}"#)
        case ("GET", "/api/screen"):
            return LoopbackHttp.json(200, currentScreenJSON())
        case ("POST", "/api/screen"):
            return handlePostScreen(req)
        case ("GET", "/api/screen/targets"):
            return LoopbackHttp.json(200, #"{"searching":false,"targets":[]}"#)
        default:
            if req.method == "DELETE", req.path.hasPrefix("/api/screen/apps/") {
                let appId = String(req.path.dropFirst("/api/screen/apps/".count))
                return handleDeleteApp(appId: appId, force: req.query["force"] == "true")
            }
            if req.path.hasPrefix("/api/connections/") {
                return LoopbackHttp.json(200, #"{"ok":true,"epoch":1,"controllers":[]}"#)
            }
            return LoopbackHttp.json(404, #"{"error":"not_found"}"#)
        }
    }

    private func handlePair(_ req: LoopbackHttp.Request) -> Data {
        let json = LoopbackHttp.parseJSON(req.body)
        let pin = json["pin"] as? String ?? ""
        let clientPin = json["clientPin"] as? String ?? ""
        if !clientPin.isEmpty {
            withState { state in
                state.pendingClientPin = clientPin
                state.approvalStatus = "pending"
            }
            return LoopbackHttp.json(
                200,
                #"{"ok":false,"pending":true,"supportedProtocol":6,"supportedProtocolMin":1}"#
            )
        }
        if !pin.isEmpty {
            withState { $0.pairPinsSubmitted.append(pin) }
            if pin == operatorPin {
                let key = withState { state -> String in
                    let hex = state.pairingKeyHex ?? String(repeating: "ab", count: 32)
                    state.pairingKeyHex = hex
                    return hex
                }
                return LoopbackHttp.json(
                    200,
                    #"{"ok":true,"sharedKey":"\#(key)","supportedProtocol":6,"supportedProtocolMin":1}"#
                )
            }
            return LoopbackHttp.json(
                200,
                #"{"ok":false,"error":"Wrong PIN","supportedProtocol":6,"supportedProtocolMin":1}"#
            )
        }
        return LoopbackHttp.json(
            200,
            #"{"ok":false,"error":"PIN required","supportedProtocol":6,"supportedProtocolMin":1}"#
        )
    }

    private func handlePairStatus() -> Data {
        let body = withState { state -> String in
            if state.approvalStatus == "approved", let key = state.stagedKeyHex {
                state.stagedKeyHex = nil
                state.approvalStatus = "none"
                return #"{"status":"approved","sharedKey":"\#(key)"}"#
            }
            return #"{"status":"\#(state.approvalStatus)"}"#
        }
        return LoopbackHttp.json(200, body)
    }

    private func handlePutConnection(_ req: LoopbackHttp.Request) -> Data {
        let json = LoopbackHttp.parseJSON(req.body)
        let controllers = json["controllers"] as? [[String: Any]] ?? []
        let salt = Data((0 ..< 8).map { UInt8($0 + 0x11) })
        let saltHex = LoopbackCrypto.hex(salt)
        let token = withState { state -> UInt32 in
            state.activeToken &+= 1
            if let keyHex = state.pairingKeyHex, let pairingKey = LoopbackCrypto.unhex(keyHex) {
                state.sessionKey = LoopbackCrypto.deriveSessionKey(
                    pairingKey: pairingKey,
                    salt: salt,
                    token: state.activeToken
                )
            }
            return state.activeToken
        }
        let tokenHex = String(format: "%08x", token)
        let applied = controllers.map { ctrl -> String in
            let idx = ctrl["ctrlIdx"] as? Int ?? 0
            let type = ctrl["type"] as? Int ?? 0
            return #"{"ctrlIdx":\#(idx),"result":"ok","appliedType":\#(type),"backend":"fake"}"#
        }.joined(separator: ",")
        let body = """
        {"connectionId":"conn-ui","token":"\(tokenHex)","sessionSalt":"\(saltHex)","epoch":1,
         "protocolVersion":6,"supportedProtocol":6,"supportedProtocolMin":1,"maxControllers":16,
         "hostFeatures":{"mouseControl":{"granted":true},"screen":{"granted":true}},
         "controllers":[\(applied)]}
        """
        return LoopbackHttp.json(200, body)
    }

    private func handleCapabilities() -> Data {
        let body = """
        {"serverVersion":"2.6.0","protocolVersion":6,"supportedProtocol":6,"supportedProtocolMin":1,
         "maxControllers":16,"motionAvailable":true,
         "backend":{"id":"vigem","supported":true,"available":true},
         "host":{"rumble":{"available":true},"mouseControl":{"supported":true,"available":true},
                 "screen":{"supported":true},"sound":{"supported":true}}}
        """
        return LoopbackHttp.json(200, body)
    }

    private func handlePostScreen(_ req: LoopbackHttp.Request) -> Data {
        let body = LoopbackHttp.parseJSON(req.body)
        withState { state in
            state.screenPosts.append(body)
            state.screenEpoch &+= 1
            if let appId = body["app"] as? String {
                state.activeAppId = appId
                if appId != "desktop" {
                    state.appRunning = true
                    state.appClosing = false
                }
            }
            if let video = body["video"] as? String {
                state.videoOn = video
                if video == "self" {
                    state.audioOn = "self"
                    state.audioRoute = "picture"
                } else if video == "none" {
                    state.audioOn = "none"
                    state.viewerSalt = nil
                }
            }
            if let audio = body["audio"] as? String {
                state.audioOn = audio == "none" ? "none" : "self"
                state.audioRoute = audio == "none" ? "off" : (audio == "device" ? "device" : "picture")
            }
            if let viewer = body["viewer"] as? [String: Any],
               let saltHex = viewer["salt"] as? String,
               let parsedSalt = LoopbackCrypto.unhex(saltHex)
            {
                state.viewerSalt = parsedSalt
            }
        }
        return LoopbackHttp.json(200, currentScreenJSON())
    }

    private func handleDeleteApp(appId: String, force: Bool) -> Data {
        if appId == "desktop" {
            return LoopbackHttp.json(400, #"{"error":"cannotCloseDesktop"}"#)
        }
        withState { state in
            state.screenDeletes.append(appId)
            if force {
                state.screenForceDeletes.append(appId)
            }
            state.screenEpoch &+= 1
            if force || !state.keepStillRunningOnGracefulClose {
                state.appRunning = false
                state.appClosing = false
                state.activeAppId = nil
                state.videoOn = "none"
                state.audioOn = "none"
                state.viewerSalt = nil
            } else {
                state.appClosing = true
            }
        }
        return LoopbackHttp.json(200, currentScreenJSON())
    }

    private func currentScreenJSON() -> String {
        let mediaPort = ports.media
        return withState { state in
            let appObj = state.activeAppId.map { #"{"id":"\#($0)","state":"running"}"# } ?? "null"
            let streamObj = streamOfferJSON(state: state, mediaPort: mediaPort)
            return """
            {"epoch":\(state.screenEpoch),
             "apps":[
               {"id":"desktop","kind":"desktop","name":"Desktop","running":true,"closing":false},
               {"id":"steamBigPicture","kind":"steamBigPicture","name":"Steam Big Picture",
                "running":\(state.appRunning),"closing":\(state.appClosing)}
             ],
             "app":\(appObj),
             "video":{"on":"\(state.videoOn)"},
             "audio":{"on":"\(state.audioOn)","route":"\(state.audioRoute)"},
             "stream":\(streamObj),
             "ended":null}
            """
        }
    }

    private func streamOfferJSON(state: State, mediaPort: UInt16) -> String {
        guard state.videoOn == "self", let viewerSalt = state.viewerSalt else { return "null" }
        let tag = LoopbackCrypto.viewerTagHex(viewerSalt: viewerSalt)
        let saltHex = LoopbackCrypto.hex(state.hostSalt)
        return """
        {"id":\(state.streamId),"port":\(mediaPort),"salt":"\(saltHex)","viewerTag":"\(tag)",
         "aead":"chacha20poly1305","captureStrategy":"virtual",
         "video":{"codec":"h264","width":320,"height":240,"fps":60},"reportEveryFrames":1}
        """
    }
}
