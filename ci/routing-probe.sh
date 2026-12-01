#!/usr/bin/env bash
# Builds the app for the iOS simulator and runs the routing checks (iosApp/RoutingProbe.swift), one launch per mode.
# Andorra tiles come from the test data of the routing package's own checkout (MIT repository, OpenStreetMap data);
# nothing is stored in this repository.
#   ci/routing-probe.sh [REGION_FOLDER]
set -euo pipefail

APP_NAME="Probe"
BUNDLE_ID="dev.probe.kmp"
PORT=8765
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/routing"
DERIVED="$ROOT/build/DerivedData"
REGION="${1:-}"
mkdir -p "$OUT"

SDK_VERSION="$(xcrun --sdk iphonesimulator --show-sdk-version 2>/dev/null || true)"
UDID="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
sdk = sys.argv[1] if len(sys.argv) > 1 else ""
want = ".iOS-" + "-".join(sdk.split(".")[:2])
runtimes = sorted((r for r in devices if ".iOS-" in r), reverse=True)
runtimes.sort(key=lambda r: not r.endswith(want))
phones = [d for r in runtimes for d in devices[r] if d["name"].startswith("iPhone")]
preferred = [d for d in phones if "Pro Max" not in d["name"] and "Plus" not in d["name"] and "SE" not in d["name"]]
print((preferred or phones)[0]["udid"])
' "$SDK_VERSION")"
echo "SDK $SDK_VERSION, simulator $UDID"

echo "::group::link shared framework"
cd "$ROOT"
./gradlew :shared:linkDebugFrameworkIosSimulatorArm64 --console=plain
echo "::endgroup::"

cd "$ROOT/iosApp"
xcodegen generate
xcrun simctl boot "$UDID" || true
echo "::group::xcodebuild"
set +e
START=$(date +%s)
xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Debug \
  -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$DERIVED" build > "$OUT/xcodebuild.log" 2>&1
XCB=$?
set -e
echo "xcodebuild exit=$XCB in $(( $(date +%s) - START )) s"
echo "::endgroup::"
if [ "$XCB" -ne 0 ]; then
  grep -nE "error:|FAILURE:|What went wrong|BUILD FAILED|Undefined symbols|ld: " -A 6 "$OUT/xcodebuild.log" | tail -n 200 || true
  exit "$XCB"
fi
grep -nE "Routing[A-Za-z]*.swift.*warning:" "$OUT/xcodebuild.log" | sort -u | head -n 20 || true

APP="$DERIVED/Build/Products/Debug-iphonesimulator/$APP_NAME.app"
PACKAGE="$DERIVED/SourcePackages/checkouts/valhalla-mobile"
TESTDATA="$PACKAGE/apple/Tests/ValhallaTests/TestData"
git -C "$PACKAGE" log -1 --format='package commit %H' | tee "$OUT/versions.txt"
head -n 3 "$PACKAGE/LICENSE.md" | tee -a "$OUT/versions.txt"
du -sh "$APP" | sed "s#$ROOT/##" | tee -a "$OUT/versions.txt"
find "$APP" -maxdepth 1 -name '*.bundle' -exec du -sk {} \; | sed "s#$APP/##" | tee -a "$OUT/versions.txt"
xcodebuild -version | tee -a "$OUT/versions.txt"

xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
DOCS="$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data)/Documents"
mkdir -p "$DOCS/andorra"
cp "$TESTDATA/valhalla_tiles.tar" "$DOCS/andorra/"
cp -R "$TESTDATA/valhalla_tiles" "$DOCS/andorra/valhalla_tiles"
SETS=("andorra=$TESTDATA/valhalla_tiles")
if [ -n "$REGION" ] && [ -d "$REGION" ]; then
  cp -R "$REGION" "$DOCS/region"
  SETS+=("region=$REGION")
fi
shasum -a 256 "$TESTDATA/valhalla_tiles.tar" | cut -c1-64 | sed 's/^/andorra tar sha256 /' | tee -a "$OUT/versions.txt"

python3 "$ROOT/ci/tile-server.py" "$PORT" "${SETS[@]}" > "$OUT/server.log" 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null || true' EXIT
sleep 2
curl -fs "http://127.0.0.1:$PORT/ctl/sets"; echo

FAILED=0
# run REPORT MODE TIMEOUT [extra launch arguments]; report names are used once per run
run() {
  local report="$1" mode="$2" limit="$3"; shift 3
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
  local launch=(xcrun simctl launch --stdout="/tmp/out-$report.log" --stderr="/tmp/err-$report.log" "$UDID" "$BUNDLE_ID"
    -probeScreen "$mode" -probeReport "$report" -probeServer "http://127.0.0.1:$PORT" "$@")
  "${launch[@]}" || { sleep 10; "${launch[@]}"; }
  local waited=0
  while [ ! -f "$DOCS/$report.done" ] && [ "$waited" -lt "$limit" ]; do sleep 2; waited=$((waited + 2)); done
  cp "$DOCS/$report.json" "$OUT/" 2>/dev/null || true
  cp "/tmp/out-$report.log" "/tmp/err-$report.log" "$OUT/" 2>/dev/null || true
  if [ ! -f "$DOCS/$report.done" ]; then
    echo "::error::$report did not finish in $limit s"
    xcrun simctl spawn "$UDID" launchctl list 2>/dev/null | grep "$BUNDLE_ID" || echo "process is gone"
    tail -n 30 "$OUT/err-$report.log" 2>/dev/null || true
    FAILED=1
  fi
  python3 - "$OUT/$report.json" <<'PY' || FAILED=1
import json, sys
try:
    report = json.load(open(sys.argv[1]))
except Exception as error:
    print("no report:", error); sys.exit(1)
print(sys.argv[1].rsplit("/", 1)[-1], "passes", report.get("passes"), "failures", report.get("failures"))
sys.exit(1 if report.get("failures") or not report.get("passes") else 0)
PY
}

run routing routing 120
xcrun simctl io "$UDID" screenshot "$OUT/routing.png" || true
run config routing-config 180
run demand routing-demand 420
for mb in 64 192 1000; do run "memory-andorra-$mb" routing-memory 120 -probeCacheMb "$mb" -probeSet andorra; done
if [ -d "$DOCS/region" ]; then
  for mb in 8 64 192 1000; do run "memory-region-$mb" routing-memory 300 -probeCacheMb "$mb" -probeSet region; done
  for mb in 64 192; do run "memory-region-lru-$mb" routing-memory 300 -probeCacheMb "$mb" -probeSet region -probeLru YES; done
fi

xcrun simctl spawn "$UDID" log show --last 20m --predicate "process == \"$APP_NAME\"" --style compact > "$OUT/app.log" 2>/dev/null || true
cp "$HOME"/Library/Logs/DiagnosticReports/"$APP_NAME"*.ips "$OUT/" 2>/dev/null || true
exit "$FAILED"
