// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore

/// The draft `EditBindingPage` shows: the PC, the pad type the PC is to see,
/// and the type picked over a Moonlight host's own (M-2, D-5, D-82, D-88).
package struct BindingDraftSeed: Equatable {
    package let destinationId: String?
    package let emulateAs: EmulatedPad
    package let hostEmulateType: Int?

    package init(destinationId: String?, emulateAs: EmulatedPad, hostEmulateType: Int?) {
        self.destinationId = destinationId
        self.emulateAs = emulateAs
        self.hostEmulateType = hostEmulateType
    }
}

/// What a controller's binding draft is decided from: its own row, the
/// paired PCs, and the pad type remembered for it on each PC.
struct BindingDraftFacts {
    let slotId: String
    let controller: ControllerFact?
    let paired: [ConnectionFact]
    let remembered: [String: EmulatedPad]

    /// The draft the page opens with: on the PC it was opened for when that
    /// one can take the pad, else on the PC the pad is bound to, else on the
    /// one PC that can be meant.
    func opening(preselecting preselectedPcId: String?) -> BindingDraftSeed {
        let ownType = controller?.emulateAs ?? InputKind.onScreen.defaultEmulation
        if let preselectedPcId, selectable.contains(where: { $0.id == preselectedPcId }) {
            return draft(on: preselectedPcId, keeping: ownType)
        }
        if let current = controller?.destination?.id {
            return BindingDraftSeed(destinationId: current, emulateAs: ownType, hostEmulateType: hostOverride)
        }
        guard let onlyCandidate else {
            return BindingDraftSeed(destinationId: nil, emulateAs: ownType, hostEmulateType: nil)
        }
        return draft(on: onlyCandidate, keeping: ownType)
    }

    /// The draft on `pcId`: the pad type remembered there, else the one
    /// drafted so far, and the host's override on the PC that has it.
    func draft(on pcId: String, keeping emulateAs: EmulatedPad) -> BindingDraftSeed {
        BindingDraftSeed(
            destinationId: pcId,
            emulateAs: remembered[pcId] ?? emulateAs,
            hostEmulateType: controller?.destination?.id == pcId ? hostOverride : nil
        )
    }

    private var hostOverride: Int? {
        controller?.hostEmulation.flatMap { $0.isOverride ? $0.type : nil }
    }

    /// The paired PCs that can take the pad: its own, and any with room.
    private var selectable: [ConnectionFact] {
        paired.filter { pc in
            guard pc.state != .needsPairing else { return false }
            return pc.boundControllerIds.contains(slotId) || pc.boundControllerIds.count + pc.otherSlots < pc.maxControllers
        }
    }

    /// The only PC that answers, or the only PC there is while none does.
    private var onlyCandidate: String? {
        let ready = selectable.filter { pc in
            switch pc.state {
            case .online, .unsteady: true
            case .connecting, .offline, .needsPairing: false
            }
        }
        let candidates = ready.isEmpty ? selectable : ready
        return candidates.count == 1 ? candidates.first?.id : nil
    }
}
