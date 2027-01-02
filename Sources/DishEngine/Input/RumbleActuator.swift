// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreHaptics
import Foundation
import GameController
import Synchronization

/// Per-controller haptic actuator: `GCController.haptics` and two
/// `CHHapticEngine`s, one per motor of a pair: the handles, the strong
/// (low-frequency) motor at `.leftHandle` and the weak one at `.rightHandle`,
/// so one satellite rumble drives both; or the triggers, `.leftTrigger` and
/// `.rightTrigger`, which only the bench drives. Vibration only: the light
/// bar has its own return path. It runs on the feedback queue, which owns it.
///
/// Engines are kept started: starting one per command adds ~5–10 ms. Each
/// motor keeps a persistent `CHHapticAdvancedPatternPlayer` for its hold
/// duration and modulates rumble intensity in place via `sendParameters`
/// (`.hapticIntensityControl`) instead of recreating XPC players on every
/// intensity change; a zero level stops playback while retaining the player.
///
/// A controller that exposes no haptics (legacy MFi pads, some PS3
/// adapters) makes `init?` fail, and the caller skips actuation.
final class RumbleActuator {
    private let controller: GCController
    private var leftMotor: HapticMotor?
    private var rightMotor: HapticMotor?

    /// Nil when the controller vends no engine at either motor of the pair.
    init?(controller: GCController, pair: MotorPair) {
        guard let haptics = controller.haptics else { return nil }
        self.controller = controller
        leftMotor = haptics.createEngine(withLocality: pair.left).flatMap(HapticMotor.init(engine:))
        rightMotor = haptics.createEngine(withLocality: pair.right).flatMap(HapticMotor.init(engine:))
        if leftMotor == nil, rightMotor == nil {
            return nil
        }
    }

    func shutdown() {
        leftMotor?.shutdown()
        rightMotor?.shutdown()
        leftMotor = nil
        rightMotor = nil
    }

    /// The longest one packet may run the motors. The satellite owns a held
    /// level: it re-sends it every 200 ms, well inside the 500 ms it stamps,
    /// and sends the stop itself, so the duration is only the safety net
    /// against a dead host, and a continuous packet (`durationMs == 0`) holds
    /// for this long too rather than until the next packet.
    static let maxHoldMs: UInt16 = 1500

    /// How long a packet runs the motors.
    static func holdSeconds(durationMs: UInt16) -> TimeInterval {
        let capped = durationMs == 0 ? maxHoldMs : min(durationMs, maxHoldMs)
        return TimeInterval(capped) / 1000.0
    }

    /// Each motor at its level, normalised from the wire's 0...65535 to
    /// CoreHaptics' 0...1: on the handles, the strong motor is the left.
    func apply(left: UInt16, right: UInt16, durationMs: UInt16) {
        let duration = Self.holdSeconds(durationMs: durationMs)
        leftMotor?.drive(magnitude: left, duration: duration)
        rightMotor?.drive(magnitude: right, duration: duration)
    }
}

/// The pair of motors an actuator drives, by the localities GameController
/// names for them (`GCDeviceHapticsLocality.h`).
enum MotorPair {
    case handles
    case triggers

    var left: GCHapticsLocality {
        switch self {
        case .handles: .leftHandle
        case .triggers: .leftTrigger
        }
    }

    var right: GCHapticsLocality {
        switch self {
        case .handles: .rightHandle
        case .triggers: .rightTrigger
        }
    }
}

/// Whether this device has a local Taptic Engine the on-screen controller's
/// rumble plays on; false on Apple TV and in the simulator.
package func phoneHasHaptics() -> Bool {
    #if os(tvOS)
    false
    #else
    CHHapticEngine.capabilitiesForHardware().supportsHaptics
    #endif
}

/// The on-screen controller's rumble on the iPhone's own Taptic Engine. The
/// phone has one actuator, so it plays the stronger of the two motors. It
/// runs on the feedback queue, as a pad's actuator does.
final class PhoneRumble {
    private let motor: HapticMotor

