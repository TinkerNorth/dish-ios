// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Apple TV Diagnostics page (`D-97`, `D-102`): surfaces `UIScreen.maximumFramesPerSecond`,
/// `UIScreen.calibratedLatency`, 500 KB `UserDefaults` footprint, Local Network
/// status, active PC sessions + actionable single-fix hints, and live events.
package struct TVDiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @Environment(TVShellState.self) private var shell

    private let words = L10n.app

    package var body: some View {
        let diag = model.diagnosticsFacts
        let display = shell.displayDiagnostics
        let usedKb = max(1, (display.userDefaultsBytes + 1023) / 1024)

        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s12) {
                hardwareSection(display: display, usedKb: usedKb)
                sessionsSection
                eventsSection(diag.events)
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(words.diagnostics)
        .onAppear { _ = model.pageAppeared(.diagnostics) }
        .onDisappear { model.pageDisappeared(.diagnostics) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.diagnostics")
    }

    private func hardwareSection(display: TVDisplayDiagnostics, usedKb: Int) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            TVSectionHeader(title: words.thisAppleTV)
            infoRow(label: words.tvRefreshRate, value: words.hertz(display.maxFramesPerSecond))
            infoRow(
                label: words.tvCalibratedLatency,
                value: display.calibratedLatencyMs.map(words.latency) ?? words.notAvailable
            )
            infoRow(label: words.localNetwork, value: localNetworkText(model.localNetworkStatus))
            infoRow(label: words.tvUserDefaultsBudget, value: words.tvMemoryKbOfLimit(usedKb, 500))
            if display.storageLimitExceeded {
                Text(words.tvStorageLimitWarning)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.warning)
            }
        }
    }

    private var sessionsSection: some View {
        let pcs = model.screenPlayFacts.pcs
        return VStack(alignment: .leading, spacing: DishSpace.s4) {
            TVSectionHeader(title: words.pcs)
            if pcs.isEmpty {
                Text(words.noPCsForDiagnostics)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
            } else {
                ForEach(pcs) { pc in
                    VStack(alignment: .leading, spacing: DishSpace.s3) {
                        infoRow(label: pc.pcName, value: tvHostPipelineSummary(screen: pc, words: words))
                        if let fix = model.activeStreamDiagnosticFix(for: pc) {
                            let copy = tvDiagnosticFixCopy(fix)
                            HStack(spacing: DishSpace.s5) {
                                Text(copy.message)
                                    .font(DishFont.detail)
                                    .foregroundStyle(DishTheme.warning)
                                Spacer(minLength: 0)
                                Button(copy.actionTitle) {
                                    model.applyStreamDiagnosticFix(fix, for: pc.id)
                                }
                                .buttonStyle(TVActionButtonStyle(emphasis: .tonal, compact: true))
                            }
                        }
                    }
                }
            }
        }
    }

    private func eventsSection(_ events: [DiagnosticsEvent]) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s4) {
            TVSectionHeader(title: words.events)
            if events.isEmpty {
                Text(words.noEventsYet)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
            } else {
                ForEach(events.prefix(12)) { event in
                    Text(eventSummary(event))
                        .font(DishFont.monoDetail)
                        .foregroundStyle(DishTheme.muted)
                }
            }
        }
    }

    private func infoRow(label: String, value: String) -> some View {
        HStack(spacing: DishSpace.s6) {
            Text(label)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Spacer(minLength: 0)
            Text(value)
                .font(DishFont.mono)
                .foregroundStyle(DishTheme.primary)
        }
        .padding(.horizontal, DishSpace.s8)
        .padding(.vertical, DishSpace.s5)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surface)
        )
    }

    private func localNetworkText(_ status: LocalNetworkStatus) -> String {
        switch status {
        case .allowed: words.localNetworkAllowed
        case .denied: words.localNetworkDenied
        case .unknown: words.localNetworkNotAsked
        }
    }

    private func eventSummary(_ event: DiagnosticsEvent) -> String {
        let subjectText: String = switch event.subject {
        case let .named(name): name
        case .onScreenGamepad: words.onScreenController
        }
        return switch event.kind {
        case .linkAppeared: words.eventLinkAppeared(subjectText, String(describing: event.to))
        case .linkChanged: words.eventLinkChanged(subjectText, String(describing: event.from), String(describing: event.to))
        case .linkRemoved: words.eventLinkRemoved(subjectText)
        case .padAttached: words.eventPadAttached(subjectText)
        case .padDetached: words.eventPadDetached(subjectText)
        case .padBound: words.eventPadBound(subjectText, event.host)
        case .padUnbound: words.eventPadUnbound(subjectText, event.host)
        }
    }
}

