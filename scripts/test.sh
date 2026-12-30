#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  test.sh - one xcodebuild test run on a simulator this script creates,
#  boots and deletes (scripts/ci-simulator.sh). Called by ci-local.sh and by
#  ios-ci.yml.
#
#  Usage: test.sh <suite>
#    iphone          every test target of the DishApp scheme on an iPhone 17 Pro
#    ipad            the UI tests again on an iPad Pro 11-inch, where the tabs
#                    open into a sidebar and the windows turn with the device
#    lock-stats      the lock-law and tracked-lock tests with LOCK_STATS compiled
#                    in, on an iPhone
#    tvos            every test target of the DishTVApp scheme (including
#                    DishTVTests and live DishTVUITests) on an Apple TV 4K
#    tvos-lock-stats the lock-law and tracked-lock tests with LOCK_STATS compiled
#                    in, on an Apple TV 4K
#
#  Environment:
#    DISH_SIM_DESTINATION   run the iphone and lock-stats suites on this
#                           xcodebuild destination instead of creating a
#                           simulator.
#    DISH_IPAD_DESTINATION  the same for the ipad suite.
#    DISH_TVOS_DESTINATION  the same for the tvos and tvos-lock-stats suites.
#    DISH_XCTESTRUN         path to a prebuilt .xctestrun from a prior
#                           build-for-testing step; skips building and runs
#                           xcodebuild test-without-building directly.
#    DISH_ONLY_TESTING      optional whitespace-separated list of test
#                           identifiers passed as -only-testing:<id>. On the
#                           ipad suite it stands in for the UI bundle as a
#                           whole: xcodebuild runs the union of its
#                           -only-testing filters.
#    DISH_SKIP_TESTING      optional whitespace-separated list of test
#                           identifiers passed as -skip-testing:<id>.
# ============================================================================

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

[ $# -eq 1 ] || { sed -n '4,35p' "$0" >&2; exit 2; }
suite="$1"

quiet=()
[ -n "${GITHUB_ACTIONS:-}" ] || quiet=(-quiet)

sim_platform="iOS"
scheme="DishApp"
generic_dest="generic/platform=iOS Simulator"
is_lock_stats=0

case "$suite" in
    iphone)
        name="CI iPhone"; prefix="iPhone 17 Pro"; override="${DISH_SIM_DESTINATION:-}"
        extra=(-enableCodeCoverage YES)
        ;;
    ipad)
        name="CI iPad"; prefix="iPad Pro 11-inch"; override="${DISH_IPAD_DESTINATION:-}"
        extra=(-enableCodeCoverage YES)
        [ -n "${DISH_ONLY_TESTING:-}" ] || extra+=(-only-testing:DishUITests)
        ;;
    lock-stats)
        name="CI iPhone"; prefix="iPhone 17 Pro"; override="${DISH_SIM_DESTINATION:-}"
        is_lock_stats=1
        extra=(
            -only-testing:DishEngineTests/LockLawTests
            -only-testing:DishEngineTests/TrackedLockTests
        )
        ;;
    tvos)
        sim_platform="tvOS"
        scheme="DishTVApp"
        generic_dest="generic/platform=tvOS Simulator"
        name="CI Apple TV"; prefix="Apple TV 4K"; override="${DISH_TVOS_DESTINATION:-}"
        extra=(-enableCodeCoverage YES)
        ;;
    tvos-lock-stats)
        sim_platform="tvOS"
        generic_dest="generic/platform=tvOS Simulator"
        name="CI Apple TV"; prefix="Apple TV 4K"; override="${DISH_TVOS_DESTINATION:-}"
        is_lock_stats=1
        extra=(
            -only-testing:DishEngineTests/LockLawTests
            -only-testing:DishEngineTests/TrackedLockTests
        )
        ;;
    *) sed -n '4,35p' "$0" >&2; exit 2 ;;
esac

export DISH_SIM_PLATFORM="$sim_platform"

if [ -n "${DISH_ONLY_TESTING:-}" ]; then
    for target in ${DISH_ONLY_TESTING}; do
        extra+=("-only-testing:${target}")
    done
fi
if [ -n "${DISH_SKIP_TESTING:-}" ]; then
    for target in ${DISH_SKIP_TESTING}; do
        extra+=("-skip-testing:${target}")
    done
fi

