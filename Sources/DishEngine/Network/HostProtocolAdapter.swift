// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// Transport-agnostic host protocol seam (D-98) allowing Satellite, clean-room
/// Moonlight/Apollo/Vibepollo/Sunshine/Wolf, and future native `punktfunk/2`
/// transports to plug straight into Dish's shared zero-lock media, input, and
/// session UI pipelines without duplicating view or renderer logic.
package protocol HostProtocolAdapter: AnyObject, Sendable {
    var protocolKind: HostProtocolKind { get }
    var softwareKind: HostSoftwareKind { get }
    var frameSource: PictureFrameSource { get }
    var formatDescriptionMailbox: FormatDescriptionMailbox { get }
    var supportsNativeDesktopInput: Bool { get }
    var supportsVirtualDisplay: Bool { get }

    func sendKeyboard(down: Bool, hidUsage: UInt16, modifiers: UInt8)
    func sendUtf8Text(_ text: String)
    func sendPointerRelative(dx: Int16, dy: Int16, buttons: UInt8, scrollV: Int16, scrollH: Int16)
    func sendPointerAbsolute(xNorm: Float, yNorm: Float, buttons: UInt8)
    func stop()
}

/// Clean stub adapter prepared for the upcoming frozen `punktfunk/2` native
/// wire protocol (`D-98`). Punktfunk hosts advertising `--gamestream` stream
/// immediately via `MoonlightMediaReceiver` + `MoonlightControlSession`.
package final class PunktfunkTransportAdapter: HostProtocolAdapter {
    package let protocolKind: HostProtocolKind = .punktfunk
    package let softwareKind: HostSoftwareKind = .punktfunk
    package let frameSource: PictureFrameSource
    package let formatDescriptionMailbox = FormatDescriptionMailbox()
    package let supportsNativeDesktopInput = true
    package let supportsVirtualDisplay = true

    private let host: PunktfunkHost
    private let gameStreamBridge: MoonlightMediaReceiver?

    package init(host: PunktfunkHost, gameStreamBridge: MoonlightMediaReceiver? = nil) {
        self.host = host
        self.gameStreamBridge = gameStreamBridge
        frameSource = gameStreamBridge?.frameSource ?? PictureFrameSource(
            frames: PictureFrameMailbox(),
            cursor: CursorStateMailbox()
        )
    }

    package var endpointDescription: String {
        "\(host.address):\(host.port) (\(host.protocolVersion))"
    }

    package func sendKeyboard(down _: Bool, hidUsage _: UInt16, modifiers _: UInt8) {}
    package func sendUtf8Text(_: String) {}
    package func sendPointerRelative(dx _: Int16, dy _: Int16, buttons _: UInt8, scrollV _: Int16, scrollH _: Int16) {}
    package func sendPointerAbsolute(xNorm _: Float, yNorm _: Float, buttons _: UInt8) {}

    package func stop() {
        gameStreamBridge?.stopAsync()
        frameSource.frames.clear()
        frameSource.cursor.clear()
        formatDescriptionMailbox.clear()
    }
}
