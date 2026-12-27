// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Encoders and decoders for every protocol 6 media-lane inner message.
package enum ScreenWire {

    // MARK: - Zero-allocation buffer encoders (uplink hot path)

    package static let pingBytes = 16
    package static let probeAckBytes = 14
    package static let maxReportBytes = MediaFlags.reportHeaderBytes
        + MediaFlags.maxReportTimings * MediaFlags.reportTimingBytes
        + 4
        + MediaFlags.maxReportNeeded

    @discardableResult
    package static func writePing(seq: UInt32, clientTimeUs: UInt64, into buf: UnsafeMutableRawBufferPointer) -> Int {
        precondition(buf.count >= pingBytes)
        buf[0] = MediaMessageKind.ping
        buf[1] = 0
        buf[2] = 0
        buf[3] = 0
        storeU32BE(seq, into: buf, at: 4)
        storeU64BE(clientTimeUs, into: buf, at: 8)
        return pingBytes
    }

    @discardableResult
    package static func writeProbeAck(
        probeId: UInt16,
        datagramBytes: UInt16,
        token: Data,
        into buf: UnsafeMutableRawBufferPointer
    ) -> Int {
        precondition(token.count == MediaFlags.probeTokenBytes && buf.count >= probeAckBytes)
        buf[0] = MediaMessageKind.probeAck
        buf[1] = 0
        storeU16BE(probeId, into: buf, at: 2)
        storeU16BE(datagramBytes, into: buf, at: 4)
        _ = token.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: buf[6 ..< 14]))
        return probeAckBytes
    }

    @discardableResult
    package static func writeReport(_ report: MediaReportPacket, into buf: UnsafeMutableRawBufferPointer) -> Int {
        let timingCount = min(report.timing.count, MediaFlags.maxReportTimings)
        let hasGap = (report.flags & MediaFlags.reportGap) != 0
        let neededCount = hasGap ? min(report.needed.count, MediaFlags.maxReportNeeded) : 0
        let totalBytes = MediaFlags.reportHeaderBytes
            + timingCount * MediaFlags.reportTimingBytes
            + (hasGap ? (4 + neededCount) : 0)
        precondition(buf.count >= totalBytes)
        writeReportHeader(report, timingCount: timingCount, neededCount: neededCount, into: buf)
        var cursor = MediaFlags.reportHeaderBytes
        for index in 0 ..< timingCount {
            let entry = report.timing[index]
            storeU32BE(entry.frame, into: buf, at: cursor)
            storeU32BE(entry.firstArrivalUs, into: buf, at: cursor + 4)
            storeU16BE(entry.spanUs, into: buf, at: cursor + 8)
            storeU16BE(entry.packets, into: buf, at: cursor + 10)
            cursor += MediaFlags.reportTimingBytes
        }
        if hasGap {
            storeU32BE(report.gapFrame, into: buf, at: cursor)
            cursor += 4
            for index in 0 ..< neededCount {
                buf[cursor] = report.needed[index]
                cursor += 1
            }
        }
        return totalBytes
    }

    // MARK: - Encoders

    package static func encodePing(seq: UInt32, clientTimeUs: UInt64) -> Data {
        var out = Data(count: pingBytes)
        out.withUnsafeMutableBytes { buf in
            _ = writePing(seq: seq, clientTimeUs: clientTimeUs, into: buf)
        }
        return out
    }

    package static func encodePong(_ packet: MediaPongPacket) -> Data {
        var out = Data(count: 32)
        out.withUnsafeMutableBytes { buf in
            buf[0] = MediaMessageKind.pong
            storeU32BE(packet.seq, into: buf, at: 4)
            storeU64BE(packet.clientTimeUs, into: buf, at: 8)
            storeU64BE(packet.hostReceiveUs, into: buf, at: 16)
            storeU64BE(packet.hostSendUs, into: buf, at: 24)
        }
        return out
    }

    package static func encodeProbe(probeId: UInt16, token: Data, datagramBytes: Int) -> Data {
        precondition(token.count == MediaFlags.probeTokenBytes)
        let innerHeader = 12
        let padding = max(datagramBytes - MediaCrypto.clearHeaderBytes - MediaCrypto.authTagBytes - innerHeader, 0)
        var out = Data(count: innerHeader + padding)
        out.withUnsafeMutableBytes { buf in
            buf[0] = MediaMessageKind.probe
            storeU16BE(probeId, into: buf, at: 2)
            _ = token.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: buf[4 ..< 12]))
        }
        return out
    }

    package static func encodeProbeAck(probeId: UInt16, datagramBytes: UInt16, token: Data) -> Data {
        var out = Data(count: probeAckBytes)
        out.withUnsafeMutableBytes { buf in
            _ = writeProbeAck(probeId: probeId, datagramBytes: datagramBytes, token: token, into: buf)
        }
        return out
    }

    package static func encodeIdle(_ packet: MediaIdlePacket) -> Data {
        var out = Data(count: 12)
        out.withUnsafeMutableBytes { buf in
            buf[0] = MediaMessageKind.idle
            buf[1] = packet.state
            storeU32BE(packet.newestFrame, into: buf, at: 4)
            storeU32BE(packet.sendTimeUs, into: buf, at: 8)
        }
        return out
    }

    package static func encodeEnd(reason: UInt8) -> Data {
        Data([MediaMessageKind.end, reason, 0, 0])
    }

    package static func encodeAudio(_ packet: MediaAudioPacket) -> Data {
        let hasPrev = packet.previous != nil
        let flags: UInt8 = hasPrev ? (packet.flags | MediaFlags.audioRedundant) : (packet.flags & ~MediaFlags.audioRedundant)
        let prevCount = packet.previous?.count ?? 0
        var out = Data(count: 16 + packet.primary.count + prevCount)
        out.withUnsafeMutableBytes { buf in
            buf[0] = MediaMessageKind.audio
            buf[1] = flags
            storeU16BE(UInt16(clamping: packet.primary.count), into: buf, at: 2)
            storeU32BE(packet.seq, into: buf, at: 4)
            storeU32BE(packet.sendTimeUs, into: buf, at: 8)
            storeU32BE(packet.captureAgeUs, into: buf, at: 12)
            let primaryEnd = 16 + packet.primary.count
            _ = packet.primary.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: buf[16 ..< primaryEnd]))
            if let prev = packet.previous, !prev.isEmpty {
                _ = prev.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: buf[primaryEnd ..< (primaryEnd + prev.count)]))
            }
        }
        return out
    }

    package static func encodeVideo(_ packet: MediaVideoPacket) -> Data {
        var out = Data(count: ShardPlan.videoHeaderBytes + packet.payload.count)
        out.withUnsafeMutableBytes { buf in
            buf[0] = MediaMessageKind.video
            buf[1] = packet.flags
            storeU16BE(packet.capture10us, into: buf, at: 2)
            storeU32BE(packet.frame, into: buf, at: 4)
            storeU32BE(packet.refFrame, into: buf, at: 8)
            storeU32BE(packet.frameBytes, into: buf, at: 12)
            storeU16BE(packet.dataShards, into: buf, at: 16)
            storeU16BE(packet.parityShards, into: buf, at: 18)
            storeU16BE(packet.shard, into: buf, at: 20)
            storeU16BE(packet.encode10us, into: buf, at: 22)
            storeU32BE(packet.sendTimeUs, into: buf, at: 24)
            storeU32BE(packet.captureAgeUs, into: buf, at: 28)
            if !packet.payload.isEmpty {
                _ = packet.payload.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: buf[ShardPlan.videoHeaderBytes...]))
            }
        }
        return out
    }

    package static func encodeCursor(_ packet: MediaCursorPacket) -> Data {
        let hasShape = packet.shapeChunk != nil
        let hasStandard = !hasShape && packet.standardShapeId != nil
        var flags = packet.flags & ~(MediaFlags.cursorHasShape | MediaFlags.cursorStandardShape)
        if hasShape {
            flags |= MediaFlags.cursorHasShape
        } else if hasStandard {
            flags |= MediaFlags.cursorStandardShape
        }
        let shapeExtra: Int = if let chunk = packet.shapeChunk {
            MediaFlags.cursorShapeHeaderBytes + chunk.bytes.count
        } else if hasStandard {
            1
        } else {
            0
        }
        var out = Data(count: MediaFlags.cursorHeaderBytes + shapeExtra)
        out.withUnsafeMutableBytes { buf in
            buf[0] = MediaMessageKind.cursor
            buf[1] = flags
            storeU16BE(packet.shapeGen, into: buf, at: 2)
            storeU16BE(UInt16(bitPattern: packet.x), into: buf, at: 4)
            storeU16BE(UInt16(bitPattern: packet.y), into: buf, at: 6)
            storeU16BE(packet.hotspotX, into: buf, at: 8)
            storeU16BE(packet.hotspotY, into: buf, at: 10)
            if let chunk = packet.shapeChunk {
                storeU16BE(chunk.width, into: buf, at: 12)
                storeU16BE(chunk.height, into: buf, at: 14)
                buf[16] = chunk.chunkIndex
                buf[17] = chunk.chunkTotal
                if !chunk.bytes.isEmpty {
                    let start = MediaFlags.cursorHeaderBytes + MediaFlags.cursorShapeHeaderBytes
                    _ = chunk.bytes.copyBytes(to: UnsafeMutableRawBufferPointer(rebasing: buf[start...]))
                }
            } else if let standardShapeId = packet.standardShapeId {
                buf[12] = standardShapeId
            }
        }
        return out
    }

    package static func encodeReport(_ report: MediaReportPacket) -> Data {
        let timingCount = min(report.timing.count, MediaFlags.maxReportTimings)
        let hasGap = (report.flags & MediaFlags.reportGap) != 0
        let neededCount = hasGap ? min(report.needed.count, MediaFlags.maxReportNeeded) : 0
        let totalBytes = MediaFlags.reportHeaderBytes
            + timingCount * MediaFlags.reportTimingBytes
            + (hasGap ? (4 + neededCount) : 0)
        var out = Data(count: totalBytes)
        out.withUnsafeMutableBytes { buf in
            _ = writeReport(report, into: buf)
        }
        return out
    }

    private static func writeReportHeader(
        _ report: MediaReportPacket,
        timingCount: Int,
        neededCount: Int,
        into buf: UnsafeMutableRawBufferPointer
    ) {
        buf[0] = MediaMessageKind.report
        buf[1] = report.flags
        buf[2] = UInt8(timingCount)
        buf[3] = UInt8(neededCount)
        storeU32BE(report.ackFrame, into: buf, at: 4)
        storeU32BE(report.ackMask, into: buf, at: 8)
        storeU32BE(report.highestFrame, into: buf, at: 12)
        storeU32BE(report.highestPacket, into: buf, at: 16)
        storeU32BE(report.receivedPackets, into: buf, at: 20)
        storeU32BE(report.echoSendTimeUs, into: buf, at: 24)
        storeU32BE(report.echoArrivalUs, into: buf, at: 28)
        storeU16BE(report.holdUs, into: buf, at: 32)
        storeU16BE(report.maxLossRun, into: buf, at: 34)
        storeU16BE(report.pipelineUs, into: buf, at: 36)
        storeU16BE(report.decode10us, into: buf, at: 38)
    }

    // MARK: - Decoders
}

