// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Single root shell-owned 10-foot pairing sheet (`D-96`, `D-97`, `D-98`):
/// - Left (Path B — Primary on TV): giant `64 pt` tabular code + countdown +
///   Companion QR handoff (`CIQRCodeGenerator`) + `Rename this Apple TV`.
/// - Right (Path A): native 4-drum `TVPinPicker` (zero painful tvOS QWERTY
///   keyboard!) whose wrong-PIN errors remain strictly isolated from Path B.
/// - Moonlight / Sunshine / Apollo / Vibepollo / Wolf / Punktfunk: vendor-accurate
///   OTP instructions + scannable QR code for the host's web UI!
package struct TVPairSheet: View {
    private enum PairFocus: Hashable {
        case cancel
        case rename
        case retry
        case submitPin
    }

    let serverId: String
    let onDismiss: @MainActor () -> Void

    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(SettingsStore.self) private var settingsStore
    @FocusState private var sheetFocus: PairFocus?
    @State private var pickerModel = TVPinPickerModel()
    @State private var renaming = false
    @State private var nameDraft = ""
    @State private var finished = false

    private let words = L10n.app

    package init(serverId: String, onDismiss: @escaping @MainActor () -> Void) {
        self.serverId = serverId
        self.onDismiss = onDismiss
    }

    package var body: some View {
        let viewState = tvPairSheetViewState(
            pairing: connectionsStore.openPairing,
            moonlight: connectionsStore.openMoonlightPairing,
            serverId: serverId,
            deviceName: settingsStore.preferencesFacts.deviceName,
            words: words
        )
        Group {
            switch viewState.kind {
            case let .satellite(sat):
                satelliteBody(sat)
                    .onChange(of: sat.pathAError) { _, error in
                        if error != nil {
                            pickerModel.reset()
                        }
                    }
            case let .moonlight(ml):
                moonlightBody(ml)
            case .ended:
                DishTheme.background
                    .ignoresSafeArea()
                    .onAppear {
                        finished = true
                        onDismiss()
                    }
            }
        }
        .onDisappear {
            if !finished {
                connectionsStore.cancelPairing(serverId)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.pairSheet")
    }

    private func satelliteBody(_ sat: TVPairSheetViewState.SatelliteState) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                HStack {
                    Text(sat.title)
                        .font(DishFont.title)
                        .foregroundStyle(DishTheme.onSurface)
                    Spacer(minLength: 0)
                    Button(words.cancel, action: cancelPairing)
                        .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
                        .focused($sheetFocus, equals: .cancel)
                        .accessibilityIdentifier("tv.pair.cancel")
                }
                .focusSection()
                HStack(alignment: .top, spacing: DishSpace.s12) {
                    pathBColumn(sat)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    pathAColumn(sat)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .tvOverscanSafeArea()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DishTheme.background.ignoresSafeArea())
    }

    private func pathBColumn(_ sat: TVPairSheetViewState.SatelliteState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s6) {
            SectionEyebrow(title: sat.pathBTitle, color: DishTheme.primary)
            Text(sat.pathBCode)
                .font(DishFont.numeric)
                .tracking(DishSize.clientPinTracking)
                .foregroundStyle(DishTheme.primary)
                .accessibilityIdentifier("pair.clientPin")
            Text(sat.pathBDescription)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.muted)
            HStack(spacing: DishSpace.s4) {
                if sat.pathBWaiting {
                    ProgressView()
                }
                Text(sat.pathBStatus)
                    .font(DishFont.detail)
                    .foregroundStyle(sat.pathBStatusColor)
                    .accessibilityIdentifier("tv.pair.pathBStatus")
            }
            if let retryTitle = sat.pathBRetryTitle {
                Button(retryTitle) { connectionsStore.newCode(serverId) }
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                    .focused($sheetFocus, equals: .retry)
                    .accessibilityIdentifier("tv.pair.tryAgain")
            }
            companionQrSection(sat)
            renameSection(sat)
            Spacer(minLength: 0)
        }
        .padding(DishSpace.s8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surface)
        )
        .focusSection()
    }

    private func pathAColumn(_ sat: TVPairSheetViewState.SatelliteState) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s6) {
            SectionEyebrow(title: sat.pathAHint, color: DishTheme.muted)
            Text(sat.pathAPrompt)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.onSurface)
            TVPinPicker(
                model: $pickerModel,
                enabled: sat.pathAEnabled,
                errorHighlight: sat.pathAError != nil,
                onSubmit: { pin in connectionsStore.submitPin(serverId, pin: pin) },
                onEscapeLeft: { sheetFocus = .rename },
                onEscapeRight: { sheetFocus = .submitPin }
            )
            if sat.pathASubmitting {
                ProgressView()
            }
            if let error = sat.pathAError {
                Text(error)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.error)
                    .accessibilityIdentifier("tv.pair.pathAError")
            }
            Button(words.done) { connectionsStore.submitPin(serverId, pin: pickerModel.pinString) }
                .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                .focused($sheetFocus, equals: .submitPin)
                .disabled(!sat.pathAEnabled)
                .accessibilityIdentifier("tv.pair.submitPin")
            Spacer(minLength: 0)
        }
        .padding(DishSpace.s8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surface)
        )
        .focusSection()
    }

    @ViewBuilder
    private func companionQrSection(_ sat: TVPairSheetViewState.SatelliteState) -> some View {
        if let qrImage = TVQRCodeGenerator.generate(from: sat.companionQrPayload, scale: 6) {
            HStack(spacing: DishSpace.s5) {
                DishQRCodeSurface(
                    image: qrImage,
                    size: DishSize.welcomeMark,
                    padding: DishSpace.s2,
                    cornerRadius: TVMetrics.tileRadius
                )
                .accessibilityIdentifier("tv.pair.companionQr")
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    Text(words.tvScanWithPhone)
                        .font(DishFont.subheadline.weight(.semibold))
                        .foregroundStyle(DishTheme.onSurface)
                    Text(words.tvCompanionQrHint)
                        .font(DishFont.caption)
                        .foregroundStyle(DishTheme.muted)
                }
            }
        }
    }

    @ViewBuilder
    private func renameSection(_ sat: TVPairSheetViewState.SatelliteState) -> some View {
        if renaming {
            HStack(spacing: DishSpace.s4) {
                TextField(words.appleTV, text: $nameDraft)
                    .onSubmit(commitRename)
                Button(words.done, action: commitRename)
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled, compact: true))
                Button(words.cancel, action: cancelRename)
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            }
            #if os(tvOS)
            .onExitCommand(perform: cancelRename)
            #endif
        } else {
            Button(words.tvRenameThisAppleTV) {
                nameDraft = sat.deviceName
                renaming = true
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            .focused($sheetFocus, equals: .rename)
        }
    }

    private func moonlightBody(_ ml: TVPairSheetViewState.MoonlightState) -> some View {
        VStack(spacing: DishSpace.s8) {
            Text(ml.title)
                .font(DishFont.title)
                .foregroundStyle(DishTheme.onSurface)
            Text(ml.prompt)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.muted)
                .multilineTextAlignment(.center)
            if !ml.pin.isEmpty {
                Text(ml.pin)
                    .font(DishFont.numeric)
                    .tracking(DishSize.clientPinTracking)
                    .foregroundStyle(DishTheme.primary)
                    .accessibilityIdentifier("tv.pair.moonlightPin")
            }
            if ml.waiting {
                ProgressView()
            }
            if let url = ml.webUiUrl {
                moonlightWebUiQr(url: url)
            }
            if let error = ml.errorText {
                Text(error)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.error)
            }
            HStack(spacing: DishSpace.s6) {
                if let retry = ml.retryTitle {
                    Button(retry) { connectionsStore.newCode(serverId) }
                        .buttonStyle(TVActionButtonStyle(emphasis: .tonal))
                }
                Button(words.cancel, action: cancelPairing)
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle))
                    .accessibilityIdentifier("tv.pair.cancel")
            }
        }
        .tvOverscanSafeArea()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DishTheme.background.ignoresSafeArea())
    }

    @ViewBuilder
    private func moonlightWebUiQr(url: URL) -> some View {
        if let qr = TVQRCodeGenerator.generate(from: url.absoluteString, scale: 8) {
            HStack(spacing: DishSpace.s6) {
                DishQRCodeSurface(
                    image: qr,
                    size: DishSize.welcomeMark + DishSpace.s12,
                    padding: DishSpace.s3,
                    cornerRadius: TVMetrics.tileRadius
                )
                VStack(alignment: .leading, spacing: DishSpace.s2) {
                    Text(words.openWebUiAction)
                        .font(DishFont.headline)
                        .foregroundStyle(DishTheme.onSurface)
                    Text(url.absoluteString)
                        .font(DishFont.monoDetail)
                        .foregroundStyle(DishTheme.primary)
                }
            }
        }
    }

    private func commitRename() {
        connectionsStore.renameThisIPhone(serverId, to: nameDraft)
        renaming = false
        sheetFocus = .rename
    }

    private func cancelRename() {
        renaming = false
        sheetFocus = .rename
    }

    private func cancelPairing() {
        finished = true
        connectionsStore.cancelPairing(serverId)
        onDismiss()
    }
}
