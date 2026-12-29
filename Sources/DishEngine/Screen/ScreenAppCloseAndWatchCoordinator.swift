// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation
import Observation

/// Owns the 8 s close-app grace escalation, 10-minute still-picture wake-lock
/// lapse, 3 s transient banner notice clearing, 2 Hz isolated leaf telemetry
/// publishing, and D-102 live stream diagnostic trackers.
@MainActor
@Observable
package final class ScreenAppCloseAndWatchCoordinator {
    package static let stillPictureLapseSeconds: TimeInterval = 600
    package static let closeAppWatchSeconds: TimeInterval = 8
    package static let transientNoticeSeconds: TimeInterval = 3
    package static let telemetryPublishIntervalSeconds: TimeInterval = 0.5

    package private(set) var pictureHoldingScreenAwake = false

    @ObservationIgnored package let telemetry = ScreenTelemetryStore()
    @ObservationIgnored package var closeAppWatchDuration: TimeInterval = ScreenAppCloseAndWatchCoordinator.closeAppWatchSeconds
    @ObservationIgnored package var lastTelemetryPublishAt: [String: Date] = [:]
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var rawTelemetry: [String: ScreenStreamStats] = [:]
    @ObservationIgnored private var closeWatchTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var stillPictureTask: Task<Void, Never>?
    @ObservationIgnored private var bannerNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var telemetryTimerTask: Task<Void, Never>?
    @ObservationIgnored private var lastPictureFrameCount: Int64 = 0
    @ObservationIgnored private var lastPictureFrameTime: Date
    @ObservationIgnored private var streamStartedAtByPc: [String: Date] = [:]
    @ObservationIgnored private var highLossSinceByPc: [String: Date] = [:]
    @ObservationIgnored private var decodeFailureCountByPc: [String: Int] = [:]

    package init(now: @escaping @MainActor () -> Date = Date.init) {
        self.now = now
        lastPictureFrameTime = now()
    }

    isolated deinit {
        stillPictureTask?.cancel()
        bannerNoticeTask?.cancel()
        telemetryTimerTask?.cancel()
        for task in closeWatchTasks.values {
            task.cancel()
        }
    }

    var isTelemetryTimerRunning: Bool {
        telemetryTimerTask != nil
    }

    package func rawTelemetrySnapshot(for pcId: String) -> ScreenStreamStats {
        rawTelemetry[pcId] ?? ScreenStreamStats()
    }

    package func noteFrameAdvanced(framesPosted: Int64) {
        guard framesPosted != lastPictureFrameCount else { return }
        lastPictureFrameCount = framesPosted
        lastPictureFrameTime = now()
        if !pictureHoldingScreenAwake {
            pictureHoldingScreenAwake = true
        }
    }

    package func startStillPictureWatch(
        activePictureFrames: @escaping @MainActor () -> Int64?,
        isStillActive: @escaping @MainActor () -> Bool,
        telemetrySnapshotProvider: @escaping @MainActor () -> ScreenTelemetrySnapshot
    ) {
        stillPictureTask?.cancel()
        lastPictureFrameTime = now()
        pictureHoldingScreenAwake = true
        startTelemetryTimerIfNeeded(isActive: isStillActive, snapshotProvider: telemetrySnapshotProvider)
        stillPictureTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { return }
                guard let posted = activePictureFrames() else {
                    pictureHoldingScreenAwake = false
                    return
                }
                if posted != lastPictureFrameCount {
                    lastPictureFrameCount = posted
                    lastPictureFrameTime = now()
                    if !pictureHoldingScreenAwake {
                        pictureHoldingScreenAwake = true
                    }
                } else if now().timeIntervalSince(lastPictureFrameTime) >= Self.stillPictureLapseSeconds {
                    if pictureHoldingScreenAwake {
                        pictureHoldingScreenAwake = false
                    }
                }
            }
        }
    }

    package func stopStillPictureWatch(isAnyStreamActive: Bool) {
        stillPictureTask?.cancel()
        stillPictureTask = nil
        pictureHoldingScreenAwake = false
        bannerNoticeTask?.cancel()
        bannerNoticeTask = nil
        stopTelemetryTimerIfIdle(isAnyStreamActive: isAnyStreamActive)
    }

    package func startTelemetryTimerIfNeeded(
        isActive: @escaping @MainActor () -> Bool,
        snapshotProvider: @escaping @MainActor () -> ScreenTelemetrySnapshot
    ) {
        guard telemetryTimerTask == nil else { return }
        telemetry.update(snapshotProvider())
        telemetryTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { return }
                guard isActive() else {
                    telemetry.reset()
                    telemetryTimerTask = nil
                    return
                }
                telemetry.update(snapshotProvider())
            }
        }
    }

    package func stopTelemetryTimerIfIdle(isAnyStreamActive: Bool) {
        guard !isAnyStreamActive else { return }
        telemetryTimerTask?.cancel()
        telemetryTimerTask = nil
        telemetry.reset()
    }

    package func applyIncomingStats(
        _ stats: ScreenStreamStats,
        for pcId: String,
        currentSnapshot: PcScreenSnapshot,
        onStructuralChange: (Bool, Bool, Bool) -> Void
    ) {
        rawTelemetry[pcId] = stats
        let structuralChanged = stats.hasPicture != currentSnapshot.hasPicture
            || stats.stalled != currentSnapshot.stalled
            || stats.videoBlocked != currentSnapshot.videoBlocked
        if structuralChanged {
            onStructuralChange(stats.hasPicture, stats.stalled, stats.videoBlocked)
        }
        let currentTime = now()
        let lastPub = lastTelemetryPublishAt[pcId]
        let dueForPublish = structuralChanged
            || lastPub == nil
            || currentTime.timeIntervalSince(lastPub ?? .distantPast) >= Self.telemetryPublishIntervalSeconds
        if dueForPublish {
            lastTelemetryPublishAt[pcId] = currentTime
            telemetry.setStats(stats, for: pcId)
        }
    }

    package func clearTelemetry(for pcId: String, isAnyStreamActive: Bool) {
        rawTelemetry.removeValue(forKey: pcId)
        lastTelemetryPublishAt.removeValue(forKey: pcId)
        telemetry.removeStats(for: pcId)
        stopTelemetryTimerIfIdle(isAnyStreamActive: isAnyStreamActive)
    }

    package func armCloseWatch(
        appId: String,
        appName: String,
        on pcId: String,
        onExpired: @escaping @MainActor (_ appId: String, _ appName: String, _ noticeUntil: Date) -> Void
    ) {
        cancelCloseWatch(for: pcId)
        let delayNs = UInt64(max(closeAppWatchDuration, 0.05) * 1_000_000_000)
        closeWatchTasks[pcId] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self else { return }
            let noticeUntil = now().addingTimeInterval(Self.transientNoticeSeconds)
            onExpired(appId, appName, noticeUntil)
        }
    }

    package func cancelCloseWatch(for pcId: String) {
        closeWatchTasks.removeValue(forKey: pcId)?.cancel()
    }

    package func scheduleTransientBannerClear(onClear: @escaping @MainActor (_ currentTime: Date) -> Void) {
        bannerNoticeTask?.cancel()
        bannerNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((Self.transientNoticeSeconds + 0.1) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            onClear(now())
        }
    }

    package func cancelBannerNoticeTask() {
        bannerNoticeTask?.cancel()
        bannerNoticeTask = nil
    }

    package func diagnosticTrackers(
        for pcId: String,
        lossPercent: Double,
        isActivePicture: Bool
    ) -> (startedSecondsAgo: TimeInterval, highLossDurationSeconds: TimeInterval, consecutiveDecodeFailures: Int) {
        let current = now()
        if isActivePicture {
            if streamStartedAtByPc[pcId] == nil {
                streamStartedAtByPc[pcId] = current
            }
        } else {
            streamStartedAtByPc.removeValue(forKey: pcId)
            highLossSinceByPc.removeValue(forKey: pcId)
        }
        let startedAge = streamStartedAtByPc[pcId].map { max(0, current.timeIntervalSince($0)) } ?? 0
        if lossPercent > StreamDiagnosticClassifier.sustainedLossThresholdPercent {
            if highLossSinceByPc[pcId] == nil {
                highLossSinceByPc[pcId] = current
            }
        } else {
            highLossSinceByPc.removeValue(forKey: pcId)
        }
        let highLossDuration = highLossSinceByPc[pcId].map { max(0, current.timeIntervalSince($0)) } ?? 0
        return (startedAge, highLossDuration, decodeFailureCountByPc[pcId] ?? 0)
    }

    package func recordDecodeFailure(for pcId: String, failed: Bool) {
        if failed {
            decodeFailureCountByPc[pcId] = (decodeFailureCountByPc[pcId] ?? 0) + 1
        } else {
            decodeFailureCountByPc.removeValue(forKey: pcId)
        }
    }

    package func currentPictureStatus(for snapshot: PcScreenSnapshot) -> PicturePillStatus? {
        let currentTime = now()
        if let reconfig = snapshot.reconfiguringStatus {
            return reconfig == .applying ? .applying : .switching
        }
        if snapshot.state?.app?.isStarting == true || (!snapshot.hasPicture && !snapshot.stalled && !snapshot.videoBlocked) {
            return .starting
        }
        if snapshot.stalled {
            return .stoppedResponding
        }
        if snapshot.videoBlocked {
            return .screenNotAvailable
        }
        if !snapshot.closingAppIds.isEmpty {
            return .closing
        }
        if snapshot.stillRunningAppId != nil || (snapshot.stillRunningNoticeUntil.map { $0 > currentTime } ?? false) {
            return .stillRunning
        }
        if let until = snapshot.soundErrorNoticeUntil, until > currentTime {
            return .couldntPlaySound
        }
        if let until = snapshot.soundOffNoticeUntil, until > currentTime {
            return .soundOff
        }
        return nil
    }
}
