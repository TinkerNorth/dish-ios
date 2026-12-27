// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// HDR10 static mastering display metadata carried by Sunshine/Apollo `0x010E`
/// (`SS_HDR_METADATA`).
package struct MoonlightHdrMetadata: Equatable, Sendable {
    package let maxDisplayLuminance: UInt16
    package let minDisplayLuminance: UInt16
    package let maxContentLightLevel: UInt16
    package let maxFrameAverageLightLevel: UInt16

    package init(
        maxDisplayLuminance: UInt16,
        minDisplayLuminance: UInt16,
        maxContentLightLevel: UInt16,
        maxFrameAverageLightLevel: UInt16
    ) {
        self.maxDisplayLuminance = maxDisplayLuminance
        self.minDisplayLuminance = minDisplayLuminance
        self.maxContentLightLevel = maxContentLightLevel
        self.maxFrameAverageLightLevel = maxFrameAverageLightLevel
    }
}

/// What a host says on the control stream, decoded from the plaintext. Every
/// field is little-endian but the termination reason.
package enum MoonlightEvent: Equatable, Sendable {
    /// RUMBLE_DATA: an unused u32, then the pad, low and high motors.
    case rumble(controller: UInt16, low: UInt16, high: UInt16)
    /// RUMBLE_TRIGGERS: the pad, left and right trigger motors.
    case rumbleTriggers(controller: UInt16, left: UInt16, right: UInt16)
    /// MOTION_EVENT: start (or, at rate 0, stop) sending this motion type.
    case motionRequest(controller: UInt16, rateHz: UInt16, type: UInt8)
    /// RGB_LED (`0x5502`): the pad's lamp colour.
    case rgbLed(controller: UInt16, red: UInt8, green: UInt8, blue: UInt8)
    /// ADAPTIVE_TRIGGERS (`0x5503`): DualSense left/right adaptive trigger blocks.
    case adaptiveTriggers(controller: UInt16, eventFlags: UInt8, typeLeft: UInt8, typeRight: UInt8, left: Data, right: Data)
    /// PLAYER_LEDS (`0x5504`): DualSense / Switch player LED bitmask.
    case playerLeds(controller: UInt16, ledMask: UInt8)
    /// HDR_MODE (`0x010E`): host switched HDR10 on/off with optional mastering metadata.
    case hdrMode(enabled: Bool, metadata: MoonlightHdrMetadata?)
    /// TERMINATION: the host is ending the session; nothing is recoverable
    /// after it.
    case termination(reason: UInt32)
    /// A type this client does not act on, the host's ping echo among them.
    case unknown(type: UInt16)
}

/// Nil when the buffer cannot hold the header, or a known type's body is
/// shorter than its fields: the advertised length is never trusted to
/// index past the end.
package func decodeMoonlightEvent(_ plaintext: Data) -> MoonlightEvent? {
    var reader = ByteReader(plaintext)
    guard let type = reader.u16LE(), reader.u16LE() != nil else { return nil }
    switch type {
    case MoonlightProtocol.eventRumbleData:
        guard reader.skip(4), let controller = reader.u16LE(), let low = reader.u16LE(), let high = reader.u16LE() else { return nil }
        return .rumble(controller: controller, low: low, high: high)
    case MoonlightProtocol.eventRumbleTriggers:
        guard let controller = reader.u16LE(), let left = reader.u16LE(), let right = reader.u16LE() else { return nil }
        return .rumbleTriggers(controller: controller, left: left, right: right)
    case MoonlightProtocol.eventMotion:
        guard let controller = reader.u16LE(), let rate = reader.u16LE(), let motionType = reader.u8() else { return nil }
        return .motionRequest(controller: controller, rateHz: rate, type: motionType)
    case MoonlightProtocol.eventRgbLed:
        guard let controller = reader.u16LE(), let red = reader.u8(), let green = reader.u8(), let blue = reader.u8() else { return nil }
        return .rgbLed(controller: controller, red: red, green: green, blue: blue)
    case MoonlightProtocol.eventAdaptiveTriggers:
        return decodeAdaptiveTriggers(&reader)
    case MoonlightProtocol.eventPlayerLeds:
        guard let controller = reader.u16LE(), let ledMask = reader.u8() else { return nil }
        return .playerLeds(controller: controller, ledMask: ledMask)
    case MoonlightProtocol.packetHdrMode:
        return decodeHdrMode(&reader)
    case MoonlightProtocol.packetTermination, MoonlightProtocol.packetTerminationLegacy:
        guard let reason = reader.u32BE() else { return nil }
        return .termination(reason: reason)
    default:
        return .unknown(type: type)
    }
}

private func decodeAdaptiveTriggers(_ reader: inout ByteReader) -> MoonlightEvent? {
    guard let controller = reader.u16LE(),
          let eventFlags = reader.u8(),
          let typeLeft = reader.u8(),
          let typeRight = reader.u8(),
          let left = reader.take(10),
          let right = reader.take(10) else { return nil }
    return .adaptiveTriggers(
        controller: controller,
        eventFlags: eventFlags,
        typeLeft: typeLeft,
        typeRight: typeRight,
        left: left,
        right: right
    )
}

private func decodeHdrMode(_ reader: inout ByteReader) -> MoonlightEvent? {
    guard let enabledByte = reader.u8() else { return nil }
    let enabled = enabledByte != 0
    guard reader.skip(16),
          let maxLum = reader.u16LE(),
          let minLum = reader.u16LE(),
          let maxCll = reader.u16LE(),
          let maxFall = reader.u16LE() else
    {
        return .hdrMode(enabled: enabled, metadata: nil)
    }
    return .hdrMode(
        enabled: enabled,
        metadata: MoonlightHdrMetadata(
            maxDisplayLuminance: maxLum,
            minDisplayLuminance: minLum,
            maxContentLightLevel: maxCll,
            maxFrameAverageLightLevel: maxFall
        )
    )
}
