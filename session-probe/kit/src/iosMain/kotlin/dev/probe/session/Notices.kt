package dev.probe.session

import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import platform.Foundation.NSError
import platform.Foundation.timeIntervalSince1970
import platform.UserNotifications.UNMutableNotificationContent
import platform.UserNotifications.UNNotification
import platform.UserNotifications.UNNotificationPresentationOptionBanner
import platform.UserNotifications.UNNotificationPresentationOptionList
import platform.UserNotifications.UNNotificationPresentationOptions
import platform.UserNotifications.UNNotificationRequest
import platform.UserNotifications.UNNotificationResponse
import platform.UserNotifications.UNNotificationSettings
import platform.UserNotifications.UNTimeIntervalNotificationTrigger
import platform.UserNotifications.UNUserNotificationCenter
import platform.UserNotifications.UNUserNotificationCenterDelegateProtocol
import platform.darwin.NSObject
import kotlin.coroutines.resume

/**
 * Local notifications without asking for authorization (the simulator cannot pre-grant them): does add succeed,
 * does the pending list show it, does a cancel work, and can a "dead-man" notice be pushed forward every minute
 * from the background.
 */
internal object Notices {
    private const val FILE = "notices.ndjson"
    private val center: UNUserNotificationCenter get() = UNUserNotificationCenter.currentNotificationCenter()
    private val delegate = Delegate()
    var delegateSetAt = 0.0
        private set

    /** Called from the app's init, before launching finishes, so an action that launched the app reaches it. */
    fun installDelegate() {
        center.delegate = delegate
        delegateSetAt = now()
    }

    private suspend fun settings(): UNNotificationSettings? = suspendCancellableCoroutine { c ->
        center.getNotificationSettingsWithCompletionHandler { s -> c.resume(s) }
    }

    private suspend fun add(id: String, afterSeconds: Double): NSError? = suspendCancellableCoroutine { c ->
        val content = UNMutableNotificationContent().apply {
            setTitle("Session stopped")
            setBody("The test session is no longer recording.")
        }
        val trigger = UNTimeIntervalNotificationTrigger.triggerWithTimeInterval(afterSeconds, repeats = false)
        val request = UNNotificationRequest.requestWithIdentifier(id, content = content, trigger = trigger)
        center.addNotificationRequest(request) { error -> c.resume(error) }
    }

    /** id -> next trigger date (epoch seconds) of every pending request. */
    private suspend fun pending(): Map<String, Double?> = suspendCancellableCoroutine { c ->
        center.getPendingNotificationRequestsWithCompletionHandler { list ->
            val map = LinkedHashMap<String, Double?>()
            list?.forEach { r ->
                val request = r as? UNNotificationRequest ?: return@forEach
                val next = (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate()?.timeIntervalSince1970
                map[request.identifier] = next
            }
            c.resume(map)
        }
    }

    private suspend fun delivered(): List<String> = suspendCancellableCoroutine { c ->
        center.getDeliveredNotificationsWithCompletionHandler { list ->
            c.resume(list?.mapNotNull { (it as? UNNotification)?.request?.identifier } ?: emptyList())
        }
    }

    /** Foreground basics at launch: authorization state, add, pending, cancel. */
    suspend fun basics() {
        val s = settings()
        ev(FILE, "settings", "authorization" to s?.authorizationStatus, "alert" to s?.alertSetting, "delegateSetAt" to delegateSetAt)
        val error = add("basic", 3600.0)
        val afterAdd = pending()
        center.removePendingNotificationRequestsWithIdentifiers(listOf("basic"))
        delay(300)
        val afterCancel = pending()
        ev(
            FILE, "basics", "addError" to error.brief(), "pendingAfterAdd" to afterAdd.keys.toList(),
            "pendingAfterCancel" to afterCancel.keys.toList(),
        )
        Probe.set("notices", "auth=${s?.authorizationStatus} addError=${error?.code} pending=${afterAdd.keys} afterCancel=${afterCancel.keys}")
    }

    /** The dead-man pattern: remove and add "deadman" 600 s ahead, then read its next trigger date back. */
    suspend fun pushDeadMan(leadSeconds: Double = 600.0) {
        center.removePendingNotificationRequestsWithIdentifiers(listOf("deadman"))
        val error = add("deadman", leadSeconds)
        val list = pending()
        ev(
            FILE, "deadman", "addError" to error.brief(), "pending" to list.keys.toList(), "next" to list["deadman"],
            "lead" to leadSeconds,
        )
        Probe.set("deadman", "pushed at ${now().toLong()}, next ${list["deadman"]?.toLong()}, error ${error?.code}")
    }

    /** A notice with a short lead: after it is due, is it still pending, and is it in the delivered list? */
    suspend fun shortLead() {
        val error = add("short", 20.0)
        ev(FILE, "shortAdded", "addError" to error.brief(), "pending" to pending().keys.toList())
        delay(50_000)
        ev(FILE, "shortAfter50s", "pending" to pending().keys.toList(), "delivered" to delivered())
    }

    fun clear() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    private class Delegate : NSObject(), UNUserNotificationCenterDelegateProtocol {
        override fun userNotificationCenter(
            center: UNUserNotificationCenter,
            willPresentNotification: UNNotification,
            withCompletionHandler: (UNNotificationPresentationOptions) -> Unit,
        ) {
            ev(FILE, "willPresent", "id" to willPresentNotification.request.identifier)
            withCompletionHandler(UNNotificationPresentationOptionBanner or UNNotificationPresentationOptionList)
        }

        override fun userNotificationCenter(
            center: UNUserNotificationCenter,
            didReceiveNotificationResponse: UNNotificationResponse,
            withCompletionHandler: () -> Unit,
        ) {
            ev(FILE, "response", "id" to didReceiveNotificationResponse.notification.request.identifier,
                "action" to didReceiveNotificationResponse.actionIdentifier)
            withCompletionHandler()
        }
    }
}
