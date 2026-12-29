// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if os(tvOS)
import CoreMedia
import DishCore
import DishEngine
import DishSharedUI
import Foundation
import GameController
import SwiftUI
import UIKit

struct TVPlayInputPolicyState {
    let overlayVisible: Bool
    let drawerOrDialogOpen: Bool
    let inputMode: SessionInputMode
}

/// Callbacks wired from `TVPlayCover` into `TVPlayInputHostController`.
package struct TVPlayHostCallbacks {
    package let onMenuPress: @MainActor () -> Void
    package let onSummonOverlay: @MainActor () -> Void
    package let onModeSwitchChanged: @MainActor (Bool) -> Void
    package let onPointerRel: @MainActor (Int16, Int16, UInt8, Int16, Int16) -> Void
    package let takeFormatDescription: @MainActor () -> (format: CMVideoFormatDescription, refreshHz: Int, isHdr10: Bool)?
}

/// Thin `GCEventViewController` hosting the edge-to-edge Metal `PictureMetalUIView`
/// on Apple TV (`D-96`, `D-97`, `D-99`, `NAV-TVOS-1`, `LH-XPLAT-10`):
/// - Single-edge `UIPress.PressType.menu` interception (`pressesEnded` paired with
///   `pressesBegan`, zero redundant `UITapGestureRecognizer` double-fires).
/// - Strict Focus-Engine mutual exclusion (`controllerUserInteractionEnabled` driven
///   by `InputOwnershipReducer` / `TVPlayInputPolicy`).
/// - Zero-Hz-idle Siri Remote trackpad pan deltas in unobstructed Desktop Mode.
/// - Event-driven `TVDisplayModeController` (`AVDisplayManager` / `AVDisplayCriteria`).
/// Physical gamepad chords & virtual mouse run strictly in `DishEngine` (`PadFeed` +
/// `DesktopVirtualMouseDriver`) so `DishTV` never polls `GCController.controllers()`.
@MainActor
package final class TVPlayInputHostController: GCEventViewController {
    private let metalView: PictureMetalUIView
    private let displayModeController = TVDisplayModeController()
    private var callbacks: TVPlayHostCallbacks
    private var currentMaxFps: Int
    private var currentStreamFps: Int
    private var currentPacingMode: StreamPacingMode
    private var overlayVisible = false
    private var drawerOrDialogOpen = false
    private var inputMode: SessionInputMode = .game
    private var trackingMenuPress = false
    private var lastPanPoint: CGPoint?

    init(
        frameSource: PictureFrameSource?,
        takeLatestFrame: @escaping @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?,
        maxFps: Int,
        streamFps: Int = 60,
        pacingMode: StreamPacingMode = .balanced,
        callbacks: TVPlayHostCallbacks
    ) {
        currentMaxFps = max(maxFps, 24)
        currentStreamFps = max(streamFps, 24)
        currentPacingMode = pacingMode
        metalView = PictureMetalUIView(
            frameSource: frameSource,
            takeLatestPictureFrame: takeLatestFrame,
            maxFps: maxFps,
            active: true
        )
        self.callbacks = callbacks
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override package func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(DishTheme.pictureGround)
        metalView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(metalView)
        NSLayoutConstraint.activate([
            metalView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            metalView.topAnchor.constraint(equalTo: view.topAnchor),
            metalView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleSiriRemotePan(_:)))
        view.addGestureRecognizer(pan)
        displayModeController.onModeSwitchStateChanged = { [weak self] switching in
            guard let self else { return }
            callbacks.onModeSwitchChanged(switching)
            if !switching {
                refreshMetalHdrCriteria()
            }
        }
        displayModeController.onCriteriaChanged = { [weak self] _ in
            self?.refreshMetalHdrCriteria()
        }
        syncInteractionPolicy()
    }

    override package func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        displayModeController.attach(to: view.window)
        syncDisplayCriteriaIfAvailable()
    }

    override package func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        trackingMenuPress = false
        lastPanPoint = nil
        displayModeController.detach()
        metalView.updateHdrDisplayCriteria(active: false)
        controllerUserInteractionEnabled = true
    }

    override package func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !overlayVisible, !drawerOrDialogOpen, presses.contains(where: { $0.type == .menu }) {
            trackingMenuPress = true
            return
        }
        if handleNonMenuPressesBegan(presses) {
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override package func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !overlayVisible, !drawerOrDialogOpen, presses.contains(where: { $0.type == .menu }) {
            let shouldFire = trackingMenuPress
            trackingMenuPress = false
            if shouldFire {
                callbacks.onSummonOverlay()
            }
            return
        }
        let intercepted = presses.contains { press in
            !overlayVisible && !drawerOrDialogOpen && (press.type == .playPause || press.type == .select)
        }
        if intercepted {
            return
        }
        super.pressesEnded(presses, with: event)
    }

    override package func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if !overlayVisible, !drawerOrDialogOpen, presses.contains(where: { $0.type == .menu }) {
            trackingMenuPress = false
            return
        }
        super.pressesCancelled(presses, with: event)
    }

    func update(
        frameSource: PictureFrameSource?,
        takeLatestFrame: @escaping @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?,
        maxFps: Int,
        streamFps: Int,
        pacingMode: StreamPacingMode,
        inputPolicy: TVPlayInputPolicyState,
        callbacks: TVPlayHostCallbacks
    ) {
        self.callbacks = callbacks
        currentMaxFps = max(maxFps, 24)
        currentStreamFps = max(streamFps, 24)
        currentPacingMode = pacingMode
        overlayVisible = inputPolicy.overlayVisible
        drawerOrDialogOpen = inputPolicy.drawerOrDialogOpen
        if inputMode != inputPolicy.inputMode {
            inputMode = inputPolicy.inputMode
            lastPanPoint = nil
        }
        metalView.takeLatestPictureFrame = takeLatestFrame
        metalView.updateFrameSource(frameSource)
        metalView.updateDisplayRate(
            maxFps: currentMaxFps,
            streamFps: currentStreamFps,
            pacingMode: currentPacingMode,
            active: true
        )
        syncInteractionPolicy()
        syncDisplayCriteriaIfAvailable()
    }

    @objc private func handleSiriRemotePan(_ recognizer: UIPanGestureRecognizer) {
        guard inputMode == .desktop, !overlayVisible, !drawerOrDialogOpen else {
            lastPanPoint = nil
            return
        }
        switch recognizer.state {
        case .began:
            lastPanPoint = recognizer.translation(in: view)
        case .changed:
            let point = recognizer.translation(in: view)
            if let prev = lastPanPoint {
                let dx = Int16(clamping: Int((point.x - prev.x).rounded()))
                let dy = Int16(clamping: Int((point.y - prev.y).rounded()))
                if dx != 0 || dy != 0 {
                    callbacks.onPointerRel(dx, dy, 0, 0, 0)
                }
            }
            lastPanPoint = point
        default:
            lastPanPoint = nil
        }
    }

    private func handleNonMenuPressesBegan(_ presses: Set<UIPress>) -> Bool {
        guard !overlayVisible, !drawerOrDialogOpen else { return false }
        for press in presses {
            if press.type == .playPause {
                if inputMode == .desktop {
                    callbacks.onPointerRel(0, 0, ProtocolConstants.pointerButtonRight, 0, 0)
                    callbacks.onPointerRel(0, 0, 0, 0, 0)
                } else {
                    callbacks.onSummonOverlay()
                }
                return true
            }
            if press.type == .select {
                if inputMode == .desktop {
                    callbacks.onPointerRel(0, 0, ProtocolConstants.pointerButtonLeft, 0, 0)
                    callbacks.onPointerRel(0, 0, 0, 0, 0)
                } else {
                    callbacks.onSummonOverlay()
                }
                return true
            }
        }
        return false
    }

    private func syncInteractionPolicy() {
        controllerUserInteractionEnabled = TVPlayInputPolicy.shouldEnableControllerUserInteraction(
            overlayVisible: overlayVisible,
            drawerOrDialogOpen: drawerOrDialogOpen,
            inputMode: inputMode
        )
    }

    private func refreshMetalHdrCriteria() {
        metalView.updateHdrDisplayCriteria(active: displayModeController.isHdr10CriteriaActive)
        metalView.updateDisplayRate(
            maxFps: currentMaxFps,
            streamFps: currentStreamFps,
            pacingMode: currentPacingMode,
            active: true
        )
    }

    private func syncDisplayCriteriaIfAvailable() {
        guard let info = callbacks.takeFormatDescription() else { return }
        _ = displayModeController.apply(
            refreshHz: info.refreshHz,
            isHdr10: info.isHdr10,
            formatDescription: info.format
        )
    }
}

