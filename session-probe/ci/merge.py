#!/usr/bin/env python3
"""Merges the parts into ride-spike-v2.json, keyed by the probe's items a-k.

    merge.py PARTS_DIR OUT_FILE
"""
import glob
import json
import os
import sys


def load(parts, name):
    hits = glob.glob(os.path.join(parts, "**", f"part-{name}.json"), recursive=True)
    if not hits:
        return None
    with open(hits[0], encoding="utf-8") as f:
        return json.load(f)


def main():
    parts, target = sys.argv[1], sys.argv[2]
    build, a, b, ab, misc, ios17 = (load(parts, n) for n in ("build", "locA", "locB", "locAB", "misc", "ios17"))

    def crit(p):
        return p and p.get("criteria")

    def phase(p, name):
        return p and p.get("phases", {}).get(name)

    summary = {
        "a_backgroundFixes150s": {"A": crit(a) and crit(a)["1_backgroundFixes150s"], "B": crit(b) and crit(b)["1_backgroundFixes150s"], "AB": crit(ab) and crit(ab)["1_backgroundFixes150s"]},
        "b_longestTickGapIn7minStop": {"A": crit(a) and crit(a)["2_longestTickGapInStop"], "B": crit(b) and crit(b)["2_longestTickGapInStop"], "AB": crit(ab) and crit(ab)["2_longestTickGapInStop"]},
        "b_streamAliveAfterStop": {"A": crit(a) and crit(a)["2_streamAliveAfterStop"], "B": crit(b) and crit(b)["2_streamAliveAfterStop"], "AB": crit(ab) and crit(ab)["2_streamAliveAfterStop"]},
        "b_cadenceSetStop": {"A": phase(a, "stop-set"), "B": phase(b, "stop-set")},
        "b_cadenceCrawl05": {"A": phase(a, "crawl"), "B": phase(b, "crawl")},
        "c_backgroundRelaunch": {"A": crit(a) and crit(a)["3_backgroundRelaunch"], "B": crit(b) and crit(b)["3_backgroundRelaunch"], "AB": crit(ab) and crit(ab)["3_backgroundRelaunch"]},
        "c_rejoinSeconds": {"A": crit(a) and crit(a)["3_rejoinSeconds"], "B": crit(b) and crit(b)["3_rejoinSeconds"], "AB": crit(ab) and crit(ab)["3_rejoinSeconds"]},
        "c_backgroundRelaunchTiming": {n: p and p.get("afterTerminate", {}).get("backgroundRelaunchTiming") for n, p in (("A", a), ("B", b), ("AB", ab))},
        "b_managerBestCadence": misc and misc.get("managerBestCadence"),
        "c_willTerminateOnSimctlTerminate": {"A": a and len(a.get("willTerminateLogged", [])), "B": b and len(b.get("willTerminateLogged", []))},
        "d_sessionCycles": misc and misc.get("cycles"),
        "e_durationErrorMs": misc and misc.get("durationErrorMs"),
        "e_chains": misc and misc.get("chains"),
        "f_speechRenders": misc and [{k: r.get(k) for k in ("lang", "voice", "finished", "frames", "rate", "seconds")} for r in misc.get("renders", [])],
        "g_notifications": b and {k: v for k, v in b.get("notifications", {}).items() if k != "deadmanSamples"},
        "h_appIntentsMetadata": build and build.get("appIntentsMetadata"),
        "h_intentEvents": misc and misc.get("intent"),
        "i_plist": misc and misc.get("plist"),
        "i_accuracy": misc and misc.get("accuracy"),
        "j_serviceSession": {"iOS26": misc and misc.get("serviceSession"), "iOS17": ios17 and {k: ios17.get(k) for k in ("alive", "svc18Launch", "svc18Launches", "svc18ControlLaunches", "crashReports")}},
        "ios17_locAB": ios17 and ios17.get("locAB", {}).get("criteria"),
        "k_callObserver": misc and misc.get("calls"),
    }
    result = {
        "probe": "session probe v2 (kmp-ios-probe, branch ride-probe-v2)",
        "run": os.environ.get("GITHUB_RUN_ID"),
        "commit": os.environ.get("GITHUB_SHA"),
        "summary": summary,
        "parts": {"build": build, "locA": a, "locB": b, "locAB": ab, "misc": misc, "ios17": ios17},
    }
    with open(target, "w", encoding="utf-8") as f:
        json.dump(result, f, indent=1, ensure_ascii=False)
    print(json.dumps(summary, indent=1, ensure_ascii=False)[:20000])


if __name__ == "__main__":
    main()
