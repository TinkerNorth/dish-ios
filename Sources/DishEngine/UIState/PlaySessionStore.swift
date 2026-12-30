// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import Foundation
import Observation

/// Thin Layer-4 `@Observable` UI store exposing the 4 narrow Play slices
/// (`hasActivePictureStream`, `homePlayCardsFacts`, `activePictureFacts`,
/// `playOverlayFacts`), isolated 2 Hz telemetry reads, lock-free frame handoff,
/// and Play/Overlay/Audio/Multi-Stream/Desktop-Input intents (`ERR-R4-17`: 7 flat refs).
@MainActor
@Observable
package final class PlaySessionStore {
    @ObservationIgnored private let screen: ScreenSessionManager
    @ObservationIgnored private let playOverlay: PlayOverlayController
    @ObservationIgnored private let surface: PlaySurfaceCoordinator
    @ObservationIgnored private let orchestrator: PlayScreenOrchestrator
    @ObservationIgnored private let desktopInput: PlayDesktopInputCoordinator
    @ObservationIgnored private let streamSettings: StreamSettingsCoordinator
    @ObservationIgnored private let lifecycle: AppLifecycleCoordinator

    init(
        screen: ScreenSessionManager,
        playOverlay: PlayOverlayController,
        surface: PlaySurfaceCoordinator,
        orchestrator: PlayScreenOrchestrator,
        desktopInput: PlayDesktopInputCoordinator,
        streamSettings: StreamSettingsCoordinator,
        lifecycle: AppLifecycleCoordinator
    ) {
        self.screen = screen
        self.playOverlay = playOverlay
        self.surface = surface
        self.orchestrator = orchestrator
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

    package var screenPlayFacts: ScreenPlayFacts {
        orchestrator.screenPlayFacts
    }

    package var playFacts: PlayFacts? {
        surface.playFacts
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

    package var padHybridPreset: HybridPreset {
        surface.padArrange.hybridPreset
    }

    package var playQuickPillVisibility: QuickPillVisibility {
        surface.padArrange.quickPillVisibility
    }

    package var desktopTouchStyle: DesktopTouchStyle {
        desktopInput.desktopTouchStyle
    }

    package var telemetryHudMode: TelemetryHudMode {
        lifecycle.telemetryHudMode
    }

    package var activePictureStreamPcId: String? {
        streamSettings.activePictureStreamPcId
    }

    package var activePictureStreamAppId: String? {
        streamSettings.activePictureStreamAppId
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

    package func activePlayControlMode(for screenPlay: ScreenPlayFacts) -> PlayControlMode? {
        orchestrator.activePlayControlMode(for: screenPlay)
    }

    package func resolvedPlayControlMode(for pcId: String, appId: String?, isDesktop: Bool) -> PlayControlMode {
        orchestrator.resolvedPlayControlMode(for: pcId, appId: appId, isDesktop: isDesktop)
    }

    package func isLocalAudioMuted(for pcId: String) -> Bool {
        orchestrator.isLocalAudioMuted(for: pcId)
    }

    package func sessionInputMode(for pcId: String) -> SessionInputMode {
        desktopInput.sessionInputMode(for: pcId)
    }
}

package extension PlaySessionStore {

    // MARK: - Grouped Intents

    func performOverlay(_ intent: PlayOverlayIntent) {
        switch intent {
        case .toggle: playOverlay.toggle()
        case let .summon(focus): playOverlay.summon(initialFocus: focus)
        case .dismiss: playOverlay.dismiss()
        case let .openSubmenu(submenu, opener): playOverlay.openSubmenu(submenu, from: opener)
        case let .closeSubmenu(submenu): playOverlay.closeSubmenu(submenu)
        case let .openConfirmation(confirm): playOverlay.openConfirmation(confirm)
        case .dismissConfirmation: playOverlay.dismissConfirmation()
        case let .popBack(summon): playOverlay.popBack(summonWhenEmpty: summon)
        case let .setHold(hold, active): playOverlay.setHold(hold, active: active)
        case .noteInteraction: playOverlay.noteInteraction()
        case let .setOverlayPaused(paused): playOverlay.setOverlayPaused(paused)
        case let .setVoiceOverActive(active): playOverlay.setVoiceOverActive(active)
        }
    }

    func performQuickSettings(_ intent: LiveQuickSettingsIntent) {
        switch intent {
        case let .update(mutate): streamSettings.updateActivePictureQuickSettings(mutate)
        case let .updateDebounced(mutate): streamSettings.scheduleDebouncedQuickSettings(mutate)
        case .flushDebounced: streamSettings.flushDebouncedQuickSettings()
        case .cancelDebounced: streamSettings.cancelDebouncedQuickSettings()
        case .resetAll: streamSettings.resetActivePictureQuickSettings()
        case .resetVideo: streamSettings.resetActiveVideoQuickSettings()
        case .resetAudio: streamSettings.resetActiveAudioQuickSettings()
        case .saveForCurrentGame: streamSettings.saveActiveSessionSettingsForCurrentGame()
        case .saveForCurrentPc: streamSettings.saveActiveSessionSettingsForCurrentPc()
        case .saveVideoForCurrentGame: streamSettings.saveActiveVideoSettingsForCurrentGame()
        case .saveVideoForCurrentPc: streamSettings.saveActiveVideoSettingsForCurrentPc()
        case .saveAudioForCurrentGame: streamSettings.saveActiveAudioSettingsForCurrentGame()
        case .saveAudioForCurrentPc: streamSettings.saveActiveAudioSettingsForCurrentPc()
        }
    }

    func performDesktopInput(_ intent: DesktopInputIntent) {
        switch intent {
        case let .keyboard(down, hidUsage, modifiers):
            desktopInput.sendDesktopKeyboard(down: down, hidUsage: hidUsage, modifiers: modifiers)
        case let .text(text):
            desktopInput.sendDesktopText(text)
        case let .pointerAbs(xNorm, yNorm, buttons):
            desktopInput.sendDesktopPointerAbs(xNorm: xNorm, yNorm: yNorm, buttons: buttons)
        case let .pointerRel(dx, dy, buttons, scrollV, scrollH):
            desktopInput.sendDesktopPointerRel(dx: dx, dy: dy, buttons: buttons, scrollV: scrollV, scrollH: scrollH)
        case let .touch(contacts):
            desktopInput.sendDesktopTouch(contacts)
        case let .pen(event):
            desktopInput.sendDesktopPen(event)
        case .toggleSessionInputMode:
            desktopInput.toggleSessionInputMode()
        case let .setTouchStyle(style):
            desktopInput.setDesktopTouchStyle(style)
        case .startHardware:
            desktopInput.startHardwareKeyboardMouse()
        case .stopHardware:
            desktopInput.stopHardwareKeyboardMouse()
        case let .setHardwareOverlayVisible(visible):
            desktopInput.setHardwareOverlayVisible(visible)
        case let .setTvOverlayOrShellFocused(focused):
            desktopInput.setTvOverlayOrShellFocused(focused)
        case let .setVirtualMouseKeyboardHandler(handler):
            desktopInput.setDesktopVirtualMouseKeyboardHandler(handler)
        }
    }

    func performScreen(_ intent: PlayScreenIntent, on pcId: String) {
        switch intent {
        case let .setVideoTarget(target):
            Task { [weak screen] in await screen?.setVideoTarget(target, on: pcId) }
        case let .setPreferredDestination(target):
            screen.setPreferredDestination(target, on: pcId)
        case let .setSoundHere(enabled):
            Task { [weak screen] in await screen?.setSoundHere(enabled, on: pcId) }
        case .setSoundOff:
            Task { [weak screen] in await screen?.setSoundOff(on: pcId) }
        case .setSoundWithPicture:
            Task { [weak screen] in await screen?.setSoundWithPicture(on: pcId) }
        case .stopStreaming:
            orchestrator.stopScreenStreaming(on: pcId)
        case let .closeApp(appId):
            orchestrator.closeScreenApp(appId, on: pcId)
        case let .forceCloseApp(appId):
            orchestrator.forceCloseScreenApp(appId, on: pcId)
        case .startTargetsPolling:
            screen.startTargetPolling(for: pcId)
        case .stopTargetsPolling:
            screen.cancelTargetPolling(for: pcId)
        case let .setLocalAudioMuted(muted):
            orchestrator.setLocalAudioMuted(muted, for: pcId)
        case let .setAudioRoute(choice):
            orchestrator.setAudioStreamRoute(choice, for: pcId)
        case let .setAudioSource(source):
            streamSettings.setAudioStreamSource(source, for: pcId)
        default:
            performMultiStreamIntent(intent, on: pcId)
        }
    }

    private func performMultiStreamIntent(_ intent: PlayScreenIntent, on pcId: String) {
        switch intent {
        case .clearMultiStreamConflict:
            screen.clearMultiStreamConflict(for: pcId)
        case let .joinMultiStream(mode, appId):
            orchestrator.joinMultiStream(mode: mode, appId: appId, on: pcId)
        case let .switchMultiStreamDisplay(displayId):
            playOverlay.noteInteraction()
            Task { [weak screen] in _ = await screen?.switchMultiStreamDisplay(displayId, on: pcId) }
        case let .updateStreamInputPolicy(policy, streamId):
            playOverlay.noteInteraction()
            Task { [weak screen] in _ = await screen?.updateStreamInputPolicy(policy, streamId: streamId, on: pcId) }
        case let .stopPeerStream(streamId):
            playOverlay.noteInteraction()
            Task { [weak screen] in _ = await screen?.stopPeerStream(streamId, stopApp: false, on: pcId) }
        case let .setRosterPanicMute(muted):
            playOverlay.noteInteraction()
            Task { [weak screen] in _ = await screen?.setRosterPanicMute(muted, on: pcId) }
        case .refreshHostDisplays:
            orchestrator.refreshHostDisplays(for: pcId)
        case .refreshStreamsRoster:
            orchestrator.refreshStreamsRoster(for: pcId)
        case let .setCastOverlayMode(mode):
            Task { [weak screen] in _ = await screen?.setCastOverlayMode(mode, on: pcId) }
        default:
            break
        }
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

    func togglePicturePlaySound() {
        orchestrator.togglePicturePlaySound()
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

    func setPlayRumble(_ on: Bool) {
        surface.setPlayRumble(on)
    }

    func setPlayMotion(_ on: Bool) {
        surface.setPlayMotion(on)
    }

    func setPlayEmulateAs(_ pad: EmulatedPad) {
        surface.setPlayEmulateAs(pad)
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

    func setPadHybridPreset(_ preset: HybridPreset) {
        surface.padArrange.setHybridPreset(preset)
    }

    func setPlayQuickPillVisibility(_ visibility: QuickPillVisibility) {
        surface.padArrange.setQuickPillVisibility(visibility)
    }

    func rememberPlayControlMode(_ mode: PlayControlMode, for pcId: String, appId: String?) {
        orchestrator.rememberPlayControlMode(mode, for: pcId, appId: appId)
    }

    @discardableResult
    func hideGamepadOverlayForPhysicalController(for pcId: String, appId: String?, isDesktop: Bool) -> Bool {
        orchestrator.hideGamepadOverlayForPhysicalController(for: pcId, appId: appId, isDesktop: isDesktop)
    }

    func updatePictureViewportTransform(zoom: Float, panX: Float, panY: Float) {
        orchestrator.updatePictureViewportTransform(zoom: zoom, panX: panX, panY: panY)
    }

    func setSessionInputMode(_ mode: SessionInputMode, for pcId: String) {
        desktopInput.setSessionInputMode(mode, for: pcId)
    }

    @discardableResult
    func reconcileInputOwnership(tvOverlayOrShellFocused focusedOverride: Bool? = nil) -> InputOwnershipPlan {
        desktopInput.reconcileInputOwnership(tvOverlayOrShellFocused: focusedOverride)
    }
}
