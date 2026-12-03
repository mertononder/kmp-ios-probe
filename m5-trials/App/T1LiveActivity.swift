import ActivityKit
import SwiftUI

/// T1: start, update and end a Live Activity from the app; the extension draws it. The script launches the app,
/// opens Settings (so the Dynamic Island shows the activity), then brings the app back, which updates and ends it.
enum T1 {
    static var activity: Activity<ProbeAttributes>?
    static var wentToBackground = false
    static var finished = false
    static var failures: [String] = []

    static func content(_ step: Int, _ label: String, playing: Bool = false) -> ActivityContent<ProbeAttributes.ContentState> {
        ActivityContent(state: .init(step: step, label: label, playing: playing), staleDate: nil)
    }

    static func start() {
        let info = ActivityAuthorizationInfo()
        Log.say("areActivitiesEnabled=\(info.areActivitiesEnabled) frequentPushesEnabled=\(info.frequentPushesEnabled)")
        Log.say("activities before start=\(Activity<ProbeAttributes>.activities.count)")

        // The intent's closure as the app would set it; perform() is called directly here (the button needs a touch).
        ProbeToggleIntent.handler = { Log.say("ProbeToggleIntent.perform reached the app's handler") }
        ProbeStepIntent.handler = { Log.say("ProbeStepIntent.perform reached the app's handler") }
        Task { @MainActor in
            do {
                _ = try await ProbeToggleIntent().perform()
                _ = try await ProbeStepIntent().perform()
            } catch {
                Log.say("intent perform threw \(error)")
            }
        }

        do {
            let started = Date()
            let a = try Activity.request(
                attributes: ProbeAttributes(name: "Sample ride"),
                content: content(1, "Started", playing: true),
                pushType: nil)
            activity = a
            Log.say(String(format: "request OK in %.3f s id=%@ state=%@", Date().timeIntervalSince(started), a.id, "\(a.activityState)"))
            Task { for await s in a.activityStateUpdates { Log.say("activityStateUpdates -> \(s)") } }
            Task { for await c in a.contentUpdates { Log.say("contentUpdates -> step \(c.state.step) \(c.state.label)") } }
        } catch {
            failures.append("request: \(error)")
            Log.say("request FAILED: \(error)")
            Log.say("VERDICT T1-start FAIL \(error)")
            return
        }
        after(3) {
            Task { @MainActor in
                await activity?.update(content(2, "Updated in front", playing: true))
                Log.say("update 2 returned; state=\(String(describing: activity?.activityState)) activities=\(Activity<ProbeAttributes>.activities.count)")
            }
        }
        // If the script never sends the app to the background, end anyway.
        after(60) { finish(reason: "timeout without background") }
    }

    static func phaseChanged(_ phase: ScenePhase) {
        if phase == .background { wentToBackground = true }
        if phase == .active && wentToBackground { finish(reason: "back in front") }
    }

    static func finish(reason: String) {
        guard !finished, let a = activity else { return }
        finished = true
        Task { @MainActor in
            Log.say("finish: \(reason)")
            await a.update(content(3, "Back in front", playing: false))
            Log.say("update 3 returned; state=\(a.activityState)")
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await a.end(content(3, "Ended", playing: false), dismissalPolicy: .immediate)
            Log.say("end(.immediate) returned; state=\(a.activityState)")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let left = Activity<ProbeAttributes>.activities.count
            Log.say("after end: state=\(a.activityState) activities=\(left)")
            if left == 0 && failures.isEmpty {
                Log.say("VERDICT T1-runtime PASS start+update+end; activities after end=0; final state=\(a.activityState)")
            } else {
                Log.say("VERDICT T1-runtime FAIL activities after end=\(left) failures=\(failures)")
            }
        }
    }
}
