// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

package extension L10n {

    // MARK: - Session accessory

    var streaming: String {
        catalog.text("Streaming")
    }

    /// Plural: "1 pad", "3 pads".
    func padCount(_ pads: Int) -> String {
        catalog.format("%lld pads", pads)
    }

    /// A round trip, as the session line and a PC row show it.
    func latency(_ latencyMs: Int) -> String {
        catalog.format("%lld ms", latencyMs)
    }

    var stoppedResponding: String {
        catalog.text("Stopped responding")
    }

    var reconnect: String {
        catalog.text("Reconnect")
    }

    var dim: String {
        catalog.text("Dim")
    }

    var openSessionControls: String {
        catalog.text("Open session controls")
    }

    // MARK: - Shortcuts & Siri spoken status

    func connectToPCShort(_ pcName: String) -> String {
        catalog.format("Connect to %@", pcName)
    }

    var intentNothingStreaming: String {
        catalog.text("Nothing is streaming right now.")
    }

    var intentStoppedStreaming: String {
        catalog.text("Stopped streaming.")
    }

    var intentNotStreaming: String {
        catalog.text("Dish isn’t streaming right now.")
    }

    func intentStreamingToOne(_ pcName: String, _ pads: String) -> String {
        catalog.format("Streaming to %@ with %@.", pcName, pads)
    }

    func intentConnectedToOne(_ pcName: String) -> String {
        catalog.format("Connected to %@.", pcName)
    }

    func intentReconnectingTo(_ pcName: String) -> String {
        catalog.format("Reconnecting to %@.", pcName)
    }

    func intentLostContactWith(_ pcName: String) -> String {
        catalog.format("Lost contact with %@.", pcName)
    }

    /// Plural: "Streaming to 1 PC.", "Streaming to 2 PCs."
    func intentStreamingToPCs(_ count: Int) -> String {
        catalog.format("Streaming to %lld PCs.", count)
    }

    /// Plural: "Lost contact with 1 PC.", "Lost contact with 2 PCs."
    func intentLostContactWithPCs(_ count: Int) -> String {
        catalog.format("Lost contact with %lld PCs.", count)
    }
}
