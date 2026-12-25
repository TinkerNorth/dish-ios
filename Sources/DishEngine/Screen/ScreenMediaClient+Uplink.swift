// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation

/// Uplink `PING` / `REPORT` / `PROBE_ACK` framing and lock-free stats snapshots
/// for `MediaReceiveRunner` (runs exclusively on `ThreadRole.mediaReceive`).
extension MediaReceiveRunner {

    func drainDecodedEvents(nowUs: UInt64) -> Bool {
        var urgentReport = false
        var statsChanged = false
        client.decodedRing.drain { event in
            if event.failed {
                frameStore.resetDecoder()
                decoderLoad.reset()
                urgentReport = true
                return
            }
            frameStore.markPictureDecoded(frame: event.frame, isKeyframe: event.isKeyframe)
            if decoderLoad.pictureLeft(at: nowUs) {
                urgentReport = true
            }
            if nowUs >= event.arrivalUs {
                lastPipelineUs = saturateU16(nowUs - event.arrivalUs)
            }
            if let e2e = streamClock.captureToDisplayUs(
                sendTimeUs: event.sendTimeUs,
                captureAgeUs: event.captureAgeUs,
                displayClientUs: nowUs
            ) {
                lastCaptureToDisplayUs = e2e
            }
            if event.width > 0, event.height > 0,
               event.width != currentWidth || event.height != currentHeight || !hasPicture
            {
                currentWidth = event.width
                currentHeight = event.height
                hasPicture = true
                statsChanged = true
            }
            noteRenderedFrame(nowUs: nowUs)
        }
        if statsChanged {
            maybePublishStats(nowUs: nowUs, force: true)
        }
        return urgentReport
    }

    func noteRenderedFrame(nowUs: UInt64) {
        fpsFrameCount += 1
        if nowUs >= fpsWindowStartUs + 1_000_000 {
            let elapsed = Double(nowUs - fpsWindowStartUs) / 1_000_000.0
            measuredFps = Int((Double(fpsFrameCount) / max(elapsed, 0.001)).rounded())
            fpsFrameCount = 0
            fpsWindowStartUs = nowUs
        }
    }

    func checkTimers(nowUs: UInt64, forceReport: Bool) -> Bool {
        let pingInterval = firstPacketSeen ? Self.steadyPingIntervalUs : Self.initialPingIntervalUs
        if nowUs >= lastPingUs + pingInterval {
            sendPing(nowUs: nowUs)
        }

        var wantReport = forceReport
        if config.videoEnabled {
            if decoderLoad.isStalled(nowUs: nowUs) {
                videoDecoder?.reset()
                frameStore.resetDecoder()
                decoderLoad.reset()
                wantReport = true
            } else if decoderLoad.tick(nowUs: nowUs) {
                wantReport = true
            }
            if let gap = frameStore.lateGap(nowUs: nowUs), gap.frame != lastGapReportedFrame {
                wantReport = true
            }
        }

        if nowUs >= lastActivityUs + Self.stallThresholdUs, !stalled {
            stalled = true
            maybePublishStats(nowUs: nowUs, force: true)
        }
        if nowUs >= lastActivityUs + Self.pollThresholdUs, nowUs >= lastPollTriggeredUs + Self.pollThresholdUs {
            lastPollTriggeredUs = nowUs
            client.callbacks.onPollScreenState()
        }

        if nowUs >= lastReportUs + Self.periodicReportIntervalUs {
            wantReport = true
        }
        return wantReport
    }

    func sendPing(nowUs: UInt64) {
        let seq = nextPingSeq
        nextPingSeq &+= 1
        lastPingUs = nowUs
        sendInner(ScreenWire.encodePing(seq: seq, clientTimeUs: nowUs))
    }

    func sendReport(nowUs: UInt64) {
        lastReportUs = nowUs
        framesSinceReport = 0
        pathWindow.noteReportSent(at: nowUs)
        let behind = config.videoEnabled && (decoderLoad.isBehind || pathWindow.pathBehind)
        var flags: UInt8 = 0
        if config.videoEnabled, frameStore.needKeyframe {
            flags |= MediaFlags.reportNeedKeyframe
        }
        if behind {
            flags |= MediaFlags.reportBehind
        }
        let gap = config.videoEnabled ? frameStore.lateGap(nowUs: nowUs) : nil
        if let gap {
            flags |= MediaFlags.reportGap
            lastGapReportedFrame = gap.frame
        } else {
            lastGapReportedFrame = 0
        }
        let report = MediaReportPacket(
            flags: flags,
            ackFrame: config.videoEnabled ? frameStore.ackFrame : 0,
            ackMask: config.videoEnabled ? frameStore.ackMask : 0,
            highestFrame: config.videoEnabled ? frameStore.highestFrame : 0,
            highestPacket: frameStore.highestPacketLow32,
            receivedPackets: frameStore.receivedPacketsLow32,
            echoSendTimeUs: frameStore.hasEcho ? frameStore.echoSendTimeUs : 0,
            echoArrivalUs: frameStore.hasEcho ? UInt32(truncatingIfNeeded: frameStore.echoArrivalUs) : 0,
            holdUs: frameStore.echoHoldUs(nowUs: nowUs),
            maxLossRun: frameStore.maxLossRun(nowUs: nowUs),
            pipelineUs: config.videoEnabled ? lastPipelineUs : 0,
            decode10us: config.videoEnabled ? decoderLoad.decode10us(nowUs: nowUs) : 0,
            timing: config.videoEnabled ? frameStore.recentTimings : [],
            gapFrame: gap?.frame ?? 0,
            needed: gap?.needed ?? []
        )
        sendInner(ScreenWire.encodeReport(report))
    }

    func sendInner(_ plaintext: Data) {
        let number = nextUpPacketNumber
        nextUpPacketNumber &+= 1
        guard let datagram = try? MediaCrypto.seal(
            aead: config.aead,
            key: config.upKey,
            streamId: config.streamId,
            packetNumber: number,
            plaintext: plaintext
        ) else { return }
        var dest = config.destination
        blockingRegion("screen.sendto")
        datagram.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = withUnsafePointer(to: &dest) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.sendto(
                        client.socketFd,
                        base,
                        raw.count,
                        MSG_DONTWAIT,
                        sa,
                        socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        }
    }

    func maybePublishStats(nowUs: UInt64, force: Bool) {
        guard force || nowUs >= lastStatsPublishUs + Self.statsPublishIntervalUs else { return }
        lastStatsPublishUs = nowUs
        let latencyMs: Int? = if let e2e = lastCaptureToDisplayUs {
            Int((e2e + 500) / 1000)
        } else if let rtt = streamClock.bestRttUs {
            Int((rtt / 2 + UInt64(lastPipelineUs) + 500) / 1000)
        } else {
            nil
        }
        let stats = ScreenStreamStats(
            width: currentWidth,
            height: currentHeight,
            fps: measuredFps,
            latencyMs: latencyMs,
            stalled: stalled,
            videoBlocked: videoBlocked,
            hasPicture: hasPicture
        )
        client.statsMailbox.post(ScreenStreamStatsBox(stats))
        client.callbacks.onStatsUpdated()
    }
}
