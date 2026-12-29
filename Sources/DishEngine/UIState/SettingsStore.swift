// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Thin Layer-4 `@Observable` UI store exposing preferences, 3-tier stream
/// settings defaults/overrides, display metrics, controller DB settings, and
/// StoreKit support tips (`ERR-R4-17`: 5 flat refs).
@MainActor
@Observable
package final class SettingsStore {
    @ObservationIgnored private let lifecycle: AppLifecycleCoordinator
    @ObservationIgnored private let supportTips: SupportTipsCoordinator
    @ObservationIgnored private let streamSettings: StreamSettingsCoordinator
    @ObservationIgnored private let diagnostics: DiagnosticsAndReportCoordinator
    @ObservationIgnored private let surface: PlaySurfaceCoordinator
    @ObservationIgnored private let screen: ScreenSessionManager

    init(
        lifecycle: AppLifecycleCoordinator,
        supportTips: SupportTipsCoordinator,
        streamSettings: StreamSettingsCoordinator,
        diagnostics: DiagnosticsAndReportCoordinator,
        surface: PlaySurfaceCoordinator,
        screen: ScreenSessionManager
    ) {
        self.lifecycle = lifecycle
        self.supportTips = supportTips
        self.streamSettings = streamSettings
        self.diagnostics = diagnostics
        self.surface = surface
        self.screen = screen
    }

    // MARK: - Facts

    package var preferencesFacts: PreferencesFacts {
        lifecycle.preferencesFacts
    }

    package var globalStreamDefaults: StreamQuickSettings {
        streamSettings.globalStreamDefaults
    }

    package var displayMetrics: ScreenDisplayMetrics {
        streamSettings.displayMetrics
    }

    package var telemetryHudMode: TelemetryHudMode {
        lifecycle.telemetryHudMode
    }

    package var supportFacts: SupportFacts {
        supportTips.supportFacts
    }

    package var controllerDbFacts: ControllerDbFacts {
        diagnostics.controllerDbFacts
    }

    package func streamCapabilityGate(for pcId: String? = nil) -> StreamCapabilityGate {
        streamSettings.streamCapabilityGate(for: pcId)
    }

    package func pcStreamSettingsFacts(for pcId: String) -> PcStreamSettingsFacts {
        streamSettings.pcStreamSettingsFacts(for: pcId)
    }

    package func quickSettings(for pcId: String) -> StreamQuickSettings {
        streamSettings.quickSettings(for: pcId)
    }

    package func perPcSparseSettings(for pcId: String) -> SparseStreamSettings {
        streamSettings.perPcSparseSettings(for: pcId)
    }

    package func perGameSparseSettings(for pcId: String, appId: String) -> SparseStreamSettings {
        streamSettings.perGameSparseSettings(for: pcId, appId: appId)
    }

    package func hasPerGameOverrides(for pcId: String, appId: String) -> Bool {
        streamSettings.hasPerGameOverrides(for: pcId, appId: appId)
    }

    package func inheritedStreamSettings(for pcId: String, appId: String?) -> StreamQuickSettings {
        streamSettings.inheritedStreamSettings(for: pcId, appId: appId)
    }

    package func resolvedStreamSettings(
        for pcId: String,
        appId: String? = nil,
        includeLiveSession: Bool = true
    ) -> StreamQuickSettings {
        streamSettings.resolvedStreamSettings(for: pcId, appId: appId, includeLiveSession: includeLiveSession)
    }

    // MARK: - Intents

    package func setDeviceName(_ name: String) {
        lifecycle.setDeviceName(name)
    }

    package func setKeepScreenOn(_ enabled: Bool) {
        lifecycle.setKeepScreenOn(enabled)
    }

    package func setDimAfter(_ delay: DimDelay) {
        lifecycle.setDimAfter(delay)
    }

    package func setAppearance(_ appearance: Appearance) {
        lifecycle.setAppearance(appearance)
    }

    package func setCrashReportingEnabled(_ enabled: Bool) {
        lifecycle.setCrashReportingEnabled(enabled)
    }

    package func setPlayTelemetryHudEnabled(_ enabled: Bool) {
        lifecycle.setPlayTelemetryHudEnabled(enabled)
    }

    package func setTelemetryHudMode(_ mode: TelemetryHudMode) {
        lifecycle.setTelemetryHudMode(mode)
    }

    package func updateGlobalStreamSettings(_ mutate: (inout StreamQuickSettings) -> Void) {
        streamSettings.updateGlobalStreamSettings(mutate)
    }

    package func resetGlobalStreamSettings() {
        streamSettings.resetGlobalStreamSettings()
    }

    package func updateQuickSettings(for pcId: String, _ mutate: (inout StreamQuickSettings) -> Void) {
        streamSettings.updateQuickSettings(for: pcId, mutate)
    }

    package func resetQuickSettings(for pcId: String) {
        streamSettings.resetQuickSettings(for: pcId)
    }

    package func updatePerPcSparseSettings(for pcId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        streamSettings.updatePerPcSparseSettings(for: pcId, mutate)
    }

    package func resetPerPcKnob(_ knob: StreamSettingKnob, for pcId: String) {
        streamSettings.resetPerPcKnob(knob, for: pcId)
    }

    package func updatePerGameSparseSettings(for pcId: String, appId: String, _ mutate: (inout SparseStreamSettings) -> Void) {
        streamSettings.updatePerGameSparseSettings(for: pcId, appId: appId, mutate)
    }

    package func resetPerGameKnob(_ knob: StreamSettingKnob, for pcId: String, appId: String) {
        streamSettings.resetPerGameKnob(knob, for: pcId, appId: appId)
    }

    package func resetPerGameSettings(for pcId: String, appId: String) {
        streamSettings.resetPerGameSettings(for: pcId, appId: appId)
    }

    package func setControllerDbChecks(_ enabled: Bool) {
        diagnostics.setControllerDbChecks(enabled)
    }

    package func checkControllerDbNow() {
        diagnostics.checkControllerDbNow()
    }

    @discardableResult
    package func loadTips() -> Task<Void, Never> {
        supportTips.loadTips()
    }

    @discardableResult
    package func tip(_ tier: TipTier) -> Task<Void, Never> {
        supportTips.tip(tier)
    }

    @discardableResult
    package func restoreTips() -> Task<Void, Never> {
        supportTips.restoreTips()
    }

    package func updateDisplayMetrics(_ metrics: ScreenDisplayMetrics) {
        screen.updateDisplayMetrics(metrics)
    }

    package func updateClientFormFactor(isTablet: Bool) {
        surface.updateClientFormFactor(isTablet: isTablet)
    }

    package func updateNowPlayingTitle(_ title: String) {
        screen.updateNowPlayingTitle(title)
    }

    package func updateAcceptLanguage(_ language: String?) {
        screen.updateAcceptLanguage(language)
    }
}
