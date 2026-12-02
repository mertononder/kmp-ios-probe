package dev.probe.session

/** The default build: no iOS 18 class is referenced from Kotlin. */
internal const val SERVICE_SESSION_BUILT = false

internal fun serviceSessionProbe(): Map<String, Any?> = mapOf("built" to false)
