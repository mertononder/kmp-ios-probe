package dev.probe.session

import platform.CoreLocation.CLServiceSession
import platform.CoreLocation.CLServiceSessionAuthorizationRequirementWhenInUse

/** Built only with PROBE_SVC18=1: a Kotlin reference to an iOS 18 class in an app whose minimum is iOS 17. */
internal const val SERVICE_SESSION_BUILT = true

internal fun serviceSessionProbe(): Map<String, Any?> {
    val session = CLServiceSession.sessionRequiringAuthorization(
        CLServiceSessionAuthorizationRequirementWhenInUse,
    )
    val made = session != null
    session?.invalidate()
    return mapOf("built" to true, "made" to made)
}
