import SwiftUI
import UIKit

/// One trial per launch: `simctl launch ... -trial T1` (the argument lands in UserDefaults).
/// Every line goes to stdout, the unified log and Documents/trial-<name>.txt; lines that start with
/// "VERDICT" are the trial's result.
enum Log {
    static var name = "none"
    static var lines: [String] = []
    static var onChange: (() -> Void)?

    static func say(_ text: String) {
        let run = {
            let line = String(format: "%7.2f ", Date().timeIntervalSince(start)) + "[\(name)] " + text
            print(line)
            fflush(stdout)
            NSLog("%@", line)
            lines.append(line)
            let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? (lines.joined(separator: "\n") + "\n").write(
                to: dir.appendingPathComponent("trial-\(name).txt"), atomically: true, encoding: .utf8)
            onChange?()
        }
        if Thread.isMainThread { run() } else { DispatchQueue.main.async(execute: run) }
    }

    static let start = Date()
}

func after(_ seconds: Double, _ block: @escaping () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: block)
}

/// What a Kotlin flag would drive in the real app (D14): the cockpit hides the home indicator and defers the edges.
final class ChromeState: ObservableObject {
    @Published var cockpit = false
}

@main
struct ProbeApp: App {
    @StateObject private var chrome = ChromeState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(chrome)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var chrome: ChromeState
    @Environment(\.scenePhase) private var phase
    @State private var started = false

    var body: some View {
        // A plain UIViewController stands in for the Compose host (ComposeUIViewController).
        HostedController()
            .ignoresSafeArea()
            .persistentSystemOverlays(chrome.cockpit ? .hidden : .automatic)
            .defersSystemGestures(on: chrome.cockpit ? .all : [])
            .onAppear {
                guard !started else { return }
                started = true
                let trial = UserDefaults.standard.string(forKey: "trial") ?? "none"
                Log.name = trial
                Trials.run(trial, chrome: chrome)
            }
            .onChange(of: phase) { _, newPhase in
                Trials.phaseChanged(newPhase)
            }
    }
}

struct HostedController: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> StatusController { StatusController() }
    func updateUIViewController(_ controller: StatusController, context: Context) {}
}

final class StatusController: UIViewController {
    private let label = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        // A flat colour down to the bottom edge, so the home indicator (if drawn) stands out in a screenshot.
        view.backgroundColor = UIColor(red: 0.08, green: 0.30, blue: 0.55, alpha: 1)
        label.numberOfLines = 0
        label.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
        ])
        Log.onChange = { [weak self] in self?.label.text = Log.lines.suffix(28).joined(separator: "\n") }
    }
}

enum Trials {
    static func run(_ trial: String, chrome: ChromeState) {
        Log.say("trial \(trial) on iOS \(UIDevice.current.systemVersion), \(UIDevice.current.model)")
        switch trial {
        case "T1": T1.start()
        case "T2": T2.start()
        case "T3": T3.start(chrome)
        case "T4tel", "T4https", "T4sms": T4.start(trial)
        case "T5": T5.start()
        default: Log.say("no trial selected")
        }
    }

    static func phaseChanged(_ phase: ScenePhase) {
        Log.say("scenePhase -> \(phase)")
        if Log.name == "T1" { T1.phaseChanged(phase) }
    }
}
