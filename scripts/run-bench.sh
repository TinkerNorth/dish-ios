#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  run-bench.sh - build and run the dish-ios Release input-latency benchmark
#  (Tests/DishEngineTests/Bench/InputPathBenchTests.swift) on an iOS Simulator
#  without modifying App/, AppTV/, project.yml, or Dish.xcodeproj/.
#
#  Usage:
#    run-bench.sh build --out-dir DIR [--repo-dir DIR] [--lock-stats]
#        Compiles DishEngineTests in Release mode (-O, WMO, ENABLE_TESTABILITY=YES)
#        via scripts/engine-workspace.sh and writes the resulting .xctestrun path
#        to DIR/xctestrun.path.
#
#    run-bench.sh run --xctestrun FILE --udid UDID [--rate HZ] [--secs S]
#        [--reps N] [--only LIST] [--json PATH] [--csv PATH] [--smoke]
#        [--no-warmup]
#        Executes InputPathBenchTests/testRunInputPathBenchmark on the booted
#        simulator and writes BenchRecord JSON/CSV to the requested paths.
#
#    run-bench.sh lock-laws --xctestrun FILE --udid UDID
#        Executes LockLawTests and TrackedLockTests on a LOCK_STATS .xctestrun.
#
#    run-bench.sh report --xctestrun FILE --udid UDID --input-dir DIR
#        --output-dir DIR --version LABEL [--previous-dir DIR] [--commit SHA]
#        [--enforce-lock-gate]
#        Merges plain + lockstats BenchRecord JSONs into measurements-LABEL.json
#        and measurements-LABEL.md and evaluates the hot-role lock gate.
# ============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

usage() {
    sed -n '4,26p' "$0" >&2
    exit 2
}

abspath() {
    python3 -B -I -c 'import os, sys; print(os.path.abspath(sys.argv[1]))' "$1"
}

cmd_build() {
    local out_dir="" repo_dir="${DEFAULT_REPO_ROOT}" lock_stats=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --out-dir) out_dir="$2"; shift 2 ;;
            --repo-dir) repo_dir="$2"; shift 2 ;;
            --lock-stats) lock_stats=1; shift ;;
            *) echo "unknown build option: $1" >&2; exit 2 ;;
        esac
    done
    [ -n "${out_dir}" ] || { echo "build requires --out-dir" >&2; exit 2; }
    out_dir="$(abspath "${out_dir}")"
    repo_dir="$(abspath "${repo_dir}")"
    mkdir -p "${out_dir}"

    local scratch="${out_dir}/ws"
    local derived_data="${out_dir}/dd"
    mkdir -p "${scratch}"
    local workspace
    workspace="$("${repo_dir}/scripts/engine-workspace.sh" "${scratch}")"

    local extra=()
    if [ "${lock_stats}" -eq 1 ]; then
        extra+=('SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) LOCK_STATS')
    fi

    (
        cd "${repo_dir}"
        xcodebuild build-for-testing \
            -workspace "${workspace}" \
            -scheme DishEngineTests \
            -configuration Release \
            -destination "generic/platform=iOS Simulator" \
            -derivedDataPath "${derived_data}" \
            ARCHS=arm64 \
            ONLY_ACTIVE_ARCH=YES \
            SWIFT_COMPILATION_MODE=wholemodule \
            SWIFT_OPTIMIZATION_LEVEL=-O \
            GCC_OPTIMIZATION_LEVEL=3 \
            ENABLE_TESTABILITY=YES \
            COMPILER_INDEX_STORE_ENABLE=NO \
            CODE_SIGNING_ALLOWED=NO \
            ${extra[@]+"${extra[@]}"}
    )

    local xctestrun
    xctestrun="$(find "${derived_data}/Build/Products" -maxdepth 1 -name '*.xctestrun' | head -n 1)"
    [ -n "${xctestrun}" ] || { echo "no .xctestrun produced in ${derived_data}/Build/Products" >&2; exit 1; }
    printf '%s\n' "${xctestrun}" > "${out_dir}/xctestrun.path"
}

