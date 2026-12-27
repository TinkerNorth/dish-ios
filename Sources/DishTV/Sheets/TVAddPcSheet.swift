// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Single-field `Add PC` sheet (`D-97`, `D-98`): probes `host[:port]` in
/// `< 800 ms` across Satellite, Sunshine, Apollo, Vibepollo, Wolf, and
/// Punktfunk automatically, with iPhone Continuity Keyboard support and a
/// collapsed `Advanced` section for explicit protocol or UDP port override.
package struct TVAddPcSheet: View {
    let onDismiss: @MainActor () -> Void

    @Environment(AppModel.self) private var model

    @State private var address = ""
    @State private var udpPort = ""
    @State private var showAdvanced = false
    @State private var protocolOverride: HostProtocolKind?
    @State private var probing = false
    @State private var errorMessage: String?

    private let words = L10n.app

    package init(onDismiss: @escaping @MainActor () -> Void) {
        self.onDismiss = onDismiss
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: DishSpace.s6) {
            Text(words.tvAddPc)
                .font(DishFont.title)
                .foregroundStyle(DishTheme.onSurface)
            Text(words.tvAddPcPrompt)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.muted)
            TextField(words.addressExample, text: $address)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(connectHost)
                .accessibilityIdentifier("tv.addPc.addressField")
            if probing {
                HStack(spacing: DishSpace.s4) {
                    ProgressView()
                    Text(words.tvProbingHost)
                        .font(DishFont.detail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.error)
                    .accessibilityIdentifier("tv.addPc.error")
            }
            advancedSection
            HStack(spacing: DishSpace.s6) {
                Button(words.connect, action: connectHost)
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled))
                    .disabled(probing || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("tv.addPc.connect")
                Button(words.cancel, action: cancelSheet)
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle))
                    .accessibilityIdentifier("tv.addPc.cancel")
            }
            Spacer(minLength: 0)
        }
        .tvOverscanSafeArea()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DishTheme.background.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.addPcSheet")
    }

    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            Button { showAdvanced.toggle() } label: {
                HStack(spacing: DishSpace.s3) {
                    Text(words.advanced)
                    Image(systemName: DishSymbol.disclosure)
                }
            }
            .buttonStyle(TVActionButtonStyle(emphasis: .subtle, compact: true))
            .accessibilityIdentifier("tv.addPc.advancedToggle")

            if showAdvanced {
                HStack(spacing: DishSpace.s4) {
                    protocolButton(title: words.moonlightAuto, value: nil)
                    protocolButton(title: words.setupSatellite, value: .satellite)
                    protocolButton(title: words.moonlight, value: .moonlight)
                }
                .focusSection()
                if protocolOverride != .moonlight {
                    TextField(words.defaultPortPlaceholder, text: $udpPort)
                        .accessibilityIdentifier("tv.addPc.udpField")
                }
            }
        }
    }

    private func protocolButton(title: String, value: HostProtocolKind?) -> some View {
        Button(title) { protocolOverride = value }
            .buttonStyle(TVActionButtonStyle(emphasis: protocolOverride == value ? .tonal : .subtle, compact: true))
    }

    private func connectHost() {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if case let .invalid(reason) = parseHostAddress(trimmed) {
            errorMessage = switch reason {
            case .unbracketedIPv6: words.ipv6BracketsRequired
            case .invalidPort, .invalidUdpPort: words.invalidPort
            case .empty, .invalidHost: words.invalidAddress
            }
            return
        }
        errorMessage = nil
        probing = true
        let forced = protocolOverride
        let portText = udpPort
        Task { @MainActor in
            let detected = await model.probeAndConnectHost(trimmed, udpPort: portText, forcedProtocol: forced)
            probing = false
            if detected == nil {
                errorMessage = words.tvHostDidNotAnswer
            } else {
                onDismiss()
            }
        }
    }

    private func cancelSheet() {
        model.cancelCustomConnection()
        onDismiss()
    }
}
