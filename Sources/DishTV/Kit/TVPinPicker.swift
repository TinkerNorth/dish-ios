// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Pure, unit-testable state machine for Apple TV's 4-drum vertical `TVPinPicker`
/// (`D-97`): drives 4 digit drums with Siri Remote / D-pad Up/Down wrap (`0...9`),
/// Left/Right drum switching, Select advance + auto-submit on digit 4, and
/// Bluetooth keyboard `0...9` / Backspace without ever opening a QWERTY keyboard.
package struct TVPinPickerModel: Equatable, Sendable {
    package static let digitCount = pairingPinDigits

    package private(set) var digits: [Int]
    package private(set) var activeIndex: Int

    package init(digits: [Int] = Array(repeating: 0, count: digitCount), activeIndex: Int = 0) {
        let clamped = Array(digits.prefix(Self.digitCount))
        let padded = clamped + Array(repeating: 0, count: max(0, Self.digitCount - clamped.count))
        self.digits = padded.map { (($0 % 10) + 10) % 10 }
        self.activeIndex = min(max(activeIndex, 0), Self.digitCount - 1)
    }

    package var pinString: String {
        digits.map(String.init).joined()
    }

    package func neighbor(for index: Int, offset: Int) -> Int {
        guard digits.indices.contains(index) else { return 0 }
        return ((digits[index] + offset) % 10 + 10) % 10
    }

    package mutating func stepDigit(at index: Int, delta: Int) {
        guard digits.indices.contains(index) else { return }
        activeIndex = index
        digits[index] = ((digits[index] + delta) % 10 + 10) % 10
    }

    package mutating func moveDrum(delta: Int) {
        activeIndex = min(max(activeIndex + delta, 0), Self.digitCount - 1)
    }

    /// Handles Select on a drum: advances to the next drum, or returns the
    /// complete 4-digit PIN when confirmed on the final drum.
    package mutating func confirmDrum(at index: Int) -> String? {
        guard digits.indices.contains(index) else { return nil }
        if index < Self.digitCount - 1 {
            activeIndex = index + 1
            return nil
        }
        return pinString
    }

    /// Handles a Bluetooth keyboard digit (`0...9`): fills the active drum,
    /// advances, and returns the complete 4-digit PIN on the 4th digit.
    package mutating func enterKeyboardDigit(_ value: Int) -> String? {
        guard (0 ... 9).contains(value) else { return nil }
        digits[activeIndex] = value
        if activeIndex < Self.digitCount - 1 {
            activeIndex += 1
            return nil
        }
        return pinString
    }

    package mutating func backspace() {
        digits[activeIndex] = 0
        if activeIndex > 0 {
            activeIndex -= 1
        }
    }

    package mutating func reset() {
        digits = Array(repeating: 0, count: Self.digitCount)
        activeIndex = 0
    }
}