package extension ScreenWire {

    static func parseDownlink(_ inner: Data) -> MediaDownlinkMessage? {
        inner.withUnsafeBytes { parseDownlink($0) }
    }

    static func parseDownlink(_ buf: UnsafeRawBufferPointer) -> MediaDownlinkMessage? {
        guard let kind = buf.first else { return nil }
        switch kind {
        case MediaMessageKind.video: return parseVideo(buf).map(MediaDownlinkMessage.video)
        case MediaMessageKind.audio: return parseAudio(buf).map(MediaDownlinkMessage.audio)
        case MediaMessageKind.probe: return parseProbe(buf).map(MediaDownlinkMessage.probe)
        case MediaMessageKind.pong: return parsePong(buf).map(MediaDownlinkMessage.pong)
        case MediaMessageKind.idle: return parseIdle(buf).map(MediaDownlinkMessage.idle)
        case MediaMessageKind.end: return parseEnd(buf).map(MediaDownlinkMessage.end)
        case MediaMessageKind.cursor: return parseCursor(buf).map(MediaDownlinkMessage.cursor)
        default: return .unknown(kind)
        }
    }

    @inlinable
    static func parseVideoHeader(_ buf: UnsafeRawBufferPointer) -> VideoHeader? {
        guard buf.count > ShardPlan.videoHeaderBytes, buf[0] == MediaMessageKind.video else { return nil }
        let frameBytes = loadU32BE(buf, at: 12)
        let dataShards = loadU16BE(buf, at: 16)
        let shard = loadU16BE(buf, at: 20)
        guard let plan = ShardPlan(frameBytes: Int(frameBytes), dataShards: Int(dataShards)),
              let expectedLen = plan.expectedShardLength(for: Int(shard)),
              buf.count - ShardPlan.videoHeaderBytes == expectedLen else { return nil }
        return VideoHeader(
            flags: buf[1],
            capture10us: loadU16BE(buf, at: 2),
            frame: loadU32BE(buf, at: 4),
            refFrame: loadU32BE(buf, at: 8),
            frameBytes: frameBytes,
            dataShards: dataShards,
            parityShards: loadU16BE(buf, at: 18),
            shard: shard,
            encode10us: loadU16BE(buf, at: 22),
            sendTimeUs: loadU32BE(buf, at: 24),
            captureAgeUs: loadU32BE(buf, at: 28)
        )
    }

    static func parseVideo(_ buf: UnsafeRawBufferPointer) -> MediaVideoPacket? {
        guard let header = parseVideoHeader(buf) else { return nil }
        return MediaVideoPacket(
            flags: header.flags,
            capture10us: header.capture10us,
            frame: header.frame,
            refFrame: header.refFrame,
            frameBytes: header.frameBytes,
            dataShards: header.dataShards,
            parityShards: header.parityShards,
            shard: header.shard,
            encode10us: header.encode10us,
            sendTimeUs: header.sendTimeUs,
            captureAgeUs: header.captureAgeUs,
            payload: Data(UnsafeRawBufferPointer(rebasing: buf[ShardPlan.videoHeaderBytes...]))
        )
    }

    static func parseCursor(_ buf: UnsafeRawBufferPointer) -> MediaCursorPacket? {
        guard buf.count >= MediaFlags.cursorHeaderBytes, buf[0] == MediaMessageKind.cursor else { return nil }
        let flags = buf[1]
        let hasShape = (flags & MediaFlags.cursorHasShape) != 0
        let hasStandard = !hasShape && (flags & MediaFlags.cursorStandardShape) != 0
        var shapeChunk: MediaCursorShapeChunk?
        var standardShapeId: UInt8?
        if hasShape {
            let headerEnd = MediaFlags.cursorHeaderBytes + MediaFlags.cursorShapeHeaderBytes
            guard buf.count >= headerEnd else { return nil }
            shapeChunk = MediaCursorShapeChunk(
                width: loadU16BE(buf, at: 12),
                height: loadU16BE(buf, at: 14),
                chunkIndex: buf[16],
                chunkTotal: buf[17],
                bytes: buf.count > headerEnd ? Data(UnsafeRawBufferPointer(rebasing: buf[headerEnd...])) : Data()
            )
        } else if hasStandard {
            guard buf.count >= MediaFlags.cursorStandardShapeBytes else { return nil }
            standardShapeId = buf[12]
        }
        return MediaCursorPacket(
            flags: flags,
            shapeGen: loadU16BE(buf, at: 2),
            x: Int16(bitPattern: loadU16BE(buf, at: 4)),
            y: Int16(bitPattern: loadU16BE(buf, at: 6)),
            hotspotX: loadU16BE(buf, at: 8),
            hotspotY: loadU16BE(buf, at: 10),
            shapeChunk: shapeChunk,
            standardShapeId: standardShapeId
        )
    }

    @inlinable
    static func parseAudioSpan(_ buf: UnsafeRawBufferPointer) -> AudioSpan? {
        guard buf.count >= 16, buf[0] == MediaMessageKind.audio else { return nil }
        let flags = buf[1]
        let primaryLen = Int(loadU16BE(buf, at: 2))
        guard primaryLen > 0, 16 + primaryLen <= buf.count else { return nil }
        let primaryEnd = 16 + primaryLen
        let redundant = (flags & MediaFlags.audioRedundant) != 0
        let previousRange: Range<Int>? = (redundant && buf.count > primaryEnd) ? (primaryEnd ..< buf.count) : nil
        return AudioSpan(
            flags: flags,
            seq: loadU32BE(buf, at: 4),
            sendTimeUs: loadU32BE(buf, at: 8),
            captureAgeUs: loadU32BE(buf, at: 12),
            primaryRange: 16 ..< primaryEnd,
            previousRange: previousRange
        )
    }

    static func parseAudio(_ buf: UnsafeRawBufferPointer) -> MediaAudioPacket? {
        guard let span = parseAudioSpan(buf) else { return nil }
        let primary = Data(UnsafeRawBufferPointer(rebasing: buf[span.primaryRange]))
        let previous: Data? = span.previousRange.map { Data(UnsafeRawBufferPointer(rebasing: buf[$0])) }
        return MediaAudioPacket(
            flags: span.flags,
            seq: span.seq,
            sendTimeUs: span.sendTimeUs,
            captureAgeUs: span.captureAgeUs,
            primary: primary,
            previous: previous
        )
    }

    static func parseProbe(_ buf: UnsafeRawBufferPointer) -> MediaProbePacket? {
        guard buf.count >= 12, buf[0] == MediaMessageKind.probe else { return nil }
        return MediaProbePacket(
            probeId: loadU16BE(buf, at: 2),
            token: Data(UnsafeRawBufferPointer(rebasing: buf[4 ..< 12]))
        )
    }

    static func parsePong(_ buf: UnsafeRawBufferPointer) -> MediaPongPacket? {
        guard buf.count >= 32, buf[0] == MediaMessageKind.pong else { return nil }
        return MediaPongPacket(
            seq: loadU32BE(buf, at: 4),
            clientTimeUs: loadU64BE(buf, at: 8),
            hostReceiveUs: loadU64BE(buf, at: 16),
            hostSendUs: loadU64BE(buf, at: 24)
        )
    }

    static func parseIdle(_ buf: UnsafeRawBufferPointer) -> MediaIdlePacket? {
        guard buf.count >= 12, buf[0] == MediaMessageKind.idle else { return nil }
        return MediaIdlePacket(
            state: buf[1],
            newestFrame: loadU32BE(buf, at: 4),
            sendTimeUs: loadU32BE(buf, at: 8)
        )
    }

    static func parseEnd(_ buf: UnsafeRawBufferPointer) -> MediaEndPacket? {
        guard buf.count >= 4, buf[0] == MediaMessageKind.end else { return nil }
        return MediaEndPacket(reasonByte: buf[1])
    }

    static func parseReport(_ inner: Data) -> MediaReportPacket? {
        inner.withUnsafeBytes { parseReport($0) }
    }

    static func parseReport(_ buf: UnsafeRawBufferPointer) -> MediaReportPacket? {
        guard buf.count >= MediaFlags.reportHeaderBytes, buf[0] == MediaMessageKind.report else { return nil }
        let flags = buf[1]
        let timingCount = Int(buf[2])
        let neededCount = Int(buf[3])
        let hasGap = (flags & MediaFlags.reportGap) != 0
        guard timingCount <= MediaFlags.maxReportTimings,
              neededCount <= MediaFlags.maxReportNeeded,
              hasGap || neededCount == 0 else { return nil }
        let timingBytes = timingCount * MediaFlags.reportTimingBytes
        let required = MediaFlags.reportHeaderBytes + timingBytes + (hasGap ? (4 + neededCount) : 0)
        guard buf.count >= required else { return nil }
        let timings = parseReportTimings(buf, count: timingCount)
        let gapOffset = MediaFlags.reportHeaderBytes + timingBytes
        let gapFrame = hasGap ? loadU32BE(buf, at: gapOffset) : 0
        let needed = hasGap ? (0 ..< neededCount).map { buf[gapOffset + 4 + $0] } : []
        return MediaReportPacket(
            flags: flags,
            ackFrame: loadU32BE(buf, at: 4),
            ackMask: loadU32BE(buf, at: 8),
            highestFrame: loadU32BE(buf, at: 12),
            highestPacket: loadU32BE(buf, at: 16),
            receivedPackets: loadU32BE(buf, at: 20),
            echoSendTimeUs: loadU32BE(buf, at: 24),
            echoArrivalUs: loadU32BE(buf, at: 28),
            holdUs: loadU16BE(buf, at: 32),
            maxLossRun: loadU16BE(buf, at: 34),
            pipelineUs: loadU16BE(buf, at: 36),
            decode10us: loadU16BE(buf, at: 38),
            timing: timings,
            gapFrame: gapFrame,
            needed: needed
        )
    }

    private static func parseReportTimings(_ buf: UnsafeRawBufferPointer, count: Int) -> [MediaReportTiming] {
        (0 ..< count).map { index in
            let off = MediaFlags.reportHeaderBytes + index * MediaFlags.reportTimingBytes
            return MediaReportTiming(
                frame: loadU32BE(buf, at: off),
                firstArrivalUs: loadU32BE(buf, at: off + 4),
                spanUs: loadU16BE(buf, at: off + 8),
                packets: loadU16BE(buf, at: off + 10)
            )
        }
    }
}

/// Saturating conversion to `UInt16` (`min(max(value, 0), 65_535)`).
@inlinable
package func saturateU16(_ value: Int) -> UInt16 {
    if value <= 0 {
        return 0
    }
    return value >= Int(UInt16.max) ? UInt16.max : UInt16(value)
}

@inlinable
package func saturateU16(_ value: UInt64) -> UInt16 {
    value >= UInt64(UInt16.max) ? UInt16.max : UInt16(value)
}
