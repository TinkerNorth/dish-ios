// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// One pad a satellite session carries: the controller index it holds there
/// for as long as it stays bound, what it is emulated as, what it has, and
/// whether the satellite confirmed it plugged.
struct SatelliteSlot: Equatable {
    let controllerIndex: Int
    var controllerType: Int
    var capabilities: ControllerCapabilities
    /// The pick the catalog type is resolved from.
    var emulateAs: EmulatedPad
    /// The catalog's word on the type: whether it offers the pad render.
    var typeOffersDs4 = true
    /// The satellite confirmed the slot plugged. The desire can exist before
    /// the bitmap bit does, and that gap is not drift.
    var applied = false
    /// What the satellite last answered for the slot; nil until it answered.
    var lastApply: SlotApply?
}

/// One apply answer for a slot: the type the host says is in force, the
/// backend it put the pad on, and its result word.
struct SlotApply: Equatable {
    let appliedType: Int
    let backend: String?
    let result: String
}

/// A satellite connection's pads, keyed by slot id, up to `maxControllers`
/// (dynamically reported by the satellite, up to 16). A pad's descriptor reads
/// the switches in force for it. Pure state: the connection converges whatever
/// an edit changed.
struct SatelliteSlotTable: Equatable {
    private(set) var slots: [String: SatelliteSlot] = [:]
    /// Dynamic capacity reported by the satellite (`maxControllers`, up to 16).
    var maxControllers = ProtocolConstants.maxControllersPerConnection
    /// How many times the satellite confirmed each slot plugged, this session
    /// or an earlier one; kept across a detach, so a count never rewinds.
    private(set) var applyCounts: [String: Int] = [:]
    /// The switches for a pad with none of its own.
    var connectionFlags = ForwardingFlags()
    /// Each bound pad's switches, the global ones folded with its own.
    var slotFlags: [String: ForwardingFlags] = [:]
    /// The satellite's word on mouse control, from its probe.
    var hostMouseControl = false

    /// The bound slots in index order.
    var boundSlotIds: [String] {
        slots.sorted { $0.value.controllerIndex < $1.value.controllerIndex }.map(\.key)
    }

    var hasRoom: Bool {
        SatelliteSlots.lowestFreeIndex(taken: takenIndices, maxSlots: maxControllers) != nil
    }

    private var takenIndices: Set<Int> {
        Set(slots.values.map(\.controllerIndex))
    }

    func controllerIndex(of slotId: String) -> Int? {
        slots[slotId]?.controllerIndex
    }

    func slotId(at index: Int) -> String? {
        slots.first { $0.value.controllerIndex == index }?.key
    }

    func applyCount(of slotId: String) -> Int {
        applyCounts[slotId] ?? 0
    }

    func isApplied(_ slotId: String) -> Bool {
        slots[slotId]?.applied ?? false
    }

    // MARK: - Edits

    /// A bound slot keeps its index and takes the new facts; a new one takes
    /// the lowest free index within `maxControllers`. Nil when full.
    @discardableResult
    mutating func attach(_ slotId: String, controllerType: Int, capabilities: ControllerCapabilities, emulateAs: EmulatedPad) -> Int? {
        guard let bound = slots[slotId] else {
            guard let index = SatelliteSlots.lowestFreeIndex(taken: takenIndices, maxSlots: maxControllers) else { return nil }
            slots[slotId] = SatelliteSlot(
                controllerIndex: index,
                controllerType: controllerType,
                capabilities: capabilities,
                emulateAs: emulateAs
            )
            return index
        }
        var refreshed = bound
        refreshed.controllerType = controllerType
        refreshed.capabilities = capabilities
        refreshed.emulateAs = emulateAs
        slots[slotId] = refreshed
        return bound.controllerIndex
    }

    /// The index the slot held, now free; nil when it was not bound.
    @discardableResult
    mutating func detach(_ slotId: String) -> Int? {
        slots.removeValue(forKey: slotId)?.controllerIndex
    }

