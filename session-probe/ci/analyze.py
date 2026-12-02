#!/usr/bin/env python3
"""Turns one part's raw logs into part-<part>.json (numbers only; the judgement is written by people).

    analyze.py build|locA|locB|misc|ios17 OUT_DIR clips/manifest.json
"""
import glob
import json
import os
import statistics
import sys


def lines(path):
    out = []
    if not os.path.exists(path):
        return out
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                out.append(json.loads(line))
            except json.JSONDecodeError:
                out.append({"k": "unparsed", "raw": line[:200]})
    return out


def read(path, limit=20000):
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()[:limit]


def stats(values):
    values = [v for v in values if v is not None]
    if not values:
        return None
    return {
        "n": len(values),
        "min": round(min(values), 4),
        "median": round(statistics.median(values), 4),
        "max": round(max(values), 4),
    }


def gaps(times, start, end):
    """Largest silence in [start, end] counting the edges: the measure of 'did it keep running'."""
    pts = [start] + sorted(t for t in times if start <= t <= end) + [end]
    return round(max(b - a for a, b in zip(pts, pts[1:])), 2) if len(pts) > 1 else None


def phases_of(out):
    marks = lines(os.path.join(out, "phases.ndjson"))
    result = []
    for i, m in enumerate(marks):
        end = marks[i + 1]["t"] if i + 1 < len(marks) else m["t"] + 1
        result.append((m["phase"], m["t"], end))
    return result


def location_part(out, name):
    docs = os.path.join(out, "docs")
    loc = lines(os.path.join(docs, "loc.ndjson"))
    ticks = lines(os.path.join(docs, "ticks.ndjson"))
    launches = lines(os.path.join(docs, "launches.ndjson"))
    fixes = [e for e in loc if e.get("k") == "fix"]
    empty = [e for e in loc if e.get("k") == "update"]
    per_phase = {}
    for phase, start, end in phases_of(out):
        f = [e for e in fixes if start <= e["t"] < end]
        u = [e for e in empty if start <= e["t"] < end]
        tk = [e for e in ticks if start <= e["t"] < end]
        ft = [e["t"] for e in f]
        intervals = [b - a for a, b in zip(ft, ft[1:])]
        per_phase[phase] = {
            "seconds": round(end - start, 1),
            "fixes": len(f),
            "fixesBackground": sum(1 for e in f if e.get("s") == "background"),
            "fixInterval": stats(intervals),
            "longestSilenceWithoutFix": gaps(ft, start, end),
            "stationaryFlags": sum(1 for e in f + u if e.get("st")),
            "updatesWithoutLocation": len(u),
            "speeds": stats([e.get("spd") for e in f if (e.get("spd") or -1) >= 0]),
            "distinctPositions": len({(round(e["lat"], 5), round(e["lon"], 5)) for e in f}),
            "diagnostics": sorted({e.get("diag") for e in f + u if e.get("diag")}),
            "ticks": len(tk),
            "ticksBackground": sum(1 for e in tk if e.get("s") == "background"),
            "longestTickGap": gaps([e["t"] for e in tk], start, end),
            "slowSwitches": [{"on": e.get("on"), "t": e["t"]} for e in loc if e.get("k") == "slow" and start <= e["t"] < end],
        }
    marks = {p: s for p, s, _ in phases_of(out)}
    terminate, relaunch, end_t = marks.get("terminate"), marks.get("relaunch"), marks.get("end")
    boots = [e for e in launches if e.get("k") == "boot"]
    relaunched_in_background = [e for e in boots if terminate and relaunch and terminate <= e["t"] < relaunch]
    manual = [e for e in boots if relaunch and e["t"] >= relaunch]
    first_fix_after = None
    first_fix_after_background_boot = None
    if relaunched_in_background:
        boot_t = relaunched_in_background[0]["t"]
        after = [e["t"] for e in fixes if e["t"] >= boot_t]
        if after:
            first_fix_after_background_boot = {"bootAfterTerminate": round(boot_t - terminate, 2), "firstFixAfterBoot": round(after[0] - boot_t, 2)}
    if manual:
        after = [e["t"] for e in fixes if e["t"] >= manual[0]["t"]]
        if after:
            first_fix_after = round(after[0] - relaunch, 2)
    running_after = lines(os.path.join(out, "after-terminate.ndjson"))
    stop = per_phase.get("stop-set", {})
    moving_bg = per_phase.get("moving-background", {})
    later = per_phase.get("crawl", {}).get("fixes", 0) + per_phase.get("moving-again", {}).get("fixes", 0)
    result = {
        "part": name,
        "option": {"locA": "A", "locB": "B", "locAB": "B + live updater"}.get(name, name),
        "phases": per_phase,
        "launches": launches,
        "willTerminateLogged": [e for e in launches if e.get("k") == "willTerminate"],
        "handlerErrors": [e for e in loc if e.get("k") in ("handlerError", "fail")][:20],
        "pauses": [e for e in loc if e.get("k") in ("paused", "resumed")],
        "start": next((e for e in loc if e.get("k") == "start"), None),
        "afterTerminate": {
            "processSeenRunning": len(running_after),
            "backgroundRelaunches": relaunched_in_background,
            "manualLaunch": manual[:1],
            "secondsFromManualLaunchToFirstFix": first_fix_after,
            "backgroundRelaunchTiming": first_fix_after_background_boot,
        },
        "criteria": {
            "1_backgroundFixes150s": moving_bg.get("fixesBackground"),
            "1_backgroundFixInterval": moving_bg.get("fixInterval"),
            "2_longestTickGapInStop": stop.get("longestTickGap"),
            "2_streamAliveAfterStop": later > 0,
            "3_backgroundRelaunch": len(relaunched_in_background) > 0,
            "3_rejoinSeconds": first_fix_after,
            "4_handlerErrors": sum(1 for e in loc if e.get("k") == "handlerError"),
            "aliveAtEnd": (read(os.path.join(out, "alive.txt")) or "").strip(),
            "crashReports": [os.path.basename(p) for p in glob.glob(os.path.join(out, "*.ips"))],
        },
    }
    live = lines(os.path.join(docs, "loc-live.ndjson"))
    if live:
        result["liveUpdaterAlongside"] = {
            phase: sum(1 for e in live if e.get("k") == "fix" and start <= e["t"] < end) for phase, start, end in phases_of(out)
        }
    if name == "locB":
        notices = lines(os.path.join(docs, "notices.ndjson"))
        dead = [e for e in notices if e.get("k") == "deadman"]
        result["notifications"] = {
            "settings": next((e for e in notices if e.get("k") == "settings"), None),
            "basics": next((e for e in notices if e.get("k") == "basics"), None),
            "deadmanPushes": len(dead),
            "deadmanPushesInBackground": sum(1 for e in dead if e.get("s") == "background"),
            "deadmanAddErrors": [e.get("addError") for e in dead if e.get("addError")][:5],
            "deadmanLeadSeconds": stats([e["next"] - e["t"] for e in dead if e.get("next")]),
            "deadmanPushedForwardEachTime": all(
                (b.get("next") or 0) > (a.get("next") or 0) for a, b in zip(dead, dead[1:])
            ) if len(dead) > 1 else None,
            "deadmanSamples": dead[:3] + dead[-2:],
            "shortLead": [e for e in notices if e.get("k", "").startswith("short")],
            "presented": [e for e in notices if e.get("k") in ("willPresent", "response")],
        }
    return result


