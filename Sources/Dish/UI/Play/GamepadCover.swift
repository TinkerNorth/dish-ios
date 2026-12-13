// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import SwiftUI

/// C2, the on-screen gamepad (D-73): all 5 canonical skins (Xbox, Xbox 360,
/// PlayStation w/ lightbar, DualSense w/ lightbar + mic-mute, Switch),
/// per-(skin, orientation) PadArrange offsets/scales/visibility, and Fingers
/// multi-touch input.
struct GamepadCover: View {
    let state: PlayCoverState
    let actions: PlayActions

    @State private var arranging = false

    private var labels: GamepadCoverState {
        state.gamepad
    }

    private var metrics: PadMetrics {
        state.pad.metrics
    }

    private var arrangement: PadSkinArrangement {
        state.arrange.arrangement
    }

    var body: some View {
        ZStack {
            HStack(alignment: .top, spacing: DishSpace.s12) {
                TriggerRail(title: labels.leftTrigger, breadth: metrics.rail) { actions.pad(railPull(.left, $0)) }
                    .padding(.top, DishSize.padShoulderHeight + DishSpace.s8)
                    .modifier(ClusterTransform(layout: arrangement.layout(for: .triggers)))
                VStack(spacing: DishSpace.s6) {
                    PlayTopBar(state: state, actions: actions) {
                        ShoulderButton(title: labels.leftShoulder) { hold(.leftShoulder, $0) }
                            .modifier(ClusterTransform(layout: arrangement.layout(for: .shoulders)))
                    } trailing: {
                        HStack(spacing: DishSpace.s4) {
                            arrangeButton
                            ShoulderButton(title: labels.rightShoulder) { hold(.rightShoulder, $0) }
                                .modifier(ClusterTransform(layout: arrangement.layout(for: .shoulders)))
                        }
                    }
                    HStack(alignment: .top, spacing: 0) {
                        leftHand
                        Spacer(minLength: DishSpace.s4)
                        centre
                        Spacer(minLength: DishSpace.s4)
                        rightHand
                    }
                }
                TriggerRail(title: labels.rightTrigger, breadth: metrics.rail) { actions.pad(railPull(.right, $0)) }
                    .padding(.top, DishSize.padShoulderHeight + DishSpace.s8)
                    .modifier(ClusterTransform(layout: arrangement.layout(for: .triggers)))
            }
            .padding(.vertical, DishSpace.s6)
            if arranging {
                PadArrangeView(
                    state: state.arrange,
                    selectSkin: actions.selectSkin,
                    updateCluster: actions.updateCluster,
                    reset: actions.resetArrangement,
                    done: { arranging = false }
                )
            }
        }
    }

