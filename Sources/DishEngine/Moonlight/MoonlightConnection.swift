// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.
//
// One Moonlight host as the dish holds it, the sibling of WifiConnection:
// the session's lifecycle as the pure reducer's state, the pads the
// bindings put on it, and the live session with its clocks. The manager
// owns pairing and launch and runs the reducer's effects; this owns the
// pads and the hot path. ONE SESSION PER HOST, reference counted by the
// bindings pointing at it: a Moonlight session carries up to four pads on
// one stream, so the first binding starts it, later bindings only announce
// their own pad, and the last unbind is what tears it down.

import DishCore
import Foundation
import Observation
import Synchronization

/// Four inline packed 64-bit `MoonlightRumbleMix` words owned by a Moonlight
/// host's serial `moonlightUdp` feedback path (zero per-slot class allocations).
final class MoonlightRumbleMixes: Sendable {
    private let mix0 = Atomic<Int64>(0)
    private let mix1 = Atomic<Int64>(0)
    private let mix2 = Atomic<Int64>(0)
    private let mix3 = Atomic<Int64>(0)

    func loadRelaxed(controller: Int) -> Int64 {
        switch controller {
        case 0: mix0.load(ordering: .relaxed)
        case 1: mix1.load(ordering: .relaxed)
        case 2: mix2.load(ordering: .relaxed)
        case 3: mix3.load(ordering: .relaxed)
        default: 0
        }
    }

    func storeRelaxed(_ value: Int64, controller: Int) {
        switch controller {
        case 0: mix0.store(value, ordering: .relaxed)
        case 1: mix1.store(value, ordering: .relaxed)
        case 2: mix2.store(value, ordering: .relaxed)
        case 3: mix3.store(value, ordering: .relaxed)
        default: break
        }
    }

    func resetAll() {
        mix0.store(0, ordering: .relaxed)
        mix1.store(0, ordering: .relaxed)
        mix2.store(0, ordering: .relaxed)
        mix3.store(0, ordering: .relaxed)
    }
}

private final class TelemetryTickState: Sendable {
    let count = Atomic<Int64>(0)
    let lastSentRtt = Atomic<Int>(-1)
}

/// The live session as the connection drives it: the control session in production.
protocol MoonlightLiveSession: MoonlightPadSending {
    var roundTripMs: Int64? { get }
    var linkReport: String { get }
    func tick()
    func stop()
    func stopAsync()
}

extension MoonlightLiveSession {
    func stopAsync() {
        stop()
    }
}

extension MoonlightControlSession: MoonlightLiveSession {}

/// Immutable reference box for lock-free handover of the feedback callback from
/// `@MainActor` to the host's single serial `moonlightUdp` transport queue.
private final class MoonlightFeedbackHandlerBox: Sendable {
    let handler: @Sendable (MoonlightEvent) -> Void

    init(_ handler: @escaping @Sendable (MoonlightEvent) -> Void) {
        self.handler = handler
    }
}

/// Immutable reference box for lock-free handover of `0x010E HDR_MODE` events
/// directly to the active `MoonlightMediaReceiver` on the transport queue.
private final class MoonlightHdrHandlerBox: Sendable {
    let handler: @Sendable (Bool, MoonlightHdrMetadata?) -> Void

    init(_ handler: @escaping @Sendable (Bool, MoonlightHdrMetadata?) -> Void) {
        self.handler = handler
    }
}

@MainActor
@Observable
final class MoonlightConnection: Identifiable {
    /// ENet's retransmits and pings, and the protocol's own keepalive, are
    /// paced from this clock.
    static let tickIntervalMs = 50
    /// Publish live ENet RTT into `telemetry` once per second (20 × 50 ms).
    private nonisolated static let telemetryTickStride = 20

    nonisolated let id: String
    private(set) var host: MoonlightHost
    private(set) var machine = MoonlightSessionMachineState()
    private(set) var pads: [MoonlightPadTable.Pad] = []
    /// The app the session settled on, so a later binding can say what it
    /// is joining instead of guessing from the remembered pick.
    private var activeApp = ActiveAppInfo()
    /// Isolated 1 Hz RTT telemetry observed exclusively by leaf latency views.
    @ObservationIgnored let telemetry = ConnectionTelemetry()
    /// The hot path, read on the controller threads.
    nonisolated let link: MoonlightPadLink
    /// Lock-free reference to the active `MoonlightControlSession` so RTP media
    /// receive can trigger ENet `0x0302 REQUEST_IDR` with zero `@MainActor` hop or locks.
    private nonisolated let idrSessionBox = WaitFreeBox<MoonlightControlSession>(nil, name: "moonlight.idrSession")
    /// Per-pad packed 64-bit `MoonlightRumbleMix` words owned by the host's
    /// serial `moonlightUdp` feedback path, zeroed on teardown and slot changes.
    nonisolated let rumbleMixes = MoonlightRumbleMixes()

