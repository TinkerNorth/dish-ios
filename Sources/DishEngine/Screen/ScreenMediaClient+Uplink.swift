// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import DishCore
import Foundation

/// Uplink `PING` / `REPORT` / `PROBE_ACK` framing and lock-free stats snapshots
/// for `MediaReceiveRunner` (runs exclusively on `ThreadRole.mediaReceive`).
extension MediaReceiveRunner {

    private static let uplinkPlaintextCapacity = 256
    private static let uplinkDatagramCapacity = 320

    func drainDecodedEvents(nowUs: UInt64) -> Bool {
        var urgentReport = false
        var statsChanged = false
        client.decodedRing.drain { event in
            if applyDecodedEvent(event, nowUs: nowUs, statsChanged: &statsChanged) {
                urgentReport = true
            }
        }
        if statsChanged {
            maybePublishStats(nowUs: nowUs, force: true)
        }
        return urgentReport
    }

    private func applyDecodedEvent(_ event: DecodedVideoEvent, nowUs: UInt64, statsChanged: inout Bool) -> Bool {
        if event.failed {
            telemetry.framesDropped &+= 1
            pipeline.videoDecoder?.reset()
            pipeline.frameStore.resetDecoder()
            pipeline.decoderLoad.reset()
            publishTelemetryHotValues()
            return true
        }
        pipeline.frameStore.markPictureDecoded(frame: event.frame, isKeyframe: event.isKeyframe)
        let urgent = pipeline.decoderLoad.pictureLeft(at: nowUs) || pipeline.decoderLoad.isBehind
        let e2e = pipeline.streamClock.captureToDisplayUs(
            sendTimeUs: event.sendTimeUs,
            captureAgeUs: event.captureAgeUs,
            displayClientUs: nowUs
        )
        if telemetry.noteDecodedFrame(
            decodeUs: event.decodeUs,
            captureUs: event.captureUs,
            encodeUs: event.encodeUs,
            captureAgeUs: event.captureAgeUs,
            isHdr10: event.isHdr10,
            streamHdr10: wire.streamHdr10,
            arrivalUs: event.arrivalUs,
            captureToDisplayUs: e2e,
            width: event.width,
            height: event.height,
            nowUs: nowUs
        ) {
            statsChanged = true
        }
        publishTelemetryHotValues()
        return urgent
    }

    func checkTimers(nowUs: UInt64, forceReport: Bool) -> Bool {
        let pingInterval = wire.firstPacketSeen ? Self.steadyPingIntervalUs : Self.initialPingIntervalUs
        if nowUs >= wire.lastPingUs + pingInterval {
            sendPing(nowUs: nowUs)
        }

        var wantReport = forceReport
        if wire.videoEnabled {
            if pipeline.decoderLoad.isStalled(nowUs: nowUs) {
                pipeline.videoDecoder?.reset()
                pipeline.frameStore.resetDecoder()
                pipeline.decoderLoad.reset()
                wantReport = true
            } else if pipeline.decoderLoad.tick(nowUs: nowUs) {
                wantReport = true
            }
            if let gapFrame = pipeline.frameStore.writeLateGap(nowUs: nowUs, neededBuffer: &pipeline.gapNeededScratch),
               gapFrame != wire.lastGapReportedFrame
            {
                wantReport = true
            }
        }

        if nowUs >= wire.lastActivityUs + Self.stallThresholdUs, !telemetry.stalled {
            telemetry.stalled = true
            maybePublishStats(nowUs: nowUs, force: true)
        }
        if nowUs >= wire.lastActivityUs + Self.pollThresholdUs,
           nowUs >= wire.lastPollTriggeredUs + Self.pollThresholdUs
        {
            wire.lastPollTriggeredUs = nowUs
            client.callbacks.onPollScreenState()
        }

        if nowUs >= wire.lastReportUs + Self.periodicReportIntervalUs {
            wantReport = true
        }
        return wantReport
    }

    func sendPing(nowUs: UInt64) {
        let seq = wire.nextPingSeq
        wire.nextPingSeq &+= 1
        wire.lastPingUs = nowUs
        sendInner { buf in
            ScreenWire.writePing(seq: seq, clientTimeUs: nowUs, into: buf)
        }
    }

    func sendProbeAck(probeId: UInt16, datagramBytes: UInt16, token: Data) {
        sendInner { buf in
            ScreenWire.writeProbeAck(probeId: probeId, datagramBytes: datagramBytes, token: token, into: buf)
        }
    }

