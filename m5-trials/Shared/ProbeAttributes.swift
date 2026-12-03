import ActivityKit
import AppIntents
import Foundation

/// Member of the app and of the widget extension: the only thing the two share.
struct ProbeAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var step: Int
        var label: String
        var playing: Bool
    }

    var name: String
}

/// An audio button for the Live Activity. The system runs it in the app's process; the app sets `handler`,
/// the extension leaves it nil.
struct ProbeToggleIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Toggle sample audio"
    static var handler: (() -> Void)?

    init() {}

    func perform() async throws -> some IntentResult {
        ProbeToggleIntent.handler?()
        return .result()
    }
}

/// The same with the plain Live Activity intent protocol.
struct ProbeStepIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Next sample step"
    static var handler: (() -> Void)?

    init() {}

    func perform() async throws -> some IntentResult {
        ProbeStepIntent.handler?()
        return .result()
    }
}
