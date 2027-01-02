#!/usr/bin/env bash
# SPDX-License-Identifier: LGPL-3.0-or-later
# ============================================================================
#  e2e_local.sh - loopback end-to-end: this client vs the REAL satellite
#
#  Runs the actual C++ satellite server (sibling repo; built here when its
#  binary is missing) headless with an isolated $HOME (its config, paired
#  devices and keys never touch your real profile), then drives a full
#  session from the dish-ios engine through the env-gated XCTest driver
#  `IntegrationLiveSatelliteE2ETests`, on an iOS simulator, which shares
#  this Mac's loopback:
#
#      pair (path A, real rotating PIN, TOFU-pins the real self-signed cert)
#      → declarative PUT /api/connections (slot descriptor on the first PUT)
#      → encrypted UDP input/touchpad through a pad's feed, and heartbeats
#        the server actually decrypts (its admin API must report the session
#        "active": the satellite's liveness machine only advances on
#        authenticated frames)
#      → latency window seeds from real acks
#      → graceful DELETE (admin row drains) → self-unpair (device row gone).
#
#  and the operator's side of pairing (path B): Dish files a request with
#  its client PIN, the driver answers it on the admin API the way the
#  dashboard does (POST /api/pair/respond {deviceId, accept} with a loopback
#  Origin), and the approval opens the session while a decline reads as
#  declined.
#
#  WHAT THIS VERIFIES (unentitled satellite build, the default here):
#    real-binary interop of pairing, TOFU TLS pinning, hmacProof auth, the
#    declarative session and controller REST surface, HKDF/ChaCha20-Poly1305
#    UDP both directions, liveness, and teardown. The virtual-pad backend is
#    inert without the `com.apple.developer.hid.virtual.device` entitlement,
#    so the slot applies as `backendUnavailable` and the driver asserts that
#    honest failure path instead.
#
#  WHAT STILL NEEDS ENTITLED HARDWARE:
#    the satellite's virtual pad, a game adopting it, and the rumble and
#    light-bar return path driven by real host software.
#
#  Environment knobs:
#    SATELLITE_REPO        satellite checkout (default: ../satellite)
#    SATELLITE_BIN         prebuilt binary; default: the repo's satellite.app,
#                          built when missing
#    SATELLITE_BUILD_DIR   cmake build dir name (default: build-e2e)
#    BUILD_TYPE            cmake build type (default: Release)
#    DISH_SIM_DESTINATION  the xcodebuild destination; default
#                          "platform=iOS Simulator,name=iPhone 17 Pro"
#    DISH_E2E_CREATE_SIM   when "1" and DISH_SIM_DESTINATION is unset, create
#                          and boot a fresh simulator via ci-simulator.sh in
#                          parallel with compiling DishEngineTests and delete
#                          it on exit (used by e2e.yml).
#
#  Requires: Xcode with an iOS simulator, cmake and the satellite's deps
#  (Homebrew libsodium, opus, pkg-config) to build it, and a logged-in GUI
#  session (the satellite runs an NSApplication tray app; a GUI-less SSH
#  session cannot host it).
# ============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISH_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SATELLITE_REPO="${SATELLITE_REPO:-$(cd "${DISH_ROOT}/.." && pwd)/satellite}"
SATELLITE_BUILD_DIR="${SATELLITE_BUILD_DIR:-build-e2e}"
BUILD_TYPE="${BUILD_TYPE:-Release}"
CREATE_SIM="${DISH_E2E_CREATE_SIM:-0}"
E2E_PLATFORM="${DISH_E2E_PLATFORM:-iOS}"
if [ "${E2E_PLATFORM}" = "tvOS" ]; then
    E2E_SIM_NAME="e2e Apple TV"
    E2E_SIM_PREFIX="Apple TV 4K"
else
    E2E_SIM_NAME="e2e iPhone"
    E2E_SIM_PREFIX="iPhone 17 Pro"
