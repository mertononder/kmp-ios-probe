#!/usr/bin/env bash
# Session probe on the iOS simulator. All CI logic is here so a borrowed Mac runs the same steps.
#   session-probe/ci/run.sh build            builds SessionProbe.app twice (default, and with the iOS 18 class) into build/session/apps
#   session-probe/ci/run.sh locA|locB|locAB|misc   one part on a fresh simulator (apps from build/session/apps)
#   session-probe/ci/run.sh ios17            launches both apps on an iOS 17 runtime if one exists or can be downloaded
# Every part writes build/session/<part>/ with raw app logs, phases.ndjson and part-<part>.json (ci/analyze.py).
set -euo pipefail

APP_NAME="SessionProbe"
BUNDLE_ID="dev.probe.session"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SP="$ROOT/session-probe"
APPS="$ROOT/build/session/apps"
WHAT="${1:?build|locA|locB|misc|ios17}"
OUT="$ROOT/build/session/$WHAT"
mkdir -p "$OUT" "$APPS"

# A coastal test route (public coordinates), 15 m/s, one fix per second; the stop point lies on its second leg.
ROUTE=(41.0082,28.9784 41.0250,28.9850 41.0420,29.0050 41.0560,29.0270 41.0780,29.0400 41.1000,29.0560 41.1200,29.0600)
STOP=41.02900,28.98950
STOP2=41.02909,28.98950   # 10 m north of STOP

epoch() { python3 -c 'import time; print(f"{time.time():.3f}")'; }
mark() { echo "{\"phase\":\"$1\",\"t\":$(epoch)}" >> "$OUT/phases.ndjson"; echo "== phase $1"; }

pick_sim() { # newest iPhone of the SDK's runtime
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
preferred = [d for d in phones if "Pro Max" not in d["name"] and "Plus" not in d["name"] and "SE" not in d["name"]]
print((preferred or phones)[0]["udid"])
' "$sdk"
}

running() { # no "| grep -q" under pipefail: grep's early exit fails the pipeline with SIGPIPE
  local list; list="$(xcrun simctl spawn "$UDID" launchctl list 2>/dev/null || true)"
  [[ "$list" == *"UIKitApplication:$BUNDLE_ID"* ]]
}