/// Shared StoreKit 2 Universal Purchase tips on Apple TV (`D-97`).
package struct TVSupportView: View {
    @Environment(AppModel.self) private var model

    private let words = L10n.app

    package var body: some View {
        let support = model.supportFacts
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                Text(words.supportDish)
                    .font(DishFont.largeTitle)
                    .foregroundStyle(DishTheme.onSurface)
                Text(words.supportPitch)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
                shelfView(support)
                momentView(support.moment)
                Button(words.restorePurchases) { _ = model.restoreTips() }
                    .buttonStyle(TVActionButtonStyle(emphasis: .subtle))
                    .disabled(support.busy)
                Text(words.supportFootnote)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(words.supportDish)
        .onAppear { _ = model.loadTips() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.support")
    }

    @ViewBuilder
    private func shelfView(_ support: SupportFacts) -> some View {
        switch support.shelf {
        case .loading:
            ProgressView()
        case .unavailable:
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                Text(words.tipsUnavailable)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
                Button(words.tryAgain) { _ = model.loadTips() }
                    .buttonStyle(TVActionButtonStyle(emphasis: .tonal))
            }
        case let .ready(products):
            HStack(spacing: DishSpace.s6) {
                ForEach(products, id: \.tier) { product in
                    Button { _ = model.tip(product.tier) } label: {
                        VStack(spacing: DishSpace.s2) {
                            Text(tierTitle(product.tier))
                            Text(product.displayPrice)
                                .font(DishFont.mono)
                        }
                    }
                    .buttonStyle(TVActionButtonStyle(emphasis: .filled))
                    .disabled(support.busy)
                }
            }
            .focusSection()
        }
    }

    @ViewBuilder
    private func momentView(_ moment: TipMoment) -> some View {
        switch moment {
        case .idle, .buying, .restoring:
            EmptyView()
        case .thanked:
            Text(paragraph(words.thankYou, words.thankYouBody))
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.success)
        case .pending:
            Text(words.tipPending)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
        case .failed:
            Text(words.tipFailed)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.error)
        case .nothingToRestore:
            Text(words.nothingToRestore)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
        }
    }

    private func tierTitle(_ tier: TipTier) -> String {
        switch tier {
        case .small: words.smallTip
        case .medium: words.mediumTip
        case .large: words.largeTip
        }
    }
}

/// Apple TV Help & FAQ highlighting TV Game Mode, Match Dynamic Range / Frame Rate,
/// Menu & controller shortcuts, and Desktop virtual cursor guidance (`D-97`).
package struct TVHelpView: View {
    @Environment(TVShellState.self) private var shell

    private let words = L10n.app

    package var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                faqCard(title: words.tvGameModeHelpTitle, body: words.tvGameModeHelpBody)
                faqCard(title: words.controlsLabel, body: words.tvOverlayShortcutHint)
                faqCard(title: words.tvDesktopCursor, body: words.tvDesktopCursorHint)
                faqCard(title: words.whatIsSatellite, body: words.whatIsSatelliteAnswer)
                Button(words.getSatellite) {
                    shell.openQR(PageLink(title: words.getSatellite, url: DishLinks.satellite))
                }
                .buttonStyle(TVActionButtonStyle(emphasis: .tonal))
                .accessibilityIdentifier("tv.help.getSatelliteQr")
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(words.helpAndFaq)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.help")
    }

    private func faqCard(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: DishSpace.s3) {
            Text(title)
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            Text(body)
                .font(DishFont.body)
                .foregroundStyle(DishTheme.muted)
        }
        .padding(DishSpace.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: TVMetrics.cardRadius, style: .continuous)
                .fill(DishTheme.surface)
        )
    }
}

/// Apple TV About page: ALL external URLs open `TVLinkQRModal` (zero-browser rule!).
package struct TVAboutView: View {
    let appVersion: String

    @Environment(TVShellState.self) private var shell

    private let words = L10n.app

    package var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s8) {
                Text(words.aboutLine(appVersion))
                    .font(DishFont.title)
                    .foregroundStyle(DishTheme.onSurface)
                Text(words.lgplNotice)
                    .font(DishFont.body)
                    .foregroundStyle(DishTheme.muted)
                VStack(alignment: .leading, spacing: DishSpace.s4) {
                    qrLinkRow(id: "tv.about.website", title: words.website, url: DishLinks.website)
                    qrLinkRow(id: "tv.about.source", title: words.sourceCode, url: DishLinks.source)
                    qrLinkRow(id: "tv.about.privacy", title: words.privacyPolicy, url: DishLinks.privacy)
                    qrLinkRow(id: "tv.about.satellite", title: words.getSatellite, url: DishLinks.satellite)
                    Button { shell.settingsPath.append(.licenses) } label: {
                        HStack {
                            Text(words.openSourceLicenses)
                                .font(DishFont.headline)
                                .foregroundStyle(DishTheme.onSurface)
                            Spacer(minLength: 0)
                            Image(systemName: DishSymbol.disclosure)
                                .foregroundStyle(DishTheme.muted)
                        }
                    }
                    .buttonStyle(TVRowButtonStyle())
                    .accessibilityIdentifier("tv.about.licenses")
                }
                .focusSection()
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(words.about)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.about")
    }

    private func qrLinkRow(id: String, title: String, url: URL?) -> some View {
        Button { shell.openQR(PageLink(title: title, url: url)) } label: {
            HStack {
                Text(title)
                    .font(DishFont.headline)
                    .foregroundStyle(DishTheme.onSurface)
                Spacer(minLength: 0)
                Text(words.tvShowQrCode)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.primary)
            }
        }
        .buttonStyle(TVRowButtonStyle())
        .accessibilityIdentifier(id)
    }
}

/// Bundled third-party acknowledgements (`THIRD_PARTY.md`) on Apple TV.
package struct TVLicensesView: View {
    let noticeText: String?

    private let words = L10n.app

    package var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DishSpace.s6) {
                Text(noticeText ?? words.licenseManifestUnreadable)
                    .font(DishFont.monoDetail)
                    .foregroundStyle(DishTheme.onSurface)
            }
            .tvOverscanSafeArea()
        }
        .background(DishTheme.background.ignoresSafeArea())
        .navigationTitle(words.openSourceLicenses)
    }
}
