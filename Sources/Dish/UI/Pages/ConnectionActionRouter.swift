// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishEngine
import DishSharedUI
import SwiftUI

/// Both PC inventories use the same actions and retain their own navigation stack.
@MainActor
struct ConnectionActionRouter {
    let model: AppModel
    let navigation: NavigationStore
    let open: (Page) -> Void
    let openURL: OpenURLAction

    func perform(_ action: ConnectionRowAction) {
        switch action {
        case let .open(id): open(.pcDetail(id: id))
        case let .pair(serverId): navigation.send(.openSheet(.pair(serverId: serverId)))
        case let .connect(id): model.connect(id)
        case let .reconnect(id): model.reconnect(id)
        case let .cancel(id): model.disconnect(id)
        case let .disconnect(id): model.disconnect(id)
        case let .forget(id): model.forget(id)
        case let .openMouse(id):
            model.openMouse(for: id)
            navigation.send(.openPlay(.mouse))
        case .updateDish:
            if let url = DishLinks.website {
                openURL(url)
            }
        }
    }
}
