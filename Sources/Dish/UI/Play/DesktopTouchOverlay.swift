// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishKernel
import DishSharedUI
import SwiftUI

/// Non-observable engine holder for 120 Hz trackpad, direct touch, native
/// multi-touch, Apple Pencil `MSG_PEN`, and pinch-zoom/pan over live video.
@MainActor
private final class DesktopTouchEngineHolder {
    var engine = ScreenMouseTouchEngine(mode: .trackpad)
    var lastPencilInContact = false
    var lastPencilXNorm: UInt16 = 32768
    var lastPencilYNorm: UInt16 = 32768
    var activeTouchIds: Set<UInt32> = []
    var activeTouchPositions: [UInt32: (xNorm: UInt16, yNorm: UInt16)] = [:]
}

/// D-99 / D-108 translucent touch surface over live PC video:
/// - **Trackpad**: ballistic relative cursor, tap LMB, double-tap-drag, 2-finger tap RMB,
///   2-finger V+H scroll, pinch-zoom & pan into Metal `ViewportTransformMailbox`, 3-finger overlay summon
/// - **Direct touch**: 1:1 absolute pointer (`MSG_POINTER_ABS`) + optional Native Multi-Touch (`MSG_TOUCH`)
/// - **Apple Pencil**: real pressure + altitude/azimuth tilt (`MSG_PEN`) + double-tap right-click
/// - **iPadOS Pointer Hover & Trackpad Scroll**: routed via `FingerAuxiliaryCallbacks`
/// - **Mouse Action Dock**: translucent floating L / M / R / Drag Lock rail + Zoom reset pill.
struct DesktopTouchOverlay: View {
    let state: DesktopOverlayState
    var nativeMultiTouch = false
    var overlayOpacity: Double = DishOpacity.touchOverlayDefault
    let onPointerAbs: @MainActor (Float, Float, UInt8) -> Void
    let onPointerRel: @MainActor (Int16, Int16, UInt8, Int16, Int16) -> Void
    let onTouch: @MainActor ([Protocol7Wire.TouchContact]) -> Void
    let onPen: @MainActor (Protocol7Wire.PenEvent) -> Void
    let onViewportChanged: @MainActor (Float, Float, Float) -> Void
    let onSummonOverlay: @MainActor () -> Void

    @State private var holder = DesktopTouchEngineHolder()
    @State private var zoomDisplayScale = 1.0
    @State private var dragLocked = false

