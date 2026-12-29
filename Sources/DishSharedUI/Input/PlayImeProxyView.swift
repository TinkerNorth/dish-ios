// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if !os(tvOS)
import DishKernel
import SwiftUI
import UIKit

/// Invisible `UIKeyInput` responder + SwiftUI `inputAccessoryView` providing:
/// - Always-working Backspace (`hasText == true` so iOS fires `deleteBackward()` even on empty buffer)
/// - Full UTF-8 / CJK / emoji input via `insertText(_:)`
/// - 3-state sticky modifiers (`Ctrl`, `Alt`, `Shift`, `Win`: off -> armed -> locked)
///   plus quick PC special keys (`Esc`, `Tab`, `Del`, `F1–F12`, arrows)
/// - Works identically in BOTH Game Mode and Desktop Mode
/// - Zero literal UIKit color constructors outside `Theme.swift` (uses `UIHostingController` with `DishTheme`).
package struct PlayImeProxyView: UIViewRepresentable {
    @Binding package var isPresented: Bool
    package let onKey: @MainActor (Bool, UInt16, UInt8) -> Void
    package let onText: @MainActor (String) -> Void

    package init(
        isPresented: Binding<Bool>,
        onKey: @escaping @MainActor (Bool, UInt16, UInt8) -> Void,
        onText: @escaping @MainActor (String) -> Void
    ) {
        _isPresented = isPresented
        self.onKey = onKey
        self.onText = onText
    }

    package func makeUIView(context: Context) -> PlayImeResponderView {
        let view = PlayImeResponderView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onKey = onKey
        view.onText = onText
        view.onDismiss = { isPresented = false }
        return view
    }

    package func updateUIView(_ view: PlayImeResponderView, context: Context) {
        view.onKey = onKey
        view.onText = onText
        view.onDismiss = { isPresented = false }
        if isPresented, !view.isFirstResponder {
            Task { @MainActor in
                if view.window != nil, !view.isFirstResponder {
                    _ = view.becomeFirstResponder()
                }
            }
        } else if !isPresented, view.isFirstResponder {
            view.releaseLockedModifiers()
            _ = view.resignFirstResponder()
        }
    }
}

/// First-responder `UIKeyInput` proxy that guarantees `hasText == true` so iOS
/// ALWAYS delivers `deleteBackward()` (USB HID `0x2A`) to the PC.
@MainActor
package final class PlayImeResponderView: UIView, UIKeyInput {
    var onKey: @MainActor (Bool, UInt16, UInt8) -> Void = { _, _, _ in }
    var onText: @MainActor (String) -> Void = { _ in }
    var onDismiss: @MainActor () -> Void = {}

    private var reducer = StickyModifierReducer()
    private var showFunctionRow = false
    private var accessoryHost: UIHostingController<ImeAccessoryBarView>?
    private var cachedAccessoryView: UIView?

    package var autocorrectionType: UITextAutocorrectionType = .no
    package var autocapitalizationType: UITextAutocapitalizationType = .none
    package var spellCheckingType: UITextSpellCheckingType = .no
    package var smartQuotesType: UITextSmartQuotesType = .no
    package var smartDashesType: UITextSmartDashesType = .no

    override package var canBecomeFirstResponder: Bool {
        true
    }

    /// Always returns `true` so Backspace (`deleteBackward()`) fires even when no
    /// local text buffer exists (fixes the classic empty `TextField` Backspace bug).
    package var hasText: Bool {
        true
    }

    override package var inputAccessoryView: UIView? {
        if let cachedAccessoryView {
            return cachedAccessoryView
        }
        let host = UIHostingController(rootView: makeAccessoryBar())
        host.view.backgroundColor = .clear
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 48)
        host.view.autoresizingMask = [.flexibleWidth]
        accessoryHost = host
        cachedAccessoryView = host.view
        return host.view
    }

    package func insertText(_ text: String) {
        if text == "\n" {
            pulseKey(0x28)
            return
        }
        if reducer.hasActiveModifiers,
           text.unicodeScalars.count == 1,
           let scalar = text.unicodeScalars.first,
           let mapped = StickyModifierReducer.asciiToHidUsage(scalar)
        {
            var mask = reducer.activeMoonlightMask
            if mapped.needsShift {
                mask |= StickyModifierKey.shift.moonlightMaskBit
            }
            onKey(true, mapped.usage, mask)
            onKey(false, mapped.usage, mask)
            releaseArmedModifiers()
            return
        }
        onText(text)
    }

    package func deleteBackward() {
        pulseKey(0x2A)
    }

    override package func resignFirstResponder() -> Bool {
        releaseLockedModifiers()
        return super.resignFirstResponder()
    }

    func releaseLockedModifiers() {
        let released = reducer.releaseAll()
        for key in released {
            onKey(false, key.hidUsage, reducer.activeMoonlightMask)
        }
        refreshAccessoryBar()
    }

    private func makeAccessoryBar() -> ImeAccessoryBarView {
        ImeAccessoryBarView(
            reducer: reducer,
            showFunctionRow: showFunctionRow,
            onToggleModifier: { [weak self] key in self?.toggleModifier(key) },
            onToggleFunctionRow: { [weak self] in self?.toggleFunctionRow() },
            onPulseKey: { [weak self] usage in self?.pulseKey(usage) },
            onDone: { [weak self] in self?.dismissKeyboard() }
        )
    }

    private func refreshAccessoryBar() {
        accessoryHost?.rootView = makeAccessoryBar()
    }

    private func toggleFunctionRow() {
        showFunctionRow.toggle()
        refreshAccessoryBar()
    }

    private func toggleModifier(_ key: StickyModifierKey) {
        if let edge = reducer.toggle(key) {
            onKey(edge, key.hidUsage, reducer.activeMoonlightMask)
        }
        refreshAccessoryBar()
    }

    private func pulseKey(_ usage: UInt16) {
        let mask = reducer.activeMoonlightMask
        onKey(true, usage, mask)
        onKey(false, usage, mask)
        releaseArmedModifiers()
    }

    private func releaseArmedModifiers() {
        let released = reducer.consumeArmed()
        for key in released {
            onKey(false, key.hidUsage, reducer.activeMoonlightMask)
        }
        if !released.isEmpty {
            refreshAccessoryBar()
        }
    }

    private func dismissKeyboard() {
        releaseLockedModifiers()
        _ = resignFirstResponder()
        onDismiss()
    }
}

