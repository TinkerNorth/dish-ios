// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation

/// Weak-owner `ScreenHostBridge` connecting `ScreenSessionManager` to the
/// Layer-3 domain coordinators inside `AppContainer` with zero post-init
/// mutable closure hooks on `ScreenSessionManager`.
@MainActor
final class ContainerScreenHostBridge: ScreenHostBridge {
    weak var owner: AppContainer?

    var isSceneActive: Bool {
        owner?.coordinators.discovery.isSceneActive ?? false
    }

    var currentLinkKind: ViewerLinkKind {
        owner?.coordinators.lifecycle.reachabilityLinkKind ?? .wifi
    }

    func resolvedSettings(for pcId: String, appId: String?) -> StreamQuickSettings {
        owner?.coordinators.streamSettings.resolvedStreamSettings(for: pcId, appId: appId) ?? .defaults
    }

    func autoBindUnboundControllers(to pcId: String) -> [String] {
        owner?.coordinators.binding.autoBindPhysicalControllersIfUnbound(to: pcId) ?? []
    }

    func pictureSessionEnded(for pcId: String) {
        owner?.coordinators.streamSettings.clearLiveSessionOverrides(for: pcId)
        owner?.coordinators.screenOrchestrator.clearSessionControlModes(for: pcId)
    }

    func resetPlayOverlay() {
        owner?.playOverlay.resetForSessionEnd()
    }
}
