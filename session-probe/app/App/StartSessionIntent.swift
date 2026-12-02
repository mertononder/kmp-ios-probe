import AppIntents
import SessionKit

/// An App Intent in Swift that opens the app and hands the event to Kotlin.
struct StartSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start session"
    static let description = IntentDescription("Starts a test session in the probe.")
    static let openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Probe.shared.onIntent(name: "startSession")
        return .result()
    }
}

/// Every phrase names the app through .applicationName; the Turkish phrases come from tr.lproj/AppShortcuts.strings.
struct ProbeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartSessionIntent(),
            phrases: [
                "Start session in \(.applicationName)",
                "Start a \(.applicationName) session",
            ],
            shortTitle: "Start session",
            systemImageName: "play.circle"
        )
    }
}