/// Native 10-foot 4-drum `TVPinPicker` (`D-97`): Up/Down cycles `0...9` with
/// muted `±1` neighbor previews, Left/Right shifts drums, Select advances and
/// submits on the 4th drum, and `GCKeyboard` digits type directly in.
package struct TVPinPicker: View {
    @Binding var model: TVPinPickerModel
    let enabled: Bool
    let errorHighlight: Bool
    let onSubmit: @MainActor (String) -> Void
    let onEscapeLeft: (@MainActor () -> Void)?
    let onEscapeRight: (@MainActor () -> Void)?

    @FocusState private var focusedDrum: Int?

    package init(
        model: Binding<TVPinPickerModel>,
        enabled: Bool,
        errorHighlight: Bool,
        onSubmit: @escaping @MainActor (String) -> Void,
        onEscapeLeft: (@MainActor () -> Void)? = nil,
        onEscapeRight: (@MainActor () -> Void)? = nil
    ) {
        _model = model
        self.enabled = enabled
        self.errorHighlight = errorHighlight
        self.onSubmit = onSubmit
        self.onEscapeLeft = onEscapeLeft
        self.onEscapeRight = onEscapeRight
    }

    package var body: some View {
        HStack(spacing: DishSpace.s4) {
            ForEach(0 ..< TVPinPickerModel.digitCount, id: \.self) { index in
                TVPinDrumCell(
                    previousDigit: model.neighbor(for: index, offset: -1),
                    currentDigit: model.digits[index],
                    nextDigit: model.neighbor(for: index, offset: 1),
                    isFocused: focusedDrum == index,
                    errorHighlight: errorHighlight,
                    index: index,
                    onConfirm: { confirm(at: index) }
                )
                .focused($focusedDrum, equals: index)
                .disabled(!enabled)
            }
        }
        .focusSection()
        .onMoveCommand(perform: handleMove)
        .onKeyPress(characters: .decimalDigits) { press in
            handleDigitKey(press.characters)
        }
        .onKeyPress(.delete) {
            handleBackspaceKey()
        }
        .onChange(of: model.activeIndex) { _, next in
            if focusedDrum != nil {
                focusedDrum = next
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tv.pair.pinPicker")
    }

    private func confirm(at index: Int) {
        guard enabled else { return }
        if let pin = model.confirmDrum(at: index) {
            onSubmit(pin)
        } else {
            focusedDrum = model.activeIndex
        }
    }

    private func handleMove(_ direction: MoveCommandDirection) {
        guard enabled else { return }
        let index = focusedDrum ?? model.activeIndex
        switch direction {
        case .up:
            model.stepDigit(at: index, delta: 1)
        case .down:
            model.stepDigit(at: index, delta: -1)
        case .left:
            if index == 0, let onEscapeLeft {
                focusedDrum = nil
                onEscapeLeft()
            } else {
                model.moveDrum(delta: -1)
                focusedDrum = model.activeIndex
            }
        case .right:
            if index == TVPinPickerModel.digitCount - 1, let onEscapeRight {
                focusedDrum = nil
                onEscapeRight()
            } else {
                model.moveDrum(delta: 1)
                focusedDrum = model.activeIndex
            }
        @unknown default:
            break
        }
    }

    private func handleDigitKey(_ characters: String) -> KeyPress.Result {
        guard enabled, let first = characters.first, let digit = Int(String(first)) else {
            return .ignored
        }
        if let pin = model.enterKeyboardDigit(digit) {
            onSubmit(pin)
        }
        focusedDrum = model.activeIndex
        return .handled
    }

    private func handleBackspaceKey() -> KeyPress.Result {
        guard enabled else { return .ignored }
        model.backspace()
        focusedDrum = model.activeIndex
        return .handled
    }
}

private struct TVPinDrumCell: View {
    let previousDigit: Int
    let currentDigit: Int
    let nextDigit: Int
    let isFocused: Bool
    let errorHighlight: Bool
    let index: Int
    let onConfirm: @MainActor () -> Void

    var body: some View {
        Button(action: onConfirm) {
            VStack(spacing: DishSpace.s2) {
                Text(String(previousDigit))
                    .font(DishFont.detail.monospacedDigit())
                    .foregroundStyle(DishTheme.muted)
                    .opacity(DishOpacity.disabled)
                Text(String(currentDigit))
                    .font(DishFont.numeric)
                    .foregroundStyle(DishTheme.onSurface)
                Text(String(nextDigit))
                    .font(DishFont.detail.monospacedDigit())
                    .foregroundStyle(DishTheme.muted)
                    .opacity(DishOpacity.disabled)
            }
            .frame(
                width: TVMetrics.space24,
                height: TVMetrics.space24 + DishSpace.s12
            )
            .background(
                RoundedRectangle(cornerRadius: TVMetrics.tileRadius, style: .continuous)
                    .fill(isFocused ? DishTheme.surfaceFloating : DishTheme.surfaceDim)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TVMetrics.tileRadius, style: .continuous)
                    .strokeBorder(strokeColor, lineWidth: isFocused ? TVMetrics.focusRing : DishSize.contrastStroke)
            )
            .scaleEffect(isFocused ? TVMetrics.focusScale : 1.0)
            .animation(DishMotion.pressIn, value: isFocused)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(String(currentDigit)))
        .accessibilityIdentifier("tv.pair.drum.\(index)")
    }

    private var strokeColor: Color {
        if isFocused {
            return DishTheme.primary
        }
        return errorHighlight ? DishTheme.error : DishTheme.outlineStrong
    }
}
