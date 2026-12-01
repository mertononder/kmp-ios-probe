@file:OptIn(ExperimentalObjCName::class)

package dev.probe.kmp

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.experimental.ExperimentalObjCName
import kotlin.native.ObjCName
import kotlin.time.TimeSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.IO
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.withContext

/** One answer of the engine: either [json], or an error. Nothing throws across the Swift/Kotlin boundary. */
@ObjCName("NativeRouteResult")
class NativeRouteResult(val json: String?, val errorCode: Int, val errorMessage: String?)

/** One open engine. Implemented in Swift. */
@ObjCName("NativeRoutingEngine")
interface NativeRoutingEngine {
    @ObjCName("route")
    fun route(requestJson: String): NativeRouteResult

    @ObjCName("traceAttributes")
    fun traceAttributes(requestJson: String): NativeRouteResult

    @ObjCName("close")
    fun close()
}

@ObjCName("NativeRoutingOpen")
class NativeRoutingOpen(val engine: NativeRoutingEngine?, val errorCode: Int, val errorMessage: String?)

@ObjCName("NativeRoutingFactory")
interface NativeRoutingFactory {
    @ObjCName("open")
    fun open(configPath: String): NativeRoutingOpen
}

/** The Swift half of the routing probe. [run] blocks until the checks of one launch are finished. */
@ObjCName("NativeProbeRunner")
interface NativeProbeRunner {
    fun run(mode: String)

    /** A config file the Kotlin checks can open, and the request they send. */
    fun kotlinConfigPath(): String

    fun kotlinRequest(): String

    /** Adds one `key=value` pair from Kotlin to the report. */
    fun note(key: String, value: String)

    fun check(key: String, pass: Boolean, detail: String)

    fun threadStackBytes(): Long

    /** Writes the last state of the report and the marker file the CI waits for. */
    fun finish()
}

@Composable
internal fun RoutingProbeScreen(mode: String, factory: NativeRoutingFactory, runner: NativeProbeRunner) {
    var state by remember { mutableStateOf("running $mode") }
    LaunchedEffect(Unit) {
        withContext(Dispatchers.IO) {
            runner.run(mode)
            if (mode == "routing") kotlinChecks(factory, runner)
            runner.finish()
        }
        state = "done $mode"
    }
    MaterialTheme(colorScheme = lightColorScheme()) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.safeDrawingPadding().padding(24.dp)) {
                Text("Routing probe", fontSize = 26.sp)
                Text(state, fontSize = 14.sp)
            }
        }
    }
}

/** The same calls as the Swift checks, but driven from Kotlin worker threads through the exported interfaces. */
private suspend fun kotlinChecks(factory: NativeRoutingFactory, runner: NativeProbeRunner) {
    try {
        runner.note("io_thread_stack_bytes", runner.threadStackBytes().toString())
        val missing = factory.open("/nonexistent/config.json")
        runner.check(
            "open_missing_config", missing.engine == null,
            "code=${missing.errorCode} message=${missing.errorMessage}",
        )
        val opened = factory.open(runner.kotlinConfigPath())
        val engine = opened.engine
        runner.check("open", engine != null, "code=${opened.errorCode} message=${opened.errorMessage}")
        if (engine == null) return
        val request = runner.kotlinRequest()
        val times = ArrayList<Long>()
        val lengths = HashSet<Int>()
        repeat(10) {
            val mark = TimeSource.Monotonic.markNow()
            val result = engine.route(request)
            times += mark.elapsedNow().inWholeMicroseconds
            lengths += result.json?.length ?: -result.errorCode
        }
        runner.note("ten_routes_us", times.joinToString(","))
        runner.check("ten_routes", lengths.size == 1 && lengths.first() > 500, "distinct lengths=$lengths")

        // Four coroutines on one engine: the wrapper has to serialise them.
        val mark = TimeSource.Monotonic.markNow()
        val parallel = withContext(Dispatchers.IO) {
            (1..4).map { async { (1..5).map { engine.route(request).json?.length ?: -1 } } }.awaitAll().flatten()
        }
        runner.note("parallel_20_routes_ms", mark.elapsedNow().inWholeMilliseconds.toString())
        runner.check("parallel", parallel.toSet() == lengths.toSet(), "distinct lengths=${parallel.toSet()}")

        val bad = engine.route("not json")
        runner.check(
            "bad_json", bad.json == null && bad.errorCode != 0,
            "code=${bad.errorCode} message=${bad.errorMessage}",
        )
        engine.close()
        engine.close()
        val closed = engine.route(request)
        runner.check(
            "closed", closed.json == null && closed.errorCode == -2,
            "code=${closed.errorCode} message=${closed.errorMessage}",
        )
        val closedTrace = engine.traceAttributes(request)
        runner.check("closed_trace", closedTrace.json == null && closedTrace.errorCode == -2, "code=${closedTrace.errorCode}")
    } catch (t: Throwable) {
        runner.check("no_kotlin_exception", false, "${t::class.simpleName}: ${t.message}")
    }
}
