// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The decrypted control-stream plaintext of every message the dish sends a
// Moonlight host. Each begins with the control header `[type u16][len u16]`;
// an INPUT_DATA message continues with `[data size u32 BIG-endian][input
// type u32]` and the struct body. Sealing and ENet framing happen elsewhere.

import Foundation

package enum MoonlightInput {
    /// One pad's state as CONTROLLER_MULTI carries it. `buttons` is the full
    /// 32-bit field, split on the wire into its low and high words; a pad
    /// whose bit is cleared from `activeMask` is being unplugged.
    package struct PadFrame: Equatable {
        package var controller: UInt8
        package var activeMask: UInt16
        package var buttons: UInt32
        package var leftTrigger: UInt8
        package var rightTrigger: UInt8
        package var leftX: Int16
        package var leftY: Int16
        package var rightX: Int16
        package var rightY: Int16

        package init(
            controller: UInt8,
            activeMask: UInt16,
            buttons: UInt32 = 0,
            leftTrigger: UInt8 = 0,
            rightTrigger: UInt8 = 0,
            leftX: Int16 = 0,
            leftY: Int16 = 0,
            rightX: Int16 = 0,
            rightY: Int16 = 0
        ) {
            self.controller = controller
            self.activeMask = activeMask
            self.buttons = buttons
            self.leftTrigger = leftTrigger
            self.rightTrigger = rightTrigger
            self.leftX = leftX
            self.leftY = leftY
            self.rightX = rightX
            self.rightY = rightY
        }
    }

    /// Which pad turned up, what the host should emulate it as, what it can do.
    package struct PadArrival: Equatable {
        package var controller: UInt8
        package var type: UInt8
        package var capabilities: UInt8
        package var supportedButtons: UInt32

        package init(controller: UInt8, type: UInt8, capabilities: UInt8, supportedButtons: UInt32) {
            self.controller = controller
            self.type = type
            self.capabilities = capabilities
            self.supportedButtons = supportedButtons
        }
    }

    package static func controllerMulti(_ frame: PadFrame) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerMultiLength, type: MoonlightInputType.controllerMulti)
        writer.u16LE(MoonlightProtocol.multiHeaderWord)
        writer.u16LE(UInt16(frame.controller))
        writer.u16LE(frame.activeMask)
        writer.u16LE(MoonlightProtocol.multiMidWord)
        writer.u16LE(UInt16(truncatingIfNeeded: frame.buttons))
        writer.u8(frame.leftTrigger)
        writer.u8(frame.rightTrigger)
        writer.i16LE(frame.leftX)
        writer.i16LE(frame.leftY)
        writer.i16LE(frame.rightX)
        writer.i16LE(frame.rightY)
        writer.u16LE(MoonlightProtocol.multiTailWordA)
        writer.u16LE(UInt16(truncatingIfNeeded: frame.buttons >> 16))
        writer.u16LE(MoonlightProtocol.multiTailWordB)
        return writer.data
    }

    /// The body is eight bytes: a reserved byte follows the capabilities so
    /// the button mask sits at offset 4, where the host's aligned struct
    /// reads it. Seven bytes made a live host read `capabilities [FF03]`.
    package static func controllerArrival(_ arrival: PadArrival) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerArrivalLength, type: MoonlightInputType.controllerArrival)
        writer.u8(arrival.controller)
        writer.u8(arrival.type)
        writer.u8(arrival.capabilities)
        writer.u8(0)
        writer.u32LE(arrival.supportedButtons)
        return writer.data
    }

    /// One pointer on the emulated pad's touch surface; `x` and `y` are
    /// normalized 0...1, `pressure` 1 for a solid contact.
    package static func controllerTouch(controller: UInt8, event: UInt8, pointerId: UInt32, x: Float, y: Float, pressure: Float) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerTouchLength, type: MoonlightInputType.controllerTouch)
        writer.u8(controller)
        writer.u8(event)
        writer.u16LE(0)
        writer.u32LE(pointerId)
        writer.f32LE(x)
        writer.f32LE(y)
        writer.f32LE(pressure)
        return writer.data
    }

    /// One IMU sample in the wire's units: gyro in degrees per second,
    /// accelerometer in metres per second squared.
    package static func controllerMotion(controller: UInt8, type: UInt8, x: Float, y: Float, z: Float) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerMotionLength, type: MoonlightInputType.controllerMotion)
        writer.u8(controller)
        writer.u8(type)
        writer.u16LE(0)
        writer.f32LE(x)
        writer.f32LE(y)
        writer.f32LE(z)
        return writer.data
    }

    package static func controllerBattery(controller: UInt8, state: UInt8, percentage: UInt8) -> Data {
        var writer = beginInput(length: MoonlightProtocol.controllerBatteryLength, type: MoonlightInputType.controllerBattery)
        writer.u8(controller)
        writer.u8(state)
        writer.u8(percentage)
        writer.u8(0)
        return writer.data
    }

    /// The mouse deltas are the protocol's other big-endian fields.
    package static func mouseMoveRel(deltaX: Int16, deltaY: Int16) -> Data {
        var writer = beginInput(length: MoonlightProtocol.mouseMoveRelLength, type: MoonlightInputType.mouseMoveRel)
        writer.i16BE(deltaX)
        writer.i16BE(deltaY)
        return writer.data
    }

    package static func mouseButton(down: Bool, button: UInt8) -> Data {
        let type = down ? MoonlightInputType.mouseButtonDown : MoonlightInputType.mouseButtonUp
        var writer = beginInput(length: MoonlightProtocol.mouseButtonLength, type: type)
        writer.u8(button)
        return writer.data
    }

    /// The amount twice, big-endian, then a zero word; 120 per wheel notch,
    /// positive is up.
    package static func mouseScroll(amount: Int16) -> Data {
        var writer = beginInput(length: MoonlightProtocol.mouseScrollLength, type: MoonlightInputType.mouseScroll)
        writer.i16BE(amount)
        writer.i16BE(amount)
        writer.i16BE(0)
        return writer.data
    }

    /// Horizontal mouse scroll (`0x55000003`), 120 per notch, big-endian.
    package static func mouseHScroll(amount: Int16) -> Data {
        var writer = beginInput(length: MoonlightProtocol.mouseHScrollLength, type: MoonlightInputType.mouseHScroll)
        writer.i16BE(amount)
        return writer.data
    }

    /// Absolute pointer move (`0x00000005`): `(x, y)` in `[0, refW] × [0, refH]`,
    /// big-endian signed 16-bit coordinates and reference dimensions.
    package static func mouseMoveAbs(x: Int16, y: Int16, refWidth: Int16, refHeight: Int16) -> Data {
        var writer = beginInput(length: MoonlightProtocol.mouseMoveAbsLength, type: MoonlightInputType.mouseMoveAbs)
        writer.i16BE(x)
        writer.i16BE(y)
        writer.u16BE(0)
        writer.i16BE(refWidth)
        writer.i16BE(refHeight)
        return writer.data
    }

    /// Keyboard key down (`0x00000003`) or key up (`0x00000004`) using Windows
    /// virtual-key code (`vkCode`, OR'd with `0x8000` per GameStream convention).
    package static func keyboard(down: Bool, keyCode: UInt16, modifiers: UInt8, flags: UInt8 = 0) -> Data {
        let type = down ? MoonlightInputType.keyboardDown : MoonlightInputType.keyboardUp
        var writer = beginInput(length: MoonlightProtocol.keyboardLength, type: type)
        writer.u8(flags)
        writer.u16LE(keyCode | 0x8000)
        writer.u8(modifiers)
        writer.u16LE(0)
        return writer.data
    }

    /// Direct UTF-8 text injection (`0x00000017`) for OSK / IME / composed characters.
    package static func utf8Text(_ text: String) -> Data {
        let utf8 = Data(text.utf8.prefix(128))
        let totalLength = MoonlightProtocol.controlHeaderLength + 8 + utf8.count
        var writer = beginInput(length: totalLength, type: MoonlightInputType.utf8Text)
        writer.append(utf8)
        return writer.data
    }

    /// Touch event (`0x55000001`): normalized `0...1` screen coordinates.
    package static func touchEvent(
        eventType: UInt8,
        pointerId: UInt32,
        x: Float,
        y: Float,
        pressure: Float = 1.0,
        contactAreaMajor: Float = 0,
        contactAreaMinor: Float = 0,
        rotation: UInt16 = 0
    ) -> Data {
        var writer = beginInput(length: MoonlightProtocol.touchInputLength, type: MoonlightInputType.touch)
        writer.u8(eventType)
        writer.u8(0)
        writer.u16LE(rotation)
        writer.u32LE(pointerId)
        writer.f32LE(x)
        writer.f32LE(y)
        writer.f32LE(pressure)
        writer.f32LE(contactAreaMajor)
        writer.f32LE(contactAreaMinor)
        return writer.data
    }

    /// Stylus / Apple Pencil event (`0x55000002`).
    package static func penEvent(
        eventType: UInt8,
        toolType: UInt8,
        penButtons: UInt8,
        x: Float,
        y: Float,
        pressure: Float,
        tilt: UInt8,
        rotation: UInt16 = 0
    ) -> Data {
        var writer = beginInput(length: MoonlightProtocol.penInputLength, type: MoonlightInputType.pen)
        writer.u8(eventType)
        writer.u8(toolType)
        writer.u8(penButtons)
        writer.u8(0)
        writer.f32LE(x)
        writer.f32LE(y)
        writer.f32LE(pressure)
        writer.f32LE(0)
        writer.f32LE(0)
        writer.u16LE(rotation)
        writer.u8(tilt)
        writer.u8(0)
        return writer.data
    }

    /// Immediate IDR keyframe request (`0x0302`) sent on stream start or unrecoverable loss.
    package static func idrFrame() -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.idrFrameLength)
        writer.u16LE(MoonlightProtocol.packetIdrFrame)
        writer.u16LE(UInt16(MoonlightProtocol.idrFrameLength - MoonlightProtocol.controlHeaderLength))
        writer.u32LE(0)
        writer.u32LE(0)
        return writer.data
    }

    /// Reference Frame Invalidation (`0x0301`) for lost frame range `[startFrame, endFrame]`.
    package static func referenceFrameInvalidation(startFrame: UInt32, endFrame: UInt32) -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.rfiLength)
        writer.u16LE(MoonlightProtocol.packetRfi)
        writer.u16LE(UInt16(MoonlightProtocol.rfiLength - MoonlightProtocol.controlHeaderLength))
        writer.u32LE(startFrame)
        writer.u32LE(0)
        writer.u32LE(endFrame)
        return writer.data
    }

    /// Frame FEC completion status (`0x5502`) reported back to Sunshine/Apollo/Vibepollo.
    package static func frameFecStatus(
        frameIndex: UInt32,
        highestSeq: UInt16,
        nextContiguousSeq: UInt16,
        missingPackets: UInt16,
        fecRecovered: UInt16
    ) -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.frameFecStatusLength)
        writer.u16LE(MoonlightProtocol.packetFrameFecStatus)
        writer.u16LE(UInt16(MoonlightProtocol.frameFecStatusLength - MoonlightProtocol.controlHeaderLength))
        writer.u32LE(frameIndex)
        writer.u16LE(highestSeq)
        writer.u16LE(nextContiguousSeq)
        writer.u16LE(missingPackets)
        writer.u16LE(fecRecovered)
        writer.u32LE(0)
        writer.u32LE(0)
        return writer.data
    }

    /// The keepalive, in the form Wolf captured from a real client: a
    /// four-byte length word of 4 and four zero bytes.
    package static func periodicPing() -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.periodicPingLength)
        writer.u16LE(MoonlightProtocol.packetPeriodicPing)
        writer.u16LE(UInt16(MoonlightProtocol.periodicPingLength - MoonlightProtocol.controlHeaderLength))
        writer.u32LE(4)
        writer.u32LE(0)
        return writer.data
    }

    /// The graceful end of a session, reason big-endian.
    package static func termination() -> Data {
        var writer = ByteWriter(capacity: MoonlightProtocol.terminationLength)
        writer.u16LE(MoonlightProtocol.packetTermination)
        writer.u16LE(UInt16(MoonlightProtocol.terminationLength - MoonlightProtocol.controlHeaderLength))
        writer.u32BE(MoonlightProtocol.terminateReasonGraceful)
        return writer.data
    }

    /// The control header and the INPUT_DATA wrapper: the data size counts
    /// from the input type to the end of the message.
    private static func beginInput(length: Int, type: UInt32) -> ByteWriter {
        var writer = ByteWriter(capacity: length)
        writer.u16LE(MoonlightProtocol.packetInputData)
        writer.u16LE(UInt16(length - MoonlightProtocol.controlHeaderLength))
        writer.u32BE(UInt32(length - MoonlightProtocol.controlHeaderLength - 4))
        writer.u32LE(type)
        return writer
    }
}