    /// Nil on an iPhone without haptics, and in the simulator.
    init?() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics, let engine = try? CHHapticEngine(),
              let motor = HapticMotor(engine: engine) else { return nil }
        self.motor = motor
    }

    func apply(strong: UInt16, weak: UInt16, durationMs: UInt16) {
        motor.drive(
            magnitude: phoneRumbleMagnitude(strong: strong, weak: weak),
            duration: RumbleActuator.holdSeconds(durationMs: durationMs)
        )
    }

    func shutdown() {
        motor.shutdown()
    }
}

/// One actuator for two motors: the stronger one is what the hand feels.
func phoneRumbleMagnitude(strong: UInt16, weak: UInt16) -> UInt16 {
    max(strong, weak)
}

/// What a motor does with one command on its persistent `CHHapticAdvancedPatternPlayer`.
enum MotorStep: Equatable {
    /// Same cached hold duration: reuse the persistent player and update
    /// intensity via `sendParameters(.hapticIntensityControl)`.
    case update(intensity: Float)
    /// No player yet or hold duration changed: build a persistent advanced player.
    case rebuild(duration: TimeInterval, intensity: Float)
    /// Zero: stop playback while keeping the cached player alive for the next wave.
    case stop
}

/// How an existing persistent `CHHapticAdvancedPatternPlayer` restarts its hold
/// window when a new non-zero command arrives at the same duration.
enum PlaybackRestartAction: Equatable {
    /// Player is still running well before its finite duration expires: rewind to 0.
    case seekOnly
    /// Player was stopped, completed naturally, or reached/neared its expiry deadline:
    /// rewind to 0 AND start playback so finite pulses never go permanently silent.
    case seekAndStart
}

/// Safety margin before natural pattern completion where we force `seek(0)` + `start`
/// rather than relying on `seek(0)` alone against an expiring CoreHaptics timeline.
let hapticCompletionSafetyMarginNs: UInt64 = 10_000_000

/// Pure decision for reusing an existing `CHHapticAdvancedPatternPlayer`:
/// only skips `start` when playback is confirmed active, not completed, and
/// well before its finite duration deadline.
func playbackRestartAction(
    wasPlaying: Bool,
    completed: Bool,
    nowNs: UInt64,
    expiresAtNs: UInt64
) -> PlaybackRestartAction {
    guard wasPlaying, !completed, nowNs &+ hapticCompletionSafetyMarginNs < expiresAtNs else {
        return .seekAndStart
    }
    return .seekOnly
}

/// The step for a command of `magnitude` held for `duration` given the cached
/// player's `playerDuration` (nil while no player exists).
func motorStep(playerDuration: TimeInterval?, magnitude: UInt16, duration: TimeInterval) -> MotorStep {
    guard magnitude > 0 else { return .stop }
    let intensity = Float(magnitude) / 65535.0
    if playerDuration == duration {
        return .update(intensity: intensity)
    }
    return .rebuild(duration: duration, intensity: intensity)
}

private final class HapticFlags: Sendable {
    let playerCompleted = Atomic<Bool>(false)
    let needsRebuild = Atomic<Bool>(false)
}

/// One motor's engine and persistent `CHHapticAdvancedPatternPlayer`.
final class HapticMotor {
    private let engine: CHHapticEngine
    private var player: (any CHHapticAdvancedPatternPlayer)?
    private var playerDuration: TimeInterval?
    private var isPlaying = false
    private var expiresAtNs: UInt64 = 0
    private let flags = HapticFlags()

    init?(engine: CHHapticEngine) {
        let flags = flags
        // Auto-restart after system resource reclamation, backgrounding, Siri,
        // or audio-session interruptions; rebuilds the invalidated player on next drive.
        engine.resetHandler = { [weak engine] in
            flags.needsRebuild.store(true, ordering: .releasing)
            try? engine?.start()
        }
        engine.stoppedHandler = { _ in
            flags.needsRebuild.store(true, ordering: .releasing)
        }
        do {
            try engine.start()
        } catch {
            return nil
        }
        self.engine = engine
    }