def manager_cadence(out, docs):
    fixes = [e for e in lines(os.path.join(docs, "loc.ndjson")) if e.get("k") == "fix"]
    result = {}
    for phase, start, end in phases_of(out):
        if phase not in ("set-best", "crawl-best"):
            continue
        f = [e for e in fixes if start <= e["t"] < end]
        t = [e["t"] for e in f]
        result[phase] = {
            "seconds": round(end - start, 1),
            "fixes": len(f),
            "interval": stats([b - a for a, b in zip(t, t[1:])]),
            "speeds": sorted({e.get("spd") for e in f})[:8],
            "longestSilenceWithoutFix": gaps(t, start, end),
        }
    return result


def misc_part(out, manifest):
    docs = os.path.join(out, "docs")
    audio = lines(os.path.join(docs, "audio.ndjson"))
    misc = lines(os.path.join(docs, "misc.ndjson"))
    cycles = [e for e in audio if e.get("k") == "cycle"]
    containers = []
    for e in (x for x in audio if x.get("k") == "container"):
        name = e["clip"]
        expected = manifest.get(name)
        source = manifest.get(name.split(".")[0] + ".ogg")
        e = dict(e)
        e["ffprobeSeconds"] = expected
        e["minusFfprobeMs"] = round((e["duration"] - expected) * 1000, 1) if e.get("duration") and expected else None
        e["minusSourceMs"] = round((e["duration"] - source) * 1000, 1) if e.get("duration") and source else None
        containers.append(e)
    chains = {}
    for e in (x for x in audio if x.get("k") == "chain"):
        key = f'{e.get("variant")} {e.get("first")}'
        chains.setdefault(key, []).append(e)
    chain_stats = {
        key: {
            "runs": len(v),
            "gapFinishMs": stats([e["gapFinish"] * 1000 for e in v if e.get("gapFinish") is not None]),
            "gapDeviceMs": stats([e["gapDevice"] * 1000 for e in v if e.get("gapDevice") is not None]),
            "errors": [e.get("error") or e.get("startError") for e in v if e.get("error") or e.get("startError")][:3],
        }
        for key, v in chains.items()
    }
    return {
        "part": "misc",
        "phases": {p: round(e - s, 1) for p, s, e in phases_of(out)},
        "configure": next((e for e in audio if e.get("k") == "configure"), None),
        "cycles": {
            "count": len(cycles),
            "backgroundCount": sum(1 for e in cycles if e.get("s") == "background"),
            "activateFailures": [e.get("activateError") for e in cycles if not e.get("activate")],
            "deactivateFailures": [e.get("deactivateError") for e in cycles if not e.get("deactivate")],
            "played": sum(1 for e in cycles if e.get("played")),
            "finished": sum(1 for e in cycles if e.get("finished")),
        },
        "containers": containers,
        "durationErrorMs": {
            ext: stats([abs(e["minusFfprobeMs"]) for e in containers if e["clip"].endswith(ext) and e.get("minusFfprobeMs") is not None])
            for ext in ("m4a", "mp4", "caf")
        },
        "chains": chain_stats,
        "interruptions": [e for e in audio if e.get("k") in ("interruption", "routeChange", "decodeError")][:20],
        "voices": next((e for e in audio if e.get("k") == "voices"), None),
        "renders": [e for e in audio if e.get("k") == "render"],
        "audioDone": any(e.get("k") == "done" for e in audio),
        "plist": next((e for e in misc if e.get("k") == "plist"), None),
        "accuracy": next((e for e in misc if e.get("k") == "accuracy"), None),
        "calls": next((e for e in misc if e.get("k") == "calls"), None),
        "serviceSession": next((e for e in misc if e.get("k") == "serviceSession"), None),
        "intent": lines(os.path.join(docs, "intent.ndjson")),
        "launches": lines(os.path.join(docs, "launches.ndjson")),
        "managerBestCadence": manager_cadence(out, docs),
        "privacy": read(os.path.join(out, "privacy.txt"), 4000),
        "fixesDuringAudio": sum(1 for e in lines(os.path.join(docs, "loc.ndjson")) if e.get("k") == "fix" and e.get("s") == "background"),
        "alive": (read(os.path.join(out, "alive.txt")) or "").strip(),
        "crashReports": [os.path.basename(p) for p in glob.glob(os.path.join(out, "*.ips"))],
    }


