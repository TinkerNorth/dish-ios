// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Root Apple TV shell (`D-96`, `D-97`):
/// - Native top floating `TabView` hosting all 4 canonical `N-2` places:
///   `Home`, `Controllers`, `Connections`, `Settings`.
/// - Full-screen root `ZStack` layer for `TVPlayCover` when a live video stream
///   is active (avoiding modal presentation Menu-to-dismiss interference!).
/// - Single root shell-owned modal `.sheet` for `TVPairSheet` (pairing continuity),
///   `TVAddPcSheet`, and `TVLinkQRModal`.
package struct TVShellView: View {
    let appVersion: String
    let thirdPartyNoticeText: String?

    @Environment(PlaySessionStore.self) private var playStore
    @Environment(ConnectionsStore.self) private var connectionsStore
    @Environment(ControllersStore.self) private var controllersStore
    @Environment(TVShellState.self) private var shell

    private let words = L10n.app

    package init(appVersion: String, thirdPartyNoticeText: String?) {
        self.appVersion = appVersion
        self.thirdPartyNoticeText = thirdPartyNoticeText
    }

    package var body: some View {
        let isStreaming = playStore.hasActivePictureStream
        let layers = tvShellLayers(isStreaming: isStreaming, toast: shell.toast)
        ZStack(alignment: .bottom) {
            rootTabView
                .opacity(layers.tabsOpacity)
                .allowsHitTesting(layers.tabsEnabled)
                .disabled(!layers.tabsEnabled)
            if layers.showsPlayCover {
                TVPlayCover()
            }
            if let toast = layers.toast {
                TVToastBanner(
                    toast: toast,
                    onUndo: { slotIds in
                        controllersStore.undoAutoBoundControllers(slotIds)
                        shell.dismissToast()
                    },
                    onDismiss: shell.dismissToast
                )
                .padding(.bottom, TVMetrics.safeY)
            }
        }
        .sheet(item: modalBinding) { modal in
            modalContent(modal)
        }
        .onAppear {
            syncShellFocus(isStreaming: isStreaming, hasModal: shell.activeModal != nil)
        }
        .onChange(of: isStreaming) { _, streaming in
            if streaming {
                shell.dismissModal()
            }
            syncShellFocus(isStreaming: streaming, hasModal: shell.activeModal != nil)
        }
        .onChange(of: shell.activeModal) { _, modal in
            syncShellFocus(isStreaming: isStreaming, hasModal: modal != nil)
        }
        .onChange(of: connectionsStore.activePairingSheetId) { _, activeId in
            syncPairingModal(activeId)
        }
        .onChange(of: playStore.pendingScreenEvent) { _, envelope in
            handleScreenEvent(envelope)
        }
    }

    private func syncShellFocus(isStreaming: Bool, hasModal: Bool) {
        let focused = tvShellOwnsFocus(isStreaming: isStreaming, hasActiveModal: hasModal)
        playStore.performDesktopInput(.setTvOverlayOrShellFocused(focused))
    }

    private var rootTabView: some View {
        TabView(selection: tabBinding) {
            Tab(words.home, systemImage: DishSymbol.picture, value: TVTab.home) {
                NavigationStack(path: homePathBinding) {
                    TVHomeView()
                        .navigationDestination(for: TVRoute.self, destination: routeDestination)
                }
            }
            Tab(words.controllers, systemImage: DishSymbol.controls, value: TVTab.controllers) {
                NavigationStack(path: controllersPathBinding) {
                    TVControllersView()
                        .navigationDestination(for: TVRoute.self, destination: routeDestination)
                }
            }
            Tab(words.connections, systemImage: DishSymbol.pc, value: TVTab.connections) {
                NavigationStack(path: connectionsPathBinding) {
                    TVConnectionsView()
                        .navigationDestination(for: TVRoute.self, destination: routeDestination)
                }
            }
            Tab(words.settings, systemImage: DishSymbol.arrange, value: TVTab.settings) {
                NavigationStack(path: settingsPathBinding) {
                    TVSettingsView()
                        .navigationDestination(for: TVRoute.self, destination: routeDestination)
                }
            }
        }
        .tint(DishTheme.primary)
    }

    @ViewBuilder
    private func routeDestination(_ route: TVRoute) -> some View {
        switch route {
        case let .pcDetail(id):
            TVConnectionDetailView(pcId: id)
        case let .allApps(pcId):
            TVAllAppsView(pcId: pcId)
        case let .gameDetail(pcId, appId):
            TVGameDetailView(pcId: pcId, appId: appId)
        case let .controllerDetail(id):
            TVControllerDetailView(slotId: id)
        case .diagnostics:
            TVDiagnosticsView()
        case .support:
            TVSupportView()
        case .about:
            TVAboutView(appVersion: appVersion)
        case .licenses:
            TVLicensesView(noticeText: thirdPartyNoticeText)
        case .help:
            TVHelpView()
        }
    }

    @ViewBuilder
    private func modalContent(_ modal: TVModal) -> some View {
        switch modal {
        case let .pair(serverId):
            TVPairSheet(serverId: serverId, onDismiss: { shell.dismissModal(if: .pair(serverId: serverId)) })
        case .addPc:
            TVAddPcSheet(onDismiss: { shell.dismissModal(if: .addPc) })
        case let .linkQR(link):
            TVLinkQRModal(link: link, onDismiss: { shell.dismissModal(if: .linkQR(link)) })
        case let .multiStreamJoin(pcId, appId):
            TVMultiStreamJoinDrawer(
                pcId: pcId,
                appId: appId,
                onDismiss: { shell.dismissModal(if: .multiStreamJoin(pcId: pcId, appId: appId)) }
            )
        }
    }

    private var tabBinding: Binding<TVTab> {
        Binding(get: { shell.selectedTab }, set: { shell.selectedTab = $0 })
    }

    private var homePathBinding: Binding<[TVRoute]> {
        Binding(get: { shell.homePath }, set: { shell.homePath = $0 })
    }

    private var controllersPathBinding: Binding<[TVRoute]> {
        Binding(get: { shell.controllersPath }, set: { shell.controllersPath = $0 })
    }

    private var connectionsPathBinding: Binding<[TVRoute]> {
        Binding(get: { shell.connectionsPath }, set: { shell.connectionsPath = $0 })
    }

    private var settingsPathBinding: Binding<[TVRoute]> {
        Binding(get: { shell.settingsPath }, set: { shell.settingsPath = $0 })
    }

    private var modalBinding: Binding<TVModal?> {
        Binding(get: { shell.activeModal }, set: { shell.activeModal = $0 })
    }

    private func syncPairingModal(_ activeId: String?) {
        if let activeId {
            if case let .pair(current) = shell.activeModal, current == activeId {
                return
            }
            shell.openPair(serverId: activeId)
        } else if case .pair = shell.activeModal {
            shell.dismissModal()
        }
    }

    private func handleScreenEvent(_ envelope: ScreenEventEnvelope?) {
        guard let envelope else { return }
        defer { playStore.consumeScreenEvent(envelope.id) }
        switch envelope.event {
        case let .controllersAutoBound(_, pcName, slotIds):
            let message = tvControllersAutoBoundMessage(
                names: controllersStore.controllerNames(for: slotIds),
                pcName: pcName,
                words: words
            )
            shell.showToast(TVToastMessage(message: message, undoTitle: words.undo, undoSlotIds: slotIds))
        case let .soundEnded(_, pcName, reason):
            shell.showToast(TVToastMessage(message: tvSoundEndedMessage(pcName: pcName, reason: reason, words: words)))
        case let .multiStreamFailed(pcId, code, fallbackDisplayId, _):
            if fallbackDisplayId != nil {
                shell.openMultiStreamJoin(pcId: pcId, appId: nil)
            } else {
                shell.showToast(TVToastMessage(message: tvMultiStreamErrorMessage(code: code, words: words)))
            }
        case .pictureFailed:
            shell.showToast(TVToastMessage(message: words.couldntShowTheScreen))
        case .soundFailed:
            shell.showToast(TVToastMessage(message: words.couldntPlayTheSound))
        case .nothingPlayable:
            shell.showToast(TVToastMessage(message: words.couldntStart))
        case let .castTargetGone(_, _, targetName):
            shell.showToast(TVToastMessage(message: words.castTargetUnavailable(targetName)))
        case .openPictureSurface, .closePictureSurface:
            break
        }
    }
}