/// SwiftUI wrapper around `TVPlayInputHostController` for full-bleed tvOS streaming.
package struct TVPlayInputHostView: UIViewControllerRepresentable {
    let frameSource: PictureFrameSource?
    let takeLatestFrame: @MainActor () -> (buffer: CVPixelBuffer, isHdr10: Bool)?
    let maxFps: Int
    var streamFps = 60
    var pacingMode: StreamPacingMode = .balanced
    let overlayVisible: Bool
    let drawerOrDialogOpen: Bool
    let inputMode: SessionInputMode
    let callbacks: TVPlayHostCallbacks

    package func makeUIViewController(context _: Context) -> TVPlayInputHostController {
        TVPlayInputHostController(
            frameSource: frameSource,
            takeLatestFrame: takeLatestFrame,
            maxFps: maxFps,
            streamFps: streamFps,
            pacingMode: pacingMode,
            callbacks: callbacks
        )
    }

    package func updateUIViewController(_ controller: TVPlayInputHostController, context _: Context) {
        controller.update(
            frameSource: frameSource,
            takeLatestFrame: takeLatestFrame,
            maxFps: maxFps,
            streamFps: streamFps,
            pacingMode: pacingMode,
            inputPolicy: TVPlayInputPolicyState(
                overlayVisible: overlayVisible,
                drawerOrDialogOpen: drawerOrDialogOpen,
                inputMode: inputMode
            ),
            callbacks: callbacks
        )
    }
}
#endif
