// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CoreMedia
import Foundation
#if os(tvOS)
import AVFoundation
import AVKit
import UIKit
#endif

/// Deduplication key so `TVDisplayModeController` applies `preferredDisplayCriteria`
/// once per `(refreshHz, isHdr10)` change and never thrashes HDMI resyncs.
package struct TVDisplayModeKey: Equatable, Sendable {
    package let refreshHz: Int
    package let isHdr10: Bool

    package init(refreshHz: Int, isHdr10: Bool) {
        self.refreshHz = refreshHz
        self.isHdr10 = isHdr10
    }
}

/// Testable seam around `UIWindow.avDisplayManager` (`AVDisplayCriteria`).
@MainActor
package protocol TVDisplayCriteriaDriver: AnyObject {
    var isDisplayModeSwitchInProgress: Bool { get }
    func applyCriteria(refreshRate: Float, formatDescription: CMVideoFormatDescription)
    func clearCriteria()
}

#if os(tvOS)
/// Live `AVDisplayManager` driver backed by the tvOS streaming `UIWindow`.
@MainActor
final class WindowDisplayCriteriaDriver: TVDisplayCriteriaDriver {
    weak var window: UIWindow?

    init(window: UIWindow?) {
        self.window = window
    }

    var isDisplayModeSwitchInProgress: Bool {
        window?.avDisplayManager.isDisplayModeSwitchInProgress ?? false
    }

    func applyCriteria(refreshRate: Float, formatDescription: CMVideoFormatDescription) {
        guard let manager = window?.avDisplayManager else { return }
        manager.preferredDisplayCriteria = AVDisplayCriteria(
            refreshRate: refreshRate,
            formatDescription: formatDescription
        )
    }

    func clearCriteria() {
        window?.avDisplayManager.preferredDisplayCriteria = nil
    }
}
#endif

