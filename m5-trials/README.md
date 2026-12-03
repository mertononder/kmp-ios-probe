# Toolchain trials T1-T5

A Swift-only app (`ProbeApp`, `com.example.probe`) and an empty widget extension, built with XcodeGen and run on the
iOS simulator by `ci/run.sh` (workflow "M5 trials", on a push to `m5-trials`). Each launch runs one trial
(`-trial T1` ... `-trial T5`); the app writes `Documents/trial-<n>.txt`, the script collects it, takes screenshots and
writes `summary.txt` with one `VERDICT` line per check.

| Trial | Question |
|---|---|
| T1 | Does an XcodeGen widget extension start, update and end a Live Activity from the app, with an `AudioPlaybackIntent` / `LiveActivityIntent` button compiled in? How much build time does the extension add? |
| T2 | Does `AVPlayer` start an HTTPS HLS audio stream under a non-mixable `.playback` session, with Now Playing info and remote command handlers? |
| T3 | Do `.persistentSystemOverlays(.hidden)` and `.defersSystemGestures(on: .all)` on the SwiftUI root take effect over a `UIViewControllerRepresentable` child, and does a simulator screenshot show the home indicator at all? |
| T4 | `MFMessageComposeViewController.canSendText()`, `canOpenURL` and `open` for `tel:`, `sms:` and an `https://wa.me/` link, with no query schemes declared. |
| T5 | Core Motion and compass availability on the simulator, and samples from 3 s of 50 Hz updates. |

Audio: Apple's public HLS example streams (developer.apple.com, "HTTP Live Streaming examples"). Phone numbers are
from the fictional 555-01xx range.
