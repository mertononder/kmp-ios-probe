#!/usr/bin/env bash
# Toolchain trials T1-T5 on the iOS simulator (see m5-trials/README.md). All CI logic is here, so a borrowed Mac runs
# the same steps:  bash m5-trials/ci/run.sh
# Writes build/m5-trials/: build logs and times, screenshots, the app's trial-*.txt, summary.txt.
set -euo pipefail

APP_NAME="ProbeApp"
BUNDLE_ID="com.example.probe"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TR="$ROOT/m5-trials"
OUT="$ROOT/build/m5-trials"
mkdir -p "$OUT"
SUMMARY="$OUT/summary.txt"
: > "$SUMMARY"
say() { echo "$*" | tee -a "$SUMMARY"; }

pick_sim() { # an iPhone (with a Dynamic Island: no SE, no Plus/Max needed) of the SDK's runtime
  local sdk
  sdk="$(xcrun --sdk iphonesimulator --show-sdk-version 2>/dev/null || true)"
  xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
sdk = sys.argv[1] if len(sys.argv) > 1 else ""
want = ".iOS-" + "-".join(sdk.split(".")[:2])
runtimes = sorted((r for r in devices if ".iOS-" in r), reverse=True)
runtimes.sort(key=lambda r: not r.endswith(want))
phones = [d for r in runtimes for d in devices[r] if d["name"].startswith("iPhone")]
preferred = [d for d in phones if "Pro Max" not in d["name"] and "Plus" not in d["name"] and "SE" not in d["name"] and "Air" not in d["name"]]
print((preferred or phones)[0]["udid"])
' "$sdk"
}

UDID="$(pick_sim)"
{
  echo "## xcode"; xcodebuild -version
  echo "## sdk"; xcrun --sdk iphonesimulator --show-sdk-version
  echo "## simulator"; xcrun simctl list devices | grep "$UDID" || true
  echo "## runtimes"; xcrun simctl list runtimes
  echo "## macOS"; sw_vers
} > "$OUT/environment.txt" 2>&1
cat "$OUT/environment.txt"
say "ENV $(xcodebuild -version | tr '\n' ' ') | simulator: $(xcrun simctl list devices | grep "$UDID" | sed 's/^ *//')"

echo "::group::xcodegen"
cd "$TR"
mkdir -p Bare
xcodegen generate
xcodebuild -list -project Trials.xcodeproj
echo "::endgroup::"

DEST="platform=iOS Simulator,id=$UDID"
build() { # label scheme derived-data
  local label="$1" scheme="$2" derived="$3" log="$OUT/xcodebuild-$1.log" start code
  start=$(python3 -c 'import time; print(time.time())')
  set +e
  xcodebuild -project Trials.xcodeproj -scheme "$scheme" -configuration Debug -destination "$DEST" \
    -derivedDataPath "$derived" build > "$log" 2>&1
  code=$?
  set -e
  local secs; secs=$(python3 -c "import time; print(f'{time.time() - $start:.1f}')")
  say "BUILD $label scheme=$scheme exit=$code seconds=$secs"
  if [ "$code" -ne 0 ]; then
    grep -nE "error:|BUILD FAILED|Undefined symbols|ld: " -A 6 "$log" | tail -n 150 | tee "$OUT/errors-$label.txt" || true
  fi
  return "$code"
}

echo "::group::T1 builds (clean, each in its own DerivedData)"
BUILD_OK=1
build bare ProbeAppBare "$ROOT/build/dd-bare" || BUILD_OK=0
build ext-only ProbeWidgets "$ROOT/build/dd-ext" || BUILD_OK=0
build full ProbeApp "$ROOT/build/dd-full" || BUILD_OK=0
# Second round in the opposite order, so that a warm system cache does not favour one side.
build full-2 ProbeApp "$ROOT/build/dd-full-2" || true
build bare-2 ProbeAppBare "$ROOT/build/dd-bare-2" || true
if [ "$BUILD_OK" = 1 ]; then
  # Incremental: one edit in the extension's Swift file, then the full app again.
  echo "// touched $(date +%s)" >> "$TR/Widgets/ProbeWidgets.swift"
  build incr-ext-edit ProbeApp "$ROOT/build/dd-full" || true
  git -C "$ROOT" checkout -- m5-trials/Widgets/ProbeWidgets.swift || true
fi
echo "::endgroup::"
grep -hE "warning:.*(Sendable|concurrency|intent|Intent|ActivityKit|appex)" "$OUT"/xcodebuild-*.log | sort -u | head -n 40 > "$OUT/warnings.txt" || true

