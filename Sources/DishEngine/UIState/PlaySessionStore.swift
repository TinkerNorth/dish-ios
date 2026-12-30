// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Thin Layer-4 `@Observable` UI store exposing the 4 narrow Play slices
/// (`hasActivePictureStream`, `homePlayCardsFacts`, `activePictureFacts`,
/// `playOverlayFacts`), isolated 2 Hz telemetry reads, lock-free frame handoff,
/// and Play/Overlay/Audio/Multi-Stream/Desktop-Input intents.
@MainActor
@Observable
package final class PlaySessionStore {
    @ObservationIgnored private let screen: ScreenSessionManager
    @ObservationIgnored private let playOverlay: PlayOverlayController
    @ObservationIgnored private let surface: PlaySurfaceCoordinator
    @ObservationIgnored private let orchestrator: PlayScreenOrchestrator
    @ObservationIgnored private let controlModes: PlayControlModeCoordinator
    @ObservationIgnored private let desktopInput: PlayDesktopInputCoordinator
    @ObservationIgnored private let streamSettings: StreamSettingsCoordinator
    @ObservationIgnored private let lifecycle: AppLifecycleCoordinator

    init(
        screen: ScreenSessionManager,
        playOverlay: PlayOverlayController,
        surface: PlaySurfaceCoordinator,
        orchestrator: PlayScreenOrchestrator,
        controlModes: PlayControlModeCoordinator,
        desktopInput: PlayDesktopInputCoordinator,
        streamSettings: StreamSettingsCoordinator,
        lifecycle: AppLifecycleCoordinator
    ) {
        self.screen = screen
        self.playOverlay = playOverlay
        self.surface = surface
        self.orchestrator = orchestrator
        self.controlModes = controlModes
        self.desktopInput = desktopInput
        self.streamSettings = streamSettings
        self.lifecycle = lifecycle
    }

    // MARK: - Narrow Observable Slices (`IOS-B3`)

    package var hasActivePictureStream: Bool {
        orchestrator.hasActivePictureStream
    }

    package var homePlayCardsFacts: HomePlayCardsFacts {
        orchestrator.homePlayCardsFacts
    }

    package var activePictureFacts: ActivePictureFacts {
        orchestrator.activePictureFacts
    }

    package var playOverlayFacts: PlayOverlayFacts {
        orchestrator.playOverlayFacts
    }

    package var playFacts: PlayFacts? {
        surface.facts.playFacts
    }

    package var pictureHoldingScreenAwake: Bool {
        orchestrator.pictureHoldingScreenAwake
    }

    package var pendingScreenEvent: ScreenEventEnvelope? {
        screen.pendingUiEvent
    }

    package var playOverlayOpacity: Double {
        surface.padArrange.overlayOpacity
    }

    package var padStickBehavior: PadStickBehavior {
        surface.padArrange.stickBehavior
    }

    package var padHapticsEnabled: Bool {
        surface.padArrange.hapticsEnabled
    }

    package var quickSettingsDebouncePending: Bool {
        streamSettings.quickSettingsDebouncePending.state
    }

    // MARK: - Isolated 2 Hz Telemetry & Lock-Free Media Frame Reads

    package func livePictureTelemetry(for pcId: String) -> ScreenStreamStats {
        orchestrator.livePictureTelemetry(for: pcId)
    }

    package func screenTelemetrySnapshot(for pcId: String? = nil) -> ScreenTelemetrySnapshot {
        orchestrator.screenTelemetrySnapshot(for: pcId)
    }

    package func audioStreamHealth(for pcId: String) -> AudioHealthMetrics {
        orchestrator.audioStreamHealth(for: pcId)
    }

    package func activeStreamDiagnosticFix(for fact: PcScreenFact) -> StreamDiagnosticFix? {
        streamSettings.activeStreamDiagnosticFix(for: fact)
    }

    package func multiStreamFacts(for pcId: String) -> MultiStreamFacts {
        orchestrator.multiStreamFacts(for: pcId)
    }

    package func activePictureFrameSource() -> PictureFrameSource? {
        orchestrator.activePictureFrameSource()
    }

    package func activeVideoFormatBox(for pcId: String? = nil) -> VideoFormatDescriptionBox? {
        orchestrator.activeVideoFormatBox(for: pcId)
    }

    package func takeLatestDecodedPictureFrame() -> DecodedPictureFrame? {
        orchestrator.takeLatestDecodedPictureFrame()
    }

    package func activePictureDisplaySignal(for pcId: String? = nil) -> (refreshHz: Int, isHdr10: Bool)? {
        orchestrator.activePictureDisplaySignal(for: pcId)
    }

    package func defaultPlayScreenForPicture(on pcId: String) -> PlayScreen {
        orchestrator.defaultPlayScreenForPicture(on: pcId)
    }

    package func activePlayControlMode(for picture: ActivePictureFacts) -> PlayControlMode? {
        controlModes.active(for: picture)
    }
}

