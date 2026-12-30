// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import Foundation

/// A pad as a PC can be told of it: what it carries and the pad it is by
/// default.
struct BindablePad {
    let capabilities: ControllerCapabilities
    let family: EmulatedPad
}

/// What a cancelled apply puts back: the pad's binding, its picked type,
/// what the target PC remembered for it and its Moonlight type, as they were
/// before the apply began.
struct ApplyRollback {
    let slotId: String
    let targetConnectionId: String
    let priorConnectionId: String?
    let priorPickedType: EmulatedPad?
    let priorTargetRememberedEmulation: EmulatedPad?
    let priorMoonlightType: Int?

    @MainActor
    static func capture(slotId: String, targetConnectionId: String, pads: ControllerStack, hub: ConnectionHub) -> ApplyRollback {
        ApplyRollback(
            slotId: slotId,
            targetConnectionId: targetConnectionId,
            priorConnectionId: hub.bindings[slotId],
            priorPickedType: pads.types.typeFor(slotId),
            priorTargetRememberedEmulation: pads.perPcEmulation.remembered(slotId: slotId, connectionId: targetConnectionId),
            priorMoonlightType: hub.hostEmulation(slotId: slotId)?.type
        )
    }

    /// Puts everything back; `pad` is the pad as it is now, nil when it has gone.
    @MainActor
    func restore(pads: ControllerStack, hub: ConnectionHub, pad: BindablePad?) {
        if let priorPickedType {
            pads.types.setType(priorPickedType, for: slotId)
        } else {
            pads.types.clear(slotId)
        }
        if let priorTargetRememberedEmulation {
            pads.perPcEmulation.remember(priorTargetRememberedEmulation, slotId: slotId, connectionId: targetConnectionId)
        } else {
            pads.perPcEmulation.forget(slotId: slotId, connectionId: targetConnectionId)
        }
        guard let priorConnectionId else {
            hub.unbind(slotId: slotId)
            return
        }
        if priorConnectionId != targetConnectionId {
            hub.unbind(slotId: slotId)
        }
        guard let pad else { return }
        let restored = hub.bind(
            slotId: slotId,
            connectionId: priorConnectionId,
            capabilities: pad.capabilities,
            emulateAs: priorPickedType ?? pad.family,
            pick: priorPickedType
        )
        if restored, ConnectionHub.isMoonlight(priorConnectionId) {
            hub.setMoonlightEmulatedType(slotId: slotId, priorMoonlightType)
        }
    }
}