/// Coordinates Apple TV HDMI refresh-rate & HDR10 display mode matching (`D-97`):
/// - Sets `preferredDisplayCriteria = AVDisplayCriteria(refreshRate:formatDescription:)`
///   using the exact VideoToolbox SPS/VUI `CMVideoFormatDescription`.
/// - Deduplicates by `(refreshHz, isHdr10)` to avoid repeated HDMI blackouts.
/// - Observes `AVDisplayManagerModeSwitchStart` / `End` so the 4 s overlay timer
///   pauses cleanly across non-QMS HDMI mode switches.
/// - Resets `preferredDisplayCriteria = nil` on Leave stream, disconnect, or background.
@MainActor
package final class TVDisplayModeController {
    package private(set) var currentKey: TVDisplayModeKey?
    package private(set) var isModeSwitchInProgress = false
    package var onModeSwitchStateChanged: (@MainActor (Bool) -> Void)?
    package var onCriteriaChanged: (@MainActor (TVDisplayModeKey?) -> Void)?

    package var isHdr10CriteriaActive: Bool {
        currentKey?.isHdr10 == true
    }

    private var driver: (any TVDisplayCriteriaDriver)?
    private var lastFormatDescription: CMVideoFormatDescription?
    private var lastFormatIsHdr10: Bool?
    private let center: NotificationCenter
    private var switchObservers: [NSObjectProtocol] = []

    /// True when `formatDescription` explicitly signals HDR10 PQ / HLG or >= 10-bit
    /// dynamic range so a stale PQ format description is NEVER applied during SDR mode.
    package static func isFormatDescriptionHdr10(_ formatDescription: CMVideoFormatDescription) -> Bool {
        if let transfer = CMFormatDescriptionGetExtension(
            formatDescription,
            extensionKey: kCMFormatDescriptionExtension_TransferFunction
        ) as? String {
            if transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
                || transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            {
                return true
            }
        }
        if let bits = CMFormatDescriptionGetExtension(
            formatDescription,
            extensionKey: kCMFormatDescriptionExtension_BitsPerComponent
        ) as? NSNumber, bits.intValue >= 10 {
            return true
        }
        return false
    }

    package init(center: NotificationCenter = .default) {
        self.center = center
    }

    #if os(tvOS)
    package func attach(to window: UIWindow?) {
        let manager = window?.avDisplayManager
        attach(driver: WindowDisplayCriteriaDriver(window: window), notificationObject: manager)
    }
    #endif

    package func attach(driver: any TVDisplayCriteriaDriver, notificationObject: AnyObject? = nil) {
        detach()
        self.driver = driver
        isModeSwitchInProgress = driver.isDisplayModeSwitchInProgress
        #if os(tvOS)
        switchObservers = [
            center.addObserver(
                forName: .AVDisplayManagerModeSwitchStart,
                object: notificationObject,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleModeSwitchChange(inProgress: true)
                }
            },
            center.addObserver(
                forName: .AVDisplayManagerModeSwitchEnd,
                object: notificationObject,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleModeSwitchChange(inProgress: false)
                }
            },
            center.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resetToDefault()
                }
            },
            center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resetToDefault()
                }
            }
        ]
        #endif
    }

    /// Applies display criteria if `(refreshHz, isHdr10)` or `formatDescription`
    /// (dimensions, codec, transfer function / dynamic range) changed since the
    /// last apply. When `isHdr10 == false` while a stale HDR10 PQ `formatDescription`
    /// is still cached, clears HDMI criteria immediately and NEVER passes the PQ
    /// description to `applyCriteria`, waiting cleanly for the first real SDR
    /// `CMVideoFormatDescription` (`D-103`).
    @discardableResult
    package func apply(refreshHz: Int, isHdr10: Bool, formatDescription: CMVideoFormatDescription) -> Bool {
        guard let driver else { return false }
        let formatIsHdr10 = Self.isFormatDescriptionHdr10(formatDescription)
        if !isHdr10, formatIsHdr10 {
            let hadCriteria = currentKey != nil || lastFormatDescription != nil
            guard hadCriteria else { return false }
            currentKey = nil
            lastFormatDescription = nil
            lastFormatIsHdr10 = nil
            driver.clearCriteria()
            onCriteriaChanged?(nil)
            return true
        }
        let clampedHz = max(refreshHz, 24)
        let key = TVDisplayModeKey(refreshHz: clampedHz, isHdr10: isHdr10)
        let formatChanged = lastFormatDescription.map { !CMFormatDescriptionEqual($0, otherFormatDescription: formatDescription) } ?? true
        let dynamicRangeChanged = lastFormatIsHdr10 != formatIsHdr10
        guard key != currentKey || formatChanged || dynamicRangeChanged else { return false }
        let revertingFromHdr10 = currentKey?.isHdr10 == true && !isHdr10
        currentKey = key
        lastFormatDescription = formatDescription
        lastFormatIsHdr10 = formatIsHdr10
        if revertingFromHdr10 {
            driver.clearCriteria()
        }
        driver.applyCriteria(refreshRate: Float(clampedHz), formatDescription: formatDescription)
        onCriteriaChanged?(key)
        return true
    }

    /// Explicitly notifies a mode-switch state transition (used by tests & notifications).
    package func handleModeSwitchChange(inProgress: Bool) {
        guard isModeSwitchInProgress != inProgress else { return }
        isModeSwitchInProgress = inProgress
        onModeSwitchStateChanged?(inProgress)
    }

    /// Resets HDMI output cleanly back to Apple TV's default UI mode.
    package func resetToDefault() {
        let hadKey = currentKey != nil
        currentKey = nil
        lastFormatDescription = nil
        lastFormatIsHdr10 = nil
        driver?.clearCriteria()
        if hadKey {
            onCriteriaChanged?(nil)
        }
        if isModeSwitchInProgress {
            handleModeSwitchChange(inProgress: false)
        }
    }

    package func detach() {
        resetToDefault()
        for token in switchObservers {
            center.removeObserver(token)
        }
        switchObservers.removeAll()
        driver = nil
    }
}