package extension PlaySessionStore {

    // MARK: - Grouped Intents

    func performOverlay(_ intent: PlayOverlayIntent) {
        playOverlay.perform(intent)
    }

    func performQuickSettings(_ intent: LiveQuickSettingsIntent) {
        streamSettings.perform(intent)
    }

    func performDesktopInput(_ intent: DesktopInputIntent) {
        desktopInput.perform(intent)
    }

    func performScreen(_ intent: PlayScreenIntent, on pcId: String) {
        orchestrator.perform(intent, on: pcId)
    }

    func performMultiStream(_ intent: MultiStreamIntent, on pcId: String) {
        orchestrator.perform(intent, on: pcId)
    }

    // MARK: - Core Play & On-Screen Intents

    @discardableResult
    func requestPlay(appId: String?, on pcId: String, cardStaysInView: Bool = false) -> PlayRequestOutcome {
        orchestrator.requestPlay(appId: appId, on: pcId, cardStaysInView: cardStaysInView)
    }

    func pressPlayAppTile(appId: String, on pcId: String, cardStaysInView: Bool) {
        orchestrator.pressPlayAppTile(appId: appId, on: pcId, cardStaysInView: cardStaysInView)
    }

    func showScreenHere(on pcId: String) {
        orchestrator.showScreenHere(on: pcId)
    }

    func leavePlayCover() {
        orchestrator.leavePlayCover()
    }

    @discardableResult
    func pageAppeared(_ page: ShownPage) -> Task<Void, Never>? {
        lifecycle.pageAppeared(page)
    }

    func pageDisappeared(_ page: ShownPage) {
        lifecycle.pageDisappeared(page)
    }

    func closeActivePictureApp(_ appId: String) {
        orchestrator.closeActivePictureApp(appId)
    }

    func forceCloseActivePictureApp(_ appId: String) {
        orchestrator.forceCloseActivePictureApp(appId)
    }

    func switchActivePictureApp(_ appId: String) {
        orchestrator.switchActivePictureApp(appId)
    }

    func dismissActiveStillRunningNotice() {
        guard let pcId = screen.activePicturePcId else { return }
        screen.dismissStillRunningNotice(on: pcId)
    }

    func clearPendingPlayTiles() {
        screen.clearAllPendingTiles()
    }

    func consumeScreenEvent(_ id: UUID) {
        screen.consumeUiEvent(id)
    }

    func cyclePictureTelemetryHudMode() {
        lifecycle.cyclePictureTelemetryHudMode()
    }

    func applyActivePictureDiagnosticFix(_ fix: StreamDiagnosticFix) {
        streamSettings.applyActivePictureDiagnosticFix(fix)
    }

    func applyStreamDiagnosticFix(_ fix: StreamDiagnosticFix, for pcId: String) {
        streamSettings.applyStreamDiagnosticFix(fix, for: pcId)
    }

    func aimPlay(at slotId: String) {
        surface.aimPlay(at: slotId)
    }

    func aimMouse(at connectionId: String) {
        surface.aimMouse(at: connectionId)
    }

    func openPlay(_ target: PlayScreen) {
        surface.openPlay(target)
    }

    func openMouse(for connectionId: String) {
        surface.openMouse(for: connectionId)
    }

    func closePlay() {
        surface.closePlay()
    }

    func reconnectPlayTarget() {
        surface.reconnectPlayTarget()
    }

    func onScreenPad(_ event: OnScreenPadEvent) {
        surface.onScreen.apply(event)
    }

    func tapOnScreenTouchpad() {
        surface.onScreen.tapTouchpad()
    }

    func onScreenTouch(_ event: TouchSurfaceEvent) {
        surface.onScreen.touch(event)
    }

    func setPlayOverlayOpacity(_ value: Double) {
        surface.padArrange.setOverlayOpacity(value)
    }

    func setPadStickBehavior(_ behavior: PadStickBehavior) {
        surface.padArrange.setStickBehavior(behavior)
    }

    func setPadHapticsEnabled(_ enabled: Bool) {
        surface.padArrange.setHapticsEnabled(enabled)
    }

    func rememberPlayControlMode(_ mode: PlayControlMode, for pcId: String, appId: String?) {
        controlModes.remember(mode, for: pcId, appId: appId)
    }

    @discardableResult
    func hideGamepadOverlayForPhysicalController(for pcId: String, appId: String?, isDesktop: Bool) -> Bool {
        controlModes.hideGamepadForPhysicalController(for: pcId, appId: appId, isDesktop: isDesktop)
    }

    func updatePictureViewportTransform(zoom: Float, panX: Float, panY: Float) {
        orchestrator.updatePictureViewportTransform(zoom: zoom, panX: panX, panY: panY)
    }
}