def ios17_part(out):
    docs = os.path.join(out, "docs")
    loc = location_part(out, "locAB")
    return {
        "part": "ios17",
        "runtimes": (read(os.path.join(out, "runtimes.txt")) or "")[-600:],
        "locAB": {k: loc.get(k) for k in ("phases", "start", "handlerErrors", "afterTerminate", "liveUpdaterAlongside", "criteria")},
        "svc18Launch": read(os.path.join(out, "svc18-launch.txt"), 3000),
        "svc18Launches": lines(os.path.join(out, "svc18-launches.ndjson")),
        "svc18ControlLaunches": lines(os.path.join(out, "svc18-control-launches.ndjson")),
        "svc18SystemLog": read(os.path.join(out, "svc18-system.log"), 6000),
        "svc18Reports": read(os.path.join(out, "svc18-reports.txt"), 2000),
        "launches": lines(os.path.join(docs, "launches.ndjson")),
        "serviceSession": [e for e in lines(os.path.join(docs, "misc.ndjson")) if e.get("k") == "serviceSession"],
        "alive": (read(os.path.join(out, "alive.txt")) or "").strip(),
        "svc18Console": (read(os.path.join(out, "svc18-console.txt"), 3000) or "").strip(),
        "crashReports": [os.path.basename(p) for p in glob.glob(os.path.join(out, "*.ips"))],
        "crashHeads": [read(p, 1500) for p in glob.glob(os.path.join(out, "*.ips"))][:2],
    }


def build_part(out):
    return {
        "part": "build",
        "build": read(os.path.join(out, "build.txt")),
        "optionalErrors": read(os.path.join(out, "errors-optional.txt"), 6000),
        "linkage": read(os.path.join(out, "linkage.txt"), 8000),
        "bundle": read(os.path.join(out, "bundle.txt"), 30000),
        "appIntentsMetadata": sorted(
            os.path.relpath(p, out) for p in glob.glob(os.path.join(out, "Metadata.appintents", "**"), recursive=True)
        ),
    }


def main():
    what, out, manifest_path = sys.argv[1], sys.argv[2], sys.argv[3]
    manifest = json.load(open(manifest_path)) if os.path.exists(manifest_path) else {}
    if what in ("locA", "locB", "locAB"):
        result = location_part(out, what)
    elif what == "misc":
        result = misc_part(out, manifest)
    elif what == "ios17":
        result = ios17_part(out)
    else:
        result = build_part(out)
    path = os.path.join(out, f"part-{what}.json")
    with open(path, "w", encoding="utf-8") as f:
        json.dump(result, f, indent=1, ensure_ascii=False)
    print(json.dumps(result.get("criteria") or {k: result[k] for k in list(result)[:6]}, indent=1, ensure_ascii=False)[:6000])


if __name__ == "__main__":
    main()
