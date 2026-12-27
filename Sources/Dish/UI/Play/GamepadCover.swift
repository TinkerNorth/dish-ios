// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// C2, the on-screen gamepad (D-73, D-80): all 5 canonical skins, dynamic
/// zero-overflow scaling across landscape and upright viewports, independent
/// L3/R3 click-stick arrangement, mirrored shoulder/trigger offsets, and
/// `Fingers.swift` multi-touch input.
struct GamepadCover<LivePill: View>: View {
    let state: PlayCoverState
    let actions: PlayActions
    var openArrange: @MainActor () -> Void = {}
    @ViewBuilder let livePill: (CGFloat) -> LivePill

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
        switch state.pad.mode {
        case .landscape:
            landscapeBody
        case .upright:
            uprightBody
        }
    }

    // MARK: - Landscape layout

    private var landscapeBody: some View {
        HStack(alignment: .top, spacing: metrics.outerGap) {
            TriggerRail(title: labels.leftTrigger, breadth: metrics.rail) { actions.pad(railPull(.left, $0)) }
                .padding(.top, metrics.shoulderHeight + metrics.rowGap)
                .modifier(ClusterTransform(layout: arrangement.layout(for: .triggers)))
            VStack(spacing: metrics.rowGap) {
                if state.picture == nil {
                    PlayTopBar(
                        state: state,
                        actions: actions,
                        buttonSize: metrics.roundButton,
                        spacing: metrics.clusterGap,
                        pill: { livePill(metrics.roundButton) },
                        leading: {
                            ShoulderButton(title: labels.leftShoulder, width: metrics.shoulderWidth, height: metrics.shoulderHeight) {
                                hold(.leftShoulder, $0)
                            }
                            .modifier(ClusterTransform(layout: arrangement.layout(for: .shoulders)))
                        },
                        trailing: {
                            HStack(spacing: metrics.clusterGap) {
                                arrangeButton
                                ShoulderButton(title: labels.rightShoulder, width: metrics.shoulderWidth, height: metrics.shoulderHeight) {
                                    hold(.rightShoulder, $0)
                                }
                                .modifier(ClusterTransform(layout: arrangement.layout(for: .shoulders), mirrorX: true))
                            }
                        }
                    )
                } else {
                    HStack(spacing: metrics.clusterGap) {
                        ShoulderButton(title: labels.leftShoulder, width: metrics.shoulderWidth, height: metrics.shoulderHeight) {
                            hold(.leftShoulder, $0)
                        }
                        .modifier(ClusterTransform(layout: arrangement.layout(for: .shoulders)))
                        Spacer(minLength: DishSpace.s2)
                        ShoulderButton(title: labels.rightShoulder, width: metrics.shoulderWidth, height: metrics.shoulderHeight) {
                            hold(.rightShoulder, $0)
                        }
                        .modifier(ClusterTransform(layout: arrangement.layout(for: .shoulders), mirrorX: true))
                    }
                }
                HStack(alignment: .top, spacing: 0) {
                    leftHand
                    Spacer(minLength: metrics.columnGap)
                    centre
                    Spacer(minLength: metrics.columnGap)
                    rightHand
                }
            }
            TriggerRail(title: labels.rightTrigger, breadth: metrics.rail) { actions.pad(railPull(.right, $0)) }
                .padding(.top, metrics.shoulderHeight + metrics.rowGap)
                .modifier(ClusterTransform(layout: arrangement.layout(for: .triggers), mirrorX: true))
        }
        .padding(.horizontal, metrics.horizontalPadding)
        .padding(.vertical, metrics.verticalPadding)
    }

    // MARK: - Upright / narrow portrait layout (D-80)

    private var uprightBody: some View {
        VStack(spacing: metrics.rowGap) {
            if state.picture == nil {
                PlayTopBar(
                    state: state,
                    actions: actions,
                    buttonSize: metrics.roundButton,
                    spacing: metrics.clusterGap,
                    pill: { livePill(metrics.roundButton) },
                    leading: { EmptyView() },
                    trailing: { arrangeButton }
                )
            }
            uprightShoulderRow
            uprightTrackpadRow
            Spacer(minLength: 0)
            uprightActionRow
            uprightStickRow
            centerButtonsRow
        }
        .padding(.horizontal, metrics.horizontalPadding)
        .padding(.vertical, metrics.verticalPadding)
    }

    private var uprightShoulderRow: some View {
        HStack(spacing: metrics.clusterGap) {
            TriggerRail(title: labels.leftTrigger, breadth: metrics.rail, horizontal: true, height: metrics.shoulderHeight) {
                actions.pad(railPull(.left, $0))
            }
            .modifier(ClusterTransform(layout: arrangement.layout(for: .triggers)))
            ShoulderButton(title: labels.leftShoulder, width: metrics.shoulderWidth, height: metrics.shoulderHeight) {
                hold(.leftShoulder, $0)
            }
            .modifier(ClusterTransform(layout: arrangement.layout(for: .shoulders)))
            Spacer(minLength: metrics.columnGap)
            ShoulderButton(title: labels.rightShoulder, width: metrics.shoulderWidth, height: metrics.shoulderHeight) {
                hold(.rightShoulder, $0)
            }
            .modifier(ClusterTransform(layout: arrangement.layout(for: .shoulders), mirrorX: true))
            TriggerRail(title: labels.rightTrigger, breadth: metrics.rail, horizontal: true, height: metrics.shoulderHeight) {
                actions.pad(railPull(.right, $0))
            }
            .modifier(ClusterTransform(layout: arrangement.layout(for: .triggers), mirrorX: true))
        }
    }

    @ViewBuilder private var uprightTrackpadRow: some View {
        let touchpadLayout = arrangement.layout(for: .trackpad)
        if state.trackpad {
            HStack(spacing: metrics.clusterGap) {
                VStack(spacing: DishSpace.s1) {
                    if labels.hasLightbar {
                        lightbarView
                    }
                    if touchpadLayout.visible {
                        Trackpad(size: metrics.trackpad, onFinger: { actions.touch(fingerMove($0, $1)) }, onTap: { actions.tap() })
                            .modifier(ClusterTransform(layout: touchpadLayout))
                    }
                }
                if labels.hasMicMute {
                    micMuteView
                }
            }
        }
    }

    private var uprightActionRow: some View {
        let dpadLayout = arrangement.layout(for: .dpad)
        let faceLayout = arrangement.layout(for: .faceButtons)
        return HStack(alignment: .center, spacing: 0) {
            if dpadLayout.visible {
                DirectionPad(key: metrics.dpadKey) { actions.pad(dpadMove($0)) }
                    .modifier(ClusterTransform(layout: dpadLayout))
            }
            Spacer(minLength: metrics.columnGap)
            FaceDiamond(state: labels, size: metrics.face, verticalOverlap: metrics.faceOverlap, hold: hold)
                .modifier(ClusterTransform(layout: faceLayout))
        }
    }

    private var uprightStickRow: some View {
        HStack(alignment: .center, spacing: 0) {
            leftStickPair
            Spacer(minLength: metrics.columnGap)
            rightStickPair
        }
    }

    // MARK: - Shared clusters

    private var arrangeButton: some View {
        Button(action: openArrange) {
            Image(systemName: DishSymbol.arrange)
                .font(DishFont.detail)
                .foregroundStyle(DishTheme.onSurface)
                .frame(width: metrics.roundButton, height: metrics.roundButton)
                .background(Circle().fill(DishTheme.surface))
                .overlay(Circle().stroke(DishTheme.outline, lineWidth: DishSize.padStroke))
        }
        .buttonStyle(.round)
        .accessibilityLabel(Text(state.arrange.title))
    }

    private var leftStickPair: some View {
        let stickLayout = arrangement.layout(for: .leftStick)
        let clickLayout = arrangement.layout(for: .leftClickStick)
        return HStack(alignment: .center, spacing: metrics.clusterGap) {
            PadStickControl(base: metrics.stick, thumb: metrics.stickThumb, label: nil) { actions.pad(stickMove(.left, $0)) }
                .modifier(ClusterTransform(layout: stickLayout))
            if clickLayout.visible {
                PadStickControl(base: metrics.clickStick, thumb: metrics.clickStickThumb, label: labels.leftThumb) {
                    clickStick(.left, $0)
                }
                .modifier(ClusterTransform(layout: clickLayout))
            }
        }
    }

    private var rightStickPair: some View {
        let stickLayout = arrangement.layout(for: .rightStick)
        let clickLayout = arrangement.layout(for: .rightClickStick)
        return HStack(alignment: .center, spacing: metrics.clusterGap) {
            if clickLayout.visible {
                PadStickControl(base: metrics.clickStick, thumb: metrics.clickStickThumb, label: labels.rightThumb) {
                    clickStick(.right, $0)
                }
                .modifier(ClusterTransform(layout: clickLayout))
            }
            PadStickControl(base: metrics.stick, thumb: metrics.stickThumb, label: nil) { actions.pad(stickMove(.right, $0)) }
                .modifier(ClusterTransform(layout: stickLayout))
        }
    }

    private var leftHand: some View {
        let dpadLayout = arrangement.layout(for: .dpad)
        return VStack(alignment: .leading, spacing: 0) {
            leftStickPair
            Spacer(minLength: metrics.rowGap)
            if dpadLayout.visible {
                DirectionPad(key: metrics.dpadKey) { actions.pad(dpadMove($0)) }
                    .padding(.leading, metrics.dpadIndent)
                    .modifier(ClusterTransform(layout: dpadLayout))
            }
        }
    }

    private var centre: some View {
        let touchpadLayout = arrangement.layout(for: .trackpad)
        return VStack(spacing: metrics.rowGap) {
            if labels.hasLightbar {
                lightbarView
            }
            if state.trackpad {
                if touchpadLayout.visible {
                    Trackpad(size: metrics.trackpad, onFinger: { actions.touch(fingerMove($0, $1)) }, onTap: { actions.tap() })
                        .modifier(ClusterTransform(layout: touchpadLayout))
                }
            }
            if labels.hasMicMute {
                micMuteView
            }
            Spacer(minLength: 0)
            centerButtonsRow
            Spacer(minLength: 0)
        }
    }

    private var rightHand: some View {
        let faceLayout = arrangement.layout(for: .faceButtons)
        return VStack(alignment: .trailing, spacing: 0) {
            FaceDiamond(state: labels, size: metrics.face, verticalOverlap: metrics.faceOverlap, hold: hold)
                .modifier(ClusterTransform(layout: faceLayout))
            Spacer(minLength: metrics.rowGap)
            rightStickPair
        }
    }

    @ViewBuilder private var centerButtonsRow: some View {
        let centerLayout = arrangement.layout(for: .centerButtons)
        if centerLayout.visible {
            HStack(spacing: metrics.clusterGap) {
                RoundPadButton(face: .symbol(PlaySymbol.view), size: metrics.roundButton) { hold(.back, $0) }
                RoundPadButton(face: .symbol(PlaySymbol.guide), size: metrics.roundButton) { hold(.guide, $0) }
                RoundPadButton(face: .symbol(PlaySymbol.menu), size: metrics.roundButton) { hold(.start, $0) }
            }
            .modifier(ClusterTransform(layout: centerLayout))
        }
    }

    private var lightbarView: some View {
        Capsule()
            .fill(DishTheme.primary)
            .frame(width: metrics.lightbarWidth, height: metrics.lightbarHeight)
            .accessibilityHidden(true)
    }

    private var micMuteView: some View {
        Image(systemName: DishSymbol.micMute)
            .font(DishFont.caption)
            .foregroundStyle(DishTheme.muted)
            .frame(width: metrics.micMuteSize, height: metrics.micMuteSize)
            .background(Circle().fill(DishTheme.surfaceDim))
            .accessibilityLabel(Text(labels.micMuteLabel))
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
    var mirrorX = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(CGFloat(layout.scale))
            .offset(clusterOffset(layout, mirrorX: mirrorX))
    }
}

