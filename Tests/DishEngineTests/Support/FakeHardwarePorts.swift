// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation
@testable import DishEngine

/// A sound output the test describes.
struct FakeAudioOutput: AudioOutputInfoProviding {
    var channels: Int
    var deviceName: String

    func maxOutputChannels() -> Int {
        channels
    }

    func outputDeviceName() -> String {
        deviceName
    }
}

/// A device's decoders as the test describes them.
struct FakeHardwareCaps: HardwareCapabilitiesProviding {
    var codecs: [String]
    var av1 = false
    var chroma444: Bool

    func supportsHardwareAv1() -> Bool {
        av1
    }

    func supportsHardwareChroma444() -> Bool {
        chroma444
    }

    func supportedVideoCodecs() -> [String] {
        codecs
    }
}
