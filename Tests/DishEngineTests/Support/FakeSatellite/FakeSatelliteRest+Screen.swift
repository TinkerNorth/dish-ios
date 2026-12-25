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
            state.screenPosts.append(body)
            if let handler = state.screenPostHandler {
                return handler(body)
            }
            state.screenEpoch &+= 1
            let raw = state.screenStateJSON ?? Self.defaultScreenJSON(epoch: state.screenEpoch)
            return (200, raw)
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
            state.screenDeletes.append(appId)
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