    private var words: L10n {
        .app
    }

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onFingers(Rectangle(), auxiliary: auxiliaryCallbacks) { handleFingers($0) }
            if zoomDisplayScale > 1.01 {
                zoomResetPill
                    .padding(.top, DishSpace.s12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
            }
            mouseActionDock
                .opacity(mouseDockOpacity(base: overlayOpacity, dragLocked: dragLocked))
                .padding(.trailing, DishSpace.s4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        .animation(.easeOut(duration: 0.2), value: zoomDisplayScale > 1.01)
        .onAppear(perform: syncEngineMode)
        .onChange(of: state.isDirectTouch) { _, _ in syncEngineMode() }
        .onChange(of: nativeMultiTouch) { _, _ in syncEngineMode() }
    }

    private var auxiliaryCallbacks: FingerAuxiliaryCallbacks {
        FingerAuxiliaryCallbacks(
            onHover: { point, size in handleHover(point: point, size: size) },
            onScrollWheel: { dx, dy in handleScrollWheel(dx: dx, dy: dy) },
            onPencilDoubleTap: { tapRightMouseButton() }
        )
    }

    private var zoomResetPill: some View {
        Button(formattedZoomResetLabel(zoom: zoomDisplayScale, words: words), action: resetZoom)
            .buttonStyle(OverlayActionButtonStyle(fill: DishTheme.surfaceFloating, ink: DishTheme.onSurface))
            .accessibilityIdentifier("play.zoomReset")
    }

    private var mouseActionDock: some View {
        VStack(spacing: DishSpace.s2) {
            dockHoldControl("L", buttonBit: ProtocolConstants.pointerButtonLeft)
            dockHoldControl("M", buttonBit: ProtocolConstants.pointerButtonMiddle)
            dockHoldControl("R", buttonBit: ProtocolConstants.pointerButtonRight)
            Button(action: toggleDragLock) {
                Image(systemName: DishSymbol.mouse)
                    .font(DishFont.detail)
                    .foregroundStyle(mouseDockButtonInk(active: dragLocked))
                    .frame(width: DishSize.mouseDockWidth, height: DishSize.quickPillHeight)
                    .background(
                        RoundedRectangle(cornerRadius: DishSize.chipCorner, style: .continuous)
                            .fill(mouseDockButtonFill(active: dragLocked))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DishSize.chipCorner, style: .continuous)
                            .strokeBorder(DishTheme.padOverlayStroke, lineWidth: DishSize.padStroke)
                    )
            }
            .buttonStyle(.capsule)
            .accessibilityLabel(Text(words.dragLockLabel))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("play.mouseDock")
    }

    private func dockHoldControl(_ title: String, buttonBit: UInt8) -> some View {
        Text(title)
            .font(DishFont.padSmall)
            .foregroundStyle(DishTheme.onSurface)
            .frame(width: DishSize.mouseDockWidth, height: DishSize.quickPillHeight)
            .background(
                RoundedRectangle(cornerRadius: DishSize.chipCorner, style: .continuous)
                    .fill(DishTheme.padOverlayFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DishSize.chipCorner, style: .continuous)
                    .strokeBorder(DishTheme.padOverlayStroke, lineWidth: DishSize.padStroke)
            )
            .onHold(RoundedRectangle(cornerRadius: DishSize.chipCorner, style: .continuous)) { held in
                onPointerRel(0, 0, held ? buttonBit : 0, 0, 0)
            }
    }

    private func syncEngineMode() {
        if state.isDirectTouch {
            holder.engine.mode = nativeMultiTouch ? .nativeMultiTouch : .directMouse
        } else {
            holder.engine.mode = .trackpad
        }
    }

    private func handleFingers(_ change: FingerChange) {
        let viewW = Double(max(change.size.width, 1))
        let viewH = Double(max(change.size.height, 1))
        let video = resolvedDesktopVideoDimensions(state: state, viewWidth: viewW, viewHeight: viewH)
        if handlePencilIfPresent(change: change, video: video) {
            return
        }
        if holder.engine.mode == .nativeMultiTouch {
            handleNativeMultiTouch(change: change, video: video)
            return
        }
        let output = holder.engine.step(
            fingers: makeTouchPoints(from: change.fingers),
            lifts: makeTouchLifts(from: change.lifts),
            timestamp: ProcessInfo.processInfo.systemUptime,
            viewWidth: viewW,
            viewHeight: viewH,
            videoWidth: video.width,
            videoHeight: video.height
        )
        applyEngineOutput(output)
    }

    private func handlePencilIfPresent(change: FingerChange, video: (width: Double, height: Double)) -> Bool {
        if let pencil = change.fingers.first(where: \.isPencil) {
            let penEvent = makeProtocol7PenEvent(
                from: pencil,
                inContact: true,
                size: change.size,
                videoWidth: video.width,
                videoHeight: video.height,
                viewport: holder.engine.viewport
            )
            holder.lastPencilInContact = true
            holder.lastPencilXNorm = penEvent.xNorm
            holder.lastPencilYNorm = penEvent.yNorm
            onPen(penEvent)
            return true
        }
        if holder.lastPencilInContact {
            holder.lastPencilInContact = false
            onPen(Protocol7Wire.PenEvent(
                eventType: 0,
                toolAndButtons: 0x01,
                xNorm: holder.lastPencilXNorm,
                yNorm: holder.lastPencilYNorm,
                pressure: 0
            ))
        }
        return false
    }

    private func handleNativeMultiTouch(change: FingerChange, video: (width: Double, height: Double)) {
        let contacts = makeProtocol7TouchContacts(
            from: change.fingers,
            activeIds: &holder.activeTouchIds,
            activePositions: &holder.activeTouchPositions,
            size: change.size,
            videoWidth: video.width,
            videoHeight: video.height,
            viewport: holder.engine.viewport
        )
        if !contacts.isEmpty {
            onTouch(contacts)
        }
    }

    private func applyEngineOutput(_ output: ScreenMouseTouchEngine.Output) {
        if output.summonOverlay {
            onSummonOverlay()
        }
        if output.viewportChanged {
            let uniform = holder.engine.viewport.metalUniform()
            onViewportChanged(uniform.zoom, uniform.panX, uniform.panY)
            zoomDisplayScale = holder.engine.viewport.zoom
        }
        if output.sendRel {
            onPointerRel(output.relDx, output.relDy, output.relButtons, output.scrollV, output.scrollH)
        }
        if output.tapLeftClick {
            onPointerRel(0, 0, ProtocolConstants.pointerButtonLeft, 0, 0)
            onPointerRel(0, 0, 0, 0, 0)
        }
        if output.tapRightClick {
            tapRightMouseButton()
        }
        if output.sendAbs {
            onPointerAbs(output.absX, output.absY, output.absButtons)
        }
    }

    private func handleHover(point: CGPoint, size: CGSize) {
        let viewW = Double(max(size.width, 1))
        let viewH = Double(max(size.height, 1))
        let video = resolvedDesktopVideoDimensions(state: state, viewWidth: viewW, viewHeight: viewH)
        let norm = holder.engine.viewport.screenToVideo(
            screenX: Double(point.x),
            screenY: Double(point.y),
            viewWidth: viewW,
            viewHeight: viewH,
            videoWidth: video.width,
            videoHeight: video.height
        )
        onPointerAbs(Float(norm.x), Float(norm.y), 0)
    }

    private func handleScrollWheel(dx: CGFloat, dy: CGFloat) {
        let sv = Int16(clamping: Int(dy * 4.0))
        let sh = Int16(clamping: Int(dx * 4.0))
        onPointerRel(0, 0, 0, sv, sh)
    }

    private func tapRightMouseButton() {
        onPointerRel(0, 0, ProtocolConstants.pointerButtonRight, 0, 0)
        onPointerRel(0, 0, 0, 0, 0)
    }

    private func toggleDragLock() {
        dragLocked.toggle()
        holder.engine.dragLocked = dragLocked
        onPointerRel(0, 0, dragLocked ? ProtocolConstants.pointerButtonLeft : 0, 0, 0)
    }

    private func resetZoom() {
        holder.engine.viewport.reset()
        zoomDisplayScale = 1.0
        onViewportChanged(1.0, 0.0, 0.0)
    }
}
