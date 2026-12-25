// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreVideo
import DishCore
import Foundation

/// Wires Protocol 6 screen & sound sessions, auto-binding of connected unbound
/// physical controllers on Play, display metrics, and latest decoded frames
/// onto `AppModel`.
package extension AppModel {

    internal func wireScreen() {
        let wifi = network.wifi
        wifi.onScreenGrantChanged = { [weak self] pcId, granted, reason in
            self?.screen.handleGrantChanged(pcId: pcId, granted: granted, denyReason: reason)
        }
        wifi.onScreenEpochNoticed = { [weak self] pcId, epoch in
            self?.screen.handleEpochNoticed(pcId: pcId, epoch: epoch)
        }
        screen.isSceneActive = { [weak self] in
            self?.isSceneActive ?? false
        }
        screen.autoBindUnboundControllers = { [weak self] pcId in
            self?.autoBindPhysicalControllersIfUnbound(to: pcId) ?? []
        }
        screen.undoAutoBoundControllers = { [weak self] slotIds in
            for slotId in slotIds {
                self?.unbind(slotId: slotId)
            }
        }
    }

    /// Lock-free pull of the latest decoded `CVPixelBuffer` for `PictureSurfaceView`.
    func takeLatestPictureFrame() -> CVPixelBuffer? {
        screen.takeLatestPictureFrame()
    }

    /// Updates native display pixel ceiling & max refresh rate (e.g. 120 Hz ProMotion)
    /// read by `DishScene` from the active `UIWindowScene.screen`.
    func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        screen.updateDisplayMetrics(metrics)
    }

    /// Sets the localized generic Now Playing title (`"PC sound"`, never a PC name).
    func updateNowPlayingTitle(_ title: String) {
        screen.updateNowPlayingTitle(title)
    }

    /// Reverses an automatic controller bind from the Play card's tier-4 Undo toast.
    func undoAutoBoundControllers(_ slotIds: [String]) {
        screen.undoAutoBoundControllers(slotIds)
    }

    /// Binds every connected physical controller that is currently unbound to `pcId`
    /// when the person plays an app (D-91). Never moves controllers already bound
    /// elsewhere and never binds the on-screen controller automatically.
    private func autoBindPhysicalControllersIfUnbound(to pcId: String) -> [String] {
        var newlyBound: [String] = []
        for slot in pads.slots where network.hub.bindings[slot.id] == nil {
            bind(slotId: slot.id, to: pcId)
            if network.hub.bindings[slot.id] == pcId {
                newlyBound.append(slot.id)
            }
        }
        return newlyBound
    }
}
