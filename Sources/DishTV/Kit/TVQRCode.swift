// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreGraphics
import CoreImage
import Foundation

/// Pure local `CIQRCodeGenerator` renderer for `TVLinkQRModal` and Companion
/// pairing QR codes (`D-97`). Performs zero network calls and scales with
/// nearest-neighbor clarity for 10-foot living-room scanning.
package enum TVQRCodeGenerator {

    /// Renders `payload` as a crisp square monochrome `CGImage`, or nil if empty.
    package static func generate(from payload: String, scale: CGFloat = 10) -> CGImage? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let clampedScale = max(scale, 1)
        let scaled = output.transformed(by: CGAffineTransform(scaleX: clampedScale, y: clampedScale))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        return context.createCGImage(scaled, from: scaled.extent)
    }

    /// Builds a Companion pairing handoff URI (`dish://pair-relay?v=1&...`) carrying
    /// the host address, protocol, and Path B approval PIN for 1-tap iPhone scanning.
    package static func companionPairingPayload(hostName: String, address: String, code: String) -> String {
        var components = URLComponents()
        components.scheme = "dish"
        components.host = "pair-relay"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "v", value: "1"),
            URLQueryItem(name: "protocol", value: "satellite")
        ]
        if !address.isEmpty {
            items.append(URLQueryItem(name: "host", value: address))
        }
        if !hostName.isEmpty {
            items.append(URLQueryItem(name: "name", value: hostName))
        }
        if !code.isEmpty {
            items.append(URLQueryItem(name: "pin", value: code))
        }
        components.queryItems = items
        return components.string ?? "dish://pair-relay?v=1"
    }
}
