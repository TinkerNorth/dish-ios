// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

import Foundation

/// D-103 (3-tier stream settings & live mid-stream controls) and D-104 (offline
/// rich game library & box-art metadata) localized vocabulary.
package extension L10n {

    var gameSettingsTitle: String {
        catalog.text("Game settings")
    }

    var defaultBadge: String {
        catalog.text("Default")
    }

    var customBadge: String {
        catalog.text("Custom")
    }

    var resetToDefault: String {
        catalog.text("Reset to default")
    }

    var nativeResolution: String {
        catalog.text("Native")
    }

    var onHdr10: String {
        catalog.text("On (HDR10)")
    }

    var offSdr: String {
        catalog.text("Off (SDR)")
    }

    var colorLabel: String {
        catalog.text("Color")
    }

    var displayStrategyLabel: String {
        catalog.text("Display strategy")
    }

    var sessionModeLabel: String {
        catalog.text("Session mode")
    }

    var framePacingLabel: String {
        catalog.text("Frame pacing")
    }

    var lowestLatency: String {
        catalog.text("Lowest latency")
    }

    var balanced: String {
        catalog.text("Balanced")
    }

    var smooth: String {
        catalog.text("Smooth")
    }

    var soundFormatLabel: String {
        catalog.text("Sound format")
    }

    var gameOption: String {
        catalog.text("Game")
    }

    var applyingStatus: String {
        catalog.text("Applying…")
    }

    var switchingStatus: String {
        catalog.text("Switching…")
    }

    var thisSessionScope: String {
        catalog.text("This session")
    }

    var saveForThisGame: String {
        catalog.text("Save for this game")
    }

    var saveForThisPc: String {
        catalog.text("Save for this PC")
    }

    var appliesOnNextLaunch: String {
        catalog.text("Applies on next launch.")
    }

    var restartStreamToApply: String {
        catalog.text("Restart stream to apply.")
    }

    var notSupportedOnThisPc: String {
        catalog.text("Not supported on this PC")
    }

    func autoWithResolved(_ summary: String) -> String {
        catalog.format("Auto (%@)", summary)
    }

    func defaultWithInherited(_ value: String) -> String {
        catalog.format("Default (%@)", value)
    }

    var libraryTitle: String {
        catalog.text("Library")
    }

    var searchLibraryPlaceholder: String {
        catalog.text("Search library")
    }

    var scanningLibraryStatus: String {
        catalog.text("Scanning library…")
    }

    var refreshLibraryAction: String {
        catalog.text("Refresh library")
    }

    var filterAll: String {
        catalog.text("All")
    }

    var filterInstalled: String {
        catalog.text("Installed")
    }

    var filterCustomSettings: String {
        catalog.text("Custom settings")
    }

    var sortLabel: String {
        catalog.text("Sort")
    }

    var sortRecentlyPlayed: String {
        catalog.text("Recently played")
    }

    var sortMostPlayed: String {
        catalog.text("Most played")
    }

    var sortNameAscending: String {
        catalog.text("Name (A to Z)")
    }

    var lastPlayedLabel: String {
        catalog.text("Last played")
    }

    var playtimeLabel: String {
        catalog.text("Playtime")
    }

    var releaseYearLabel: String {
        catalog.text("Release year")
    }

    var genresLabel: String {
        catalog.text("Genres")
    }

    var sourceLabel: String {
        catalog.text("Source")
    }

    var installSizeLabel: String {
        catalog.text("Install size")
    }

    var noMatchingApps: String {
        catalog.text("No matching apps")
    }

    var clearFiltersAction: String {
        catalog.text("Clear filters")
    }

    var detailsAndSettingsAction: String {
        catalog.text("Details and settings")
    }

    func appsCount(_ count: Int) -> String {
        catalog.format("%lld apps", count)
    }

    func hoursCount(_ count: Int) -> String {
        catalog.format("%lld hours", count)
    }
}
