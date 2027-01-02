// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Darwin
import DishCore
import Foundation

struct MoonlightMediaAddress: Sendable {
    let storage: sockaddr_storage
    let length: socklen_t
    let family: Int32
}

struct MoonlightLoopContext {
    let config: MoonlightMediaConfig
    let videoFd: Int32
    let audioFd: Int32
    let videoAddr: MoonlightMediaAddress
    let audioAddr: MoonlightMediaAddress
    let videoReassembler: MoonlightVideoReassembler
    let audioReassembler: MoonlightAudioReassembler
    let decoder: VideoToolboxDecoder
    let opusDecoder: Opus5msDecoder?
    let audioPlayer: ScreenAudioPlayer?
    let videoPingFallback: Data?
    let audioPingFallback: Data?
}

struct MoonlightLoopMetrics {
    var lastWindowNs: UInt64
    var lastPingNs: UInt64 = 0
    var pingSeq: UInt32 = 1
    var recvBuf: [UInt8]
    var idrCallbackHeld: MoonlightIdrCallbackBox?
    var framesDecoded: UInt64 = 0
    var fpsFrames = 0
    var bytesInWindow: UInt64 = 0
    var width = 0
    var height = 0
    var lastDecodeUs: UInt32 = 0
}

final class MoonlightIdrCallbackBox: Sendable {
    let callback: @Sendable () -> Void

    init(_ callback: @escaping @Sendable () -> Void) {
        self.callback = callback
    }
}

