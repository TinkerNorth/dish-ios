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
            framesDropped &+= 1
            videoDecoder?.reset()
            frameStore.resetDecoder()
            decoderLoad.reset()
            publishTelemetryHotValues()
            return true
        }
        frameStore.markPictureDecoded(frame: event.frame, isKeyframe: event.isKeyframe)
        let urgent = decoderLoad.pictureLeft(at: nowUs) || decoderLoad.isBehind
        if event.decodeUs > 0 {
            lastClientDecodeUs = Int(min(event.decodeUs, UInt64(Int.max)))
        }
        if event.captureUs > 0 || event.encodeUs > 0 || event.isHdr10 != lastFrameHdr10 {
            noteHostFrameTimings(
                captureUs: event.captureUs,
                encodeUs: event.encodeUs,
                captureAgeUs: event.captureAgeUs,
                isHdr10: event.isHdr10
            )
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
           event.width != currentWidth || event.height != currentHeight || !hasPicture || event.isHdr10 != lastFrameHdr10
        {
            currentWidth = event.width
            currentHeight = event.height
            hasPicture = true
            statsChanged = true
        }
        noteRenderedFrame(nowUs: nowUs)
        publishTelemetryHotValues()
        return urgent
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
        if videoEnabled {
            if decoderLoad.isStalled(nowUs: nowUs) {
                videoDecoder?.reset()
                frameStore.resetDecoder()
                decoderLoad.reset()
                wantReport = true
            } else if decoderLoad.tick(nowUs: nowUs) {
                wantReport = true
            }
            if let gapFrame = frameStore.writeLateGap(nowUs: nowUs, neededBuffer: &gapNeededScratch),
               gapFrame != lastGapReportedFrame
            {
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
        lastReportUs = nowUs
        framesSinceReport = 0
        pathWindow.noteReportSent(at: nowUs)
        let behind = videoEnabled && decoderLoad.isBehind
        var flags: UInt8 = 0
        if videoEnabled, frameStore.needKeyframe {
            flags |= MediaFlags.reportNeedKeyframe
        }
        if behind {
            flags |= MediaFlags.reportBehind
        }
        let gapFrame = videoEnabled ? frameStore.writeLateGap(nowUs: nowUs, neededBuffer: &gapNeededScratch) : nil
        if let gapFrame {
            flags |= MediaFlags.reportGap
            lastGapReportedFrame = gapFrame
        } else {
            lastGapReportedFrame = 0
        }
        let report = MediaReportPacket(
            flags: flags,
            ackFrame: videoEnabled ? frameStore.ackFrame : 0,
            ackMask: videoEnabled ? frameStore.ackMask : 0,
            highestFrame: videoEnabled ? frameStore.highestFrame : 0,
            highestPacket: frameStore.highestPacketLow32,
            receivedPackets: frameStore.receivedPacketsLow32,
            echoSendTimeUs: frameStore.hasEcho ? frameStore.echoSendTimeUs : 0,
            echoArrivalUs: frameStore.hasEcho ? UInt32(truncatingIfNeeded: frameStore.echoArrivalUs) : 0,
            holdUs: frameStore.echoHoldUs(nowUs: nowUs),
            maxLossRun: frameStore.maxLossRun(nowUs: nowUs),
            pipelineUs: videoEnabled ? lastPipelineUs : 0,
            decode10us: videoEnabled ? decoderLoad.decode10us(nowUs: nowUs) : 0,
            timing: videoEnabled ? frameStore.recentTimings : [],
            gapFrame: gapFrame ?? 0,
            needed: gapFrame != nil ? gapNeededScratch : []
        )
        sendInner { buf in
            ScreenWire.writeReport(report, into: buf)
        }
    }

    func sendInner(_ writePlaintext: (UnsafeMutableRawBufferPointer) -> Int) {
        let number = nextUpPacketNumber
        nextUpPacketNumber &+= 1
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
        if !rateWindowHasBaseline {
            rateWindowHasBaseline = true
            rateWindowStartUs = nowUs
            rateWindowBytes = UInt64(max(0, bytes))
            rateWindowReceivedStart = frameStore.receivedPackets
            rateWindowHighestStart = packetNumber
            return
        }
        rateWindowBytes &+= UInt64(max(0, bytes))
        let elapsed = nowUs > rateWindowStartUs ? (nowUs - rateWindowStartUs) : 0
        guard elapsed >= 1_000_000 else { return }
        let bits = rateWindowBytes &* 8
        measuredBitrateBps = Int(min((bits * 1_000_000) / elapsed, UInt64(Int.max)))
        let expected = packetNumber > rateWindowHighestStart ? (packetNumber - rateWindowHighestStart) : 0
        let received = frameStore.receivedPackets >= rateWindowReceivedStart
            ? (frameStore.receivedPackets - rateWindowReceivedStart)
            : 0
        if expected > 0 {
            let lost = expected > received ? (expected - received) : 0
            measuredLossPerMillion = Int(min((lost * 1_000_000) / expected, 1_000_000))
        }
        rateWindowStartUs = nowUs
        rateWindowBytes = 0
        rateWindowReceivedStart = frameStore.receivedPackets
        rateWindowHighestStart = packetNumber
        publishTelemetryHotValues()
    }

    func notePongRtt(_ rttUs: UInt64) {
        if let prev = prevRttUs {
            let delta = rttUs >= prev ? (rttUs - prev) : (prev - rttUs)
            let deltaInt = Int(min(delta, UInt64(Int.max)))
            lastJitterUs += (deltaInt - lastJitterUs) / 16
        }
        prevRttUs = rttUs
        publishTelemetryHotValues()
    }

    func noteHostFrameTimings(captureUs: UInt32, encodeUs: UInt32, captureAgeUs: UInt32, isHdr10: Bool) {
        if captureUs > 0 {
            lastCaptureUs = Int(captureUs)
        }
        if encodeUs > 0 {
            lastEncodeUs = Int(encodeUs)
        }
        let hostWork = lastCaptureUs + lastEncodeUs
        if captureAgeUs > 0 {
            lastHostQueueUs = max(0, Int(captureAgeUs) - hostWork)
        }
        lastFrameHdr10 = isHdr10 || streamHdr10
        publishTelemetryHotValues()
    }

    func publishTelemetryHotValues() {
        let rttUs = Int(min(streamClock.bestRttUs ?? 0, UInt64(Int.max)))
        client.telemetrySeqlock.write(ScreenTelemetryHotValues(
            captureUs: lastCaptureUs,
            encodeUs: lastEncodeUs,
            hostQueueUs: lastHostQueueUs,
            networkRttUs: rttUs,
            networkOneWayUs: rttUs / 2,
            jitterUs: lastJitterUs,
            clientDecodeUs: lastClientDecodeUs,
            clientPipelineUs: Int(lastPipelineUs),
            fps: measuredFps,
            bitrateBps: measuredBitrateBps,
            lossPerMillion: measuredLossPerMillion,
            framesDropped: framesDropped,
            hdr10Active: lastFrameHdr10
        ))
    }

    func maybePublishStats(nowUs: UInt64, force: Bool) {
        guard force || nowUs >= lastStatsPublishUs + Self.statsPublishIntervalUs else { return }
        lastStatsPublishUs = nowUs
        publishTelemetryHotValues()
        let latencyMs: Int? = if let e2e = lastCaptureToDisplayUs {
            Int((e2e + 500) / 1000)
        } else if let rtt = streamClock.bestRttUs {
            Int((rtt / 2 + UInt64(lastPipelineUs) + 500) / 1000)
        } else {
            nil
        }
        let rttMs = streamClock.bestRttUs.map { Int(($0 + 500) / 1000) }
        let decodeMs: Int? = lastClientDecodeUs > 0 ? (lastClientDecodeUs + 500) / 1000 : nil
        let codecName: String? = switch codec {
        case .av1: "AV1"
        case .hevc: "HEVC"
        case .h264: "H.264"
        case nil: nil
        }
        let strategyName: String? = switch config.captureStrategy?.lowercased() {
        case "virtual", "virtual_driver_encode", "virtual_capture": "Virtual"
        case "mirror", "physical_mirror": "Mirror"
        default: nil
        }
        let lossPercent = measuredLossPerMillion.map { min(max(Double($0) / 10000.0, 0.0), 100.0) } ?? 0.0
        let stats = ScreenStreamStats(
            width: currentWidth,
            height: currentHeight,
            fps: measuredFps,
            latencyMs: latencyMs,
            rttMs: rttMs,
            decodeMs: decodeMs,
            bitsPerSecond: UInt64(max(0, measuredBitrateBps)),
            lossPercent: lossPercent,
            codec: codecName,
            captureStrategy: strategyName,
            stalled: stalled,
            videoBlocked: videoBlocked,
            hasPicture: hasPicture,
            hdr10: lastFrameHdr10
        )
        client.statsMailbox.post(ScreenStreamStatsBox(stats))
        client.callbacks.onStatsUpdated()
    }
}