    /// Rumble, trigger rumble and the lamp for the pad a host event names;
    /// handed from the main actor to the transport's single serial queue
    /// lock-free via `Mailbox` + `ReaderHeld`.
    private nonisolated let feedbackHandlerMail = Mailbox<MoonlightFeedbackHandlerBox>()
    private nonisolated let feedbackHandlerHeld = ReaderHeld<MoonlightFeedbackHandlerBox>()
    private nonisolated let hdrHandlerMail = Mailbox<MoonlightHdrHandlerBox>()
    private nonisolated let hdrHandlerHeld = ReaderHeld<MoonlightHdrHandlerBox>()
    @ObservationIgnored private var runtime = RuntimeState()
    @ObservationIgnored private let tickQueue = ThreadRole.heartbeat.queue(label: "dish.moonlight.tick", qos: .userInteractive)

    private struct ActiveAppInfo: Equatable {
        var id: String?
        var name: String?
    }

    private struct RuntimeState {
        var effectsRunner: (([MoonlightSessionEffect]) -> Void)?
        var session: (any MoonlightLiveSession)?
        var pinger: MoonlightMediaPinger?
        var ticker: (any DispatchSourceTimer)?
    }

    init(id: String, host: MoonlightHost, link: MoonlightPadLink = MoonlightPadLink()) {
        self.id = id
        self.host = host
        self.link = link
    }

    var sessionAppId: String? {
        activeApp.id
    }

    var sessionAppName: String? {
        activeApp.name
    }

    var phase: MoonlightSessionPhase {
        machine.phase
    }

    var isStreaming: Bool {
        machine.phase == .streaming
    }

    /// A session being brought up or live: a converge waits or announces,
    /// never opens a second.
    var hasSession: Bool {
        !moonlightSessionNeedsStart(machine.phase)
    }

    var padCount: Int {
        link.count
    }

    var hasRoom: Bool {
        !link.isFull
    }

    var controlRoundTripMs: Int64? {
        runtime.session?.roundTripMs
    }

    func updateHost(_ host: MoonlightHost) {
        self.host = host
    }

    func setFeedbackHandler(_ handler: @escaping @Sendable (MoonlightEvent) -> Void) {
        feedbackHandlerMail.post(MoonlightFeedbackHandlerBox(handler))
    }

    func setHdrModeHandler(_ handler: (@Sendable (Bool, MoonlightHdrMetadata?) -> Void)?) {
        let box = MoonlightHdrHandlerBox(handler ?? { _, _ in })
        hdrHandlerMail.post(box)
    }

    nonisolated func requestIdrFrame() {
        idrSessionBox.withValue { $0?.sendIdrRequest() }
    }

    func setEffectsRunner(_ runner: @escaping ([MoonlightSessionEffect]) -> Void) {
        runtime.effectsRunner = runner
    }

    // MARK: - The lifecycle

    /// One step of the session's lifecycle; the effects are the manager's to
    /// run. The reducer ignores a stray late completion, so a phase is never
    /// corrupted by one.
    func apply(_ event: MoonlightSessionEvent) -> [MoonlightSessionEffect] {
        let reduction = reduceMoonlightSession(machine, event)
        guard let next = reduction.next else { return [] }
        machine = next
        return reduction.effects
    }

    /// The `startStreaming` effect: the connected session adopted, every
    /// pad announced on it at rest, its clocks ticking, the media pings
    /// running on.
    func adopt(session: any MoonlightLiveSession, pinger: MoonlightMediaPinger?, appId: String?, appName: String?) {
        runtime.session = session
        runtime.pinger = pinger
        activeApp = ActiveAppInfo(id: appId, name: appName)
        idrSessionBox.store(session as? MoonlightControlSession)
        link.install(session)
        startTicking(session)
    }

    /// The `sendTermination` effect: the session is told it is ending (non-blocking on `@MainActor`).
    func sendTermination() {
        runtime.session?.stopAsync()
    }

