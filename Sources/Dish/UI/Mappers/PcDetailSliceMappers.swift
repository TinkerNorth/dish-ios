// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import Foundation

/// Narrow slice overload for `PcDetailPage` consuming `HomePlayCardsFacts`,
/// `PcPowerFacts`, and `PcStreamSettingsFacts` so the page never subscribes to
/// overlay stack or active picture churn (`IOS-B3`, V14/V15).
func pcDetailPageState(
    paired: [ConnectionFact],
    now: Date,
    controllers: [ControllerFact],
    homeCards: HomePlayCardsFacts,
    activePairing: OpenPairing? = nil,
    deviceName: String = "",
    power: PcPowerFacts = PcPowerFacts(),
    streamSettings: PcStreamSettingsFacts = PcStreamSettingsFacts(),
    id: String,
    words: L10n = .app
) -> PcDetailPageState {
    pcDetailPageState(
        paired: paired,
        now: now,
        controllers: controllers,
        screen: ScreenPlayFacts(pcs: homeCards.pcs, moonlightAppsByPc: homeCards.moonlightAppsByPc),
        activePairing: activePairing,
        deviceName: deviceName,
        hasLearnedMac: power.hasLearnedMac,
        waking: power.isWaking,
        hasDualProtocolPeer: power.hasDualProtocolPeer,
        quickSettings: streamSettings.current,
        sparseQuickSettings: streamSettings.sparse,
        inheritedQuickSettings: streamSettings.inherited,
        displayMetrics: streamSettings.display,
        capabilityGate: streamSettings.capabilityGate,
        id: id,
        words: words
    )
}
