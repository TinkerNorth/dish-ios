// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if canImport(CoreMotion)
import CoreMotion
#endif
import DishCore
import Foundation

/// One reading of the device's own motion sensors in the device's frame:
/// rotation in rad/s, gravity and the user's acceleration in g, as
/// `CMDeviceMotion` reports them.
package struct DeviceMotionReading: Equatable, Sendable {
    package let rotationRate: MotionAxes
    package let gravity: MotionAxes
    package let userAcceleration: MotionAxes

    package init(rotationRate: MotionAxes, gravity: MotionAxes, userAcceleration: MotionAxes) {
        self.rotationRate = rotationRate
        self.gravity = gravity
        self.userAcceleration = userAcceleration
    }
}

/// The seam to the device's motion sensors: whether it has them, and a
/// stream of readings delivered off `@MainActor` on a dedicated high-priority
/// serial queue while started. `DeviceMotionSensor` is the production iOS one;
/// `InertMotionSensor` is used on tvOS (where CoreMotion is absent) and tests.
@MainActor
package protocol MotionSensor: AnyObject {
    var isAvailable: Bool { get }
    func start(_ reading: @escaping @Sendable (DeviceMotionReading) -> Void)
    func stop()
}

/// Inert no-op motion sensor for tvOS (no CoreMotion SDK) and headless tests.
@MainActor
package final class InertMotionSensor: MotionSensor {
    package init() {}
    package var isAvailable: Bool {
        false
    }

    package func start(_: @escaping @Sendable (DeviceMotionReading) -> Void) {}
    package func stop() {}
}

/// Platform default motion sensor (`DeviceMotionSensor` on iOS/iPadOS,
/// `InertMotionSensor` on tvOS).
@MainActor
package func defaultMotionSensor() -> any MotionSensor {
    #if canImport(CoreMotion)
    DeviceMotionSensor()
    #else
    InertMotionSensor()
    #endif
}

#if canImport(CoreMotion)
/// The iPhone's device motion through CoreMotion, delivered on a dedicated
/// serial `.userInteractive` `OperationQueue` so 100 Hz motion conversion,
/// ChaCha20-Poly1305 sealing, and `sendto` never run on `@MainActor`.
@MainActor
package final class DeviceMotionSensor: MotionSensor {
    /// The wire holds motion at 250 Hz; the phone reads at 100.
    private static let intervalSeconds: TimeInterval = 0.01
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.tinkernorth.dish.motion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        queue.underlyingQueue = ThreadRole.input.queue(label: "com.tinkernorth.dish.motion", qos: .userInteractive)
        return queue
    }()

    package init() {}

    package var isAvailable: Bool {
        manager.isDeviceMotionAvailable
    }

    package func start(_ reading: @escaping @Sendable (DeviceMotionReading) -> Void) {
        manager.deviceMotionUpdateInterval = Self.intervalSeconds
        manager.startDeviceMotionUpdates(to: queue) { motion, _ in
            guard let motion else { return }
            reading(deviceMotionReading(motion))
        }
    }

    package func stop() {
        manager.stopDeviceMotionUpdates()
        queue.cancelAllOperations()
    }
}

private func deviceMotionReading(_ motion: CMDeviceMotion) -> DeviceMotionReading {
    DeviceMotionReading(
        rotationRate: MotionAxes(x: motion.rotationRate.x, y: motion.rotationRate.y, z: motion.rotationRate.z),
        gravity: MotionAxes(x: motion.gravity.x, y: motion.gravity.y, z: motion.gravity.z),
        userAcceleration: MotionAxes(x: motion.userAcceleration.x, y: motion.userAcceleration.y, z: motion.userAcceleration.z)
    )
}
#endif

/// Which way the iPhone lies on its side, named by where its top points.
package enum LandscapeSide: Equatable, Sendable {
    case topLeft
    case topRight
}

/// How far gravity must lean along the phone's long side before the side
/// flips, so a phone flat on a table keeps the side it had, as iOS keeps
/// its interface orientation.
let landscapeFlipGravity = 0.5

/// The side the phone lies on: gravity pulls toward its right edge (in
/// portrait terms) when its top points left, toward its left edge when its
/// top points right.
package func landscapeSide(previous: LandscapeSide, gravityX: Double) -> LandscapeSide {
    guard abs(gravityX) >= landscapeFlipGravity else { return previous }
    return gravityX < 0 ? .topLeft : .topRight
}

/// The phone's axes turned into the pad's: +X right, +Y up, +Z toward the
/// player, for a phone held on its side as a pad is held.
package func padAxes(_ axes: MotionAxes, side: LandscapeSide) -> MotionAxes {
    switch side {
    case .topLeft: MotionAxes(x: -axes.y, y: axes.x, z: axes.z)
    case .topRight: MotionAxes(x: axes.y, y: -axes.x, z: axes.z)
    }
}

/// The phone's reading as the wire's motion sample, the pad's frame on the
/// side the phone lies on; CoreMotion's units and signs are GameController's.
package func phoneMotionToWire(_ reading: DeviceMotionReading, side: LandscapeSide) -> MotionSample {
    gcMotionToWire(
        rotationRateRad: padAxes(reading.rotationRate, side: side),
        gravity: padAxes(reading.gravity, side: side),
        userAccel: padAxes(reading.userAcceleration, side: side)
    )
}
