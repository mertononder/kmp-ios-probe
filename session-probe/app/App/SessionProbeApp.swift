import SwiftUI
import UIKit
import SessionKit

/// Records the launch options (a location relaunch carries UIApplication.LaunchOptionsKey.location) and starts the
/// Kotlin side before any scene exists, as a background relaunch has no window.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let keys = (launchOptions ?? [:]).keys.map { $0.rawValue }
        Probe.shared.boot(launchKeys: keys)
        return true
    }
}

@main
struct SessionProbeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        // Sets the notification delegate before launching finishes.
        Probe.shared.early()
    }

    var body: some Scene {
        WindowGroup {
            StatusView()
        }
    }
}

struct StatusView: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Session probe").font(.title2).bold()
                    Text(Probe.shared.status())
                        .font(.system(size: 12, design: .monospaced))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
        }
    }
}