extension MoonlightMediaReceiver {
    func drainVideoSocket(
        fd: Int32,
        reassembler: MoonlightVideoReassembler,
        decoder: VideoToolboxDecoder,
        chroma444: Bool,
        metrics: inout MoonlightLoopMetrics,
        idrCallback: MoonlightIdrCallbackBox?
    ) {
        for _ in 0 ..< 64 {
            let received: Int = metrics.recvBuf.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base, raw.count, MSG_DONTWAIT)
            }
            guard received > 0 else { break }
            metrics.bytesInWindow &+= UInt64(received)
            let arrivalUs = DispatchTime.now().uptimeNanoseconds / 1000
            metrics.recvBuf.withUnsafeBytes { raw in
                let slice = UnsafeRawBufferPointer(rebasing: raw[..<received])
                reassembler.ingest(slice) { meta, accessUnit in
                    let isHdr = hdr10Enabled.load(ordering: .acquiring)
                    let rawUnit = UnsafeRawBufferPointer(accessUnit)
                    let ok = decoder.submit(
                        frame: meta.frameIndex,
                        annexB: rawUnit,
                        isKeyframe: meta.isKeyframe,
                        isHdr10: isHdr,
                        isChroma444: chroma444,
                        arrivalUs: arrivalUs,
                        submitUs: DispatchTime.now().uptimeNanoseconds / 1000
                    )
                    if !ok, meta.isKeyframe {
                        idrCallback?.callback()
                    }
                }
            }
        }
    }

    func drainAudioSocket(
        fd: Int32,
        reassembler: MoonlightAudioReassembler,
        opusDecoder: Opus5msDecoder?,
        audioPlayer: ScreenAudioPlayer?,
        metrics: inout MoonlightLoopMetrics
    ) {
        for _ in 0 ..< 32 {
            let received: Int = metrics.recvBuf.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base, raw.count, MSG_DONTWAIT)
            }
            guard received > 0 else { break }
            metrics.bytesInWindow &+= UInt64(received)
            metrics.recvBuf.withUnsafeBytes { raw in
                let slice = UnsafeRawBufferPointer(rebasing: raw[..<received])
                reassembler.ingest(slice) { _, opusSlice, _ in
                    guard let opusDecoder, let audioPlayer else { return }
                    _ = opusDecoder.decodeRaw(UnsafeRawBufferPointer(opusSlice), into: audioPlayer)
                }
            }
        }
    }

    func publishWindowIfDue(nowNs: UInt64, metrics: inout MoonlightLoopMetrics) {
        guard nowNs &- metrics.lastWindowNs >= 1_000_000_000 else { return }
        let elapsedSec = Double(nowNs &- metrics.lastWindowNs) / 1_000_000_000.0
        let bps = Int(min(Double(metrics.bytesInWindow) * 8.0 / max(elapsedSec, 0.1), Double(Int.max)))
        let fps = Int(min(Double(metrics.fpsFrames) / max(elapsedSec, 0.1), Double(Int.max)))
        telemetrySeqlock.write(ScreenTelemetryHotValues(
            clientDecodeUs: Int(metrics.lastDecodeUs),
            fps: fps,
            bitrateBps: bps,
            hdr10Active: hdr10Enabled.load(ordering: .acquiring)
        ))
        metrics.lastWindowNs = nowNs
        metrics.fpsFrames = 0
        metrics.bytesInWindow = 0
    }

    func sendPing(fd: Int32, addr: MoonlightMediaAddress, payload: String?, fallback: Data?, seq: UInt32) {
        let packet = payload.map { MoonlightMediaPing.ssPing(payload: $0, sequence: seq) } ?? fallback ?? MoonlightMediaPing.legacy
        var storage = addr.storage
        _ = packet.withUnsafeBytes { raw in
            withUnsafePointer(to: &storage) { addrPtr in
                addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.sendto(fd, raw.baseAddress, raw.count, 0, sa, addr.length)
                }
            }
        }
    }

    static func openMediaUdpSocket(family: Int32) -> Int32? {
        let fd = Darwin.socket(family, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tos = af41Tos
        if family == AF_INET6 {
            _ = setsockopt(fd, IPPROTO_IPV6, IPV6_TCLASS, &tos, socklen_t(MemoryLayout<Int32>.size))
        } else {
            _ = setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, socklen_t(MemoryLayout<Int32>.size))
        }
        var serviceType = Int32(NET_SERVICE_TYPE_VI)
        _ = setsockopt(fd, SOL_SOCKET, SO_NET_SERVICE_TYPE, &serviceType, socklen_t(MemoryLayout<Int32>.size))
        var rcvBuf = recvBufBytes
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.fcntl(fd, F_SETFL, O_NONBLOCK)
        return fd
    }

    static func makeAddress(ip: String, port: UInt16) -> MoonlightMediaAddress? {
        var v4 = sockaddr_in()
        v4.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        v4.sin_family = sa_family_t(AF_INET)
        v4.sin_port = port.bigEndian
        if ip.withCString({ Darwin.inet_pton(AF_INET, $0, &v4.sin_addr) }) == 1 {
            var storage = sockaddr_storage()
            withUnsafeMutableBytes(of: &storage) { dst in
                withUnsafeBytes(of: &v4) { src in
                    if let dstBase = dst.baseAddress, let srcBase = src.baseAddress {
                        dstBase.copyMemory(from: srcBase, byteCount: MemoryLayout<sockaddr_in>.size)
                    }
                }
            }
            return MoonlightMediaAddress(storage: storage, length: socklen_t(MemoryLayout<sockaddr_in>.size), family: AF_INET)
        }
        let cleanV6 = ip.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        var v6 = sockaddr_in6()
        v6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        v6.sin6_family = sa_family_t(AF_INET6)
        v6.sin6_port = port.bigEndian
        if cleanV6.withCString({ Darwin.inet_pton(AF_INET6, $0, &v6.sin6_addr) }) == 1 {
            var storage = sockaddr_storage()
            withUnsafeMutableBytes(of: &storage) { dst in
                withUnsafeBytes(of: &v6) { src in
                    if let dstBase = dst.baseAddress, let srcBase = src.baseAddress {
                        dstBase.copyMemory(from: srcBase, byteCount: MemoryLayout<sockaddr_in6>.size)
                    }
                }
            }
            return MoonlightMediaAddress(storage: storage, length: socklen_t(MemoryLayout<sockaddr_in6>.size), family: AF_INET6)
        }
        return nil
    }
}
