// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// The protocol constants and the tiny wire-string mappers shared by the wire
// layer, the REST DTO parsers and the pure reducers: the client-side subset of
// satellite/src/core/types.h. See satellite/docs/contract.md.

import Foundation

/// Wire and REST constants (contract SSOT: `satellite/docs/contract.md`).
package enum ProtocolConstants {

    /// The newest protocol version this client speaks. It rides in every
    /// pairing and session request as the offer; the satellite settles each
    /// session on it or answers 409 with its own range (contract
    /// §Versioning, `settleAccepted` / `settleRejected`). Version 2 reshaped
    /// 0x000C into the POINTER frame and added the feedback return paths;
    /// version 3 added HAPTIC_AUDIO with no frame change; version 4 put the
    /// extended-buttons word behind the INPUT report and added the
    /// `extendedButtons` cap; version 5 adds session-scoped MSG_POINTER
    /// (0x0016), MSG_POINTER_REFUSED (0x0017) and `disabledByHost`; version 6
    /// adds screen, sound and apps (`hostFeatures.screen`, 4-byte screen-epoch
    /// HEARTBEAT, MSG_SCREEN_STATE 0x0018, `/api/screen` and media UDP 9880);
    /// version 7 adds extended 24-byte MSG_POINTER (0x0016), keyboard/text/
    /// absolute+relative pointer/touch/pen/clipboard/session-mode (`0x0019`–
    /// `0x0020`), 32-byte HKDF `sessionSalt`, and Game/Desktop modes (D-99);
    /// version 8 adds multi-stream sessions (`/api/screen/streams`, `/displays`,
    /// `/input-policy`, `/roster/panic-mute`) and soundStrategy (`D-105`..`D-109`).
    package static let protocolVersion = 8

    /// The oldest version this client still speaks end to end. A session
    /// settled on 1 streams the 16-byte TOUCHPAD frame and gets no feedback
    /// return paths; the client never offers below this.
    package static let protocolVersionMin = 1

    /// What an absent `protocolVersion` field means: a peer from before
    /// versioning (contract §Versioning).
    package static let protocolVersionWhenAbsent = 1

    /// What an absent `catalogVersion` field means: the legacy catalog of two
    /// types with no `emulates` (contract §Catalog).
    package static let catalogVersionWhenAbsent = 1

    /// Whether a settled session speaks the version-2 frames. Every version
    /// gate in the client goes through this or `settledSpeaksV4`.
    @inlinable
    package static func settledSpeaksV2(_ settledVersion: Int) -> Bool {
        settledVersion >= 2
    }

    /// Whether a settled session carries the extended-buttons word behind
    /// the INPUT report (contract §Extended buttons).
    @inlinable
    package static func settledSpeaksV4(_ settledVersion: Int) -> Bool {
        settledVersion >= 4
    }

    /// Whether a settled session speaks protocol 5: session-scoped
    /// MSG_POINTER (0x0016) and MSG_POINTER_REFUSED (0x0017).
    @inlinable
    package static func settledSpeaksV5(_ settledVersion: Int) -> Bool {
        settledVersion >= 5
    }

    /// Whether a settled session speaks protocol 6: screen grant, 4-byte
    /// screen-epoch HEARTBEAT and MSG_SCREEN_STATE (0x0018).
    @inlinable
    package static func settledSpeaksV6(_ settledVersion: Int) -> Bool {
        settledVersion >= 6
    }

    /// Whether a settled session speaks protocol 7: 24-byte MSG_POINTER,
    /// keyboard/text/pointer/touch/pen/clipboard/session-mode (`0x0019`–`0x0020`).
    @inlinable
    package static func settledSpeaksV7(_ settledVersion: Int) -> Bool {
        settledVersion >= 7
    }

    /// Whether a settled session speaks protocol 8: multi-stream `/api/screen/streams`,
    /// virtual displays, per-stream input policy, and panic mute.
    @inlinable
    package static func settledSpeaksV8(_ settledVersion: Int) -> Bool {
        settledVersion >= 8
    }

    /// The MSG_INPUT payload a settled session sends: 13 bytes before
    /// version 4, 17 from it.
    @inlinable
    package static func inputPayloadBytes(settledVersion: Int) -> Int {
        settledSpeaksV4(settledVersion) ? inputPayloadBytesV4 : inputPayloadBytes
    }

    // MARK: - UDP opcodes (contract §UDP messages)

    // Topology-mutation opcodes 0x0004 (ADD), 0x0005 (REMOVE), 0x0006 (ACK),
    // 0x0007 (SERVER_STATUS), 0x0008 (TYPE) and 0x000E (CAPS_UPDATE) are
    // DELETED in protocol-1 — they are intentionally NOT defined here so a
    // stray reference fails to compile. Topology mutation is REST-only, and
    // server status rides in every enriched heartbeat ack.

    /// c→s: ctrlIdx(1) + GamepadReport(12, XUSB layout, LE), and on a session
    /// settled on version 4 or later the extended-buttons word (u32 LE)
    /// behind it; the receiver tells the two shapes apart by length.
    package static let msgInput: UInt16 = 0x0001
    /// c→s: empty payload.
    package static let msgHeartbeat: UInt16 = 0x0002
    /// s→c: enriched ack — see `HeartbeatAck`.
    package static let msgHeartbeatAck: UInt16 = 0x0003
    /// s→c: ctrlIdx(1) + strong/weak/durationMs (3 × u16 BE).
    package static let msgRumble: UInt16 = 0x0009
    /// c→s: ctrlIdx(1) + gyro/accel (6 × i16 LE) + timestampDeltaUs(u32 LE).
    package static let msgMotion: UInt16 = 0x000A
    /// c→s: ctrlIdx(1) + level(1) + status(1).
    package static let msgBattery: UInt16 = 0x000B
    /// c→s: ctrlIdx(1) + 15 bytes on a version-1 session
    /// (`Encoders.touchpadPayload`), ctrlIdx(1) + 18 bytes on version 2 and
    /// later (`Encoders.pointerPayload`); the receiver tells them apart by
    /// length.
    package static let msgTouchpad: UInt16 = 0x000C
    /// s→c: ctrlIdx(1) + r(1) + g(1) + b(1).
    package static let msgLightbar: UInt16 = 0x000D
    /// s→c: reason(1) — see `CloseReason`.
    package static let msgSessionClose: UInt16 = 0x000F
    /// s→c (version 2): ctrlIdx(1) + left block(11) + right block(11), the
    /// DualSense trigger-effect fields verbatim. Sent only to a session whose
    /// descriptor advertised `triggerEffects`.
    package static let msgTriggerEffects: UInt16 = 0x0010
    /// s→c (version 2): ctrlIdx(1) + ledMask(1), bit 0 the leftmost LED. Sent
    /// only to a session whose descriptor advertised `playerLeds`.
    package static let msgPlayerLeds: UInt16 = 0x0011
    /// c→s (version 2): ctrlIdx(1) + seq(u16 BE) + one 20 ms Opus packet of
    /// the pad's microphone. Gated on `mic`.
    package static let msgMicAudio: UInt16 = 0x0012
    /// s→c (version 2): ctrlIdx(1) + seq(u16 BE) + one 20 ms Opus packet for
    /// the pad's speaker. Gated on `speaker`.
    package static let msgSpeakerAudio: UInt16 = 0x0013
    /// s→c (version 2): ctrlIdx(1) + state(1: 0 off, 1 on, 2 pulse), the
    /// mic-mute lamp. Gated on `mic`.
    package static let msgMicLed: UInt16 = 0x0014
    /// s→c (version 3): ctrlIdx(1) + seq(u16 BE) + one 20 ms Opus packet of
    /// the DualSense haptics lanes. Gated on `hapticAudio`.
    package static let msgHapticAudio: UInt16 = 0x0015
    /// c→s (version 5): session-scoped pointer report (no ctrlIdx), strictly
    /// the 18-byte TouchpadReportV2 payload, gated on `mouseControlGranted`.
    package static let msgPointer: UInt16 = 0x0016
    /// s→c (version 5): state(1: 1 = UIPI refused active, 0 = cleared).
    package static let msgPointerRefused: UInt16 = 0x0017
    /// s→c (version 6): screenEpoch(u32 BE), sent when the PC's screen epoch moves
    /// or when a HEARTBEAT carried another epoch.
    package static let msgScreenState: UInt16 = 0x0018
    /// c→s (version 7): keyboard key down/up (`10 B`).
    package static let msgKeyboard: UInt16 = 0x0019
    /// c→s (version 7): UTF-8 text injection (`4 + N B`).
    package static let msgText: UInt16 = 0x001A
    /// c→s (version 7): absolute normalized pointer (`16 B`).
    package static let msgPointerAbs: UInt16 = 0x001B
    /// c→s (version 7): relative hardware/virtual-mouse pointer (`14 B`).
    package static let msgPointerRel: UInt16 = 0x001C
    /// c→s (version 7): multi-touch screen contacts (`4 + 14*N B`).
    package static let msgTouch: UInt16 = 0x001D
    /// c→s (version 7): Apple Pencil / stylus input (`18 B`).
    package static let msgPen: UInt16 = 0x001E
    /// bidirectional (version 7): chunked clipboard sync (`10 + N B`).
    package static let msgClipboard: UInt16 = 0x001F
    /// bidirectional (version 7): Desktop Mode (`0`) vs Game Mode (`1`) (`8 B`).
    package static let msgSessionMode: UInt16 = 0x0020

    // MARK: - Wire sizes (contract §Crypto / §UDP messages)

    /// Cleartext packet header: token(4 BE) + counter(4 BE).
    package static let headerSize = 8
    /// Inner frame header: msgType(2 BE) + msgLen(2 BE).
    package static let innerHeaderSize = 4
    /// Poly1305 authentication tag appended to every ciphertext.
    package static let authTagSize = 16
    /// pairingKey / sessionKey length in bytes.
    package static let cryptoKeySize = 32
    /// ChaCha20-Poly1305-IETF nonce length in bytes.
    package static let cryptoNonceSize = 12
    /// HKDF salt minted by the server per session PUT (8 bytes v1–v6, 32 bytes v7).
    package static let sessionSaltSize = 8
    package static let sessionSaltSizeV7 = 32

    /// MSG_INPUT inner payload: ctrlIdx(1) + XUSB report(12 LE).
    package static let inputPayloadBytes = 13
    /// MSG_INPUT inner payload on a session settled on version 4 or later:
    /// the 13 bytes above + extButtons(u32 LE).
    package static let inputPayloadBytesV4 = 17
    /// MSG_MOTION inner payload: ctrlIdx(1) + 6 × i16 LE + u32 LE.
    package static let motionPayloadBytes = 17
    /// MSG_BATTERY inner payload: ctrlIdx(1) + level(1) + status(1).
    package static let batteryPayloadBytes = 3
    /// MSG_TOUCHPAD payload length AFTER the 1-byte ctrlIdx: flags(1) +
    /// f0(id1+x2+y2) + f1(id1+x2+y2) + eventTimeMs(u32 LE) = 15 bytes
    /// (16 with ctrlIdx). The trailing eventTimeMs is the protocol-1 addition
    /// (was 12); the server requires msgLen >= 16 inner, so a legacy 12-byte
    /// body is dropped.
    package static let touchpadPayloadBytes = 15
    /// The POINTER shape of MSG_TOUCHPAD (version 2), AFTER the 1-byte
    /// ctrlIdx: fingerFlags(1) + buttons(1) + f0(id1+x2+y2) + f1(id1+x2+y2)
    /// + eventTimeMs(u32 LE) + scrollV(i16 LE) = 18 bytes (19 with ctrlIdx).
    /// The click moved out of the finger flags into the buttons byte.
    package static let pointerPayloadBytes = 18
    /// POINTER fingerFlags bits.
    package static let pointerFinger0Active: UInt8 = 0x01
    package static let pointerFinger1Active: UInt8 = 0x02
    /// POINTER buttons bits.
    package static let pointerButtonLeft: UInt8 = 0x01
    package static let pointerButtonRight: UInt8 = 0x02
    package static let pointerButtonMiddle: UInt8 = 0x04
    package static let pointerButtonX1: UInt8 = 0x08
    package static let pointerButtonX2: UInt8 = 0x10
    /// Satellite `MSG_KEYBOARD` (`0x0019`) modifier bit order (differs from Moonlight!).
    package static let satModCtrl: UInt8 = 0x01
    package static let satModShift: UInt8 = 0x02
    package static let satModAlt: UInt8 = 0x04
    package static let satModMeta: UInt8 = 0x08
    /// `MSG_KEYBOARD` (`0x0019`) flags bits.
    package static let keyboardFlagDown: UInt8 = 0x01
    package static let keyboardFlagRepeat: UInt8 = 0x02
    package static let keyboardFlagReleaseAll: UInt8 = 0x04
    /// `MSG_POINTER_ABS` (`0x001B`) flags bits (MUST be non-zero on wire).
    package static let pointerAbsFlagHasMove: UInt8 = 0x01
    package static let pointerAbsFlagHasButtons: UInt8 = 0x02
    package static let pointerAbsFlagHasScroll: UInt8 = 0x04
    /// `MSG_POINTER_REL` (`0x001C`) flags bits.
    package static let pointerRelFlagRawGame: UInt8 = 0x01
    package static let pointerRelFlagHasButtons: UInt8 = 0x02
    /// Protocol 7 touch, pen, text, clipboard, and session-mode constants.
    package static let textMaxUtf8Bytes = 256
    package static let touchMaxContacts = 10
    package static let touchRotationUnknown: UInt8 = 0xFF
    package static let penTiltUnknown: Int16 = 0x7FFF
    package static let penRotationUnknown: UInt16 = 0xFFFF
    package static let clipboardMaxChunkBytes = 1400
    package static let clipboardFlagRequestSync: UInt8 = 0x01
    package static let clipboardFlagAck: UInt8 = 0x02
    package static let sessionModeReasonAuto: UInt8 = 0
    package static let sessionModeReasonUser: UInt8 = 1
    package static let sessionModeReasonLaunch: UInt8 = 2
    package static let sessionModeReasonExit: UInt8 = 3
    /// POINTER scrollV is an event: one wheel notch is 120, a resend is 0.
    package static let scrollUnitsPerNotch: Int16 = 120
    /// MSG_POINTER (0x0016) extended Protocol 7 size: 18 B v5 + scrollH(i16 LE) + eventTimeUs(u32 LE) = 24 B.
    package static let pointerPayloadBytesV7 = 24
    /// Protocol 7 fixed message payload sizes (`0x0019`–`0x0020`).
    package static let keyboardPayloadBytes = 10
    package static let textHeaderBytes = 4
    package static let pointerAbsPayloadBytes = 16
    package static let pointerRelPayloadBytes = 14
    package static let touchHeaderBytes = 4
    package static let touchContactBytes = 14
    package static let penPayloadBytes = 18
    package static let clipboardHeaderBytes = 10
    package static let sessionModePayloadBytes = 8
    /// MSG_HEARTBEAT_ACK payload: backendAvailable(1) + count(1) +
    /// epoch(u16 BE) + bitmap(u16 BE). Drives the reconcile loop.
    package static let heartbeatAckPayloadBytes = 6
    /// MSG_RUMBLE payload: ctrlIdx(1) + strong(2 BE) + weak(2 BE) + dur(2 BE).
    package static let rumblePayloadBytes = 7
    /// MSG_LIGHTBAR payload: ctrlIdx(1) + r(1) + g(1) + b(1).
    package static let lightbarPayloadBytes = 4
    /// One DualSense trigger-effect block: the mode byte plus ten parameters.
    package static let triggerEffectBlockBytes = 11
    /// MSG_TRIGGER_EFFECTS payload: ctrlIdx(1) + left(11) + right(11).
    package static let triggerEffectsPayloadBytes = 1 + 2 * triggerEffectBlockBytes
    /// MSG_PLAYER_LEDS payload: ctrlIdx(1) + ledMask(1).
    package static let playerLedsPayloadBytes = 2
    /// MSG_MIC_LED payload: ctrlIdx(1) + state(1).
    package static let micLedPayloadBytes = 2
    /// MSG_POINTER_REFUSED payload: state(1).
    package static let pointerRefusedPayloadBytes = 1
    /// MSG_SCREEN_STATE payload (version 6): screenEpoch(u32 BE).
    package static let screenStatePayloadBytes = 4
    /// MSG_HEARTBEAT payload for a protocol 6 session holding the `screen` grant:
    /// screenEpoch(u32 BE).
    package static let heartbeatScreenEpochPayloadBytes = 4
    /// Default UDP port for the protocol 6 media lane (contract §Ports).
    package static let defaultScreenPort = 9880

    // MARK: - Datagram ceiling (contract §Crypto)

    /// One Ethernet MTU in either direction, so a full audio frame crosses a
    /// LAN without fragmenting. A longer datagram is truncated on read and
    /// fails the AEAD.
    package static let udpDatagramMaxBytes = 1500
    /// What the crypto framing leaves for `msgType | msgLen | payload`'s
    /// payload: 1500 − header(8) − inner header(4) − tag(16).
    package static let udpMaxInnerPayloadBytes = udpDatagramMaxBytes - headerSize - innerHeaderSize - authTagSize

    // MARK: - Liveness (contract §Liveness)

    /// Heartbeat cadence — 2000 ms (NOT the 250 ms the pre-contract docs claimed).
    package static let heartbeatIntervalMs = 2000
    /// Consecutive missed acks before the link displays "not responding".
    package static let heartbeatMissNotResponding = 2
    /// Consecutive missed acks before the link counts as dead.
    package static let heartbeatMissMax = 5
    // (The satellite's REST-liveness reaper grace — 15 s of provisional
    // liveness after a session PUT — is server-side policy the client never
    // consults; its former mirror constant here was dropped as dead, W4C-F1.)

    // MARK: - Latency readout (dish-linux Util/LatencyWindow.h; android #138)

    /// Sliding heartbeat-RTT window capacity — 64 samples span ~2 min at the
    /// 2 s cadence, so the median answers "now", not "since session open".
    package static let latencyWindowCapacity = 64

    // MARK: - Send-counter exhaustion (contract §Crypto)

    /// Clients SHOULD proactively re-PUT (fresh token/salt/key; counters back
    /// to 1) once the UDP send counter crosses this — a counter can never wrap.
    /// See `counterNeedsRepush(_:)`.
    package static let counterRepushThreshold: UInt32 = 0xF000_0000

    // MARK: - Controller capability bits (descriptor caps word)

    package static let capAnalogTriggers: UInt16 = 0x0001
    package static let capRumble: UInt16 = 0x0002
    package static let capMotion: UInt16 = 0x0004
    package static let capLightbar: UInt16 = 0x0008
    /// Version-2 actuators. A cap advertises what THIS client can land on the
    /// pad; the satellite sends 0x0010 / 0x0011 only to a session that claimed
    /// it.
    package static let capTriggerEffects: UInt16 = 0x0010
    package static let capPlayerLeds: UInt16 = 0x0020
    /// Controller audio, each direction its own claim: `mic` sources
    /// MSG_MIC_AUDIO (and takes the mic-lamp return path), `speaker` accepts
    /// MSG_SPEAKER_AUDIO.
    package static let capMic: UInt16 = 0x0040
    package static let capSpeaker: UInt16 = 0x0080
    /// Version 3: this client plays the haptic waveform into the pad's own
    /// audio function. Without the claim the host reduces the lanes to
    /// MSG_RUMBLE.
    package static let capHapticAudio: UInt16 = 0x0100
    /// Version 4: this slot's pad sources the INPUT extended-buttons word.
    /// A claim, not a receive gate: the host reads the word whatever the
    /// cap says.
    package static let capExtendedButtons: UInt16 = 0x0200

    // MARK: - Extended buttons (contract §Extended buttons), in SDL's names

    package static let extButtonRightPaddle1: UInt32 = 0x0001
    package static let extButtonLeftPaddle1: UInt32 = 0x0002
    package static let extButtonRightPaddle2: UInt32 = 0x0004
    package static let extButtonLeftPaddle2: UInt32 = 0x0008
    package static let extButtonMisc1: UInt32 = 0x0010
    package static let extButtonLeftPadClick: UInt32 = 0x0020
    package static let extButtonRightPadClick: UInt32 = 0x0040
    package static let extButtonLeftTriggerClick: UInt32 = 0x0080
    package static let extButtonRightTriggerClick: UInt32 = 0x0100
    package static let extButtonLeftStickTouch: UInt32 = 0x0200
    package static let extButtonRightStickTouch: UInt32 = 0x0400
    package static let extButtonLeftGripTouch: UInt32 = 0x0800
    package static let extButtonRightGripTouch: UInt32 = 0x1000
    /// The bits above are the word; a sender writes the rest as 0.
    package static let extButtonsKnownMask: UInt32 = 0x1FFF

    // MARK: - Controller types (catalog ids / descriptor `type`)

    package static let controllerTypeXbox: UInt8 = 0
    package static let controllerTypePlayStation: UInt8 = 1
    package static let controllerTypeDualSense: UInt8 = 2
    package static let controllerTypeSwitchPro: UInt8 = 3
    /// Version 4: the DualSense with the four paddles the extended-buttons
    /// word carries. Listed last by the catalog and never a client's default.
    package static let controllerTypeDualSenseEdge: UInt8 = 4

    /// A session carries at most 16 controller slots (also the enriched-ack
    /// bitmap breadth).
    package static let maxControllersPerConnection = 16

    // MARK: - Battery wire constants

    /// `level` byte meaning "percentage unknown" (status may still be known).
    package static let batteryLevelUnknown: UInt8 = 0xFF

    // MARK: - 401 machine-readable causes (contract §Error model)

    /// Either code is TERMINAL: drop the key, surface "re-pair needed", stop
    /// retrying. Carried in the 401 body `{"error":"unauthorized","code":...}`.
    package static let authCodeNotPaired = "NOT_PAIRED"
    package static let authCodeBadProof = "BAD_PROOF"
    /// 403 error code from `/api/screen` routes when the session lacks the `screen` grant.
    package static let authCodeScreenNotGranted = "SCREEN_NOT_GRANTED"
    /// Structured `/api/screen` error strings (protocol constants, never localized).
    package static let screenErrorUnknownApp = "unknownApp"
    package static let screenErrorUnknownTarget = "unknownTarget"
    package static let screenErrorNothingPlayable = "nothingPlayable"
    /// Structured Protocol 8 `/api/screen/streams*` error codes.
    package static let v8ErrorTakeoverRequiresAdmin = "TAKEOVER_REQUIRES_ADMIN"
    package static let v8ErrorUnknownDisplay = "UNKNOWN_DISPLAY"
    package static let v8ErrorUnknownApp = "UNKNOWN_APP"
    package static let v8ErrorUnknownTarget = "UNKNOWN_TARGET"
    package static let v8ErrorVirtualDisplayLimitReached = "VIRTUAL_DISPLAY_LIMIT_REACHED"
    package static let v8ErrorNothingPlayable = "NOTHING_PLAYABLE"
    package static let v8ErrorEncoderCapacityExhausted = "ENCODER_CAPACITY_EXHAUSTED"
    package static let v8ErrorVirtualDisplayDriverUnavailable = "VIRTUAL_DISPLAY_DRIVER_UNAVAILABLE"
    /// Pairing error string returned on HTTP 429 when a PIN is burned.
    package static let pairErrorPinBurned = "pinBurned"

    // MARK: - Host-feature deny reasons (protocol constants, never localized)

    package static let hostDenyNotSupported = "notSupported"
    package static let hostDenyDisabledByHost = "disabledByHost"
    package static let hostDenyBackendUnavailable = "backendUnavailable"
    package static let hostDenyDenied = "denied"

    /// Fixed POSIX locale for wire, hex, PIN and JSON formatting so regional
    /// numeral or decimal conventions never corrupt protocol text.
    package static let posixLocale = Locale(identifier: "en_US_POSIX")
}

