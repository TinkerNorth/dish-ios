// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

extension FakeSatelliteRest {

    func getScreen(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        let body = FakeSatelliteHttp.parseJSON(request.body)
        if case let .unauthorized(code) = authenticate(request, body: body) {
            return unauthorized(code)
        }
        return store.with { state -> FakeSatelliteHttp.Response in
            guard state.activeToken != nil, state.allowScreen, state.screenSupported else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            if let lang = request.headers["accept-language"] {
                state.lastScreenAcceptLanguage = lang
            }
            let raw = state.screenStateJSON ?? Self.defaultScreenJSON(epoch: state.screenEpoch)
            return FakeSatelliteHttp.json(200, raw: raw)
        }
    }

    func postScreen(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        let body = FakeSatelliteHttp.parseJSON(request.body)
        if case let .unauthorized(code) = authenticate(request, body: body) {
            return unauthorized(code)
        }
        let outcome = store.with { state -> (Int, String) in
            guard state.activeToken != nil, state.allowScreen, state.screenSupported else {
                return (403, #"{"error":"forbidden","code":"SCREEN_NOT_GRANTED"}"#)
            }
            if let lang = request.headers["accept-language"] {
                state.lastScreenAcceptLanguage = lang
            }
            state.screenRequestLog.append("POST /api/screen")
            state.screenPosts.append(body)
            if let rejection = Self.validateScreenWrite(body, activeStreamId: state.activeScreenStreamId) {
                return rejection
            }
            let reply: (Int, String)
            if let handler = state.screenPostHandler {
                reply = handler(body)
            } else {
                state.screenEpoch &+= 1
                let raw = state.screenStateJSON ?? Self.defaultScreenJSON(epoch: state.screenEpoch)
                reply = (200, raw)
            }
            if reply.0 == 200 {
                state.activeScreenStreamId = Self.extractStreamId(from: reply.1)
            }
            return reply
        }
        return FakeSatelliteHttp.json(outcome.0, raw: outcome.1)
    }

    func deleteScreenApp(_ request: FakeSatelliteHttp.Request, appId: String) -> FakeSatelliteHttp.Response {
        let body = FakeSatelliteHttp.parseJSON(request.body)
        if case let .unauthorized(code) = authenticate(request, body: body) {
            return unauthorized(code)
        }
        let outcome = store.with { state -> (Int, String) in
            guard state.activeToken != nil, state.allowScreen, state.screenSupported else {
                return (403, #"{"error":"forbidden","code":"SCREEN_NOT_GRANTED"}"#)
            }
            if let lang = request.headers["accept-language"] {
                state.lastScreenAcceptLanguage = lang
            }
            let force = request.query["force"] == "true"
            state.screenDeletes.append(appId)
            if force {
                state.screenForceDeletes.append(appId)
            }
            if let forceHandler = state.screenDeleteAppForceHandler {
                return forceHandler(appId, force)
            }
            if let handler = state.screenDeleteAppHandler {
                return handler(appId)
            }
            if appId == "desktop" {
                return (400, #"{"error":"cannotCloseDesktop"}"#)
            }
            let raw = state.screenStateJSON ?? Self.defaultScreenJSON(epoch: state.screenEpoch)
            return (200, raw)
        }
        return FakeSatelliteHttp.json(outcome.0, raw: outcome.1)
    }

    func getScreenTargets(_ request: FakeSatelliteHttp.Request) -> FakeSatelliteHttp.Response {
        let body = FakeSatelliteHttp.parseJSON(request.body)
        if case let .unauthorized(code) = authenticate(request, body: body) {
            return unauthorized(code)
        }
        return store.with { state -> FakeSatelliteHttp.Response in
            guard state.activeToken != nil, state.allowScreen, state.screenSupported else {
                return FakeSatelliteHttp.json(403, ["error": "forbidden", "code": "SCREEN_NOT_GRANTED"])
            }
            state.screenTargetGets += 1
            return FakeSatelliteHttp.json(200, raw: state.screenTargetsJSON)
        }
    }

    /// Enforces contract §Write: `POST /api/screen`:
    /// - A `viewer` block must carry a valid UDP `port` (1...65535) and a 16-byte
    ///   hex `salt`.
    /// - Asking for `video: "self"` or `audio: "self"` without a valid `viewer`
    ///   and without `keep` naming the caller's live stream returns HTTP 400.
    private static func validateScreenWrite(_ body: [String: Any], activeStreamId: UInt32?) -> (Int, String)? {
        var hasValidViewer = false
        if let viewer = body["viewer"] as? [String: Any] {
            guard let port = viewer["port"] as? Int,
                  port >= 1,
                  port <= Int(UInt16.max),
                  let saltHex = viewer["salt"] as? String,
                  saltHex.count == 32,
                  FakeSatelliteCrypto.hexToData(saltHex)?.count == 16 else
            {
                return (400, #"{"error":"invalidViewer"}"#)
            }
            hasValidViewer = true
        } else if body["viewer"] != nil {
            return (400, #"{"error":"invalidViewer"}"#)
        }

        let asksSelf = (body["video"] as? String == "self") || (body["audio"] as? String == "self")
        guard asksSelf else { return nil }
        if hasValidViewer {
            return nil
        }
        if let keepNum = body["keep"] as? NSNumber,
           let liveId = activeStreamId,
           keepNum.uint32Value == liveId
        {
            return nil
        }
        return (400, #"{"error":"missingViewer"}"#)
    }

    private static func extractStreamId(from rawJSON: String) -> UInt32? {
        let parsed = FakeSatelliteHttp.parseJSON(Data(rawJSON.utf8))
        guard let stream = parsed["stream"] as? [String: Any],
              let idNum = stream["id"] as? NSNumber else { return nil }
        return idNum.uint32Value
    }

    static func defaultScreenJSON(epoch: UInt32) -> String {
        """
        {"epoch":\(epoch),
         "apps":[
           {"id":"desktop","kind":"desktop","name":"Desktop","running":true},
           {"id":"steamBigPicture","kind":"steamBigPicture","name":"Steam Big Picture","running":false}
         ],
         "app":null,
         "video":{"on":"none"},
         "audio":{"on":"none","route":"picture"},
         "stream":null,
         "ended":null}
        """
    }

    static func sessionHostFeatures(
        state: FakeSatelliteStore.State,
        wantsMouse: Bool,
        wantsScreen: Bool
    ) -> [String: Any] {
        var hostFeatures: [String: Any] = ["mouseControl": ["granted": wantsMouse]]
        if wantsScreen {
            if state.allowScreen, state.screenSupported {
                hostFeatures["screen"] = ["granted": true]
            } else {
                let reason = state.screenSupported ? state.screenDenyReason : "notSupported"
                hostFeatures["screen"] = ["granted": false, "reason": reason]
            }
        }
        return hostFeatures
    }

    static func appliedControllers(_ controllers: [[String: Any]], failure: String?) -> [[String: Any]] {
        controllers.map { ctrl -> [String: Any] in
            [
                "ctrlIdx": ctrl["ctrlIdx"] as? Int ?? 0,
                "result": failure ?? "ok",
                "appliedType": ctrl["type"] as? Int ?? 0,
                "backend": "fake",
                "motion": ["sinkSupportedForType": true, "backendOk": true]
            ]
        }
    }

    static func sameTopology(_ old: [[String: Any]], _ new: [[String: Any]]) -> Bool {
        func keyed(_ list: [[String: Any]]) -> [Int: Int] {
            var out: [Int: Int] = [:]
            for ctrl in list {
                out[ctrl["ctrlIdx"] as? Int ?? 0] = ctrl["type"] as? Int ?? 0
            }
            return out
        }
        return keyed(old) == keyed(new)
    }
}