private struct ImeSpecialKey: Identifiable {
    let id: String
    let label: String
    let usage: UInt16
}

private let primarySpecialKeys: [ImeSpecialKey] = [
    ImeSpecialKey(id: "esc", label: "Esc", usage: 0x29),
    ImeSpecialKey(id: "tab", label: "Tab", usage: 0x2B),
    ImeSpecialKey(id: "del", label: "Del", usage: 0x4C),
    ImeSpecialKey(id: "left", label: "←", usage: 0x50),
    ImeSpecialKey(id: "up", label: "↑", usage: 0x52),
    ImeSpecialKey(id: "down", label: "↓", usage: 0x51),
    ImeSpecialKey(id: "right", label: "→", usage: 0x4F)
]

private let functionRowKeys: [ImeSpecialKey] = (1 ... 12).map { index in
    ImeSpecialKey(id: "f\(index)", label: "F\(index)", usage: UInt16(0x39 + index))
}

private struct ImeAccessoryBarView: View {
    let reducer: StickyModifierReducer
    let showFunctionRow: Bool
    let onToggleModifier: @MainActor (StickyModifierKey) -> Void
    let onToggleFunctionRow: @MainActor () -> Void
    let onPulseKey: @MainActor (UInt16) -> Void
    let onDone: @MainActor () -> Void

    var body: some View {
        HStack(spacing: DishSpace.s2) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DishSpace.s2) {
                    modifierChip(.ctrl, label: "Ctrl")
                    modifierChip(.alt, label: "Alt")
                    modifierChip(.shift, label: "Shift")
                    modifierChip(.win, label: "Win")
                    Button(showFunctionRow ? "123" : "Fn", action: onToggleFunctionRow)
                        .buttonStyle(ImeKeyStyle(active: showFunctionRow, locked: false))
                    ForEach(showFunctionRow ? functionRowKeys : primarySpecialKeys) { key in
                        Button(key.label) { onPulseKey(key.usage) }
                            .buttonStyle(ImeKeyStyle(active: false, locked: false))
                    }
                }
                .padding(.leading, DishSpace.s3)
            }
            Button(L10n.app.done, action: onDone)
                .buttonStyle(ImeKeyStyle(active: true, locked: false))
                .padding(.trailing, DishSpace.s3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DishTheme.playPillSurface)
    }

    private func modifierChip(_ key: StickyModifierKey, label: String) -> some View {
        let state = reducer.state(for: key)
        return Button(state == .locked ? "\(label)•" : label) {
            onToggleModifier(key)
        }
        .buttonStyle(ImeKeyStyle(active: state.isActive, locked: state == .locked))
    }
}

private struct ImeKeyStyle: ButtonStyle {
    let active: Bool
    let locked: Bool

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let fill = locked ? DishTheme.primary : (active ? DishTheme.primaryFill : DishTheme.playPillKeySurface)
        let activeInk = locked ? DishTheme.onPrimary : (active ? DishTheme.playPillSuccess : DishTheme.playPillText)
        let ink = isEnabled ? activeInk : DishTheme.playPillDisabled
        configuration.label
            .font(DishFont.monoDetail)
            .foregroundStyle(ink)
            .padding(.horizontal, DishSpace.s4)
            .frame(minHeight: DishSize.quickPillHeight)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(DishTheme.playPillBorder, lineWidth: DishSize.contrastStroke))
            .scaleEffect(configuration.isPressed ? DishMotion.pressScale : 1)
    }
}
#endif
