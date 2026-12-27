// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Media-lane message kinds (`satellite/docs/contract.md`, "Messages").
package enum MediaMessageKind {
    package static let video: UInt8 = 0x01
    package static let audio: UInt8 = 0x02
    package static let probe: UInt8 = 0x03
    package static let pong: UInt8 = 0x04
    package static let idle: UInt8 = 0x05
    package static let end: UInt8 = 0x06
    package static let cursor: UInt8 = 0x07
    package static let ping: UInt8 = 0x81
    package static let report: UInt8 = 0x82
    package static let probeAck: UInt8 = 0x83
}

/// Media-lane flag bits and sentinels.
package enum MediaFlags {
    package static let videoKeyframe: UInt8 = 0x01
    package static let videoRepair: UInt8 = 0x02
    package static let videoHdr10: UInt8 = 0x04
    package static let videoChroma444: UInt8 = 0x08
    package static let videoFecGf16: UInt8 = 0x10
    package static let videoIntraOnly: UInt8 = 0x20
    package static let audioRedundant: UInt8 = 0x01
    package static let audioPcm16: UInt8 = 0x02
    package static let cursorVisible: UInt8 = 0x01
    package static let cursorHasShape: UInt8 = 0x02
    package static let cursorStandardShape: UInt8 = 0x04
    package static let cursorHeaderBytes = 12
    package static let cursorShapeHeaderBytes = 6
    package static let cursorStandardShapeBytes = 13
    package static let reportGap: UInt8 = 0x01
    package static let reportNeedKeyframe: UInt8 = 0x02
    package static let reportBehind: UInt8 = 0x04
    package static let idleBlocked: UInt8 = 0x01
    package static let nothingToEcho: UInt16 = 0xFFFF
    package static let probeTokenBytes = 8
    package static let reportHeaderBytes = 40
    package static let reportTimingBytes = 12
    package static let maxReportTimings = 4
    package static let maxReportNeeded = 32
}

/// Reasons a screen or sound viewing ended (`satellite/docs/contract.md`, "Ending").
/// Unknown bytes or wire strings read as `.stopped`.
package enum ScreenEndReason: UInt8, Equatable, Sendable, CaseIterable {
    case appExited = 1
    case launchFailed = 2
    case closed = 3
    case stopped = 4
    case takenOver = 5
    case disabledByHost = 6
    case captureFailed = 7
    case encoderFailed = 8
    case viewerLost = 9
    case sessionClosed = 10
    case shutdown = 11
    case restarted = 12
    case viewerFailed = 13

    package var wireName: String {
        switch self {
        case .appExited: "appExited"
        case .launchFailed: "launchFailed"
        case .closed: "closed"
        case .stopped: "stopped"
        case .takenOver: "takenOver"
        case .disabledByHost: "disabledByHost"
        case .captureFailed: "captureFailed"
        case .encoderFailed: "encoderFailed"
        case .viewerLost: "viewerLost"
        case .sessionClosed: "sessionClosed"
        case .shutdown: "shutdown"
        case .restarted: "restarted"
        case .viewerFailed: "viewerFailed"
        }
    }

    package init(wireByte: UInt8) {
        self = ScreenEndReason(rawValue: wireByte) ?? .stopped
    }

    package init(wireName: String) {
        switch wireName {
        case "appExited": self = .appExited
        case "launchFailed": self = .launchFailed
        case "closed": self = .closed
        case "stopped": self = .stopped
        case "takenOver": self = .takenOver
        case "disabledByHost": self = .disabledByHost
        case "captureFailed": self = .captureFailed
        case "encoderFailed": self = .encoderFailed
        case "viewerLost": self = .viewerLost
        case "sessionClosed": self = .sessionClosed
        case "shutdown": self = .shutdown
        case "restarted": self = .restarted
        case "viewerFailed": self = .viewerFailed
        default: self = .stopped
        }
    }
}

