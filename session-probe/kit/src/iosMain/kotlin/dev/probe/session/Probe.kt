package dev.probe.session

import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import platform.Foundation.NSNotificationCenter
import platform.Foundation.NSOperationQueue
import platform.Foundation.NSTimer
import platform.Foundation.NSUserDefaults
import platform.UIKit.UIApplicationDidEnterBackgroundNotification
import platform.UIKit.UIApplicationWillEnterForegroundNotification
import platform.UIKit.UIApplicationWillTerminateNotification
import platform.posix.getpid

/**
 * Entry point for the Swift shell. Swift calls `Probe.shared.early()` from the App's init, `boot(launchKeys:)` from
 * didFinishLaunching, `onIntent(name:)` from the App Intent and `status()` for the screen.
 *
 * The mode comes from the launch argument `-sessionMode <mode>` and is saved, so a launch without it (a background
 * relaunch, or the manual launch after `simctl terminate`) rejoins the same mode, as an app would rejoin its session.
 */
object Probe {
    private const val LAUNCHES = "launches.ndjson"
    private val scope = MainScope()
    private val lines = LinkedHashMap<String, String>()
    private var booted = false
    private var mode = "idle"
    private var location: LocationOption? = null
    private var extra: LocationOption? = null
    private var ticks = 0
    private var timer: NSTimer? = null
    private var backgroundEntries = 0

    internal fun set(key: String, value: Any?) {
        lines[key] = value.toString()
    }

    fun early() {
        Notices.installDelegate()
        Files.append(LAUNCHES, json(mapOf("k" to "early", "t" to now(), "s" to appState(), "pid" to getpid())))
    }

    fun boot(launchKeys: List<String>) {
        if (booted) return
        booted = true
        val argument = NSUserDefaults.standardUserDefaults.stringForKey("sessionMode")
        val saved = Files.read("mode.txt")?.trim()?.takeIf { it.isNotEmpty() }
        val rejoin = argument == null && saved != null
        mode = argument ?: saved ?: "idle"
        if (argument != null) Files.write("mode.txt", argument)
        Files.append(
            LAUNCHES,
            json(
                mapOf(
                    "k" to "boot", "t" to now(), "s" to appState(), "mode" to mode, "rejoin" to rejoin, "keys" to launchKeys,
                    "pid" to getpid(), "os" to osVersion(), "serviceSessionBuilt" to SERVICE_SESSION_BUILT,
                ),
            ),
        )
        set("mode", "$mode${if (rejoin) " (rejoined)" else ""}, launch keys $launchKeys")
        observeLifecycle()
        when (mode) {
            "locA" -> startLocation(LiveUpdatesOption("loc.ndjson"))
            // Both at once: the manager carries the fixes and the tick, the live updater is there for the relaunch.
            "locAB" -> {
                LiveUpdatesOption("loc-live.ndjson").also { extra = it }.start()
                startLocation(ManagerOption("loc.ndjson"))
            }
            "locB" -> {
                startLocation(ManagerOption("loc.ndjson"))
                scope.launch {
                    delay(3_000)
                    Notices.basics()
                    Notices.pushDeadMan()
                }
            }
            "misc" -> {
                startLocation(ManagerOption("loc.ndjson", slowAfterSeconds = 1e9))
                scope.launch {
                    delay(2_000)
                    plistProbe()
                    callProbe()
                    accuracyProbe()
                    AudioProbe().speech()
                }
            }
            "svc18" -> ev("misc.ndjson", "serviceSession", "result" to serviceSessionProbe())
        }
        NSUserDefaults.standardUserDefaults.stringForKey("probeIntent")?.let { onIntent(it, "launch argument") }
    }

    fun onIntent(name: String) = onIntent(name, "app intent")

    private fun onIntent(name: String, source: String) {
        ev("intent.ndjson", "intent", "name" to name, "source" to source, "mode" to mode)
        set("intent", "$name via $source at ${now().toLong()}")
    }

    fun status(): String = lines.entries.joinToString("\n") { "${it.key}: ${it.value}" }

    private fun startLocation(option: LocationOption) {
        location = option
        option.start()
        timer = NSTimer.scheduledTimerWithTimeInterval(5.0, repeats = true) { _ -> tick() }
    }

    /** The 5 s tick of the design (break detection, notice 93, the dead-man push): does it run during a stop behind? */
    private fun tick() {
        ticks++
        ev("ticks.ndjson", "tick", "n" to ticks, "fixes" to location?.fixes)
        location?.onTick()
        if (mode == "locB" && ticks % 12 == 0) scope.launch { Notices.pushDeadMan() }
        set("ticks", "$ticks, last at ${now().toLong()}")
    }

    private fun observeLifecycle() {
        val nc = NSNotificationCenter.defaultCenter
        val main = NSOperationQueue.mainQueue
        nc.addObserverForName(UIApplicationDidEnterBackgroundNotification, `object` = null, queue = main) { _ ->
            backgroundEntries++
            ev("app.ndjson", "background", "n" to backgroundEntries)
            if (backgroundEntries == 1) onFirstBackground()
        }
        nc.addObserverForName(UIApplicationWillEnterForegroundNotification, `object` = null, queue = main) { _ ->
            ev("app.ndjson", "foreground")
        }
        nc.addObserverForName(UIApplicationWillTerminateNotification, `object` = null, queue = main) { _ ->
            Files.append(LAUNCHES, json(mapOf("k" to "willTerminate", "t" to now(), "pid" to getpid())))
        }
    }

    private fun onFirstBackground() {
        when (mode) {
            "locB" -> scope.launch { Notices.shortLead() }
            "misc" -> scope.launch {
                delay(3_000)
                val audio = AudioProbe()
                audio.observe()
                audio.configure()
                audio.cycles()
                audio.containers()
                audio.chains("c1.m4a", "c2.m4a")
                audio.chains("c1.mp4", "c2.mp4", runs = 5)
                ev("audio.ndjson", "done")
                set("audio", "done at ${now().toLong()}")
            }
        }
    }
}
