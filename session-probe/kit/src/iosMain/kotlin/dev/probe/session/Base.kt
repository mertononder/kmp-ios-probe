package dev.probe.session

import kotlinx.cinterop.ByteVar
import kotlinx.cinterop.CPointer
import kotlinx.cinterop.ExperimentalForeignApi
import kotlinx.cinterop.ObjCObjectVar
import kotlinx.cinterop.alloc
import kotlinx.cinterop.allocArray
import kotlinx.cinterop.memScoped
import kotlinx.cinterop.ptr
import kotlinx.cinterop.toKString
import kotlinx.cinterop.value
import platform.Foundation.NSDate
import platform.Foundation.NSDocumentDirectory
import platform.Foundation.NSError
import platform.Foundation.NSProcessInfo
import platform.Foundation.NSSearchPathForDirectoriesInDomains
import platform.Foundation.NSUserDomainMask
import platform.Foundation.timeIntervalSince1970
import platform.UIKit.UIApplication
import platform.UIKit.UIApplicationState
import platform.darwin.dispatch_after
import platform.darwin.dispatch_async
import platform.darwin.dispatch_get_main_queue
import platform.darwin.dispatch_time
import platform.darwin.DISPATCH_TIME_NOW
import platform.posix.FILE
import platform.posix.fclose
import platform.posix.fflush
import platform.posix.fgets
import platform.posix.fopen
import platform.posix.fputs

/** Wall clock in epoch seconds: the CI script marks its phases with the same clock (the simulator shares the host's). */
internal fun now(): Double = NSDate().timeIntervalSince1970

/** Main thread only. */
internal fun appState(): String = when (UIApplication.sharedApplication.applicationState) {
    UIApplicationState.UIApplicationStateActive -> "active"
    UIApplicationState.UIApplicationStateInactive -> "inactive"
    else -> "background"
}

internal fun osVersion(): String = NSProcessInfo.processInfo.operatingSystemVersionString

internal fun osAtLeast(major: Int): Boolean =
    NSProcessInfo.processInfo.operatingSystemVersionString.substringAfter("Version ").substringBefore('.').trim().toIntOrNull()
        ?.let { it >= major } ?: false

internal fun onMain(block: () -> Unit) = dispatch_async(dispatch_get_main_queue()) { block() }

@OptIn(ExperimentalForeignApi::class)
internal fun afterSeconds(seconds: Double, block: () -> Unit) =
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (seconds * 1e9).toLong()), dispatch_get_main_queue()) { block() }

/** Runs an Objective-C call that reports through an NSError out-parameter. */
@OptIn(ExperimentalForeignApi::class, kotlinx.cinterop.BetaInteropApi::class)
internal fun <T> withError(block: (kotlinx.cinterop.CPointer<ObjCObjectVar<NSError?>>) -> T): Pair<T, NSError?> = memScoped {
    val error = alloc<ObjCObjectVar<NSError?>>()
    val result = block(error.ptr)
    result to error.value
}

internal fun NSError?.brief(): Any? = this?.let { mapOf("domain" to it.domain, "code" to it.code, "text" to it.localizedDescription) }

/** Plain files in Documents through stdio: appends are flushed at once, so a killed process loses nothing it logged. */
@OptIn(ExperimentalForeignApi::class)
internal object Files {
    val docs: String by lazy {
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, true).first() as String
    }
    private val open = HashMap<String, CPointer<FILE>>()

    fun append(name: String, line: String) {
        val file = open.getOrPut(name) { fopen("$docs/$name", "a") ?: return }
        fputs(line + "\n", file)
        fflush(file)
    }

    fun write(name: String, text: String) {
        val file = fopen("$docs/$name", "w") ?: return
        fputs(text, file)
        fclose(file)
    }

    fun read(name: String): String? {
        val file = fopen("$docs/$name", "r") ?: return null
        val text = StringBuilder()
        memScoped {
            val buffer = allocArray<ByteVar>(4096)
            while (fgets(buffer, 4096, file) != null) text.append(buffer.toKString())
        }
        fclose(file)
        return text.toString()
    }
}

/** One JSON line per event: t = epoch seconds, s = application state, k = kind. Main thread only. */
internal fun ev(file: String, kind: String, vararg fields: Pair<String, Any?>) {
    val map = LinkedHashMap<String, Any?>()
    map["t"] = now()
    map["s"] = appState()
    map["k"] = kind
    fields.forEach { map[it.first] = it.second }
    Files.append(file, json(map))
}

internal fun json(value: Any?): String = when (value) {
    null -> "null"
    is String -> buildString {
        append('"')
        value.forEach { c ->
            when {
                c == '"' -> append("\\\"")
                c == '\\' -> append("\\\\")
                c == '\n' -> append("\\n")
                c == '\r' -> append("\\r")
                c == '\t' -> append("\\t")
                c < ' ' -> append(' ')
                else -> append(c)
            }
        }
        append('"')
    }
    is Boolean, is Int, is Long, is Short, is Byte -> value.toString()
    is UInt, is ULong -> value.toString()
    is Double -> if (value.isNaN() || value.isInfinite()) "null" else value.toString()
    is Float -> json(value.toDouble())
    is Number -> value.toString()
    is Map<*, *> -> value.entries.joinToString(",", "{", "}") { json(it.key.toString()) + ":" + json(it.value) }
    is Iterable<*> -> value.joinToString(",", "[", "]") { json(it) }
    is Array<*> -> value.joinToString(",", "[", "]") { json(it) }
    else -> json(value.toString())
}