fi
export DISH_SIM_PLATFORM="${E2E_PLATFORM}"
# The newest available "iPhone 17 Pro" by id. A bare name means OS=latest,
# which fails on a Mac whose newest runtime has no such device, and a runner
# whose device set is not created yet lists none at all.
default_destination() {
    local udid
    udid="$(xcrun simctl list devices available -j 2>/dev/null | python3 -I -c '
import json, re, sys
found = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"SimRuntime\.iOS-(\d+)-(\d+)$", runtime)
    if match is None:
        continue
    version = (int(match.group(1)), int(match.group(2)))
    found += [(version, d["udid"]) for d in devices if d.get("name") == "iPhone 17 Pro" and d.get("isAvailable")]
print(max(found)[1] if found else "")
')"
    if [ -n "${udid}" ]; then
        echo "platform=iOS Simulator,id=${udid}"
    else
        echo "platform=iOS Simulator,name=iPhone 17 Pro"
    fi
}

REST_PORT=9443   # compile-time constant in the satellite (DEFAULT_CLIENT_PORT)
ADMIN_PORT=9877  # loopback admin surface (DEFAULT_WEB_PORT)
UDP_PORT=9876    # data plane (DEFAULT_UDP_PORT)

log()  { printf '[e2e] %s\n' "$*"; }
fail() { printf '[e2e] ERROR: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- preflight
for port in "${REST_PORT}" "${ADMIN_PORT}"; do
    if nc -z 127.0.0.1 "${port}" >/dev/null 2>&1; then
        fail "port ${port} is already in use; is a real satellite running? Stop it first."
    fi
done
# UDP has no connect-probe; a stale binding on the data-plane port would make
# the satellite's bind fail (or a stray listener eat the datagrams).
if lsof -nP -iUDP:"${UDP_PORT}" >/dev/null 2>&1; then
    fail "UDP port ${UDP_PORT} is already bound; is a real satellite running? Stop it first."
fi

E2E_WORK="$(mktemp -d "${TMPDIR:-/tmp}/dish-ios-e2e-work.XXXXXX")"
E2E_HOME="$(mktemp -d /tmp/dish-ios-e2e-home.XXXXXX)"
SAT_LOG="${E2E_HOME}/satellite.log"
SAT_PID=""
SIM_PID=""
SIM_UDID=""
SIM_OUT="${E2E_WORK}/sim.udid"
SIM_ERR="${E2E_WORK}/sim.log"

cleanup() {
    if [ -n "${SAT_PID}" ] && kill -0 "${SAT_PID}" >/dev/null 2>&1; then
        log "stopping satellite (pid ${SAT_PID})"
        kill -TERM "${SAT_PID}" >/dev/null 2>&1 || true
        for _ in $(seq 1 20); do
            kill -0 "${SAT_PID}" >/dev/null 2>&1 || break
            sleep 0.25
        done
        kill -KILL "${SAT_PID}" >/dev/null 2>&1 || true
    fi
    if [ -n "${SIM_PID}" ]; then
        wait "${SIM_PID}" >/dev/null 2>&1 || true
    fi
    if [ -z "${SIM_UDID}" ] && [ -s "${SIM_OUT}" ]; then
        SIM_UDID="$(cat "${SIM_OUT}")"
    fi
    if [ -n "${SIM_UDID}" ]; then
        xcrun simctl delete "${SIM_UDID}" >/dev/null 2>&1 || true
    fi
    rm -rf "${E2E_HOME}" "${E2E_WORK}"
}
trap cleanup EXIT

# When CI requests a managed simulator, create and boot it in the background
# now so Data Migration overlaps with compiling satellite and DishEngineTests.
if [ -z "${DISH_SIM_DESTINATION:-}" ] && [ "${CREATE_SIM}" = "1" ]; then
    log "creating and booting ${E2E_PLATFORM} simulator in background while building"
    ("${DISH_ROOT}/scripts/ci-simulator.sh" create "${E2E_SIM_NAME}" "${E2E_SIM_PREFIX}" >"${SIM_OUT}" 2>"${SIM_ERR}") &
    SIM_PID=$!
fi

# ------------------------------------------------------------------- build
if [ -n "${SATELLITE_BIN:-}" ]; then
    log "using prebuilt satellite: ${SATELLITE_BIN}"
else
    # The macOS target drops its bundle at the repo root (build convention).
    SATELLITE_BIN="${SATELLITE_REPO}/satellite.app/Contents/MacOS/satellite"
    if [ -x "${SATELLITE_BIN}" ]; then
        log "using the satellite built at ${SATELLITE_BIN}"
    else
        [ -d "${SATELLITE_REPO}" ] || fail "satellite repo not found at ${SATELLITE_REPO} (set SATELLITE_REPO)"
        log "building satellite (${BUILD_TYPE}) in ${SATELLITE_REPO}/${SATELLITE_BUILD_DIR}"
        cmake -S "${SATELLITE_REPO}" -B "${SATELLITE_REPO}/${SATELLITE_BUILD_DIR}" \
            -DCMAKE_BUILD_TYPE="${BUILD_TYPE}" >/dev/null
        # Bound -j: a bare `-j` makes a macOS runner swap into a multi-hour hang
        # (the satellite's macos-ci.yml says so), which this lane's 2.3.0 run did.
        cmake --build "${SATELLITE_REPO}/${SATELLITE_BUILD_DIR}" --target satellite -j "$(sysctl -n hw.ncpu)" >/dev/null
    fi
fi
[ -x "${SATELLITE_BIN}" ] || fail "satellite binary not found/executable at ${SATELLITE_BIN}"

# Build only DishEngineTests (and its direct package dependencies: DishCore,
# DishKernel, DishEngine) so the e2e lane does not compile the SwiftUI app or
# unrelated test targets.
log "building DishEngineTests for the ${E2E_PLATFORM} simulator"
E2E_WORKSPACE="$("${DISH_ROOT}/scripts/engine-workspace.sh" "${E2E_WORK}")"
E2E_DD="${E2E_WORK}/dd"
quiet=()
[ -n "${GITHUB_ACTIONS:-}" ] || quiet=(-quiet)
(
    cd "${DISH_ROOT}"
    xcodebuild build-for-testing \
        -workspace "${E2E_WORKSPACE}" \
        -scheme DishEngineTests \
        -destination "generic/platform=${E2E_PLATFORM} Simulator" \
        -derivedDataPath "${E2E_DD}" \
        ${quiet[@]+"${quiet[@]}"} \
        ARCHS=arm64 \
        ONLY_ACTIVE_ARCH=YES \
        SWIFT_COMPILATION_MODE=wholemodule \
        SWIFT_OPTIMIZATION_LEVEL=-Onone \
        COMPILER_INDEX_STORE_ENABLE=NO \
        CODE_SIGNING_ALLOWED=NO
)
XCTESTRUN="$(find "${E2E_DD}/Build/Products" -maxdepth 1 -name '*.xctestrun' | head -n 1)"
[ -n "${XCTESTRUN}" ] || fail "no .xctestrun produced in ${E2E_DD}/Build/Products"

if [ -n "${SIM_PID}" ]; then
    sim_status=0
    wait "${SIM_PID}" || sim_status=$?
    SIM_PID=""
    if [ -s "${SIM_ERR}" ]; then
        cat "${SIM_ERR}" >&2
    fi
    [ "${sim_status}" -eq 0 ] || fail "simulator boot failed (exit ${sim_status})"
    SIM_UDID="$(cat "${SIM_OUT}")"
    DESTINATION="platform=${E2E_PLATFORM} Simulator,id=${SIM_UDID}"
else
    DESTINATION="${DISH_SIM_DESTINATION:-$(default_destination)}"
fi

# ------------------------------------------------------------------ launch
# Hermetic: a test lane never phones GitHub for updates. The isolated HOME
# seeds the satellite's config with the update check off (dish-mac's lane
# found that the update check, left on, crashed satellite 2.1.3 mid-run), and
# since 2.3.0 the controller database check too (it would ask
# dish.tinkernorth.com ten seconds after start).
SAT_CONFIG_DIR="${E2E_HOME}/Library/Application Support/satellite"
mkdir -p "${SAT_CONFIG_DIR}"
printf '{"autoCheck": false, "autoDownload": false, "controllerDbUpdates": false}\n' >"${SAT_CONFIG_DIR}/config.json"

log "starting satellite headless (isolated HOME=${E2E_HOME}, update check off)"
HOME="${E2E_HOME}" "${SATELLITE_BIN}" >"${SAT_LOG}" 2>&1 &
SAT_PID=$!

# Readiness: the loopback admin surface answers AND the HTTPS client API
# completes a handshake (self-signed, so -k; trust is the client's TOFU job).
ready=""
for _ in $(seq 1 60); do
    if ! kill -0 "${SAT_PID}" >/dev/null 2>&1; then
        sed 's/^/[satellite] /' "${SAT_LOG}" >&2 || true
        fail "satellite exited during startup (no GUI session? see header)"
    fi
    if curl -sf "http://127.0.0.1:${ADMIN_PORT}/api/pin/status" >/dev/null 2>&1 &&
        curl -skf "https://127.0.0.1:${REST_PORT}/api/server/capabilities" >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 0.5
done
[ -n "${ready}" ] || { sed 's/^/[satellite] /' "${SAT_LOG}" >&2 || true; fail "satellite never became ready"; }
SAT_VERSION="$(curl -skf "https://127.0.0.1:${REST_PORT}/api/server/capabilities" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("serverVersion", ""))' 2>/dev/null || true)"
log "satellite ${SAT_VERSION:-?} is up: admin :${ADMIN_PORT}, client API :${REST_PORT}, UDP :${UDP_PORT}"

# ------------------------------------------------------------------ driver
# xcodebuild hands TEST_RUNNER_-prefixed variables to the test process on
# the simulator with the prefix stripped.
log "driving the session from the dish-ios engine on ${DESTINATION}"
status=0
(
    cd "${DISH_ROOT}"
    if [ -n "${SIM_UDID}" ]; then
        TEST_RUNNER_DISH_E2E_LIVE=1 \
        TEST_RUNNER_DISH_E2E_HOST=127.0.0.1 \
        TEST_RUNNER_DISH_E2E_REST_PORT="${REST_PORT}" \
        TEST_RUNNER_DISH_E2E_UDP_PORT="${UDP_PORT}" \
        TEST_RUNNER_DISH_E2E_ADMIN_PORT="${ADMIN_PORT}" \
            scripts/ci-simulator.sh run "${SIM_UDID}" "${E2E_SIM_NAME}" "${E2E_SIM_PREFIX}" \
                xcodebuild test-without-building \
                -xctestrun "${XCTESTRUN}" \
                -only-testing:DishEngineTests/IntegrationLiveSatelliteE2ETests
    else
        TEST_RUNNER_DISH_E2E_LIVE=1 \
        TEST_RUNNER_DISH_E2E_HOST=127.0.0.1 \
        TEST_RUNNER_DISH_E2E_REST_PORT="${REST_PORT}" \
        TEST_RUNNER_DISH_E2E_UDP_PORT="${UDP_PORT}" \
        TEST_RUNNER_DISH_E2E_ADMIN_PORT="${ADMIN_PORT}" \
            xcodebuild test-without-building \
                -xctestrun "${XCTESTRUN}" \
                -destination "${DESTINATION}" \
                -only-testing:DishEngineTests/IntegrationLiveSatelliteE2ETests
    fi
) || status=$?

# ------------------------------------------------------------------ report
echo
if [ "${status}" -eq 0 ]; then
    log "PASS: verified against the real satellite ${SAT_VERSION:-?} binary:"
    log "  pairing (path A, rotating PIN) · TOFU pin of the real cert"
    log "  pairing (path B, operator approval and decline on the admin API)"
    log "  hmacProof auth · declarative PUT + slot descriptor"
    log "  HKDF/AEAD UDP both directions (server marked session ACTIVE)"
    log "  latency seeding · graceful DELETE · self-unpair"
    log "still needs entitled hardware: the satellite's virtual pad,"
    log "  game adoption, live rumble/lightbar return path"
else
    log "FAIL (exit ${status}); satellite log tail:"
    tail -40 "${SAT_LOG}" | sed 's/^/[satellite] /' >&2 || true
fi
exit "${status}"