APP="$ROOT/build/dd-full/Build/Products/Debug-iphonesimulator/$APP_NAME.app"
if [ "$BUILD_OK" != 1 ] || [ ! -d "$APP" ]; then
  say "VERDICT T1-build FAIL (see errors-*.txt)"
  exit 1
fi
APPEX="$APP/PlugIns/ProbeWidgets.appex"
{
  echo "## app tree"; (cd "$APP" && find . -maxdepth 3 | sort)
  echo "## app Info.plist"; plutil -p "$APP/Info.plist"
  echo "## appex Info.plist"; plutil -p "$APPEX/Info.plist"
  echo "## sizes"; du -sh "$APP" "$APPEX" "$ROOT/build/dd-bare/Build/Products/Debug-iphonesimulator/ProbeAppBare.app"
  echo "## appex binary"; ls -la "$APPEX/ProbeWidgets" "$APPEX"/*.dylib 2>/dev/null || true
  echo "## Metadata.appintents"; find "$APP" -iname "*appintents*" -maxdepth 4 -print 2>/dev/null || true
} > "$OUT/bundle.txt" 2>&1
cat "$OUT/bundle.txt"
EXT_POINT="$(plutil -extract NSExtension.NSExtensionPointIdentifier raw "$APPEX/Info.plist" 2>/dev/null || echo missing)"
say "VERDICT T1-build PASS app+extension built; appex at PlugIns/ProbeWidgets.appex; NSExtensionPointIdentifier=$EXT_POINT; appex size $(du -sh "$APPEX" | cut -f1); app with ext $(du -sh "$APP" | cut -f1); bare app $(du -sh "$ROOT/build/dd-bare/Build/Products/Debug-iphonesimulator/ProbeAppBare.app" | cut -f1)"

echo "::group::simulator"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
xcrun simctl status_bar "$UDID" override --time "09:41" --batteryState charged --batteryLevel 100 || true
xcrun simctl spawn "$UDID" pluginkit -m -v -i com.example.probe.ProbeWidgets > "$OUT/pluginkit.txt" 2>&1 || true
cat "$OUT/pluginkit.txt"
echo "::endgroup::"

DATA_DIR=""
collect() { # trial
  DATA_DIR="$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data 2>/dev/null || true)"
  if [ -n "$DATA_DIR" ] && [ -f "$DATA_DIR/Documents/trial-$1.txt" ]; then
    cp "$DATA_DIR/Documents/trial-$1.txt" "$OUT/"
    echo "---- trial-$1.txt"; cat "$OUT/trial-$1.txt"
    grep -h "VERDICT" "$OUT/trial-$1.txt" | sed 's/^ *[0-9.]* //' >> "$SUMMARY" || true
  else
    say "VERDICT $1 INCONCLUSIVE no trial-$1.txt in the app container"
  fi
}
launch() { # trial
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
  sleep 1
  xcrun simctl launch "$UDID" "$BUNDLE_ID" -trial "$1" || { sleep 5; xcrun simctl launch "$UDID" "$BUNDLE_ID" -trial "$1"; }
}
shot() { xcrun simctl io "$UDID" screenshot "$OUT/$1.png" >/dev/null 2>&1 && echo "shot $1.png" || echo "screenshot $1 failed"; }

echo "::group::T5 motion"
launch T5; sleep 8; shot t5; collect T5
echo "::endgroup::"

echo "::group::T3 home indicator"
# FrontBoard logs each scene's client-settings diff (homeIndicatorAutoHidden, screenEdgesDeferringSystemGestures):
# stream it while T3 runs, so the system side of the preference is on record even if screenshots cannot show it.
xcrun simctl spawn "$UDID" log stream --level debug --style compact \
  --predicate 'eventMessage CONTAINS "homeIndicatorAutoHidden" OR eventMessage CONTAINS "screenEdgesDeferringSystemGestures"' \
  > "$OUT/t3-frontboard.log" 2>&1 &
STREAM_PID=$!
sleep 3
launch T3
sleep 4; shot t3-a-automatic
sleep 10; shot t3-b-cockpit-8s
sleep 6; shot t3-b-cockpit-14s
sleep 10; shot t3-c-automatic-again
kill "$STREAM_PID" 2>/dev/null || true
collect T3
python3 - "$OUT/t3-frontboard.log" >> "$SUMMARY" <<'EOF2'
import re, sys
text = open(sys.argv[1], errors="replace").read()
# Messages start with a timestamp; keep those about the probe's scene.
msgs = re.split(r"\n(?=\d{4}-\d\d-\d\d )", text)
probe = [m for m in msgs if "com.example.probe" in m or "ProbeApp" in m]
anyYes = [m for m in msgs if "homeIndicatorAutoHidden = YES" in m]
seen = []
for m in probe:
    h = re.search(r"homeIndicatorAutoHidden = (\w+)", m)
    e = re.search(r"screenEdgesDeferringSystemGestures = (\d+)", m)
    if h or e:
        seen.append(f"{m[11:23]} hidden={h.group(1) if h else '-'} edges={e.group(1) if e else '-'}")
print(f"VERDICT T3-system {'PASS' if any('hidden=YES' in s for s in seen) else 'INCONCLUSIVE'} FrontBoard client-settings diffs for the probe scene: {len(seen)}: " + " | ".join(seen[:8]) + f" (messages streamed: {len(msgs)}, about the probe: {len(probe)}; any scene with homeIndicatorAutoHidden = YES: {len(anyYes)}" + (f", first: {anyYes[0][:160]!r}" if anyYes else "") + ")")
EOF2
python3 "$TR/ci/png_bottom.py" "$OUT"/t3-*.png | tee "$OUT/t3-pixels.jsonl"
python3 - "$OUT/t3-pixels.jsonl" >> "$SUMMARY" <<'EOF'
import json, sys
rows = {}
for line in open(sys.argv[1]):
    r = json.loads(line)
    rows[r["file"]] = r
def vis(name):
    r = rows.get(name, {})
    return r.get("indicatorVisible"), r.get("differingPixels")
a, b1, b2, c = (vis(n) for n in ("t3-a-automatic.png", "t3-b-cockpit-8s.png", "t3-b-cockpit-14s.png", "t3-c-automatic-again.png"))
shows = a[0] is True
if not shows:
    verdict = "INCONCLUSIVE the screenshot does not show a home indicator even in the automatic state"
elif b1[0] is False or b2[0] is False:
    verdict = "PASS home indicator in the automatic screenshot, gone in the cockpit screenshot"
else:
    verdict = "FAIL home indicator still drawn in the cockpit screenshots"
print(f"VERDICT T3-screenshot {verdict}; differing pixels in the bottom band: automatic={a[1]} cockpit+8s={b1[1]} cockpit+14s={b2[1]} automatic-again={c[1]}")
EOF
echo "::endgroup::"

echo "::group::T2 audio"
launch T2; sleep 34; shot t2; collect T2
echo "::endgroup::"

echo "::group::T4 links (one per launch; the app must be in front to open a link)"
# Start Safari once so that its first launch does not fall inside the https case.
xcrun simctl launch "$UDID" com.apple.mobilesafari >/dev/null 2>&1 || true
sleep 8
xcrun simctl terminate "$UDID" com.apple.mobilesafari 2>/dev/null || true
for link in tel https sms; do
  launch "T4$link"
  if [ "$link" = https ]; then sleep 10; else sleep 4; fi
  shot "t4-$link"
  # The link may have put another app in front: bring the probe back so its last timers run.
  xcrun simctl launch "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
  if [ "$link" = https ]; then sleep 10; else sleep 5; fi
  collect "T4$link"
done
echo "::endgroup::"

echo "::group::T1 Live Activity"
launch T1
sleep 8; shot t1-app-front
xcrun simctl launch "$UDID" com.apple.Preferences >/dev/null 2>&1 || true
sleep 6; shot t1-settings-front-island
# Bring the probe back: it updates the activity, then ends it at once.
xcrun simctl launch "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
sleep 3; shot t1-back-in-front
sleep 7; shot t1-after-end
xcrun simctl launch "$UDID" com.apple.Preferences >/dev/null 2>&1 || true
sleep 3; shot t1-settings-after-end
collect T1
echo "::endgroup::"

xcrun simctl spawn "$UDID" log show --last 15m --predicate "process == \"$APP_NAME\" OR process == \"ProbeWidgets\" OR (process == \"SpringBoard\" AND eventMessage CONTAINS[c] \"activity\")" --style compact > "$OUT/system.log" 2>/dev/null || true
grep -iE "canOpenURL|not allowed to query|LaunchServices|activit|MFMessage|AVPlayer|FigStream|CoreMotion" "$OUT/system.log" | grep -v "^Filtering" | tail -n 200 > "$OUT/system-relevant.log" || true
cp "$HOME"/Library/Logs/DiagnosticReports/"$APP_NAME"*.ips "$HOME"/Library/Logs/DiagnosticReports/ProbeWidgets*.ips "$OUT/" 2>/dev/null || true

echo "================ SUMMARY"
cat "$SUMMARY"
