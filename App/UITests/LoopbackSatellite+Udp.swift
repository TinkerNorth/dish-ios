// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import CryptoKit
import Darwin
import Foundation

/// Control-plane (UDP 9876) heartbeat responder and media-lane (UDP 9880)
/// PONG + H.264 keyframe transmitter for `LoopbackSatellite`.
private struct ControlAckSnapshot {
    let token: UInt32
    let key: SymmetricKey?
    let screenEpoch: UInt32
    let controlEpoch: UInt16
    let bitmap: UInt16
}

extension LoopbackSatellite {

    func openLoopbackUdp() throws -> (Int32, UInt16) {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw NSError(domain: "LoopbackSatellite", code: 3) }
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            throw NSError(domain: "LoopbackSatellite", code: 4)
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &len) }
        }
        return (fd, UInt16(bigEndian: actual.sin_port))
    }

    func startControlUdpReader(fd: Int32) {
        var ackCounter: UInt32 = 1
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            drainControlUdp(fd: fd, ackCounter: &ackCounter)
        }
        source.setCancelHandler { Darwin.close(fd) }
        udpSource = source
        source.resume()
    }

    private func drainControlUdp(fd: Int32, ackCounter: inout UInt32) {
        var buf = [UInt8](repeating: 0, count: 2048)
        var peer = sockaddr_in()
        var peerLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        while true {
            let bytesRead = withUnsafeMutablePointer(to: &peer) { pPtr in
                pPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.recvfrom(fd, &buf, buf.count, MSG_DONTWAIT, sa, &peerLen)
                }
            }
            if bytesRead <= 0 {
                break
            }
            let snap = withState { state -> ControlAckSnapshot in
                var mask: UInt16 = 0
                for idx in state.slotTypes.keys where idx >= 0 && idx < 16 {
                    mask |= UInt16(1) << UInt16(idx)
                }
                return ControlAckSnapshot(
                    token: state.activeToken,
                    key: state.sessionKey,
                    screenEpoch: state.screenEpoch,
                    controlEpoch: state.controlEpoch,
                    bitmap: mask
                )
            }
            guard let key = snap.key else { continue }
            var payload = Data(count: 10)
            payload[0] = 1
            payload[1] = UInt8(truncatingIfNeeded: snap.bitmap.nonzeroBitCount)
            payload[2] = UInt8(truncatingIfNeeded: snap.controlEpoch >> 8)
            payload[3] = UInt8(truncatingIfNeeded: snap.controlEpoch)
            payload[4] = UInt8(truncatingIfNeeded: snap.bitmap >> 8)
            payload[5] = UInt8(truncatingIfNeeded: snap.bitmap)
            LoopbackCrypto.writeBE32(snap.screenEpoch, into: &payload, at: 6)
            if let datagram = LoopbackCrypto.sealControlDownlink(
                msgType: 0x0003,
                payload: payload,
                key: key,
                token: snap.token,
                counter: ackCounter
            ) {
                ackCounter &+= 1
                Self.sendUdp(datagram, fd: fd, to: peer)
            }
        }
    }

    func startMediaUdpReader(fd: Int32) {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.handleMediaIncoming(fd: fd)
        }
        source.setCancelHandler { Darwin.close(fd) }
        mediaSource = source
        source.resume()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(33), repeating: .milliseconds(33))
        timer.setEventHandler { [weak self] in
            self?.sendPeriodicVideoFrame()
        }
        mediaTimer = timer
        timer.resume()
    }

    private func handleMediaIncoming(fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 2048)
        var peer = sockaddr_in()
        var peerLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        while true {
            let bytesRead = withUnsafeMutablePointer(to: &peer) { pPtr in
                pPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.recvfrom(fd, &buf, buf.count, MSG_DONTWAIT, sa, &peerLen)
                }
            }
            if bytesRead <= 0 {
                break
            }
            mediaPeer = peer
            let datagram = Data(buf[0 ..< bytesRead])
            replyToMediaPingIfNeeded(datagram: datagram, fd: fd, peer: peer)
        }
    }

    private func replyToMediaPingIfNeeded(datagram: Data, fd: Int32, peer: sockaddr_in) {
        guard let keys = currentMediaKeys(),
              let plain = LoopbackCrypto.openMedia(key: keys.up, datagram: datagram),
              plain.count >= 16, plain[0] == 0x81 else { return }
        let seq = LoopbackCrypto.readBE32(plain, at: 4)
        let clientTimeUs = LoopbackCrypto.readBE64(plain, at: 8)
        let nowUs = LoopbackCrypto.monotonicUs()
        var pong = Data(count: 32)
        pong[0] = 0x04
        LoopbackCrypto.writeBE32(seq, into: &pong, at: 4)
        LoopbackCrypto.writeBE64(clientTimeUs, into: &pong, at: 8)
        LoopbackCrypto.writeBE64(nowUs, into: &pong, at: 16)
        LoopbackCrypto.writeBE64(nowUs, into: &pong, at: 24)
        if let sealed = LoopbackCrypto.sealMedia(
            key: keys.down,
            streamId: keys.streamId,
            packetNumber: mediaDownSeq,
            plaintext: pong
        ) {
            mediaDownSeq &+= 1
            Self.sendUdp(sealed, fd: fd, to: peer)
        }
    }

    private func sendPeriodicVideoFrame() {
        guard let peer = mediaPeer, mediaFd >= 0, !h264Keyframe.isEmpty,
              let keys = currentMediaKeys() else { return }
        let frameNo = mediaFrameSeq
        mediaFrameSeq &+= 1
        let nowUs = UInt32(truncatingIfNeeded: LoopbackCrypto.monotonicUs())
        let shards = LoopbackMediaCodec.buildVideoPackets(
            frame: frameNo,
            annexB: h264Keyframe,
            sendTimeUs: nowUs
        )
        for plain in shards {
            if let sealed = LoopbackCrypto.sealMedia(
                key: keys.down,
                streamId: keys.streamId,
                packetNumber: mediaDownSeq,
                plaintext: plain
            ) {
                mediaDownSeq &+= 1
                Self.sendUdp(sealed, fd: mediaFd, to: peer)
            }
        }
    }

    private func currentMediaKeys() -> (up: SymmetricKey, down: SymmetricKey, streamId: UInt32)? {
        withState { state in
            guard state.videoOn == "self",
                  let keyHex = state.pairingKeyHex,
                  let pairingKey = LoopbackCrypto.unhex(keyHex),
                  let viewerSalt = state.viewerSalt else { return nil }
            let upKey = LoopbackCrypto.deriveMediaKey(
                pairingKey: pairingKey,
                streamSalt: state.hostSalt,
                viewerSalt: viewerSalt,
                streamId: state.streamId,
                direction: 0x00
            )
            let downKey = LoopbackCrypto.deriveMediaKey(
                pairingKey: pairingKey,
                streamSalt: state.hostSalt,
                viewerSalt: viewerSalt,
                streamId: state.streamId,
                direction: 0x01
            )
            return (upKey, downKey, state.streamId)
        }
    }

    private static func sendUdp(_ data: Data, fd: Int32, to peer: sockaddr_in) {
        var addr = peer
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            withUnsafePointer(to: &addr) { pPtr in
                pPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    _ = Darwin.sendto(fd, base, raw.count, MSG_DONTWAIT, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
