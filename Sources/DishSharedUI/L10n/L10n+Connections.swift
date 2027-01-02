// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

package extension L10n {

    // MARK: - Connections tab

    var paired: String {
        catalog.text("Paired")
    }

    var pcs: String {
        catalog.text("PCs")
    }

    var foundOnNetwork: String {
        catalog.text("Found on network")
    }

    var lookingForPCsOnYourNetwork: String {
        catalog.text("Looking for PCs on your network…")
    }

    var searching: String {
        catalog.text("Searching…")
    }

    /// Beside the list on an iPad, and toolbar/empty action to force a fresh probe.
    var scanAgain: String {
        catalog.text("Scan again")
    }

    var addAConnection: String {
        catalog.text("Add a connection")
    }

    var manageConnections: String {
        catalog.text("Manage connections")
    }

    var customConnection: String {
        catalog.text("Custom connection")
    }

    var connectionType: String {
        catalog.text("Connection type")
    }

    var foundStatus: String {
        catalog.text("Found")
    }

    var thePcForgotThisDevice: String {
        catalog.text("The PC forgot this device")
    }

    var getSatellite: String {
        catalog.text("Get Satellite")
    }

    var installSatelliteOrMoonlight: String {
        catalog.text("Install Satellite on a PC, or add a Moonlight host.")
    }

    var homePrimerBody: String {
        catalog.text("Let Dish look for PCs on your Wi‑Fi, or set up a custom connection.")
    }

    var online: String {
        catalog.text("Online")
    }

    /// Plural: "1 controller", "3 controllers".
    func controllerCount(_ controllers: Int) -> String {
        catalog.format("%lld controllers", controllers)
    }

    var offline: String {
        catalog.text("Offline")
    }

    /// `when` is a relative date the mapper words ("yesterday").
    func offlineSeen(_ when: String) -> String {
        catalog.format("Offline · seen %@", when)
    }

    func needsPairingAt(_ address: String) -> String {
        catalog.format("Needs pairing · %@", address)
    }

    var moonlightHost: String {
        catalog.text("Moonlight host")
    }

    var noNewPCsFound: String {
        catalog.text("No new PCs found")
    }

    var connectionsFootnote: String {
        paragraph(
            catalog.text("Satellite is the fastest path."),
            catalog.text("A Moonlight host works without installing anything new, at a little more latency.")
        )
    }

    var noPCsYet: String {
        catalog.text("No PCs yet")
    }

    var connectionsNoPCsFoundYet: String {
        catalog.text("No PCs found yet")
    }

    var noPCsYetBody: String {
        catalog.text("Run Satellite on a PC on this Wi‑Fi and it shows up here.")
    }

    var cantSeeYourNetwork: String {
        catalog.text("Dish can’t see your network")
    }

    var cantSeeYourNetworkBody: String {
        paragraph(
            catalog.text("Local Network is off for Dish, so it can’t find Satellite or send input to your PC."),
            catalog.text("Turn it on and Dish picks up where it left off.")
        )
    }

    var openSettings: String {
        catalog.text("Open Settings")
    }

    var localNetworkSettingsPath: String {
        catalog.text("Settings › Dish › Local Network")
    }

    // MARK: - A row's button and a PC's page

    var pair: String {
        catalog.text("Pair")
    }

    var connect: String {
        catalog.text("Connect")
    }

    var disconnect: String {
        catalog.text("Disconnect")
    }

    var repair: String {
        catalog.text("Re-pair")
    }

    var forgetThisPC: String {
        catalog.text("Forget This PC")
    }

    var forget: String {
        catalog.text("Forget")
    }

    var pairingKeyIsDeleted: String {
        catalog.text("Its pairing key is deleted.")
    }

    /// Plural: "1 controller stops streaming", "3 controllers stop streaming".
    func controllersStopStreaming(_ controllers: Int) -> String {
        catalog.format("%lld controllers stop streaming, and you’ll need the PIN again.", controllers)
    }

    var youNeedThePinAgain: String {
        catalog.text("You’ll need the PIN again.")
    }

    var carrying: String {
        catalog.text("Carrying")
    }

    /// "2 of 4": the controllers a PC carries of the four it can.
    func countOf(_ count: Int, _ limit: Int) -> String {
        catalog.format("%lld of %lld", count, limit)
    }

    /// The index a controller holds on the PC, counted from one.
    func slot(_ index: Int) -> String {
        catalog.format("Slot %lld", index)
    }

    var nothingBoundYet: String {
        catalog.text("Nothing bound yet")
    }

    func satelliteVersion(_ version: String) -> String {
        catalog.format("Satellite %@", version)
    }

    func protocolVersion(_ version: Int) -> String {
        catalog.format("Protocol %lld", version)
    }

    var pcNoLongerRemembered: String {
        catalog.text("This PC is no longer remembered.")
    }

    /// A PC page's title while its PC is gone.
    var pc: String {
        catalog.text("PC")
    }
}
