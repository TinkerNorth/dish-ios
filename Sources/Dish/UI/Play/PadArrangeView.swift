// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// PadArrange overlay (D-73, D-80): reposition clusters via `Fingers.swift`
/// (`.onFingers` placed BEFORE `.position` so hit targets match visual chip
/// positions, tracking touch-began baseline offsets with zero quadratic
/// runaway), resize scale, show/hide optional clusters, switch skins, and
/// reset per `(skin, orientation)`.
struct PadArrangeView: View {
    let state: PadArrangeState
    let selectSkin: @MainActor (PadSkin) -> Void
    let updateCluster: @MainActor (PadCluster, PadClusterLayout) -> Void
    let reset: @MainActor () -> Void
    let done: @MainActor () -> Void

    @State private var selectedCluster: PadCluster = .leftStick
    @State private var dragSession: PadDragSession?

    var body: some View {
        ZStack {
            DishTheme.scrim.ignoresSafeArea()
            VStack(spacing: DishSpace.s5) {
                topBar
                dragCanvas
                inspectorBar
            }
            .padding(DishSpace.page)
        }
    }

    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DishSpace.s4) {
                SectionEyebrow(title: state.title, color: DishTheme.primary)
                Spacer(minLength: DishSpace.s2)
                topBarControls
            }
            VStack(alignment: .leading, spacing: DishSpace.s3) {
                HStack(spacing: DishSpace.s4) {
                    SectionEyebrow(title: state.title, color: DishTheme.primary)
                    Spacer(minLength: DishSpace.s2)
                    Button(state.doneTitle, action: done)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                }
                HStack(spacing: DishSpace.s4) {
                    skinMenu
                    Button(state.resetTitle, action: reset)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            }
        }
    }

    private var topBarControls: some View {
        HStack(spacing: DishSpace.s4) {
            skinMenu
            Button(state.resetTitle, action: reset)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            Button(state.doneTitle, action: done)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
    }

    private var skinMenu: some View {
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
        let origin = arrangeDefaultPosition(for: cluster, in: canvas, orientation: state.orientation)
        let placement = arrangeChipPlacement(
            cluster: cluster,
            layout: layout,
            origin: origin,
            canvas: canvas,
            drag: dragSession
        )
        return PadArrangeChip(
            title: state.title(for: cluster),
            selected: selectedCluster == cluster,
            visible: layout.visible,
            scale: CGFloat(layout.scale)
        )
        .offset(placement.liveOffset)
        .onFingers(Capsule()) { change in
            handleFingers(cluster: cluster, change: change)
        }
        .position(placement.anchor)
    }

    private var inspectorBar: some View {
        let layout = state.arrangement.layout(for: selectedCluster)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: DishSpace.s6) {
                inspectorTitle
                sizeSlider(layout: layout)
                visibilityToggle(layout: layout)
            }
            VStack(alignment: .leading, spacing: DishSpace.s4) {
                HStack(spacing: DishSpace.s4) {
                    inspectorTitle
                    Spacer(minLength: DishSpace.s2)
                    visibilityToggle(layout: layout)
                }
                sizeSlider(layout: layout)
            }
        }
        .padding(DishSpace.s6)
        .background(RoundedRectangle(cornerRadius: DishSize.bannerCorner, style: .continuous).fill(DishTheme.surface))
    }

    private var inspectorTitle: some View {
        Text(state.title(for: selectedCluster))
            .font(DishFont.headline)
            .foregroundStyle(DishTheme.onSurface)
            .lineLimit(1)
    }

    private func sizeSlider(layout: PadClusterLayout) -> some View {
        HStack(spacing: DishSpace.s4) {
            Text(state.sizeLabel)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.muted)
            Slider(
                value: Binding(
                    get: { layout.scale },
                    set: { applyScale($0, to: layout) }
                ),
                in: PadClusterLayout.minScale ... PadClusterLayout.maxScale
            )
            .frame(maxWidth: DishSize.mouseColumn)
        }
    }

    @ViewBuilder
    private func visibilityToggle(layout: PadClusterLayout) -> some View {
        if selectedCluster.isOptional {
            Button(layout.visible ? state.hideTitle : state.showTitle) {
                toggleVisibility(of: layout)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
    }

    private func applyScale(_ newScale: Double, to layout: PadClusterLayout) {
        let updated = PadClusterLayout(
            offsetX: layout.offsetX,
            offsetY: layout.offsetY,
            scale: newScale,
            visible: layout.visible
        )
        updateCluster(selectedCluster, updated)
    }

    private func toggleVisibility(of layout: PadClusterLayout) {
        var updated = layout
        updated.visible.toggle()
        updateCluster(selectedCluster, updated)
    }

    private func handleFingers(cluster: PadCluster, change: FingerChange) {
        guard let finger = leadFinger(change.fingers) else {
            if dragSession?.cluster == cluster {
                dragSession = nil
            }
            return
        }
        selectedCluster = cluster
        let current = state.arrangement.layout(for: cluster)
        let session = activeSession(for: cluster, fingerId: finger.id, current: current)
        dragSession = session
        let next = arrangedDragOffset(
            baselineX: session.baselineOffsetX,
            baselineY: session.baselineOffsetY,
            deltaX: Double(finger.location.x - finger.origin.x),
            deltaY: Double(finger.location.y - finger.origin.y)
        )
        let updated = PadClusterLayout(offsetX: next.x, offsetY: next.y, scale: current.scale, visible: current.visible)
        updateCluster(cluster, updated)
    }

    private func activeSession(for cluster: PadCluster, fingerId: Int, current: PadClusterLayout) -> PadDragSession {
        if let existing = dragSession {
            if existing.cluster == cluster {
                if existing.fingerId == fingerId {
                    return existing
                }
            }
        }
        return PadDragSession(
            cluster: cluster,
            fingerId: fingerId,
            baselineOffsetX: current.offsetX,
            baselineOffsetY: current.offsetY
        )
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
            .lineLimit(1)
            .foregroundStyle(DishTheme.onSurface)
            .padding(.horizontal, DishSpace.s5)
            .padding(.vertical, DishSpace.s3)
            .background(Capsule().fill(DishTheme.surfaceDim))
            .overlay(Capsule().strokeBorder(arrangeBorderColor(selected: selected), lineWidth: DishSize.padStroke))
            .scaleEffect(scale)
            .opacity(controlOpacity(enabled: visible))
    }
}
