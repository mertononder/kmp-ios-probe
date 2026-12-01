# kmp-ios-probe

A minimal Kotlin Multiplatform + Compose Multiplatform app used to check that a toolchain works end to end
when the development machine is Windows and the only Mac is a CI runner:

- shared Kotlin compiled and tested on Windows/Linux (`:shared:desktopTest`, `:shared:compileKotlinIosSimulatorArm64`)
- Xcode project generated with XcodeGen from `iosApp/project.yml`
- app built for the iOS simulator without an Apple account, launched, and screenshots uploaded as artifacts

Run: Actions → "iOS simulator build" → Run workflow. Screenshots appear in the `ios-shots` artifact.

Routing package checks (template, route, trace, error shapes, tiles over HTTP, memory): a push to the `routing-probe`
branch runs "Routing probe" (`ci/routing-probe.sh`); the JSON reports are in the `routing` artifact. Map data used by
the checks is (c) OpenStreetMap contributors (ODbL): the routing package's own Andorra test tiles, and tiles built
during the run from a Geofabrik extract. Neither is stored here.
