// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Weak-owner `ScreenHostBridge` connecting `ScreenSessionManager` to `AppModel`
/// with zero post-init mutable closure hooks on `ScreenSessionManager`.
@MainActor
final class AppModelScreenHostBridge: ScreenHostBridge {
    weak var owner: AppModel?

    var isSceneActive: Bool {
        owner?.isSceneActive ?? false
    }

    var currentLinkKind: ViewerLinkKind {
        owner?.reachability.linkKind ?? .wifi
    }

    func resolvedSettings(for pcId: String, appId: String?) -> StreamQuickSettings {
        owner?.resolvedStreamSettings(for: pcId, appId: appId) ?? .defaults
    }

    func autoBindUnboundControllers(to pcId: String) -> [String] {
        owner?.autoBindPhysicalControllersIfUnbound(to: pcId) ?? []
    }

    func pictureSessionEnded(for pcId: String) {
        owner?.clearLiveSessionOverrides(for: pcId)
        owner?.clearSessionControlModes(for: pcId)
    }

    func resetPlayOverlay() {
        owner?.playOverlay.resetForSessionEnd()
    }
}