    /// The `teardown` effect: the clocks and the pings stopped, the session
    /// stopped asynchronously and forgotten, the host-side pad state forgotten.
    /// The pads stay claimed by their bindings.
    func teardown() {
        runtime.ticker?.cancel()
        runtime.ticker = nil
        runtime.pinger?.stop()
        runtime.pinger = nil
        runtime.session?.stopAsync()
        runtime.session = nil
        idrSessionBox.store(nil)
        link.clear()
        resetAllRumbleMixes()
        telemetry.update(nil)
    }

    // MARK: - Pads

    func acquirePad(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        let hadPad = link.pad(for: slotId) != nil
        let pad = link.acquire(slotId, as: wanted)
        if let pad, !hadPad {
            resetRumbleMix(controller: pad.number)
        }
        pads = link.pads
        return pad
    }

    /// Drop the slot's pad and report how many remain.
    func releasePad(_ slotId: String) -> Int {
        let releasedNumber = link.pad(for: slotId)?.number
        let remaining = link.release(slotId)
        if let releasedNumber {
            resetRumbleMix(controller: releasedNumber)
        }
        pads = link.pads
        return remaining
    }

    func reannouncePad(_ slotId: String, as wanted: MoonlightAnnouncedPad) -> MoonlightPadTable.Pad? {
        let pad = link.reannounce(slotId, as: wanted)
        if let pad {
            resetRumbleMix(controller: pad.number)
        }
        pads = link.pads
        return pad
    }

    func resetAllRumbleMixes() {
        rumbleMixes.resetAll()
    }

    private func resetRumbleMix(controller: UInt8) {
        rumbleMixes.storeRelaxed(0, controller: Int(controller))
    }

    func pad(for slotId: String) -> MoonlightPadTable.Pad? {
        link.pad(for: slotId)
    }

    // MARK: - From the link's queues

    /// What the host says on the control stream, on the transport's queue:
    /// a motion request is the link's, a termination the lifecycle's, the
    /// rest is feedback for a pad.
    nonisolated func receive(_ event: MoonlightEvent) {
        switch event {
        case let .motionRequest(controller, rateHz, type):
            link.onMotionRequest(controller: controller, rateHz: rateHz, type: type)
        case .termination:
            Task { @MainActor in self.linkEvent(.hostTerminated) }
        case let .hdrMode(enabled, metadata):
            if let freshHdr = hdrHandlerMail.take() {
                hdrHandlerHeld.replace(with: freshHdr)
            }
            hdrHandlerHeld.current?.handler(enabled, metadata)
        case .rumble, .rumbleTriggers, .rgbLed, .adaptiveTriggers, .playerLeds:
            if let fresh = feedbackHandlerMail.take() {
                feedbackHandlerHeld.replace(with: fresh)
            }
            feedbackHandlerHeld.current?.handler(event)
        case .unknown:
            break
        }
    }

    /// The link died: a drop under a live session, which the host usually
    /// lets resume; a refusal while it was coming up.
    nonisolated func linkClosed() {
        Task { @MainActor in self.linkEvent(.controlLost) }
    }

    private func linkEvent(_ event: MoonlightSessionEvent) {
        let effects = apply(event)
        if !effects.isEmpty {
            runtime.effectsRunner?(effects)
        }
    }

    private func startTicking(_ session: any MoonlightLiveSession) {
        runtime.ticker?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: tickQueue)
        timer.schedule(
            deadline: .now() + .milliseconds(Self.tickIntervalMs),
            repeating: .milliseconds(Self.tickIntervalMs),
            leeway: .milliseconds(5)
        )
        timer.setEventHandler(handler: Self.ticking(session, owner: self))
        runtime.ticker = timer
        timer.resume()
    }

    /// The clock's handler, made outside the main actor: it runs on the tick
    /// queue, and a closure formed in an isolated method would assert the
    /// main actor there and trap. Mirrors ENet RTT into `telemetry` at 1 Hz.
    private nonisolated static func ticking(_ session: any MoonlightLiveSession, owner: MoonlightConnection) -> @Sendable () -> Void {
        let state = TelemetryTickState()
        return { [weak owner] in
            session.tick()
            let count = state.count.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
            guard count % Int64(Self.telemetryTickStride) == 0 else { return }
            let rtt = session.roundTripMs.map(Int.init) ?? -1
            guard state.lastSentRtt.load(ordering: .acquiring) != rtt else { return }
            state.lastSentRtt.store(rtt, ordering: .releasing)
            let oneWayMs: Double? = rtt >= 0 ? (Double(rtt) / 2.0 * 10).rounded() / 10 : nil
            Task { @MainActor [weak owner] in
                owner?.telemetry.update(oneWayMs)
            }
        }
    }
}
