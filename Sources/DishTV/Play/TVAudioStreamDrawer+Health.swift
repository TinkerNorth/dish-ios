// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishCore
import DishEngine
import DishSharedUI
import SwiftUI

/// Isolated 2 Hz live audio health readout & captured-channel mismatch banner
/// for `TVAudioStreamDrawer` (`D-105`, `D-110`).
struct TVAudioHealthLeaf: View {
    let pcId: String
    let facts: AudioStreamFacts
    let requestedAudio: StreamAudioPreset

    @Environment(PlaySessionStore.self) private var playStore
    private let words = L10n.app

    var body: some View {
        let state = tvAudioHealthState(
            facts: facts,
            health: playStore.audioStreamHealth(for: pcId),
            requestedAudio: requestedAudio,
            words: words
        )
        VStack(alignment: .leading, spacing: DishSpace.s2) {
            if let mismatch = state.mismatchText {
                Text(mismatch)
                    .font(DishFont.caption)
                    .foregroundStyle(DishTheme.warning)
                    .padding(.bottom, DishSpace.s2)
            }
            ForEach(state.rows) { row in
                HStack(spacing: DishSpace.s3) {
                    Text(row.label)
                        .font(DishFont.caption)
                        .foregroundStyle(DishTheme.muted)
                    Spacer(minLength: DishSpace.s2)
                    Text(row.value)
                        .font(DishFont.monoDetail)
                        .monospacedDigit()
                        .foregroundStyle(row.color)
                        .lineLimit(1)
                }
            }
        }
    }
}
