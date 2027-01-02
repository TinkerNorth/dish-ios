// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Synchronization

/// One session's datagrams by message kind, for the support file: each a
/// relaxed tally the send path and the receive loop bump without a lock,
/// a hop or an allocation, and the main actor reads when a report is made.
package final class WireTally: Sendable {
    private let input = Atomic<UInt64>(0)
    private let motion = Atomic<UInt64>(0)
    private let battery = Atomic<UInt64>(0)
    private let pointer = Atomic<UInt64>(0)
    private let heartbeat = Atomic<UInt64>(0)
    private let heartbeatAck = Atomic<UInt64>(0)
    private let rumble = Atomic<UInt64>(0)
    private let lightbar = Atomic<UInt64>(0)
    private let triggerEffects = Atomic<UInt64>(0)
    private let playerLeds = Atomic<UInt64>(0)
    private let micLed = Atomic<UInt64>(0)
    private let speaker = Atomic<UInt64>(0)
    private let haptic = Atomic<UInt64>(0)
    private let sessionClose = Atomic<UInt64>(0)
    private let other = Atomic<UInt64>(0)

    package init() {}

    /// A datagram handed to the socket. This client sends no microphone audio.
    func countSent(_ msgType: UInt16) {
        switch msgType {
        case ProtocolConstants.msgInput: input.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgMotion: motion.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgBattery: battery.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgTouchpad, ProtocolConstants.msgPointer: pointer.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgHeartbeat: heartbeat.wrappingAdd(1, ordering: .relaxed)
        default: break
        }
    }

    /// A datagram opened, whether or not this client acts on its kind.
    func countReceived(_ msgType: UInt16) {
        switch msgType {
        case ProtocolConstants.msgHeartbeatAck: heartbeatAck.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgRumble: rumble.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgLightbar: lightbar.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgTriggerEffects: triggerEffects.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgPlayerLeds: playerLeds.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgMicLed: micLed.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgSpeakerAudio: speaker.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgHapticAudio: haptic.wrappingAdd(1, ordering: .relaxed)
        case ProtocolConstants.msgSessionClose: sessionClose.wrappingAdd(1, ordering: .relaxed)
        default: other.wrappingAdd(1, ordering: .relaxed)
        }
    }

    /// A new session generation counts from zero, as the other counters do.
    func reset() {
        input.store(0, ordering: .releasing)
        motion.store(0, ordering: .releasing)
        battery.store(0, ordering: .releasing)
        pointer.store(0, ordering: .releasing)
        heartbeat.store(0, ordering: .releasing)
        heartbeatAck.store(0, ordering: .releasing)
        rumble.store(0, ordering: .releasing)
        lightbar.store(0, ordering: .releasing)
        triggerEffects.store(0, ordering: .releasing)
        playerLeds.store(0, ordering: .releasing)
        micLed.store(0, ordering: .releasing)
        speaker.store(0, ordering: .releasing)
        haptic.store(0, ordering: .releasing)
        sessionClose.store(0, ordering: .releasing)
        other.store(0, ordering: .releasing)
    }

    package var sent: BundleSent {
        BundleSent(
            input: input.load(ordering: .acquiring),
            motion: motion.load(ordering: .acquiring),
            battery: battery.load(ordering: .acquiring),
            pointer: pointer.load(ordering: .acquiring),
            mic: 0,
            heartbeat: heartbeat.load(ordering: .acquiring)
        )
    }

    package var received: BundleReceived {
        BundleReceived(
            heartbeatAck: heartbeatAck.load(ordering: .acquiring),
            rumble: rumble.load(ordering: .acquiring),
            lightbar: lightbar.load(ordering: .acquiring),
            triggerEffects: triggerEffects.load(ordering: .acquiring),
            playerLeds: playerLeds.load(ordering: .acquiring),
            micLed: micLed.load(ordering: .acquiring),
            speaker: speaker.load(ordering: .acquiring),
            haptic: haptic.load(ordering: .acquiring),
            sessionClose: sessionClose.load(ordering: .acquiring),
            other: other.load(ordering: .acquiring)
        )
    }
}