# Fast path: run tests directly against a prebuilt .xctestrun bundle.
if [ -n "${DISH_XCTESTRUN:-}" ]; then
    [ -f "${DISH_XCTESTRUN}" ] || { echo "DISH_XCTESTRUN not found: ${DISH_XCTESTRUN}" >&2; exit 1; }
    command=(
        xcodebuild test-without-building
        -xctestrun "${DISH_XCTESTRUN}"
        ${extra[@]+"${extra[@]}"}
        ${quiet[@]+"${quiet[@]}"}
    )
    printf '\n== xcodebuild test-without-building (%s) ==\n' "$suite"
    if [ -n "$override" ]; then
        "${command[@]}" -destination "$override"
        exit 0
    fi
    udid="$(scripts/ci-simulator.sh create "$name" "$prefix")"
    trap 'xcrun simctl delete "$udid" >/dev/null 2>&1 || true' EXIT
    scripts/ci-simulator.sh run "$udid" "$name" "$prefix" "${command[@]}"
    exit 0
fi

# Build + test path: overlap simulator creation/boot with build-for-testing.
work_tmp="$(mktemp -d "${TMPDIR:-/tmp}/dish-test-${suite}.XXXXXX")"
sim_pid=""
sim_out="${work_tmp}/sim.udid"
sim_err="${work_tmp}/sim.log"
udid=""

cleanup_all() {
    if [ -n "$sim_pid" ]; then
        wait "$sim_pid" >/dev/null 2>&1 || true
    fi
    if [ -z "$udid" ] && [ -s "$sim_out" ]; then
        udid="$(cat "$sim_out")"
    fi
    if [ -n "$udid" ]; then
        xcrun simctl delete "$udid" >/dev/null 2>&1 || true
    fi
    rm -rf "$work_tmp"
}
trap cleanup_all EXIT

printf '\n== xcodebuild build-for-testing + test-without-building (%s) ==\n' "$suite"

if [ -z "$override" ]; then
    (scripts/ci-simulator.sh create "$name" "$prefix" >"$sim_out" 2>"$sim_err") &
    sim_pid=$!
fi

build_settings=(
    ARCHS=arm64
    ONLY_ACTIVE_ARCH=YES
    SWIFT_COMPILATION_MODE=wholemodule
    SWIFT_OPTIMIZATION_LEVEL=-Onone
    COMPILER_INDEX_STORE_ENABLE=NO
    CODE_SIGNING_ALLOWED=NO
)

if [ "$is_lock_stats" -eq 1 ]; then
    workspace="$(scripts/engine-workspace.sh "$work_tmp")"
    derived_data="${work_tmp}/dd"
    xcodebuild build-for-testing \
        -workspace "$workspace" \
        -scheme DishEngineTests \
        -destination "$generic_dest" \
        -derivedDataPath "$derived_data" \
        ${quiet[@]+"${quiet[@]}"} \
        "${build_settings[@]}" \
        'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) LOCK_STATS'
    xctestrun="$(find "${derived_data}/Build/Products" -maxdepth 1 -name '*.xctestrun' | head -n 1)"
    [ -n "$xctestrun" ] || { echo "no .xctestrun produced in ${derived_data}/Build/Products" >&2; exit 1; }
    run_command=(
        xcodebuild test-without-building
        -xctestrun "$xctestrun"
        ${extra[@]+"${extra[@]}"}
        ${quiet[@]+"${quiet[@]}"}
    )
else
    xcodebuild build-for-testing \
        -project Dish.xcodeproj \
        -scheme "$scheme" \
        -destination "$generic_dest" \
        ${quiet[@]+"${quiet[@]}"} \
        "${build_settings[@]}"
    run_command=(
        xcodebuild test-without-building
        -project Dish.xcodeproj \
        -scheme "$scheme"
        ${extra[@]+"${extra[@]}"}
        ${quiet[@]+"${quiet[@]}"}
        CODE_SIGNING_ALLOWED=NO
    )
fi

if [ -n "$override" ]; then
    "${run_command[@]}" -destination "$override"
    exit 0
fi

sim_status=0
wait "$sim_pid" || sim_status=$?
sim_pid=""
if [ -s "$sim_err" ]; then
    cat "$sim_err" >&2
fi
if [ "$sim_status" -ne 0 ]; then
    exit "$sim_status"
fi
udid="$(cat "$sim_out")"
trap 'xcrun simctl delete "$udid" >/dev/null 2>&1 || true; rm -rf "$work_tmp"' EXIT
scripts/ci-simulator.sh run "$udid" "$name" "$prefix" "${run_command[@]}"