    func shutdown() {
        discardPlayer()
        engine.stop(completionHandler: nil)
    }

    func drive(magnitude: UInt16, duration: TimeInterval) {
        if flags.needsRebuild.exchange(false, ordering: .acquiringAndReleasing) {
            discardPlayer()
            try? engine.start()
        }
        switch motorStep(playerDuration: player == nil ? nil : playerDuration, magnitude: magnitude, duration: duration) {
        case .stop:
            stopPlayback()
        case let .update(intensity):
            applyIntensity(intensity, duration: duration)
        case let .rebuild(newDuration, intensity):
            rebuildAndStart(duration: newDuration, intensity: intensity, retrying: false)
        }
    }

    private func applyIntensity(_ intensity: Float, duration: TimeInterval) {
        guard let player else {
            rebuildAndStart(duration: duration, intensity: intensity, retrying: false)
            return
        }
        let now = uptimeNs()
        let action = playbackRestartAction(
            wasPlaying: isPlaying,
            completed: flags.playerCompleted.load(ordering: .acquiring),
            nowNs: now,
            expiresAtNs: expiresAtNs
        )
        do {
            try sendIntensity(intensity, to: player)
            try player.seek(toOffset: 0)
            if action == .seekAndStart {
                flags.playerCompleted.store(false, ordering: .releasing)
                try player.start(atTime: CHHapticTimeImmediate)
            }
            isPlaying = true
            expiresAtNs = now &+ UInt64(duration * 1_000_000_000)
        } catch {
            try? engine.start()
            rebuildAndStart(duration: duration, intensity: intensity, retrying: true)
        }
    }

    private func rebuildAndStart(duration: TimeInterval, intensity: Float, retrying: Bool) {
        discardPlayer()
        guard let fresh = makeAdvancedPlayer(duration: duration) else {
            if !retrying {
                try? engine.start()
                rebuildAndStart(duration: duration, intensity: intensity, retrying: true)
            }
            return
        }
        player = fresh
        playerDuration = duration
        do {
            flags.playerCompleted.store(false, ordering: .releasing)
            try sendIntensity(intensity, to: fresh)
            try fresh.seek(toOffset: 0)
            try fresh.start(atTime: CHHapticTimeImmediate)
            isPlaying = true
            expiresAtNs = uptimeNs() &+ UInt64(duration * 1_000_000_000)
        } catch {
            discardPlayer()
            if !retrying {
                try? engine.start()
                rebuildAndStart(duration: duration, intensity: intensity, retrying: true)
            }
        }
    }

    private func sendIntensity(_ intensity: Float, to player: any CHHapticAdvancedPatternPlayer) throws {
        let param = CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: intensity, relativeTime: 0)
        try player.sendParameters([param], atTime: CHHapticTimeImmediate)
    }

    private func stopPlayback() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        isPlaying = false
        expiresAtNs = 0
        flags.playerCompleted.store(false, ordering: .releasing)
    }

    private func discardPlayer() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
        playerDuration = nil
        isPlaying = false
        expiresAtNs = 0
        flags.playerCompleted.store(false, ordering: .releasing)
    }

    /// Full-scale continuous event (`hapticIntensity = 1.0`, `hapticSharpness = 0.5`);
    /// actual rumble intensity is scaled dynamically via `.hapticIntensityControl`.
    private func makeAdvancedPlayer(duration: TimeInterval) -> (any CHHapticAdvancedPatternPlayer)? {
        let intensity = CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0)
        let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.5)
        let event = CHHapticEvent(
            eventType: .hapticContinuous,
            parameters: [intensity, sharpness],
            relativeTime: 0,
            duration: duration
        )
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []),
              let advanced = try? engine.makeAdvancedPlayer(with: pattern) else { return nil }
        let flags = flags
        advanced.completionHandler = { _ in
            flags.playerCompleted.store(true, ordering: .releasing)
        }
        return advanced
    }
}
