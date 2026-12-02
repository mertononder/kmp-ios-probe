package dev.probe.session

import kotlinx.cinterop.ExperimentalForeignApi
import kotlinx.cinterop.useContents
import platform.CoreLocation.CLActivityTypeAutomotiveNavigation
import platform.CoreLocation.CLBackgroundActivitySession
import platform.CoreLocation.CLLiveUpdateConfigurationAutomotiveNavigation
import platform.CoreLocation.CLLocation
import platform.CoreLocation.CLLocationManager
import platform.CoreLocation.CLLocationManagerDelegateProtocol
import platform.CoreLocation.CLLocationUpdater
import platform.CoreLocation.CLUpdate
import platform.CoreLocation.kCLDistanceFilterNone
import platform.CoreLocation.kCLLocationAccuracyBest
import platform.CoreLocation.kCLLocationAccuracyHundredMeters
import platform.Foundation.NSError
import platform.Foundation.timeIntervalSince1970
import platform.darwin.NSObject
import platform.darwin.dispatch_get_main_queue

/** Fields of one fix, the same for both options. */
@OptIn(ExperimentalForeignApi::class)
private fun fixFields(location: CLLocation): Array<Pair<String, Any?>> {
    var lat = 0.0
    var lon = 0.0
    location.coordinate.useContents {
        lat = latitude
        lon = longitude
    }
    return arrayOf(
        "lat" to lat, "lon" to lon,
        "acc" to location.horizontalAccuracy, "spd" to location.speed, "crs" to location.course,
        "ts" to location.timestamp.timeIntervalSince1970,
    )
}

internal interface LocationOption {
    val label: String
    val fixes: Int
    fun start()
    fun onTick() {}
}

/**
 * Option A of the design (D5): iOS 17 live updates (CLLocationUpdater, automotive navigation) and a
 * CLBackgroundActivitySession, both made at once on every process start (also a background relaunch).
 */
@OptIn(ExperimentalForeignApi::class)
internal class LiveUpdatesOption(private val file: String) : LocationOption {
    override val label = "A live updates + background activity session"
    private val manager = CLLocationManager()
    private var updater: CLLocationUpdater? = null
    private var session: CLBackgroundActivitySession? = null
    override var fixes = 0
        private set
    private var stationary = 0
    private var empty = 0

    override fun start() {
        manager.requestWhenInUseAuthorization()
        session = CLBackgroundActivitySession.backgroundActivitySession()
        updater = CLLocationUpdater.liveUpdaterWithConfiguration(
            CLLiveUpdateConfigurationAutomotiveNavigation,
            dispatch_get_main_queue(),
        ) { update: CLUpdate? ->
            // An exception escaping an Objective-C block ends the process: catch everything here.
            runCatching { onUpdate(update) }.onFailure { ev(file, "handlerError", "what" to it.toString()) }
        }
        updater?.resume()
        ev(
            file, "start", "option" to "A", "updater" to (updater != null), "session" to (session != null),
            "auth" to manager.authorizationStatus, "accuracy" to manager.accuracyAuthorization.toString(),
        )
        Probe.set("location", label)
    }

    private fun onUpdate(update: CLUpdate?) {
        val location = update?.location
        val isStationary = update?.isStationary ?: false
        if (isStationary) stationary++
        val diag = if (update != null && osAtLeast(18)) diagnostics(update) else null
        if (location == null) {
            empty++
            ev(file, "update", "st" to isStationary, "diag" to diag)
        } else {
            fixes++
            ev(file, "fix", "st" to isStationary, "diag" to diag, *fixFields(location))
        }
        Probe.set("fixes", "$fixes (stationary updates $stationary, without location $empty)")
    }

    /** iOS 18 properties of CLUpdate: only read on 18 or later (they are plain selectors, not classes). */
    private fun diagnostics(update: CLUpdate): String = buildList {
        if (update.stationary) add("stationary")
        if (update.insufficientlyInUse) add("insufficientlyInUse")
        if (update.locationUnavailable) add("locationUnavailable")
        if (update.accuracyLimited) add("accuracyLimited")
        if (update.serviceSessionRequired) add("serviceSessionRequired")
        if (update.authorizationDenied) add("authorizationDenied")
    }.joinToString("|")
}

/**
 * Option B: the Gate C manager (background updates on, no automatic pause, automotive navigation, best accuracy)
 * plus a background activity session. SLOW = hundred-metre accuracy and a 30 m filter after 20 s without movement;
 * back to best accuracy on the first fix more than 30 m from where SLOW began.
 */
@OptIn(ExperimentalForeignApi::class)
internal class ManagerOption(private val file: String, private val slowAfterSeconds: Double = 20.0) : LocationOption {
    override val label = "B location manager + background activity session"
    private val manager = CLLocationManager()
    private val delegate = Delegate()
    private var session: CLBackgroundActivitySession? = null
    override var fixes = 0
        private set
    private var slow = false
    private var slowAnchor: CLLocation? = null
    private var lastMovingAt = 0.0
    private var lastFix: CLLocation? = null

    override fun start() {
        manager.delegate = delegate
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.activityType = CLActivityTypeAutomotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        session = CLBackgroundActivitySession.backgroundActivitySession()
        lastMovingAt = now()
        ev(
            file, "start", "option" to "B", "session" to (session != null),
            "auth" to manager.authorizationStatus, "accuracy" to manager.accuracyAuthorization.toString(),
        )
        Probe.set("location", label)
    }

    override fun onTick() {
        if (!slow && lastFix != null && now() - lastMovingAt > slowAfterSeconds) {
            slow = true
            slowAnchor = lastFix
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = 30.0
            ev(file, "slow", "on" to true)
            Probe.set("slow", "on since ${now().toLong()}")
        }
    }

    private fun onLocation(location: CLLocation) {
        fixes++
        lastFix = location
        if (location.speed >= 1.0) lastMovingAt = now()
        ev(file, "fix", "slow" to slow, *fixFields(location))
        val anchor = slowAnchor
        if (slow && anchor != null && location.distanceFromLocation(anchor) > 30.0) {
            slow = false
            slowAnchor = null
            lastMovingAt = now()
            manager.desiredAccuracy = kCLLocationAccuracyBest
            manager.distanceFilter = kCLDistanceFilterNone
            ev(file, "slow", "on" to false)
            Probe.set("slow", "off since ${now().toLong()}")
        }
        Probe.set("fixes", fixes)
    }

    private inner class Delegate : NSObject(), CLLocationManagerDelegateProtocol {
        override fun locationManager(manager: CLLocationManager, didUpdateLocations: List<*>) {
            runCatching { didUpdateLocations.forEach { (it as? CLLocation)?.let(::onLocation) } }
                .onFailure { ev(file, "handlerError", "what" to it.toString()) }
        }

        override fun locationManager(manager: CLLocationManager, didFailWithError: NSError) {
            ev(file, "fail", "error" to didFailWithError.brief())
        }

        override fun locationManagerDidPauseLocationUpdates(manager: CLLocationManager) {
            ev(file, "paused")
        }

        override fun locationManagerDidResumeLocationUpdates(manager: CLLocationManager) {
            ev(file, "resumed")
        }

        override fun locationManagerDidChangeAuthorization(manager: CLLocationManager) {
            ev(file, "auth", "status" to manager.authorizationStatus, "accuracy" to manager.accuracyAuthorization.toString())
        }
    }
}
