// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// PadArrange overlay (D-73): reposition clusters via `Fingers.swift`
/// (`.onFingers`, zero SwiftUI `DragGesture`), resize scale, show/hide optional
/// clusters, switch between all 5 skins, and reset per (skin, orientation).
struct PadArrangeView: View {
    let state: PadArrangeState
    let selectSkin: @MainActor (PadSkin) -> Void
    let updateCluster: @MainActor (PadCluster, PadClusterLayout) -> Void
    let reset: @MainActor () -> Void
    let done: @MainActor () -> Void

    @State private var selectedCluster: PadCluster = .leftStick

    var body: some View {
        ZStack {
            DishTheme.scrim.ignoresSafeArea()
            VStack(spacing: DishSpace.s6) {
                topBar
                dragCanvas
                inspectorBar
            }
            .padding(DishSpace.page)
        }
    }

    private var topBar: some View {
        HStack(spacing: DishSpace.s4) {
            SectionEyebrow(title: state.title, color: DishTheme.primary)
            Spacer()
            Menu {
                ForEach(state.skinOptions) { option in
                    Button(option.title) { selectSkin(option.skin) }
                }
            } label: {
                Label(state.skinTitle, systemImage: DishSymbol.skin)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.onSurface)
                    .padding(.horizontal, DishSpace.s6)
                    .frame(height: DishSize.padRound)
                    .background(Capsule().fill(DishTheme.surface))
            }
            Button(state.resetTitle, action: reset)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            Button(state.doneTitle, action: done)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
    }

    private var dragCanvas: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                    .fill(DishTheme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: DishSize.cardCorner, style: .continuous)
                            .strokeBorder(DishTheme.cardStroke, lineWidth: DishSize.contrastStroke)
                    )
                ForEach(PadCluster.allCases, id: \.self) { cluster in
                    clusterHandle(cluster, in: size)
                }
            }
        }
    }

    private func clusterHandle(_ cluster: PadCluster, in canvas: CGSize) -> some View {
        let layout = state.arrangement.layout(for: cluster)
        let origin = defaultPosition(for: cluster, in: canvas)
        let posX = origin.x + CGFloat(layout.offsetX)
        let posY = origin.y + CGFloat(layout.offsetY)
        return PadArrangeChip(
            title: state.title(for: cluster),
            selected: selectedCluster == cluster,
            visible: layout.visible,
            scale: CGFloat(layout.scale)
        )
        .position(x: min(max(posX, 44), max(44, canvas.width - 44)), y: min(max(posY, 28), max(28, canvas.height - 28)))
        .onFingers(Capsule()) { change in
            handleFingers(cluster: cluster, change: change)
        }
    }

    private var inspectorBar: some View {
        let layout = state.arrangement.layout(for: selectedCluster)
        return HStack(spacing: DishSpace.s6) {
            Text(state.title(for: selectedCluster))
                .font(DishFont.headline)
                .foregroundStyle(DishTheme.onSurface)
            HStack(spacing: DishSpace.s4) {
                Text(state.sizeLabel)
                    .font(DishFont.detail)
                    .foregroundStyle(DishTheme.muted)
                Slider(
                    value: Binding(
                        get: { layout.scale },
                        set: { newScale in
                            let updated = PadClusterLayout(
                                offsetX: layout.offsetX,
                                offsetY: layout.offsetY,
                                scale: newScale,
                                visible: layout.visible
                            )
                            updateCluster(selectedCluster, updated)
                        }
                    ),
                    in: PadClusterLayout.minScale ... PadClusterLayout.maxScale
                )
                .frame(maxWidth: DishSize.mouseColumn)
            }
            if selectedCluster.isOptional {
                Button(layout.visible ? state.hideTitle : state.showTitle) {
                    var updated = layout
                    updated.visible.toggle()
                    updateCluster(selectedCluster, updated)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous).fill(DishTheme.surface))
    }

    private func handleFingers(cluster: PadCluster, change: FingerChange) {
        guard let finger = leadFinger(change.fingers) else { return }
        selectedCluster = cluster
        let current = state.arrangement.layout(for: cluster)
        let deltaX = Double(finger.location.x - finger.origin.x)
        let deltaY = Double(finger.location.y - finger.origin.y)
        let updated = PadClusterLayout(
            offsetX: current.offsetX + deltaX * 0.25,
            offsetY: current.offsetY + deltaY * 0.25,
            scale: current.scale,
            visible: current.visible
        )
        updateCluster(cluster, updated)
    }

    private func defaultPosition(for cluster: PadCluster, in size: CGSize) -> CGPoint {
        switch cluster {
        case .triggers: CGPoint(x: size.width * 0.5, y: size.height * 0.14)
        case .shoulders: CGPoint(x: size.width * 0.5, y: size.height * 0.28)
        case .leftStick: CGPoint(x: size.width * 0.18, y: size.height * 0.48)
        case .leftClickStick: CGPoint(x: size.width * 0.30, y: size.height * 0.48)
        case .dpad: CGPoint(x: size.width * 0.24, y: size.height * 0.78)
        case .trackpad: CGPoint(x: size.width * 0.5, y: size.height * 0.45)
        case .centerButtons: CGPoint(x: size.width * 0.5, y: size.height * 0.72)
        case .faceButtons: CGPoint(x: size.width * 0.82, y: size.height * 0.48)
        case .rightClickStick: CGPoint(x: size.width * 0.68, y: size.height * 0.78)
        case .rightStick: CGPoint(x: size.width * 0.80, y: size.height * 0.78)
        }
    }
}

private struct PadArrangeChip: View {
    let title: String
    let selected: Bool
    let visible: Bool
    let scale: CGFloat

    var body: some View {
        Text(title)
            .font(DishFont.detail)
            .foregroundStyle(DishTheme.onSurface)
            .padding(.horizontal, DishSpace.s5)
            .padding(.vertical, DishSpace.s3)
            .background(Capsule().fill(DishTheme.surfaceDim))
            .overlay(Capsule().strokeBorder(arrangeBorderColor(selected: selected), lineWidth: DishSize.padStroke))
            .scaleEffect(scale)
            .opacity(controlOpacity(enabled: visible))
    }
}