    func sendReport(nowUs: UInt64) {
        wire.lastReportUs = nowUs
        wire.framesSinceReport = 0
        pipeline.pathWindow.noteReportSent(at: nowUs)
        let behind = wire.videoEnabled && pipeline.decoderLoad.isBehind
        var flags: UInt8 = 0
        if wire.videoEnabled, pipeline.frameStore.needKeyframe {
            flags |= MediaFlags.reportNeedKeyframe
        }
        if behind {
            flags |= MediaFlags.reportBehind
        }
        let gapFrame = wire.videoEnabled ? pipeline.frameStore.writeLateGap(nowUs: nowUs, neededBuffer: &pipeline.gapNeededScratch) : nil
        if let gapFrame {
            flags |= MediaFlags.reportGap
            wire.lastGapReportedFrame = gapFrame
        } else {
            wire.lastGapReportedFrame = 0
        }
        let report = MediaReportPacket(
            flags: flags,
            ackFrame: wire.videoEnabled ? pipeline.frameStore.ackFrame : 0,
            ackMask: wire.videoEnabled ? pipeline.frameStore.ackMask : 0,
            highestFrame: wire.videoEnabled ? pipeline.frameStore.highestFrame : 0,
            highestPacket: pipeline.frameStore.highestPacketLow32,
            receivedPackets: pipeline.frameStore.receivedPacketsLow32,
            echoSendTimeUs: pipeline.frameStore.hasEcho ? pipeline.frameStore.echoSendTimeUs : 0,
            echoArrivalUs: pipeline.frameStore.hasEcho ? UInt32(truncatingIfNeeded: pipeline.frameStore.echoArrivalUs) : 0,
            holdUs: pipeline.frameStore.echoHoldUs(nowUs: nowUs),
            maxLossRun: pipeline.frameStore.maxLossRun(nowUs: nowUs),
            pipelineUs: wire.videoEnabled ? telemetry.lastPipelineUs : 0,
            decode10us: wire.videoEnabled ? pipeline.decoderLoad.decode10us(nowUs: nowUs) : 0,
            timing: wire.videoEnabled ? pipeline.frameStore.recentTimings : [],
            gapFrame: gapFrame ?? 0,
            needed: gapFrame != nil ? pipeline.gapNeededScratch : []
        )
        sendInner { buf in
            ScreenWire.writeReport(report, into: buf)
        }
    }

    func sendInner(_ writePlaintext: (UnsafeMutableRawBufferPointer) -> Int) {
        let number = wire.nextUpPacketNumber
        wire.nextUpPacketNumber &+= 1
        withUnsafeTemporaryAllocation(byteCount: Self.uplinkPlaintextCapacity, alignment: 8) { plainBuf in
            let plainLen = writePlaintext(plainBuf)
            guard plainLen > 0, plainLen <= plainBuf.count else { return }
            let plainSlice = UnsafeRawBufferPointer(rebasing: plainBuf[..<plainLen])
            withUnsafeTemporaryAllocation(byteCount: Self.uplinkDatagramCapacity, alignment: 8) { dgBuf in
                guard let dgLen = try? MediaCrypto.seal(
                    aead: config.aead,
                    key: config.upKey,
                    streamId: config.streamId,
                    packetNumber: number,
                    plaintext: plainSlice,
                    into: dgBuf
                ), let base = dgBuf.baseAddress else { return }
                var dest = config.destination
                blockingRegion("screen.sendto")
                _ = withUnsafePointer(to: &dest) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.sendto(
                            client.socketFd,
                            base,
                            dgLen,
                            MSG_DONTWAIT,
                            sa,
                            socklen_t(MemoryLayout<sockaddr_in>.size)
                        )
                    }
                }
            }
        }
    }

    func noteReceivedDatagram(bytes: Int, packetNumber: UInt64, nowUs: UInt64) {
        if telemetry.noteReceivedDatagram(
            bytes: bytes,
            packetNumber: packetNumber,
            receivedPackets: pipeline.frameStore.receivedPackets,
            nowUs: nowUs
        ) {
            publishTelemetryHotValues()
        }
    }

    func notePongRtt(_ rttUs: UInt64) {
        telemetry.notePongRtt(rttUs)
        publishTelemetryHotValues()
    }

    func noteHostFrameTimings(captureUs: UInt32, encodeUs: UInt32, captureAgeUs: UInt32, isHdr10: Bool) {
        telemetry.noteHostFrameTimings(
            captureUs: captureUs,
            encodeUs: encodeUs,
            captureAgeUs: captureAgeUs,
            isHdr10: isHdr10,
            streamHdr10: wire.streamHdr10
        )
        publishTelemetryHotValues()
    }

    func publishTelemetryHotValues() {
        client.telemetrySeqlock.write(telemetry.hotValues(bestRttUs: pipeline.streamClock.bestRttUs))
    }

    func maybePublishStats(nowUs: UInt64, force: Bool) {
        guard force || nowUs >= wire.lastStatsPublishUs + Self.statsPublishIntervalUs else { return }
        wire.lastStatsPublishUs = nowUs
        publishTelemetryHotValues()
        let stats = telemetry.makeStats(
            bestRttUs: pipeline.streamClock.bestRttUs,
            codec: wire.codec,
            captureStrategy: config.captureStrategy
        )
        client.statsMailbox.post(ScreenStreamStatsBox(stats))
        client.callbacks.onStatsUpdated()
    }
}
