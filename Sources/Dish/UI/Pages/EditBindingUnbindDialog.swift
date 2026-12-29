// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

struct EditBindingUnbindDialog: ViewModifier {
    let control: UnbindControlState?
    @Binding var isPresented: Bool
    let confirm: @MainActor () -> Void

    func body(content: Content) -> some View {
        if let control {
            content
                .confirmationDialog(control.confirmTitle, isPresented: $isPresented, titleVisibility: .visible) {
                    Button(control.confirmButton, role: .destructive, action: confirm)
                    Button(control.cancelButton, role: .cancel) {}
                } message: {
                    Text(control.confirmMessage)
                }
                .sensoryFeedback(.warning, trigger: isPresented) { _, shown in shown }
        } else {
            content
        }
    }
}