/// Parsed 32-byte VIDEO header plus its shard bytes.
/// Bytes `2..3` (`capture10us`, u16 BE) and `22..23` (`encode10us`, u16 BE) plus
/// flag bit `0x04` (`HDR10` / BT.2020 PQ Main10) are additive Protocol 6 fields
/// (D-95); older Satellites write 0 and clear bit 2.
package struct MediaVideoPacket: Equatable, Sendable {
    package let flags: UInt8
    package let capture10us: UInt16
    package let frame: UInt32
    package let refFrame: UInt32
    package let frameBytes: UInt32
    package let dataShards: UInt16
    package let parityShards: UInt16
    package let shard: UInt16
    package let encode10us: UInt16
    package let sendTimeUs: UInt32
    package let captureAgeUs: UInt32
    package let payload: Data

    package var isKeyframe: Bool {
        (flags & MediaFlags.videoKeyframe) != 0
    }

    package var isRepair: Bool {
        (flags & MediaFlags.videoRepair) != 0
    }

    package var isHdr10: Bool {
        (flags & MediaFlags.videoHdr10) != 0
    }

    package var captureUs: UInt32 {
        UInt32(capture10us) * 10
    }

    package var encodeUs: UInt32 {
        UInt32(encode10us) * 10
    }

    package init(
        flags: UInt8,
        capture10us: UInt16 = 0,
        frame: UInt32,
        refFrame: UInt32,
        frameBytes: UInt32,
        dataShards: UInt16,
        parityShards: UInt16,
        shard: UInt16,
        encode10us: UInt16 = 0,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        payload: Data
    ) {
        self.flags = flags
        self.capture10us = capture10us
        self.frame = frame
        self.refFrame = refFrame
        self.frameBytes = frameBytes
        self.dataShards = dataShards
        self.parityShards = parityShards
        self.shard = shard
        self.encode10us = encode10us
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.payload = payload
    }
}

/// Parsed AUDIO inner packet (16-byte header + primary Opus packet + optional previous copy).
package struct MediaAudioPacket: Equatable, Sendable {
    package let flags: UInt8
    package let seq: UInt32
    package let sendTimeUs: UInt32
    package let captureAgeUs: UInt32
    package let primary: Data
    package let previous: Data?

    package init(
        flags: UInt8,
        seq: UInt32,
        sendTimeUs: UInt32,
        captureAgeUs: UInt32,
        primary: Data,
        previous: Data?
    ) {
        self.flags = flags
        self.seq = seq
        self.sendTimeUs = sendTimeUs
        self.captureAgeUs = captureAgeUs
        self.primary = primary
        self.previous = previous
    }
}

/// Parsed PROBE inner packet.
package struct MediaProbePacket: Equatable, Sendable {
    package let probeId: UInt16
    package let token: Data

    package init(probeId: UInt16, token: Data) {
        self.probeId = probeId
        self.token = token
    }
}

/// Parsed PONG inner packet.
package struct MediaPongPacket: Equatable, Sendable {
    package let seq: UInt32
    package let clientTimeUs: UInt64
    package let hostReceiveUs: UInt64
    package let hostSendUs: UInt64

    package init(seq: UInt32, clientTimeUs: UInt64, hostReceiveUs: UInt64, hostSendUs: UInt64) {
        self.seq = seq
        self.clientTimeUs = clientTimeUs
        self.hostReceiveUs = hostReceiveUs
        self.hostSendUs = hostSendUs
    }
}

/// Parsed IDLE inner packet (`state == 1` means secure desktop / lock screen).
package struct MediaIdlePacket: Equatable, Sendable {
    package let state: UInt8
    package let newestFrame: UInt32
    package let sendTimeUs: UInt32

    package var isCaptureBlocked: Bool {
        state == 1
    }

    package init(state: UInt8, newestFrame: UInt32, sendTimeUs: UInt32) {
        self.state = state
        self.newestFrame = newestFrame
        self.sendTimeUs = sendTimeUs
    }
}

/// Parsed END inner packet.
package struct MediaEndPacket: Equatable, Sendable {
    package let reasonByte: UInt8
    package var reason: ScreenEndReason {
        ScreenEndReason(wireByte: reasonByte)
    }

    package init(reasonByte: UInt8) {
        self.reasonByte = reasonByte
    }
}

