// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// Thread-local cache of ICU `DateFormatter` and `RelativeDateTimeFormatter`
/// instances keyed by `(kind, locale, timeZone)` for sites where `FormatStyle`
/// cannot preserve locale leading-zero parity (`mediumTime`) or deterministic
/// injected-`now` relative formatting (`relativeNamed` / `relativeFull`).
package enum CachedFormatters {
    package static func mediumTime(locale: Locale, timeZone: TimeZone) -> DateFormatter {
        let key = "dish.fmt.time.\(locale.identifier).\(timeZone.identifier)"
        if let existing = Thread.current.threadDictionary[key] as? DateFormatter {
            return existing
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        Thread.current.threadDictionary[key] = formatter
        return formatter
    }

    package static func relativeNamed(locale: Locale) -> RelativeDateTimeFormatter {
        let key = "dish.fmt.rel.\(locale.identifier)"
        if let existing = Thread.current.threadDictionary[key] as? RelativeDateTimeFormatter {
            return existing
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        Thread.current.threadDictionary[key] = formatter
        return formatter
    }

    package static func relativeFull(locale: Locale) -> RelativeDateTimeFormatter {
        let key = "dish.fmt.rel.full.\(locale.identifier)"
        if let existing = Thread.current.threadDictionary[key] as? RelativeDateTimeFormatter {
            return existing
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        Thread.current.threadDictionary[key] = formatter
        return formatter
    }
}