cmd_run() {
    local xctestrun="" udid="" rate="" secs="" reps="" only="" json="" csv="" smoke=0 warmup=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --xctestrun) xctestrun="$2"; shift 2 ;;
            --udid) udid="$2"; shift 2 ;;
            --rate) rate="$2"; shift 2 ;;
            --secs) secs="$2"; shift 2 ;;
            --reps) reps="$2"; shift 2 ;;
            --only) only="$2"; shift 2 ;;
            --json) json="$2"; shift 2 ;;
            --csv) csv="$2"; shift 2 ;;
            --smoke) smoke=1; shift ;;
            --no-warmup) warmup="0"; shift ;;
            *) echo "unknown run option: $1" >&2; exit 2 ;;
        esac
    done
    [ -n "${xctestrun}" ] && [ -f "${xctestrun}" ] || { echo "run requires existing --xctestrun" >&2; exit 2; }
    [ -n "${udid}" ] || { echo "run requires --udid" >&2; exit 2; }

    local env_args=("TEST_RUNNER_DISH_RUN_BENCH=1")
    [ -z "${rate}" ] || env_args+=("TEST_RUNNER_DISH_BENCH_RATE=${rate}")
    [ -z "${secs}" ] || env_args+=("TEST_RUNNER_DISH_BENCH_SECS=${secs}")
    [ -z "${reps}" ] || env_args+=("TEST_RUNNER_DISH_BENCH_REPS=${reps}")
    [ -z "${only}" ] || env_args+=("TEST_RUNNER_DISH_BENCH_ONLY=${only}")
    [ "${smoke}" -eq 0 ] || env_args+=("TEST_RUNNER_DISH_BENCH_SMOKE=1")
    [ -z "${warmup}" ] || env_args+=("TEST_RUNNER_DISH_BENCH_WARMUP=${warmup}")
    if [ -n "${json}" ]; then
        json="$(abspath "${json}")"
        mkdir -p "$(dirname "${json}")"
        env_args+=("TEST_RUNNER_DISH_BENCH_OUT=${json}")
    fi
    if [ -n "${csv}" ]; then
        csv="$(abspath "${csv}")"
        mkdir -p "$(dirname "${csv}")"
        env_args+=("TEST_RUNNER_DISH_BENCH_CSV=${csv}")
    fi

    env "${env_args[@]}" \
        xcodebuild test-without-building \
            -xctestrun "${xctestrun}" \
            -destination "platform=iOS Simulator,id=${udid}" \
            -only-testing:DishEngineTests/InputPathBenchTests/testRunInputPathBenchmark
}

cmd_lock_laws() {
    local xctestrun="" udid=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --xctestrun) xctestrun="$2"; shift 2 ;;
            --udid) udid="$2"; shift 2 ;;
            *) echo "unknown lock-laws option: $1" >&2; exit 2 ;;
        esac
    done
    [ -n "${xctestrun}" ] && [ -f "${xctestrun}" ] || { echo "lock-laws requires existing --xctestrun" >&2; exit 2; }
    [ -n "${udid}" ] || { echo "lock-laws requires --udid" >&2; exit 2; }

    xcodebuild test-without-building \
        -xctestrun "${xctestrun}" \
        -destination "platform=iOS Simulator,id=${udid}" \
        -only-testing:DishEngineTests/LockLawTests \
        -only-testing:DishEngineTests/TrackedLockTests
}

cmd_report() {
    local xctestrun="" udid="" input_dir="" output_dir="" version="" previous_dir="" commit="" enforce=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --xctestrun) xctestrun="$2"; shift 2 ;;
            --udid) udid="$2"; shift 2 ;;
            --input-dir) input_dir="$2"; shift 2 ;;
            --output-dir) output_dir="$2"; shift 2 ;;
            --version) version="$2"; shift 2 ;;
            --previous-dir) previous_dir="$2"; shift 2 ;;
            --commit) commit="$2"; shift 2 ;;
            --enforce-lock-gate) enforce=1; shift ;;
            *) echo "unknown report option: $1" >&2; exit 2 ;;
        esac
    done
    [ -n "${xctestrun}" ] && [ -f "${xctestrun}" ] || { echo "report requires existing --xctestrun" >&2; exit 2; }
    [ -n "${udid}" ] && [ -n "${input_dir}" ] && [ -n "${output_dir}" ] && [ -n "${version}" ] || {
        echo "report requires --udid, --input-dir, --output-dir, and --version" >&2
        exit 2
    }

    input_dir="$(abspath "${input_dir}")"
    output_dir="$(abspath "${output_dir}")"
    mkdir -p "${output_dir}"

    local env_args=(
        "TEST_RUNNER_DISH_BENCH_REPORT_INPUT_DIR=${input_dir}"
        "TEST_RUNNER_DISH_BENCH_REPORT_OUT_DIR=${output_dir}"
        "TEST_RUNNER_DISH_BENCH_VERSION=${version}"
    )
    if [ -n "${previous_dir}" ]; then
        env_args+=("TEST_RUNNER_DISH_BENCH_PREVIOUS_DIR=$(abspath "${previous_dir}")")
    fi
    if [ -n "${commit}" ]; then
        env_args+=("TEST_RUNNER_DISH_BENCH_COMMIT=${commit}")
    fi
    if [ "${enforce}" -eq 1 ]; then
        env_args+=("TEST_RUNNER_DISH_BENCH_ENFORCE_LOCK_GATE=1")
    fi

    env "${env_args[@]}" \
        xcodebuild test-without-building \
            -xctestrun "${xctestrun}" \
            -destination "platform=iOS Simulator,id=${udid}" \
            -only-testing:DishEngineTests/InputPathBenchTests/testBuildMeasurementsReport
}

[ $# -ge 1 ] || usage
subcommand="$1"
shift
case "${subcommand}" in
    build) cmd_build "$@" ;;
    run) cmd_run "$@" ;;
    lock-laws) cmd_lock_laws "$@" ;;
    report) cmd_report "$@" ;;
    *) usage ;;
esac