    mutating func setControllerType(_ type: Int, for slotId: String) {
        slots[slotId]?.controllerType = type
    }

    mutating func setEmulateAs(_ pad: EmulatedPad, for slotId: String) {
        slots[slotId]?.emulateAs = pad
    }

    mutating func setCapabilities(_ capabilities: ControllerCapabilities, for slotId: String) {
        slots[slotId]?.capabilities = capabilities
    }

    mutating func setTypeOffersDs4(_ offers: Bool, for slotId: String) {
        slots[slotId]?.typeOffersDs4 = offers
    }

    /// False, and nothing counted, for a slot that is not bound.
    @discardableResult
    mutating func markApplied(_ slotId: String) -> Bool {
        guard slots[slotId] != nil else { return false }
        slots[slotId]?.applied = true
        applyCounts[slotId, default: 0] += 1
        return true
    }

    /// The satellite's answer for a bound slot, whatever it was.
    mutating func recordApply(_ apply: SlotApply, for slotId: String) {
        slots[slotId]?.lastApply = apply
    }

    /// The session ended: nothing is plugged on the satellite's side.
    mutating func clearApplied() {
        for slotId in slots.keys {
            slots[slotId]?.applied = false
        }
    }

    // MARK: - What the wire is told

    func flags(for slotId: String) -> ForwardingFlags {
        slotFlags[slotId] ?? connectionFlags
    }

    /// The slot as one descriptor: the caps and the touchpad mode say what
    /// the pad has and the user allows.
    func descriptor(for slotId: String) -> ControllerDescriptor? {
        guard let slot = slots[slotId] else { return nil }
        let flags = flags(for: slotId)
        var descriptor = ControllerDescriptor()
        descriptor.ctrlIdx = slot.controllerIndex
        descriptor.type = UInt8(truncatingIfNeeded: slot.controllerType)
        descriptor.caps = descriptorCaps(slot.capabilities, flags)
        descriptor.touchpadMode = descriptorTouchpadMode(
            slot.capabilities,
            flags,
            typeOffersDs4: slot.typeOffersDs4,
            hostMouseControl: hostMouseControl
        )
        return descriptor
    }

    /// Whether any slot asks the host for the mouse.
    var wantsMouseControl: Bool {
        descriptors.contains { $0.touchpadMode == .mouse }
    }

    /// The catalog's word on the slot's type; a slot not bound offers it.
    func typeOffersDs4(for slotId: String) -> Bool {
        slots[slotId]?.typeOffersDs4 ?? true
    }

    /// The whole desired controller set for a session PUT, in index order;
    /// empty for a valid zero-controller session.
    var descriptors: [ControllerDescriptor] {
        boundSlotIds.compactMap(descriptor(for:))
    }

    func descriptorsByIndex() -> [Int: ControllerDescriptor] {
        Dictionary(uniqueKeysWithValues: descriptors.map { ($0.ctrlIdx, $0) })
    }

    func desiredSlots() -> [DesiredSlot] {
        descriptors.map { DesiredSlot(ctrlIdx: UInt8(truncatingIfNeeded: $0.ctrlIdx), type: $0.type) }
    }

    /// What the satellite confirmed, the belief the ack's bitmap is checked against.
    func appliedSlots() -> [DesiredSlot] {
        desiredSlots().filter { slotId(at: Int($0.ctrlIdx)).map(isApplied) ?? false }
    }

    /// The indices of the slots the satellite has not confirmed.
    var unappliedIndices: Set<Int> {
        Set(slots.values.filter { !$0.applied }.map(\.controllerIndex))
    }
}

/// The indices whose descriptor appeared, went or changed between two readings.
func changedIndices(_ before: [Int: ControllerDescriptor], _ after: [Int: ControllerDescriptor]) -> Set<Int> {
    Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
}
