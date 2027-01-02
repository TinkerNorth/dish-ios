// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import XCTest

/// Pins every branch of the pure device-identity startup verdict table.
final class InstallIdentityVerdictTests: XCTestCase {

    private static let deviceA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private static let deviceB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    private static let moonlightA = "1111222233334444"
    private static let moonlightB = "5555666677778888"

    private static func snapshot(
        mark: String? = nil,
        kcDevice: String? = nil,
        kcMoonlight: String? = nil,
        legacyDevice: String? = nil,
        legacyMoonlight: String? = nil,
        remembered: Bool = false,
        keychainTrust: Bool = false
    ) -> InstallIdentitySnapshot {
        InstallIdentitySnapshot(
            recordedMark: mark,
            keychainDeviceId: kcDevice,
            keychainMoonlightId: kcMoonlight,
            legacyDefaultsDeviceId: legacyDevice,
            legacyDefaultsMoonlightId: legacyMoonlight,
            hasRememberedTrust: remembered,
            hasDeviceKeychainTrust: keychainTrust
        )
    }

    func testFreshInstallRelaunchReinstallAndLegacyUpgradeVerdicts() {
        let markA = installIdentityMark(deviceId: Self.deviceA)
        let cases: [(String, InstallIdentitySnapshot, InstallIdentityVerdict)] = [
            ("brand-new install mints fresh Keychain ids", Self.snapshot(), .mintFresh),
            (
                "normal relaunch with matching mark keeps Keychain ids",
                Self.snapshot(
                    mark: markA,
                    kcDevice: Self.deviceA,
                    kcMoonlight: Self.moonlightA,
                    remembered: true,
                    keychainTrust: true
                ),
                .keep
            ),
            (
                "same-device reinstall wipes defaults but Keychain survives",
                Self.snapshot(kcDevice: Self.deviceA, kcMoonlight: Self.moonlightA, keychainTrust: true),
                .keep
            ),
            (
                "pre-Keychain in-place update with pairing keys migrates once",
                Self.snapshot(
                    legacyDevice: Self.deviceA,
                    legacyMoonlight: Self.moonlightA,
                    remembered: true,
                    keychainTrust: true
                ),
                .migrateFromLegacy
            ),
            (
                "pre-Keychain in-place update with no paired PCs migrates once",
                Self.snapshot(legacyDevice: Self.deviceA, legacyMoonlight: Self.moonlightA),
                .migrateFromLegacy
            )
        ]
        for (name, snap, expected) in cases {
            XCTAssertEqual(resolveInstallIdentityVerdict(snap), expected, name)
        }
    }

    func testBackupRestoreVerdictsRenewAcrossPreAndPostKeychainLayouts() {
        let markA = installIdentityMark(deviceId: Self.deviceA)
        let markB = installIdentityMark(deviceId: Self.deviceB)
        XCTAssertNotEqual(markA, markB, "distinct device ids must hash to distinct marks")

        let cases: [(String, InstallIdentitySnapshot, InstallIdentityVerdict)] = [
            (
                "pre-Keychain backup restored onto new device renews",
                Self.snapshot(
                    legacyDevice: Self.deviceA,
                    legacyMoonlight: Self.moonlightA,
                    remembered: true,
                    keychainTrust: false
                ),
                .renew
            ),
            (
                "post-Keychain backup restored onto new empty device renews",
                Self.snapshot(mark: markA, remembered: true, keychainTrust: false),
                .renew
            ),
            (
                "post-Keychain backup restored onto another device with its own Keychain ids renews",
                Self.snapshot(
                    mark: markA,
                    kcDevice: Self.deviceB,
                    kcMoonlight: Self.moonlightB,
                    remembered: true,
                    keychainTrust: true
                ),
                .renew
            )
        ]
        for (name, snap, expected) in cases {
            XCTAssertEqual(resolveInstallIdentityVerdict(snap), expected, name)
        }
    }
}
