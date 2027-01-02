// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// Pure, IO-free verdict for whether this install's Satellite deviceId and
// Moonlight uniqueid belong to this device, should migrate once from legacy
// UserDefaults into ThisDeviceOnly Keychain, or must renew after a device
// backup restore.

import Foundation

/// What startup does with the device identity it finds across `UserDefaults`
/// and the `ThisDeviceOnly` Keychain.
package enum InstallIdentityVerdict: Equatable, Sendable {
    /// Keychain already holds this device's ids (normal launch or same-device reinstall).
    case keep
    /// First run after updating from a pre-Keychain build on the same device:
    /// copy legacy `UserDefaults` ids into `ThisDeviceOnly` Keychain once.
    case migrateFromLegacy
    /// Fresh install with no prior ids in Keychain or `UserDefaults`.
    case mintFresh
    /// Backup restored onto a different device: clear cloned device-bound state
    /// and mint fresh `ThisDeviceOnly` Keychain ids so the two devices never collide.
    case renew
}

/// Snapshot of device-identity state read at startup before any store reads ids.
package struct InstallIdentitySnapshot: Equatable, Sendable {
    package let recordedMark: String?
    package let keychainDeviceId: String?
    package let keychainMoonlightId: String?
    package let legacyDefaultsDeviceId: String?
    package let legacyDefaultsMoonlightId: String?
    package let hasRememberedTrust: Bool
    package let hasDeviceKeychainTrust: Bool

    package init(
        recordedMark: String?,
        keychainDeviceId: String?,
        keychainMoonlightId: String?,
        legacyDefaultsDeviceId: String?,
        legacyDefaultsMoonlightId: String?,
        hasRememberedTrust: Bool,
        hasDeviceKeychainTrust: Bool
    ) {
        self.recordedMark = recordedMark
        self.keychainDeviceId = keychainDeviceId
        self.keychainMoonlightId = keychainMoonlightId
        self.legacyDefaultsDeviceId = legacyDefaultsDeviceId
        self.legacyDefaultsMoonlightId = legacyDefaultsMoonlightId
        self.hasRememberedTrust = hasRememberedTrust
        self.hasDeviceKeychainTrust = hasDeviceKeychainTrust
    }
}

/// Domain-separated hash stored in `UserDefaults` under `install_identity_mark`
/// so a restored backup carrying another device's preferences can be detected
/// without storing the raw `deviceId` in backup-eligible `UserDefaults`.
package func installIdentityMark(deviceId: String) -> String {
    sha256FingerprintHex(Data("com.tinkernorth.dish.ios.install-identity:\(deviceId)".utf8))
}

package func isValidSatelliteDeviceId(_ value: String?) -> Bool {
    guard let value, !value.isEmpty else { return false }
    return value.count >= 16 && value.allSatisfy(\.isHexDigit)
}

package func isValidMoonlightUniqueId(_ value: String?) -> Bool {
    guard let value else { return false }
    return value.count == 16 && value.allSatisfy(\.isHexDigit)
}

/// Decides whether startup keeps, migrates, mints, or renews device identity.
package func resolveInstallIdentityVerdict(_ snapshot: InstallIdentitySnapshot) -> InstallIdentityVerdict {
    let hasKeychainIds = isValidSatelliteDeviceId(snapshot.keychainDeviceId)
        && isValidMoonlightUniqueId(snapshot.keychainMoonlightId)
    let hasAnyLegacyId = isValidSatelliteDeviceId(snapshot.legacyDefaultsDeviceId)
        || isValidMoonlightUniqueId(snapshot.legacyDefaultsMoonlightId)

    if let recorded = snapshot.recordedMark, !recorded.isEmpty {
        if hasKeychainIds,
           let kcDeviceId = snapshot.keychainDeviceId,
           recorded == installIdentityMark(deviceId: kcDeviceId)
        {
            return .keep
        }
        return .renew
    }
    if hasKeychainIds {
        return .keep
    }
    if hasAnyLegacyId {
        if snapshot.hasRememberedTrust, !snapshot.hasDeviceKeychainTrust {
            return .renew
        }
        return .migrateFromLegacy
    }
    return .mintFresh
}