/// One completed-frame timing entry in a REPORT message.
package struct MediaReportTiming: Equatable, Sendable {
    package let frame: UInt32
    package let firstArrivalUs: UInt32
    package let spanUs: UInt16
    package let packets: UInt16

    package init(frame: UInt32, firstArrivalUs: UInt32, spanUs: Int, packets: Int) {
        self.frame = frame
        self.firstArrivalUs = firstArrivalUs
        self.spanUs = saturateU16(spanUs)
        self.packets = saturateU16(packets)
    }

    package init(frame: UInt32, firstArrivalUs: UInt32, spanUs: UInt16, packets: UInt16) {
        self.frame = frame
        self.firstArrivalUs = firstArrivalUs
        self.spanUs = spanUs
        self.packets = packets
    }
}

/// Full REPORT inner message (40-byte fixed header + timing[0..4] + optional GAP).
package struct MediaReportPacket: Equatable, Sendable {
    package let flags: UInt8
    package let ackFrame: UInt32
    package let ackMask: UInt32
    package let highestFrame: UInt32
    package let highestPacket: UInt32
    package let receivedPackets: UInt32
    package let echoSendTimeUs: UInt32
    package let echoArrivalUs: UInt32
    package let holdUs: UInt16
    package let maxLossRun: UInt16
    package let pipelineUs: UInt16
    package let decode10us: UInt16
    package let timing: [MediaReportTiming]
    package let gapFrame: UInt32
    package let needed: [UInt8]

    package init(
        flags: UInt8,
        ackFrame: UInt32,
        ackMask: UInt32,
        highestFrame: UInt32,
        highestPacket: UInt32,
        receivedPackets: UInt32,
        echoSendTimeUs: UInt32,
        echoArrivalUs: UInt32,
        holdUs: UInt16,
        maxLossRun: UInt16,
        pipelineUs: UInt16,
        decode10us: UInt16,
        timing: [MediaReportTiming],
        gapFrame: UInt32 = 0,
        needed: [UInt8] = []
    ) {
        self.flags = flags
        self.ackFrame = ackFrame
        self.ackMask = ackMask
        self.highestFrame = highestFrame
        self.highestPacket = highestPacket
        self.receivedPackets = receivedPackets
        self.echoSendTimeUs = echoSendTimeUs
        self.echoArrivalUs = echoArrivalUs
        self.holdUs = holdUs
        self.maxLossRun = maxLossRun
        self.pipelineUs = pipelineUs
        self.decode10us = decode10us
        self.timing = timing
        self.gapFrame = gapFrame
        self.needed = needed
    }
}

/// Optional cursor bitmap chunk attached to a `CURSOR` (`0x07`) packet.
package struct MediaCursorShapeChunk: Equatable, Sendable {
    package let width: UInt16
    package let height: UInt16
    package let chunkIndex: UInt8
    package let chunkTotal: UInt8
    package let bytes: Data

    package init(width: UInt16, height: UInt16, chunkIndex: UInt8, chunkTotal: UInt8, bytes: Data) {
        self.width = width
        self.height = height
        self.chunkIndex = chunkIndex
        self.chunkTotal = chunkTotal
        self.bytes = bytes
    }
}

/// Optional additive `CURSOR` (`0x07`) downlink message (D-95 + Protocol 7),
/// sent only when the viewer explicitly opts in via `viewer.cursor: true`.
/// Supports position-only (12 B), standard shape fast path (`0x04`, 13 B), and
/// chunked RGBA32 custom bitmaps (`0x02`).
package struct MediaCursorPacket: Equatable, Sendable {
    package let flags: UInt8
    package let shapeGen: UInt16
    package let x: Int16
    package let y: Int16
    package let hotspotX: UInt16
    package let hotspotY: UInt16
    package let shapeChunk: MediaCursorShapeChunk?
    package let standardShapeId: UInt8?

    package var isVisible: Bool {
        (flags & MediaFlags.cursorVisible) != 0
    }

    package var hasShape: Bool {
        (flags & MediaFlags.cursorHasShape) != 0 && shapeChunk != nil
    }

    package var hasStandardShape: Bool {
        (flags & MediaFlags.cursorStandardShape) != 0 && !hasShape && standardShapeId != nil
    }

    package init(
        flags: UInt8,
        shapeGen: UInt16,
        x: Int16,
        y: Int16,
        hotspotX: UInt16,
        hotspotY: UInt16,
        shapeChunk: MediaCursorShapeChunk? = nil,
        standardShapeId: UInt8? = nil
    ) {
        self.flags = flags
        self.shapeGen = shapeGen
        self.x = x
        self.y = y
        self.hotspotX = hotspotX
        self.hotspotY = hotspotY
        self.shapeChunk = shapeChunk
        self.standardShapeId = standardShapeId
    }
}

