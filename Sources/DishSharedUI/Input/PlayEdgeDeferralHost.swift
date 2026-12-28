// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#if !os(tvOS)
import SwiftUI
import UIKit

/// UIKit child view controller that enforces `preferredScreenEdgesDeferringSystemGestures = [.all]`
/// and `prefersHomeIndicatorAutoHidden = true` for the full-screen Play surface (`D-108`),
/// preventing accidental Control Center / Home Indicator swipes during thumbstick & edge play.
package struct PlayEdgeDeferralHost: UIViewControllerRepresentable {
    package init() {}

    package func makeUIViewController(context: Context) -> PlayEdgeDeferralController {
        PlayEdgeDeferralController()
    }

    package func updateUIViewController(_ controller: PlayEdgeDeferralController, context: Context) {
        controller.refreshEdgeDeferral()
    }
}

@MainActor
package final class PlayEdgeDeferralController: UIViewController {
    package override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        .all
    }

    package override var prefersHomeIndicatorAutoHidden: Bool {
        true
    }

    package override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    package override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refreshEdgeDeferral()
    }

    func refreshEdgeDeferral() {
        setNeedsUpdateOfScreenEdgesDeferringSystemGestures()
        setNeedsUpdateOfHomeIndicatorAutoHidden()
    }
}
#endif