/// The four faces in their diamond, each `size` across.
private struct FaceDiamond: View {
    let state: GamepadCoverState
    let size: CGFloat
    let verticalOverlap: CGFloat
    let hold: @MainActor (WireButton, Bool) -> Void

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: -verticalOverlap) {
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

extension GamepadCover where LivePill == StaticPlayPill {
    init(state: PlayCoverState, actions: PlayActions, openArrange: @escaping @MainActor () -> Void = {}) {
        self.init(state: state, actions: actions, openArrange: openArrange) { buttonSize in
            StaticPlayPill(pill: state.pill, buttonSize: buttonSize)
        }
    }
}

/// Static fallback pill renderer for previews and tests.
struct StaticPlayPill: View {
    let pill: PlayPillState?
    let buttonSize: CGFloat

    var body: some View {
        if let pill {
            PlayPill(state: pill, symbol: satelliteSymbol, height: buttonSize)
                .layoutPriority(-1)
        }
    }
}

/// Along the top of controller-only play screens (no live PC picture): what sits
/// at its edges, the way out and the truncatable PC pill (without `.fixedSize()`,
/// so narrow 320 pt Split View and 375 pt portrait never clip Back or Arrange).
struct PlayTopBar<Pill: View, Leading: View, Trailing: View>: View {
    let state: PlayCoverState
    let actions: PlayActions
    var buttonSize: CGFloat = DishSize.padRound
    var spacing: CGFloat = DishSpace.s4
    @ViewBuilder let pill: () -> Pill
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: spacing) {
            leading()
            Spacer(minLength: DishSpace.s2)
            HStack(spacing: spacing) {
                PlayBackButton(title: state.back, hint: state.backHint, size: buttonSize, action: actions.stop)
                pill()
            }
            Spacer(minLength: DishSpace.s2)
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