    private var arrangeButton: some View {
        Button { arranging = true } label: {
            Image(systemName: DishSymbol.arrange)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.onSurface)
                .frame(width: DishSize.padRound, height: DishSize.padRound)
                .background(Circle().fill(DishTheme.surface))
                .overlay(Circle().stroke(DishTheme.outline, lineWidth: DishSize.padStroke))
        }
        .buttonStyle(.round)
        .accessibilityLabel(Text(state.arrange.title))
    }

    private var leftHand: some View {
        let stickLayout = arrangement.layout(for: .leftStick)
        let dpadLayout = arrangement.layout(for: .dpad)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: DishSpace.s6) {
                PadStickControl(base: metrics.stick, thumb: metrics.stickThumb, label: nil) { actions.pad(stickMove(.left, $0)) }
                PadStickControl(base: metrics.clickStick, thumb: metrics.clickStickThumb, label: labels.leftThumb) {
                    clickStick(.left, $0)
                }
            }
            .modifier(ClusterTransform(layout: stickLayout))
            Spacer(minLength: 0)
            if dpadLayout.visible {
                DirectionPad(key: metrics.dpadKey) { actions.pad(dpadMove($0)) }
                    .padding(.leading, metrics.stick / 2)
                    .modifier(ClusterTransform(layout: dpadLayout))
            }
        }
    }

    private var centre: some View {
        let touchpadLayout = arrangement.layout(for: .trackpad)
        let centerLayout = arrangement.layout(for: .centerButtons)
        return VStack(spacing: DishSpace.s4) {
            if labels.hasLightbar {
                Capsule()
                    .fill(DishTheme.primary)
                    .frame(width: DishSize.lightbarWidth, height: DishSize.lightbarHeight)
                    .accessibilityHidden(true)
            }
            if state.trackpad {
                if touchpadLayout.visible {
                    Trackpad(size: metrics.trackpad, onFinger: { actions.touch(fingerMove($0, $1)) }, onTap: { actions.tap() })
                        .modifier(ClusterTransform(layout: touchpadLayout))
                }
            }
            if labels.hasMicMute {
                Image(systemName: DishSymbol.micMute)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.muted)
                    .frame(width: DishSize.micMuteSize, height: DishSize.micMuteSize)
                    .background(Circle().fill(DishTheme.surfaceDim))
                    .accessibilityLabel(Text(labels.micMuteLabel))
            }
            Spacer()
            if centerLayout.visible {
                HStack(spacing: DishSpace.s6) {
                    RoundPadButton(face: .symbol(PlaySymbol.view)) { hold(.back, $0) }
                    RoundPadButton(face: .symbol(PlaySymbol.guide)) { hold(.guide, $0) }
                    RoundPadButton(face: .symbol(PlaySymbol.menu)) { hold(.start, $0) }
                }
                .modifier(ClusterTransform(layout: centerLayout))
            }
            Spacer()
        }
    }

    private var rightHand: some View {
        let faceLayout = arrangement.layout(for: .faceButtons)
        let stickLayout = arrangement.layout(for: .rightStick)
        return VStack(alignment: .trailing, spacing: 0) {
            FaceDiamond(state: labels, size: metrics.face, hold: hold)
                .modifier(ClusterTransform(layout: faceLayout))
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: DishSpace.s6) {
                PadStickControl(base: metrics.clickStick, thumb: metrics.clickStickThumb, label: labels.rightThumb) {
                    clickStick(.right, $0)
                }
                PadStickControl(base: metrics.stick, thumb: metrics.stickThumb, label: nil) { actions.pad(stickMove(.right, $0)) }
            }
            .padding(.trailing, metrics.face)
            .modifier(ClusterTransform(layout: stickLayout))
        }
    }

    private func hold(_ button: WireButton, _ held: Bool) {
        actions.pad(padHold(button, held: held))
    }

    private func clickStick(_ stick: PadStick, _ offset: CGVector?) {
        for event in clickStickEvents(stick, offset) {
            actions.pad(event)
        }
    }
}

private struct ClusterTransform: ViewModifier {
    let layout: PadClusterLayout

    func body(content: Content) -> some View {
        content
            .scaleEffect(CGFloat(layout.scale))
            .offset(x: CGFloat(layout.offsetX), y: CGFloat(layout.offsetY))
    }
}

/// The four faces in their diamond, each `size` across.
private struct FaceDiamond: View {
    let state: GamepadCoverState
    let size: CGFloat
    let hold: @MainActor (WireButton, Bool) -> Void

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: -DishSpace.s4) {
            GridRow {
                corner
                face(state.top)
                corner
            }
            GridRow {
                face(state.left)
                Color.clear.frame(width: size, height: size).allowsHitTesting(false)
                face(state.right)
            }
            GridRow {
                corner
                face(state.bottom)
                corner
            }
        }
    }

    private var corner: some View {
        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]).allowsHitTesting(false)
    }

    private func face(_ button: FaceButtonState) -> some View {
        FaceButton(state: button, size: size) { hold(button.button, $0) }
    }
}

/// Along the top of every play screen: what sits at its edges, the way out
/// and the PC the screen sends to.
struct PlayTopBar<Leading: View, Trailing: View>: View {
    let state: PlayCoverState
    let actions: PlayActions
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: DishSpace.s6) {
            leading()
            Spacer(minLength: DishSpace.s4)
            PlayBackButton(title: state.back, action: actions.stop)
            if let pill = state.pill {
                PlayPill(state: pill, symbol: satelliteSymbol)
                    .fixedSize()
            }
            Spacer(minLength: DishSpace.s4)
            trailing()
        }
    }
}

#Preview("DualSense", traits: .landscapeLeft) {
    let facts = FactsPreview.playing(.gamepad, emulateAs: .dualSense)
    GamepadCover(state: playCoverState(facts: facts, screen: .gamepad, window: PreviewWindow.phoneOnItsSide), actions: .preview)
        .background(DishTheme.background)
        .environment(\.colorScheme, .dark)
}
