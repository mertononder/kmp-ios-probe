import AppIntents

/// iOS 26: the replacement of openAppWhenRun. Built only if this compiles with the runner's SDK (CI drops it otherwise).
@available(iOS 26.0, *)
extension StartSessionIntent {
    static var supportedModes: IntentModes { .foreground(.immediate) }
}
