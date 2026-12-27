#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  archive-device-tvos.sh - archive DishTVApp for a generic Apple TV (tvOS)
#  device and verify what it produced: Dish.app is in the archive, carries an
#  arm64 slice, reports VERSION, and embeds PlugIns/DishTVTopShelf.appex.
#
#  Usage: archive-device-tvos.sh <archive path> [build setting ...]
# ============================================================================

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

[ $# -ge 1 ] || { sed -n '4,10p' "$0" >&2; exit 2; }
archive="$1"
shift

quiet=()
[ -n "${GITHUB_ACTIONS:-}" ] || quiet=(-quiet)

rm -rf "$archive"
xcodebuild archive \
    -project Dish.xcodeproj \
    -scheme DishTVApp \
    -configuration Release \
    -destination "generic/platform=tvOS" \
    -archivePath "$archive" \
    ${quiet[@]+"${quiet[@]}"} \
    COMPILER_INDEX_STORE_ENABLE=NO \
    "$@"

app="$archive/Products/Applications/Dish.app"
[ -d "$app" ] || { echo "no Dish.app in $archive" >&2; exit 1; }
archs="$(lipo -archs "$app/Dish")"
case " $archs " in *" arm64 "*) ;; *) echo "tvOS Dish.app has no arm64 slice (got: $archs)" >&2; exit 1 ;; esac
reported="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Info.plist")"
version="$(tr -d '[:space:]' < VERSION)"
[ "$reported" = "$version" ] || { echo "tvOS Dish.app reports $reported but VERSION is $version" >&2; exit 1; }
topshelf="$app/PlugIns/DishTVTopShelf.appex"
[ -d "$topshelf" ] || { echo "DishTVTopShelf.appex missing from $app/PlugIns" >&2; exit 1; }
echo "tvOS Dish.app $reported ($archs) + DishTVTopShelf.appex archived at $archive"
