# Session probe (v2)

A small SwiftUI app around a static Kotlin/Native framework (`kit/`, framework `SessionKit`) that measures, on the
iOS simulator of a free GitHub macOS runner, what a long-running location + audio session can rely on:

| Part | What it measures |
|---|---|
| `locA` | iOS 17 live updates (`CLLocationUpdater`, automotive navigation) + `CLBackgroundActivitySession`: 150 s moving behind another app, a 7-minute stop (`simctl location set`), a 0.5 m/s crawl, moving again, `simctl terminate` with the route running (background relaunch?) and the manual relaunch (time to the first fix) |
| `locB` | the same timeline with `CLLocationManager` (background updates, no automatic pause) + a background activity session, which drops to 100 m / 30 m after 20 s without movement; local notifications without authorization and a notice pushed 10 min ahead every minute |
| `locAB` | the manager of `locB` and the live updater of `locA` together: does the tick stay regular and does iOS still relaunch the app after a terminate |
| `misc` | the voice-prompt audio session cycled ten times in the background, three clips in AAC m4a / Opus mp4 / Opus caf, two-clip chains (AVAudioPlayer on finish, AVAudioPlayer playAtTime, AVAudioEngine), speech voices and one rendered sentence, the temporary-usage purpose strings, accuracy, CallKit's call observer, an App Intent event, the iOS 18 class on iOS 26 |
| `ios17` | live updates on an iOS 17 runtime, and the variant that references `CLServiceSession` from Kotlin launched there |

The clips are synthetic tones made by `ci/make-clips.sh` (ffmpeg). A 5 s timer logs its timestamps throughout, so
gaps show when the app was suspended. Results: artifact `ride-spike-v2` (`ride-spike-v2.json`), raw logs per part.
