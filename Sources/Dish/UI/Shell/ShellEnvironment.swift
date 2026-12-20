// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import SwiftUI

extension EnvironmentValues {
    @Entry var settingsURL: URL?

    @Entry var appVersion = ""

    @Entry var thirdPartyNotice: ThirdPartyNoticeStore?

    @Entry var windowFacts = WindowFacts.phone

    @Entry var cardZoomNamespace: Namespace.ID?
}
