package dev.probe.kmp

import androidx.compose.ui.window.ComposeUIViewController
import platform.Foundation.NSUserDefaults
import platform.UIKit.UIViewController

/** Swift: `MainViewControllerKt.MainViewController(routing:factory:runner:)`. */
@Suppress("FunctionName", "unused")
fun MainViewController(
    routing: NativeRouting,
    factory: NativeRoutingFactory,
    runner: NativeProbeRunner,
): UIViewController {
    nativeRouting = routing
    val screen = NSUserDefaults.standardUserDefaults.stringForKey("probeScreen") ?: "light"
    return ComposeUIViewController {
        if (screen.startsWith("routing")) RoutingProbeScreen(screen, factory, runner) else ProbeApp(screen)
    }
}
