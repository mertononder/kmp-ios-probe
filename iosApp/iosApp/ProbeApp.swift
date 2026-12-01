import SwiftUI
import UIKit
import Shared

/// Hosts the Compose view controller exported by the shared Kotlin framework.
@main
struct ProbeApp: App {
    var body: some Scene {
        WindowGroup {
            SharedRootView()
                .ignoresSafeArea()
        }
    }
}

struct SharedRootView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        let factory = RoutingFactory()
        return MainViewControllerKt.MainViewController(
            routing: ValhallaBridge(), factory: factory, runner: RoutingProbe(factory: factory))
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