collect() { # copies the app's Documents into $OUT/docs
  local data
  data="$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data 2>/dev/null || true)"
  mkdir -p "$OUT/docs"
  [ -n "$data" ] && cp "$data"/Documents/* "$OUT/docs/" 2>/dev/null || true
}

route_start() { # speed, waypoints...
  local speed="$1"; shift
  xcrun simctl location "$UDID" clear 2>/dev/null || true
  xcrun simctl location "$UDID" start --speed="$speed" --interval=1 "$@" || echo "::warning::simctl location start failed"
}

prepare_sim() { # app path
  xcrun simctl boot "$UDID" 2>/dev/null || true
  xcrun simctl bootstatus "$UDID" -b
  xcrun simctl install "$UDID" "$1"
  xcrun simctl privacy "$UDID" grant location "$BUNDLE_ID" || echo "::warning::could not pre-grant location"
  xcrun simctl status_bar "$UDID" override --time "09:41" --batteryState charged --batteryLevel 100 || true
  xcrun simctl list devices | grep "$UDID" | tee "$OUT/simulator.txt" || true
  xcrun simctl list runtimes | tee -a "$OUT/simulator.txt" || true
}

finish_part() {
  collect
  cp "$HOME"/Library/Logs/DiagnosticReports/"$APP_NAME"*.ips "$OUT/" 2>/dev/null || true
  xcrun simctl spawn "$UDID" log show --last 30m --predicate "process == \"$APP_NAME\"" --style compact > "$OUT/app.log" 2>/dev/null || true
  python3 "$SP/ci/analyze.py" "$WHAT" "$OUT" "$SP/clips/manifest.json" || echo "::warning::analysis failed"
}

build_app() { # label, derived data dir
  local label="$1" derived="$2" log="$OUT/xcodebuild-$1.log"
  set +e
  local start; start=$(date +%s)
  xcodebuild -project "$APP_NAME.xcodeproj" -scheme "$APP_NAME" -configuration Debug \
    -destination "generic/platform=iOS Simulator" -derivedDataPath "$derived" build > "$log" 2>&1
  local code=$?
  set -e
  echo "xcodebuild $label exit=$code in $(( $(date +%s) - start )) s" | tee -a "$OUT/build.txt"
  if [ "$code" -ne 0 ]; then
    grep -nE "error:|FAILURE:|What went wrong|BUILD FAILED|Undefined symbols|ld: " -A 8 "$log" | tail -n 120 | tee "$OUT/errors-$label.txt" || true
  fi
  return "$code"
}

case "$WHAT" in
build)
  cd "$SP/app"
  # Optional Swift files are tried first and dropped if the SDK refuses them (the refusal is a result).
  cp "$SP/app/Optional/"*.swift "$SP/app/App/"
  xcodegen generate
  if build_app optional "$ROOT/build/DerivedData"; then
    echo "optional Swift files: built" | tee -a "$OUT/build.txt"
  else
    echo "optional Swift files: refused (errors-optional.txt)" | tee -a "$OUT/build.txt"
    for f in "$SP/app/Optional/"*.swift; do rm -f "$SP/app/App/$(basename "$f")"; done
    xcodegen generate
    build_app default "$ROOT/build/DerivedData"
  fi
  APP="$ROOT/build/DerivedData/Build/Products/Debug-iphonesimulator/$APP_NAME.app"
  PROBE_SVC18=1 build_app svc18 "$ROOT/build/DerivedData-svc18" || echo "svc18 variant did not build" | tee -a "$OUT/build.txt"
  SVC_APP="$ROOT/build/DerivedData-svc18/Build/Products/Debug-iphonesimulator/$APP_NAME.app"

  {
    echo "## xcode"; xcodebuild -version
    echo "## app files"; (cd "$APP" && find . -maxdepth 2 | sort)
    echo "## Metadata.appintents"; find "$APP" -iname "*appintents*" -maxdepth 2 -print -exec ls -la {} \; 2>/dev/null || true
    echo "## Info.plist"; plutil -p "$APP/Info.plist"
    for l in en tr; do echo "## $l.lproj/InfoPlist.strings"; plutil -p "$APP/$l.lproj/InfoPlist.strings" 2>/dev/null || echo missing; done
    for l in en tr; do echo "## $l.lproj/AppShortcuts.strings"; plutil -p "$APP/$l.lproj/AppShortcuts.strings" 2>/dev/null || echo missing; done
    echo "## warnings about intents"; grep -iE "appintents|AppShortcut|phrase" "$OUT"/xcodebuild-*.log | grep -iE "warning|error" | sort -u | head -n 40 || true
  } > "$OUT/bundle.txt" 2>&1
  cp -R "$APP/Metadata.appintents" "$OUT/Metadata.appintents" 2>/dev/null || true

  # How Kotlin/Native references Objective-C classes: weak or strong (strong = dyld refuses to launch where the class is missing).
  for variant in default svc18; do
    dir="$APP"; [ "$variant" = svc18 ] && dir="$SVC_APP"
    {
      echo "## $variant"
      for bin in "$dir/$APP_NAME" "$dir/$APP_NAME.debug.dylib"; do
        [ -f "$bin" ] || continue
        echo "# $(basename "$bin")"
        nm -m "$bin" 2>/dev/null | grep -E "OBJC_CLASS_\\\$_(CLServiceSession|CLLocationUpdater|CLBackgroundActivitySession|CXCallObserver|AVAudioPlayerNode|UNUserNotificationCenter)" | sort -u || true
        otool -L "$bin" | grep -E "CoreLocation|CallKit|AVF|UserNotifications" || true
      done
    } >> "$OUT/linkage.txt" 2>&1
  done
  cat "$OUT/linkage.txt"
  tar -cf "$APPS/default.tar" -C "$(dirname "$APP")" "$APP_NAME.app"
  [ -d "$SVC_APP" ] && tar -cf "$APPS/svc18.tar" -C "$(dirname "$SVC_APP")" "$APP_NAME.app"
  du -sh "$APP" | tee -a "$OUT/build.txt"
  python3 "$SP/ci/analyze.py" build "$OUT" "$SP/clips/manifest.json"
  ;;

locA|locB|locAB)
  UDID="$(pick_sim)"
  mkdir -p "$OUT/app" && tar -xf "$APPS/default.tar" -C "$OUT/app"
  prepare_sim "$OUT/app/$APP_NAME.app"
  route_start 15 "${ROUTE[@]}"
  mark foreground
  xcrun simctl launch "$UDID" "$BUNDLE_ID" -sessionMode "$WHAT"
  sleep 20
  xcrun simctl io "$UDID" screenshot "$OUT/1-foreground.png" || true
  mark moving-background
  xcrun simctl launch "$UDID" com.apple.Preferences || true
  sleep 150
  mark stop-set
  xcrun simctl location "$UDID" clear 2>/dev/null || true
  xcrun simctl location "$UDID" set "$STOP"
  sleep 420
  mark crawl
  route_start 0.5 "$STOP" "$STOP2" "$STOP" "$STOP2" "$STOP" "$STOP2" "$STOP"
  sleep 60
  mark moving-again
  route_start 15 "${ROUTE[@]}"
  sleep 30
  mark foreground-again
  xcrun simctl launch "$UDID" "$BUNDLE_ID" || true
  sleep 8
  xcrun simctl io "$UDID" screenshot "$OUT/2-after-stop.png" || true
  collect
  mark terminate
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" || true
  for i in $(seq 1 18); do # 90 s: does iOS relaunch it in the background while the route goes on?
    sleep 5
    if running; then echo "{\"k\":\"running\",\"t\":$(epoch)}" >> "$OUT/after-terminate.ndjson"; fi
  done
  mark relaunch
  xcrun simctl launch "$UDID" "$BUNDLE_ID" || true   # no mode argument: the app rejoins the saved mode
  sleep 25
  xcrun simctl io "$UDID" screenshot "$OUT/3-rejoined.png" || true
  mark end
  xcrun simctl location "$UDID" clear || true
  running && echo "running at end" > "$OUT/alive.txt" || echo "NOT running at end" > "$OUT/alive.txt"
  finish_part
  ;;

misc)
  UDID="$(pick_sim)"
  mkdir -p "$OUT/app" && tar -xf "$APPS/default.tar" -C "$OUT/app"
  prepare_sim "$OUT/app/$APP_NAME.app"
  route_start 15 "${ROUTE[@]}"
  mark foreground
  xcrun simctl launch "$UDID" "$BUNDLE_ID" -sessionMode misc -probeIntent startSession
  sleep 30
  xcrun simctl io "$UDID" screenshot "$OUT/1-foreground.png" || true
  mark background
  xcrun simctl launch "$UDID" com.apple.Preferences || true
  DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data)"
  for i in $(seq 1 80); do # up to 400 s for the audio items to finish behind Settings
    sleep 5
    grep -q '"k":"done"' "$DATA/Documents/audio.ndjson" 2>/dev/null && break
  done
  # Fix cadence of the manager at best accuracy (no SLOW in this mode) for a set point and a 0.5 m/s crawl, behind.
  mark set-best
  xcrun simctl location "$UDID" clear 2>/dev/null || true
  xcrun simctl location "$UDID" set "$STOP"
  sleep 40
  mark crawl-best
  route_start 0.5 "$STOP" "$STOP2" "$STOP" "$STOP2" "$STOP" "$STOP2" "$STOP"
  sleep 60
  mark foreground-again
  xcrun simctl launch "$UDID" "$BUNDLE_ID" || true
  sleep 6
  xcrun simctl io "$UDID" screenshot "$OUT/2-after-audio.png" || true
  { echo "## simctl privacy (does it know notifications?)"; xcrun simctl privacy 2>&1 | head -n 40
    xcrun simctl privacy "$UDID" grant notifications "$BUNDLE_ID" 2>&1 && echo "grant notifications: accepted" || echo "grant notifications: refused"
  } > "$OUT/privacy.txt" 2>&1 || true
  running && echo "running at end" > "$OUT/alive.txt" || echo "NOT running at end" > "$OUT/alive.txt"
  collect
  # The iOS 18 class referenced from Kotlin, on this (iOS 26) runtime: the control for the iOS 17 part.
  if [ -f "$APPS/svc18.tar" ]; then
    mark svc18
    mkdir -p "$OUT/svc" && tar -xf "$APPS/svc18.tar" -C "$OUT/svc"
    xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl install "$UDID" "$OUT/svc/$APP_NAME.app"
    xcrun simctl launch "$UDID" "$BUNDLE_ID" -sessionMode svc18 || true
    sleep 8
    running && echo "svc18 running" >> "$OUT/alive.txt" || echo "svc18 NOT running" >> "$OUT/alive.txt"
  fi
  xcrun simctl location "$UDID" clear || true
  mark end
  finish_part
  ;;

ios17)
  xcrun simctl list runtimes | tee "$OUT/runtimes.txt"
  runtime17() { xcrun simctl list runtimes -j | python3 -c '
import json, sys
rts = [r for r in json.load(sys.stdin)["runtimes"] if r.get("platform") == "iOS" and r["version"].startswith("17.") and r.get("isAvailable")]
rts.sort(key=lambda r: r["version"])
print(rts[-1]["identifier"] if rts else "")'; }
  RT="$(runtime17)"
  if [ -z "$RT" ]; then
    echo "no iOS 17 runtime on the image; trying a download" | tee -a "$OUT/runtimes.txt"
    xcodebuild -downloadPlatform iOS -buildVersion 17.5 > "$OUT/download.log" 2>&1 || tail -n 20 "$OUT/download.log" || true
    RT="$(runtime17)"
  fi
  if [ -z "$RT" ]; then
    echo '{"part":"ios17","runtime":null}' > "$OUT/part-ios17.json"
    exit 0
  fi
  echo "runtime $RT" | tee -a "$OUT/runtimes.txt"
  UDID="$(xcrun simctl create probe17 com.apple.CoreSimulator.SimDeviceType.iPhone-15 "$RT")"
  mkdir -p "$OUT/app" "$OUT/svc"
  tar -xf "$APPS/default.tar" -C "$OUT/app"
  prepare_sim "$OUT/app/$APP_NAME.app"
  # The combined option (manager + live updater) on iOS 17: fixes behind, a 3-minute stop, moving again, a terminate.
  route_start 15 "${ROUTE[@]}"
  mark foreground
  xcrun simctl launch "$UDID" "$BUNDLE_ID" -sessionMode locAB || true
  sleep 25
  mark moving-background
  xcrun simctl launch "$UDID" com.apple.Preferences || true
  sleep 90
  mark stop-set
  xcrun simctl location "$UDID" clear 2>/dev/null || true
  xcrun simctl location "$UDID" set "$STOP"
  sleep 180
  mark moving-again
  route_start 15 "${ROUTE[@]}"
  sleep 60
  mark foreground-again
  xcrun simctl launch "$UDID" "$BUNDLE_ID" || true
  sleep 5
  xcrun simctl io "$UDID" screenshot "$OUT/1-ios17-locAB.png" || true
  mark terminate
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" || true
  sleep 60
  mark relaunch
  xcrun simctl launch "$UDID" "$BUNDLE_ID" || true
  sleep 15
  running && echo "locAB running on iOS 17" > "$OUT/alive.txt" || echo "locAB NOT running on iOS 17" > "$OUT/alive.txt"
  collect
  if [ -f "$APPS/svc18.tar" ]; then
    # Does the app that references CLServiceSession from Kotlin start at all on iOS 17? A started process writes an
    # "early" line from the Swift App's init; dyld refusing a missing strong symbol never gets there.
    mark svc18
    tar -xf "$APPS/svc18.tar" -C "$OUT/svc"
    xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
    xcrun simctl location "$UDID" clear 2>/dev/null || true
    xcrun simctl install "$UDID" "$OUT/svc/$APP_NAME.app"
    set +e
    xcrun simctl launch "$UDID" "$BUNDLE_ID" -sessionMode svc18 > "$OUT/svc18-launch.txt" 2>&1
    echo "simctl launch exit=$?" >> "$OUT/svc18-launch.txt"
    set -e
    sleep 8
    DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data 2>/dev/null || true)"
    cp "$DATA/Documents/launches.ndjson" "$OUT/svc18-launches.ndjson" 2>/dev/null || true
    xcrun simctl spawn "$UDID" log show --last 2m --style compact       --predicate 'eventMessage CONTAINS[c] "SessionProbe" AND (eventMessage CONTAINS[c] "dyld" OR eventMessage CONTAINS[c] "symbol" OR eventMessage CONTAINS[c] "CLServiceSession" OR eventMessage CONTAINS[c] "crash" OR eventMessage CONTAINS[c] "exit")'       > "$OUT/svc18-system.log" 2>&1 || true
    ls -t "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | head -n 10 > "$OUT/svc18-reports.txt" || true
    for f in "$HOME"/Library/Logs/DiagnosticReports/*.ips; do
      [ -f "$f" ] && grep -q "SessionProbe" "$f" && cp "$f" "$OUT/" || true
    done
    # Control: the default build, same mode, same runtime.
    mark svc18-control
    xcrun simctl install "$UDID" "$OUT/app/$APP_NAME.app"
    xcrun simctl launch "$UDID" "$BUNDLE_ID" -sessionMode svc18 >> "$OUT/svc18-launch.txt" 2>&1 || true
    sleep 6
    cp "$DATA/Documents/launches.ndjson" "$OUT/svc18-control-launches.ndjson" 2>/dev/null || true
    head -c 3000 "$OUT/svc18-launch.txt"; head -n 20 "$OUT/svc18-system.log" || true
  fi
  xcrun simctl location "$UDID" clear || true
  mark end
  finish_part
  ;;
*)
  echo "unknown part $WHAT"; exit 2 ;;
esac
