// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if !os(tvOS)
import AVKit
import SwiftUI
import UIKit

/// Native Apple AirPlay / Bluetooth / speaker output route picker (`AVRoutePickerView`)
/// embedded inside the live `Audio stream` sheet on iOS/iPadOS.
package struct AudioRoutePickerView: UIViewRepresentable {
    package init() {}

    package func makeUIView(context _: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        return picker
    }

    package func updateUIView(_: AVRoutePickerView, context _: Context) {}
}
#endif
