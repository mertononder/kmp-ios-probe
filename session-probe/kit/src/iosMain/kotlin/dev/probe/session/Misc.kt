package dev.probe.session

import kotlinx.coroutines.suspendCancellableCoroutine
import platform.CallKit.CXCall
import platform.CallKit.CXCallObserver
import platform.CallKit.CXCallObserverDelegateProtocol
import platform.CoreLocation.CLLocationManager
import platform.Foundation.NSBundle
import platform.Foundation.NSDictionary
import platform.Foundation.dictionaryWithContentsOfFile
import platform.darwin.NSObject
import kotlin.coroutines.resume

private const val MISC = "misc.ndjson"

/** (i) the temporary-usage dictionary in the built Info.plist and its localisations. */
internal fun plistProbe() {
    val bundle = NSBundle.mainBundle
    val dict = bundle.objectForInfoDictionaryKey("NSLocationTemporaryUsageDescriptionDictionary") as? Map<*, *>
    val perLanguage = LinkedHashMap<String, Any?>()
    for (lang in listOf("en", "tr")) {
        val path = bundle.pathForResource("InfoPlist", ofType = "strings", inDirectory = null, forLocalization = lang)
        val strings = path?.let { NSDictionary.dictionaryWithContentsOfFile(it) as? Map<*, *> }
        perLanguage[lang] = mapOf("path" to path?.substringAfterLast(".app/"), "keys" to strings?.keys?.map { it.toString() }, "session" to strings?.get("session"))
    }
    ev(
        MISC, "plist", "dictionary" to dict?.mapKeys { it.key.toString() }, "localizations" to bundle.localizations,
        "preferred" to bundle.preferredLocalizations, "lookupSession" to bundle.localizedStringForKey("session", value = "MISSING", table = "InfoPlist"),
        "perLanguage" to perLanguage, "backgroundModes" to bundle.objectForInfoDictionaryKey("UIBackgroundModes"),
    )
    Probe.set("plist", "dictionary keys=${dict?.keys} lookup(session)=${bundle.localizedStringForKey("session", value = "MISSING", table = "InfoPlist")}")
}

/** Accuracy as the simulator grants it, and the temporary full-accuracy request with a known and an unknown key. */
internal suspend fun accuracyProbe() {
    val manager = CLLocationManager()
    val before = manager.accuracyAuthorization.toString()
    val known = request(manager, "session")
    val unknown = request(manager, "no-such-key")
    ev(MISC, "accuracy", "before" to before, "known" to known, "unknown" to unknown, "after" to manager.accuracyAuthorization.toString(),
        "auth" to manager.authorizationStatus)
    Probe.set("accuracy", "before=$before known=$known unknown=$unknown")
}

private suspend fun request(manager: CLLocationManager, key: String): Any? = suspendCancellableCoroutine { c ->
    manager.requestTemporaryFullAccuracyAuthorizationWithPurposeKey(key) { error -> c.resume(error.brief() ?: "no error") }
}

private val callDelegate = CallDelegate()
private val callObserver by lazy { CXCallObserver() }

/** (k) CallKit's call observer from Kotlin: links, needs no permission, lists no call on a quiet simulator. */
internal fun callProbe() {
    callObserver.setDelegate(callDelegate, queue = null)
    val calls = callObserver.calls.mapNotNull { it as? CXCall }
    val inCall = calls.any { !it.hasEnded }
    ev(MISC, "calls", "count" to calls.size, "inCall" to inCall)
    Probe.set("calls", "count=${calls.size} inCall=$inCall")
}

private class CallDelegate : NSObject(), CXCallObserverDelegateProtocol {
    override fun callObserver(callObserver: CXCallObserver, callChanged: CXCall) {
        ev(MISC, "callChanged", "ended" to callChanged.hasEnded, "outgoing" to callChanged.isOutgoing())
    }
}
