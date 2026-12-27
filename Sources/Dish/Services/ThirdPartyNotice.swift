// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import DishSharedUI
import Foundation

/// The bundled copy of `THIRD_PARTY.md`, nil when the build left it out.
/// The scene reads it lazily when the Licenses page opens; no view reads a bundle.
func thirdPartyNotice(in bundle: Bundle) -> String? {
    guard let url = bundle.url(forResource: "THIRD_PARTY", withExtension: "md") else { return nil }
    return try? String(contentsOf: url, encoding: .utf8)
}

/// Lazy, cached reader and Markdown parser for `THIRD_PARTY.md` so cold startup
/// performs zero disk I/O or Markdown parsing and `LicensesPage` parses blocks once.
@MainActor
final class ThirdPartyNoticeStore {
    private let loader: () -> String?
    private var cachedState: LicensesPageState?
    private var cachedVersion: String?
    private var cachedLocale: Locale?

    init(loader: @escaping () -> String?) {
        self.loader = loader
    }

    func state(appVersion: String, words: L10n = .app) -> LicensesPageState {
        let locale = words.catalog.locale
        if let cachedState, cachedVersion == appVersion, cachedLocale == locale {
            return cachedState
        }
        let built = licensesPageState(notice: loader(), appVersion: appVersion, words: words)
        cachedState = built
        cachedVersion = appVersion
        cachedLocale = locale
        return built
    }
}

@MainActor
func resolveLicensesPageState(store: ThirdPartyNoticeStore?, appVersion: String, words: L10n = .app) -> LicensesPageState {
    if let store {
        return store.state(appVersion: appVersion, words: words)
    }
    return licensesPageState(notice: nil, appVersion: appVersion, words: words)
}