/// Battery status byte on the wire — must match `satellite/src/core/types.h`
/// (`BATTERY_STATUS_*`). Values are stable across platforms.
package enum BatteryStatus: UInt8 {
    case unknown = 0
    case discharging = 1
    case charging = 2
    case full = 3
    case wired = 4
}

/// Per-controller apply outcome from the session PUT / per-controller PUT
/// response. The wire form is the lowercase string (protocol constant, never
/// localized); the numeric code mirrors satellite `APPLY_*` so error mappings
/// stay re-keyable onto strings.
package enum ApplyResult: UInt8 {
    case ok = 0
    case noSlots = 1
    case pluginFailed = 2
    case replugFailed = 3
    case backendUnavailable = 4
    case invalidType = 5
    case invalidIndex = 6
    /// An unrecognised string a newer server invented — treated as not-live
    /// rather than guessing success/failure.
    case unknown = 0xFF

    /// The wire string for this result (`"ok"`, `"noSlots"`, …).
    package var wireName: String {
        switch self {
        case .ok: "ok"
        case .noSlots: "noSlots"
        case .pluginFailed: "pluginFailed"
        case .replugFailed: "replugFailed"
        case .backendUnavailable: "backendUnavailable"
        case .invalidType: "invalidType"
        case .invalidIndex: "invalidIndex"
        case .unknown: "unknown"
        }
    }

    /// Parse a wire apply-result string. Unrecognised strings map to
    /// `.unknown` — the caller treats the slot as not-live.
    package init(wireName: String) {
        switch wireName {
        case "ok": self = .ok
        case "noSlots": self = .noSlots
        case "pluginFailed": self = .pluginFailed
        case "replugFailed": self = .replugFailed
        case "backendUnavailable": self = .backendUnavailable
        case "invalidType": self = .invalidType
        case "invalidIndex": self = .invalidIndex
        default: self = .unknown
        }
    }

    /// A slot is LIVE (streams keep flowing) when the descriptor applied OK,
    /// or when a replug failed: the previous pad is left untouched and
    /// `appliedType` reports the type still in force. Every other code means
    /// the slot is not plugged.
    package var slotIsLive: Bool {
        self == .ok || self == .replugFailed
    }
}

/// Touchpad routing modes (descriptor `touchpadMode`; wire form is the string).
package enum TouchpadMode: UInt8 {
    case ds4 = 0
    case mouse = 1
    case off = 2

    /// The wire string (`"ds4"` / `"mouse"` / `"off"`).
    package var wireName: String {
        switch self {
        case .ds4: "ds4"
        case .mouse: "mouse"
        case .off: "off"
        }
    }

    /// Parse a wire mode string; unknown → `.off` (the server's default too).
    package init(wireName: String) {
        switch wireName {
        case "ds4": self = .ds4
        case "mouse": self = .mouse
        default: self = .off
        }
    }
}
