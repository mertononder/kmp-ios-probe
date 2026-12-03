import SwiftUI
import UIKit

/// T3: the root view's .persistentSystemOverlays / .defersSystemGestures over a UIViewControllerRepresentable child,
/// toggled through an ObservableObject. Timeline: automatic 0-6 s, cockpit 6-24 s, automatic again after 24 s.
/// The script takes screenshots at about 4, 14, 20 and 30 s.
enum T3 {
    static var states: [String: (Bool, UInt)] = [:]

    static func report(_ tag: String) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
              let root = window.rootViewController
        else {
            Log.say("[\(tag)] no root view controller")
            return
        }
        let hidden = root.prefersHomeIndicatorAutoHidden
        let edges = root.preferredScreenEdgesDeferringSystemGestures.rawValue
        states[tag] = (hidden, edges)
        let childHidden = root.childForHomeIndicatorAutoHidden.map { "\(type(of: $0)) hidden=\($0.prefersHomeIndicatorAutoHidden)" } ?? "nil"
        let childEdges = root.childForScreenEdgesDeferringSystemGestures.map { "\(type(of: $0)) edges=\($0.preferredScreenEdgesDeferringSystemGestures.rawValue)" } ?? "nil"
        var hostedLine = "not found"
        if let hosted = find(StatusController.self, in: root) {
            hostedLine = "hidden=\(hosted.prefersHomeIndicatorAutoHidden) edges=\(hosted.preferredScreenEdgesDeferringSystemGestures.rawValue)"
        }
        Log.say("[\(tag)] root=\(type(of: root)) prefersHomeIndicatorAutoHidden=\(hidden) preferredScreenEdgesDeferringSystemGestures=\(edges) (all=\(UIRectEdge.all.rawValue)) childForHomeIndicatorAutoHidden=\(childHidden) childForScreenEdges=\(childEdges) representableChild: \(hostedLine) windows=\(scene.windows.count) safeAreaBottom=\(window.safeAreaInsets.bottom)")
    }

    static func find<T: UIViewController>(_ type: T.Type, in vc: UIViewController) -> T? {
        if let match = vc as? T { return match }
        for child in vc.children {
            if let match = find(type, in: child) { return match }
        }
        return nil
    }

    static func start(_ chrome: ChromeState) {
        after(1) { report("A-automatic") }
        after(6) {
            chrome.cockpit = true
            Log.say("cockpit = true")
        }
        after(7) { report("B-cockpit+1s") }
        after(16) { report("B-cockpit+10s") }
        after(24) {
            chrome.cockpit = false
            Log.say("cockpit = false")
            // Read the preference one and three seconds after the switch back (SwiftUI applies it on its next update).
            after(1) { report("C-automatic-again+1s") }
            after(3) {
                report("C-automatic-again+3s")
                let a = states["A-automatic"], b = states["B-cockpit+1s"], c = states["C-automatic-again+3s"]
                let ok = a?.0 == false && a?.1 == 0 && b?.0 == true && b?.1 == UIRectEdge.all.rawValue && c?.0 == false && c?.1 == 0
                Log.say("VERDICT T3-preference \(ok ? "PASS" : "FAIL") root hosting controller reports (hidden, edges) A=\(String(describing: a)) B+1s=\(String(describing: b)) C+3s=\(String(describing: c))")
            }
        }
    }
}
