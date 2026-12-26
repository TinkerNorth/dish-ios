// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

/// Confirmation dialog for closing a running PC app (D-91).
struct CloseAppDialog: ViewModifier {
    @Binding var state: CloseAppConfirmState?
    let confirm: @MainActor (String) -> Void

    private var presented: Binding<Bool> {
        Binding(
            get: { state != nil },
            set: {
                if !$0 {
                    state = nil
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                state?.title ?? "",
                isPresented: presented,
                titleVisibility: .visible,
                presenting: state
            ) { current in
                Button(current.confirm, role: .destructive) {
                    state = nil
                    confirm(current.id)
                }
                Button(current.cancel, role: .cancel) {
                    state = nil
                }
            } message: { current in
                Text(current.message)
            }
            .sensoryFeedback(.warning, trigger: state != nil) { _, shown in shown }
    }
}

/// Forget This PC's question, which the PC's page and a Connections row
/// both ask before a PC goes: its title, what stops, the destructive
/// Forget and Cancel. With no state there is nothing to ask.
struct ForgetDialog: ViewModifier {
    let state: ForgetPcState?
    @Binding var isPresented: Bool
    let forget: @MainActor () -> Void

    func body(content: Content) -> some View {
        if let state {
            content
                .confirmationDialog(state.title, isPresented: $isPresented, titleVisibility: .visible) {
                    Button(state.confirm, role: .destructive, action: forget)
                    Button(state.cancel, role: .cancel) {}
                } message: {
                    Text(state.message)
                }
                .sensoryFeedback(.warning, trigger: isPresented) { _, shown in shown }
        } else {
            content
        }
    }
}
