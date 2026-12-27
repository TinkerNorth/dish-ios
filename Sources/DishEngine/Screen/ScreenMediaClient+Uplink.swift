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
            if event.failed {
                videoDecoder?.reset()
                frameStore.resetDecoder()
                decoderLoad.reset()
                urgentReport = true
                return
            }
            frameStore.markPictureDecoded(frame: event.frame, isKeyframe: event.isKeyframe)
            if decoderLoad.pictureLeft(at: nowUs) || decoderLoad.isBehind {
                urgentReport = true
            }
            if nowUs >= event.arrivalUs {
                lastPipelineUs = saturateU16(nowUs - event.arrivalUs)
            }
            if event.decodeUs > 0 {
                lastDecodeUs = event.decodeUs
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
        let rttMs = streamClock.bestRttUs.map { Int(($0 + 500) / 1000) }
        let decodeMs = lastDecodeUs.map { Int(($0 + 500) / 1000) }
        let codecName: String? = switch codec {
        case .hevc: "HEVC"
        case .h264: "H.264"
        case nil: nil
        }
        let strategyName: String? = switch config.captureStrategy?.lowercased() {
        case "virtual": "Virtual"
        case "mirror": "Mirror"
        default: nil
        }
        let stats = ScreenStreamStats(
            width: currentWidth,
            height: currentHeight,
            fps: measuredFps,
            latencyMs: latencyMs,
            rttMs: rttMs,
            decodeMs: decodeMs,
            bitsPerSecond: measuredBitsPerSecond,
            lossPercent: measuredLossPercent,
            codec: codecName,
            captureStrategy: strategyName,
            stalled: stalled,
            videoBlocked: videoBlocked,
            hasPicture: hasPicture
        )
        client.statsMailbox.post(ScreenStreamStatsBox(stats))
        client.callbacks.onStatsUpdated()
    }
}

extension ScreenMediaClient {
    static func makeSockaddr(ip: String, port: UInt16) -> sockaddr_in? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        let ok = ip.withCString { Darwin.inet_pton(AF_INET, $0, &addr.sin_addr) }
        return ok == 1 ? addr : nil
    }
}

/// Immutable initial configuration handed once to the `mediaReceive` thread.
struct MediaLoopConfig: Sendable {
    let streamId: UInt32
    let aead: MediaAead
    let upKey: SymmetricKey
    let downKey: SymmetricKey
    let destination: sockaddr_in
    let codec: ScreenVideoCodec?
    let captureStrategy: String?
    let videoFps: Int
    let maxFrameBytes: Int
    let videoEnabled: Bool
    let audioEnabled: Bool
    let reportEveryFrames: Int
    let customVideoSink: VideoFrameSink?

    func withAudioEnabled(_ enabled: Bool) -> MediaLoopConfig {
        MediaLoopConfig(
            streamId: streamId,
            aead: aead,
            upKey: upKey,
            downKey: downKey,
            destination: destination,
            codec: codec,
            captureStrategy: captureStrategy,
            videoFps: videoFps,
            maxFrameBytes: maxFrameBytes,
            videoEnabled: videoEnabled,
            audioEnabled: enabled,
            reportEveryFrames: reportEveryFrames,
            customVideoSink: customVideoSink
        )
    }
}

let screenMediaTeardownQueue = DispatchQueue(label: "com.tinkernorth.dish.screen.teardown", qos: .userInitiated)