/// Any decoded downlink media message. Unknown kinds are ignored cleanly.
package enum MediaDownlinkMessage: Equatable, Sendable {
    case video(MediaVideoPacket)
    case audio(MediaAudioPacket)
    case probe(MediaProbePacket)
    case pong(MediaPongPacket)
    case idle(MediaIdlePacket)
    case end(MediaEndPacket)
    case cursor(MediaCursorPacket)
    case unknown(UInt8)
}

package extension ScreenWire {

    /// Zero-allocation VIDEO header parsed for hot-path `MediaReceiveRunner`
    /// ingestion; payload remains a slice of `buf[ShardPlan.videoHeaderBytes...]`.
    struct VideoHeader: Equatable, Sendable {
        package let flags: UInt8
        package let capture10us: UInt16
        package let frame: UInt32
        package let refFrame: UInt32
        package let frameBytes: UInt32
        package let dataShards: UInt16
        package let parityShards: UInt16
        package let shard: UInt16
        package let encode10us: UInt16
        package let sendTimeUs: UInt32
        package let captureAgeUs: UInt32

        package var isKeyframe: Bool {
            (flags & MediaFlags.videoKeyframe) != 0
        }

        package var isHdr10: Bool {
            (flags & MediaFlags.videoHdr10) != 0
        }

        package var isChroma444: Bool {
            (flags & MediaFlags.videoChroma444) != 0
        }

        package var isIntraOnly: Bool {
            (flags & MediaFlags.videoIntraOnly) != 0
        }

        package var captureUs: UInt32 {
            UInt32(capture10us) * 10
        }

        package var encodeUs: UInt32 {
            UInt32(encode10us) * 10
        }

        package init(
            flags: UInt8,
            capture10us: UInt16 = 0,
            frame: UInt32,
            refFrame: UInt32,
            frameBytes: UInt32,
            dataShards: UInt16,
            parityShards: UInt16,
            shard: UInt16,
            encode10us: UInt16 = 0,
            sendTimeUs: UInt32,
            captureAgeUs: UInt32
        ) {
            self.flags = flags
            self.capture10us = capture10us
            self.frame = frame
            self.refFrame = refFrame
            self.frameBytes = frameBytes
            self.dataShards = dataShards
            self.parityShards = parityShards
            self.shard = shard
            self.encode10us = encode10us
            self.sendTimeUs = sendTimeUs
            self.captureAgeUs = captureAgeUs
        }
    }

    /// Zero-allocation AUDIO header + slice ranges for hot-path `Opus5msDecoder`.
    struct AudioSpan: Equatable, Sendable {
        package let flags: UInt8
        package let seq: UInt32
        package let sendTimeUs: UInt32
        package let captureAgeUs: UInt32
        package let primaryRange: Range<Int>
        package let previousRange: Range<Int>?

        package init(
            flags: UInt8,
            seq: UInt32,
            sendTimeUs: UInt32,
            captureAgeUs: UInt32,
            primaryRange: Range<Int>,
            previousRange: Range<Int>?
        ) {
            self.flags = flags
            self.seq = seq
            self.sendTimeUs = sendTimeUs
            self.captureAgeUs = captureAgeUs
            self.primaryRange = primaryRange
            self.previousRange = previousRange
        }
    }
}
