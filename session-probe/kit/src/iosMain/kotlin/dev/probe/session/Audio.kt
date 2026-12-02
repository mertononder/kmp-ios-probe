package dev.probe.session

import kotlinx.cinterop.ExperimentalForeignApi
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull
import platform.AVFAudio.AVAudioEngine
import platform.AVFAudio.AVAudioFile
import platform.AVFAudio.AVAudioPCMBuffer
import platform.AVFAudio.AVAudioPlayer
import platform.AVFAudio.AVAudioPlayerDelegateProtocol
import platform.AVFAudio.AVAudioPlayerNode
import platform.AVFAudio.AVAudioPlayerNodeCompletionDataPlayedBack
import platform.AVFAudio.currentRoute
import platform.AVFAudio.otherAudioPlaying
import platform.AVFAudio.outputLatency
import platform.AVFAudio.sampleRate
import platform.AVFAudio.secondaryAudioShouldBeSilencedHint
import platform.AVFAudio.setActive
import platform.AVFAudio.AVAudioSession
import platform.AVFAudio.AVAudioSessionCategoryOptionDuckOthers
import platform.AVFAudio.AVAudioSessionCategoryOptionInterruptSpokenAudioAndMixWithOthers
import platform.AVFAudio.AVAudioSessionCategoryPlayback
import platform.AVFAudio.AVAudioSessionInterruptionNotification
import platform.AVFAudio.AVAudioSessionInterruptionTypeKey
import platform.AVFAudio.AVAudioSessionModeVoicePrompt
import platform.AVFAudio.AVAudioSessionPortDescription
import platform.AVFAudio.AVAudioSessionRouteChangeNotification
import platform.AVFAudio.AVAudioSessionRouteChangeReasonKey
import platform.AVFAudio.AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
import platform.AVFAudio.AVSpeechSynthesisVoice
import platform.AVFAudio.AVSpeechSynthesizer
import platform.AVFAudio.AVSpeechUtterance
import platform.Foundation.NSBundle
import platform.Foundation.NSNotificationCenter
import platform.Foundation.NSOperationQueue
import platform.Foundation.NSURL
import platform.darwin.NSObject

/**
 * Items (d), (e) and (f) of the design's P1: the voice-prompt session cycled in the background, three clips in three
 * containers through AVAudioPlayer, chained clips with their gaps (AVAudioPlayer on finish, AVAudioPlayer playAtTime,
 * AVAudioEngine + AVAudioPlayerNode), and the speech voices with one rendered buffer.
 */
@OptIn(ExperimentalForeignApi::class)
internal class AudioProbe(private val file: String = "audio.ndjson") {
    private val session = AVAudioSession.sharedInstance()
    private val clipDir = NSBundle.mainBundle.resourcePath + "/clips"

    private fun url(name: String) = NSURL.fileURLWithPath("$clipDir/$name")

    fun observe() {
        val nc = NSNotificationCenter.defaultCenter
        nc.addObserverForName(AVAudioSessionInterruptionNotification, `object` = null, queue = NSOperationQueue.mainQueue) { n ->
            ev(file, "interruption", "info" to n?.userInfo?.get(AVAudioSessionInterruptionTypeKey))
        }
        nc.addObserverForName(AVAudioSessionRouteChangeNotification, `object` = null, queue = NSOperationQueue.mainQueue) { n ->
            ev(file, "routeChange", "reason" to n?.userInfo?.get(AVAudioSessionRouteChangeReasonKey), "outputs" to outputs())
        }
    }

    private fun outputs(): List<String> =
        session.currentRoute.outputs.mapNotNull { (it as? AVAudioSessionPortDescription)?.portType }

    /** The design's session (D9): playback, voicePrompt, duckOthers + interruptSpokenAudioAndMixWithOthers. */
    fun configure(): Boolean {
        val (ok, error) = withError {
            session.setCategory(
                AVAudioSessionCategoryPlayback,
                mode = AVAudioSessionModeVoicePrompt,
                options = AVAudioSessionCategoryOptionDuckOthers or AVAudioSessionCategoryOptionInterruptSpokenAudioAndMixWithOthers,
                error = it,
            )
        }
        val (noAlerts, alertError) = withError { session.setPrefersNoInterruptionsFromSystemAlerts(true, it) }
        ev(
            file, "configure", "ok" to ok, "error" to error.brief(), "noSystemAlerts" to noAlerts, "noAlertsError" to alertError.brief(),
            "category" to session.category, "mode" to session.mode, "options" to session.categoryOptions,
            "otherAudioPlaying" to session.otherAudioPlaying, "silenceHint" to session.secondaryAudioShouldBeSilencedHint,
            "outputs" to outputs(), "sampleRate" to session.sampleRate, "outputLatency" to session.outputLatency,
        )
        return ok
    }

    private fun activate(on: Boolean): Pair<Boolean, Any?> {
        val (ok, error) = withError {
            session.setActive(on, withOptions = if (on) 0u else AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation, error = it)
        }
        return ok to error.brief()
    }

    /** A player whose finish is observed synchronously (so a chained play starts inside the callback). */
    private inner class Clip(val name: String) : NSObject(), AVAudioPlayerDelegateProtocol {
        val player: AVAudioPlayer?
        val loadError: Any?
        val finished = CompletableDeferred<Pair<Double, Boolean>>()
        var onFinish: (() -> Unit)? = null

        init {
            // An initializer that returns nil may surface as an exception in Kotlin: keep both outcomes as data.
            var thrown: String? = null
            val (p, e) = withError { runCatching { AVAudioPlayer(contentsOfURL = url(name), error = it) }.onFailure { t -> thrown = t.toString() }.getOrNull() }
            player = p
            loadError = e.brief() ?: thrown
            p?.delegate = this
        }

        override fun audioPlayerDidFinishPlaying(player: AVAudioPlayer, successfully: Boolean) {
            val t = now()
            runCatching { onFinish?.invoke() }
            finished.complete(t to successfully)
        }

        override fun audioPlayerDecodeErrorDidOccur(player: AVAudioPlayer, error: platform.Foundation.NSError?) {
            ev(file, "decodeError", "clip" to name, "error" to error.brief())
            finished.complete(now() to false)
        }
    }

    /** (d) ten activate / play / deactivate cycles; the caller runs this in the background. */
    suspend fun cycles(count: Int = 10) {
        var failures = 0
        repeat(count) { i ->
            val (on, onError) = activate(true)
            val clip = Clip("c3.m4a")
            val played = clip.player?.play() ?: false
            val result = withTimeoutOrNull(5_000) { clip.finished.await() }
            delay(400)
            val (off, offError) = activate(false)
            if (!on || !off || !played) failures++
            ev(
                file, "cycle", "i" to i, "activate" to on, "activateError" to onError, "played" to played,
                "finished" to (result?.second ?: false), "deactivate" to off, "deactivateError" to offError,
            )
            delay(600)
        }
        Probe.set("audio cycles", "$count cycles, $failures with a failure")
    }

    /** (e) every clip in every container: load, prepare, duration, play, finish. */
    suspend fun containers() {
        activate(true)
        for (clip in listOf("c1", "c2", "c3")) for (ext in listOf("m4a", "mp4", "caf")) {
            val name = "$clip.$ext"
            val c = Clip(name)
            val p = c.player
            val prepared = p?.prepareToPlay() ?: false
            val start = now()
            val played = p?.play() ?: false
            val result = if (played) withTimeoutOrNull(((p?.duration ?: 0.0) * 1000 + 3000).toLong()) { c.finished.await() } else null
            val (file2, fileError) = withError { runCatching { AVAudioFile(forReading = url(name), error = it) }.getOrNull() }
            val fileSeconds = file2?.let { it.length.toDouble() / it.processingFormat.sampleRate }
            ev(
                file, "container", "clip" to name, "loaded" to (p != null), "loadError" to c.loadError, "prepared" to prepared,
                "duration" to p?.duration, "channels" to p?.numberOfChannels, "played" to played,
                "finished" to result?.second, "wall" to result?.let { it.first - start },
                "fileLoaded" to (file2 != null), "fileError" to fileError.brief(), "fileSeconds" to fileSeconds,
                "fileRate" to file2?.processingFormat?.sampleRate,
            )
            delay(200)
        }
    }

    /**
     * (e) two-clip chains. gapFinish = (finish of the second - finish of the first) - duration of the second,
     * the same measure for every player; gapDevice (AVAudioPlayer only) = the second's start on the audio device clock
     * minus the first's nominal end on the same clock.
     */
    suspend fun chains(first: String, second: String, runs: Int = 10) {
        for (variant in listOf("onFinish", "playAtTime")) repeat(runs) { i ->
            val a = Clip(first)
            val b = Clip(second)
            val pa = a.player
            val pb = b.player
            if (pa == null || pb == null) {
                ev(file, "chain", "variant" to variant, "first" to first, "i" to i, "error" to "load")
                return@repeat
            }
            pa.prepareToPlay()
            pb.prepareToPlay()
            if (variant == "onFinish") a.onFinish = { pb.play() }
            val startA = pa.deviceCurrentTime
            pa.play()
            if (variant == "playAtTime") pb.playAtTime(pa.deviceCurrentTime + pa.duration - pa.currentTime)
            val endA = withTimeoutOrNull(10_000) { a.finished.await() }
            delay(150)
            val startB = pb.deviceCurrentTime - pb.currentTime
            val endB = withTimeoutOrNull(10_000) { b.finished.await() }
            ev(
                file, "chain", "variant" to variant, "first" to first, "second" to second, "i" to i,
                "gapFinish" to if (endA != null && endB != null) (endB.first - endA.first) - pb.duration else null,
                "gapDevice" to (startB - (startA + pa.duration)), "durA" to pa.duration, "durB" to pb.duration,
            )
            delay(300)
        }
        repeat(runs) { i -> engineChain(first, second, i) }
    }

    private suspend fun engineChain(first: String, second: String, i: Int) {
        val engine = AVAudioEngine()
        val node = AVAudioPlayerNode()
        val (fa, ea) = withError { runCatching { AVAudioFile(forReading = url(first), error = it) }.getOrNull() }
        val (fb, eb) = withError { runCatching { AVAudioFile(forReading = url(second), error = it) }.getOrNull() }
        if (fa == null || fb == null) {
            ev(file, "chain", "variant" to "engine", "first" to first, "i" to i, "error" to (ea ?: eb).brief())
            return
        }
        engine.attachNode(node)
        engine.connect(node, to = engine.mainMixerNode, format = fa.processingFormat)
        val doneA = CompletableDeferred<Double>()
        val doneB = CompletableDeferred<Double>()
        val played = AVAudioPlayerNodeCompletionDataPlayedBack
        node.scheduleFile(fa, atTime = null, completionCallbackType = played) { _ -> doneA.complete(now()) }
        node.scheduleFile(fb, atTime = null, completionCallbackType = played) { _ -> doneB.complete(now()) }
        engine.prepare()
        val (started, startError) = withError { engine.startAndReturnError(it) }
        if (started) node.play()
        val a = withTimeoutOrNull(10_000) { doneA.await() }
        val b = withTimeoutOrNull(10_000) { doneB.await() }
        val durB = fb.length.toDouble() / fb.processingFormat.sampleRate
        ev(
            file, "chain", "variant" to "engine", "first" to first, "second" to second, "i" to i, "started" to started,
            "startError" to startError.brief(), "gapFinish" to if (a != null && b != null) (b - a) - durB else null, "durB" to durB,
        )
        node.stop()
        engine.stop()
        delay(300)
    }

    /** (f) installed voices for Turkish and English, and one sentence rendered to buffers. */
    suspend fun speech() {
        val voices = AVSpeechSynthesisVoice.speechVoices().mapNotNull { it as? AVSpeechSynthesisVoice }
        val wanted = voices.filter { it.language.startsWith("tr") || it.language.startsWith("en") }
        ev(
            file, "voices", "total" to voices.size,
            "voices" to wanted.map { mapOf("id" to it.identifier, "name" to it.name, "lang" to it.language, "quality" to it.quality) },
        )
        for ((lang, text) in listOf("en-US" to "This is a speech test, one, two, three.", "tr-TR" to "Bu bir ses denemesidir, bir, iki, üç.", "en-GB" to "This is a speech test, one, two, three.")) {
            val synth = AVSpeechSynthesizer()
            synth.usesApplicationAudioSession = true
            val utterance = AVSpeechUtterance(string = text)
            val voice = AVSpeechSynthesisVoice.voiceWithLanguage(lang)
            utterance.voice = voice
            var frames = 0L
            var buffers = 0
            var rate = 0.0
            val done = CompletableDeferred<Unit>()
            val start = now()
            synth.writeUtterance(utterance) { buffer ->
                val pcm = buffer as? AVAudioPCMBuffer
                val n = pcm?.frameLength?.toLong() ?: 0L
                val r = pcm?.format?.sampleRate ?: 0.0
                onMain {
                    buffers++
                    frames += n
                    if (r > 0) rate = r
                    if (n == 0L) done.complete(Unit)
                }
            }
            val finished = withTimeoutOrNull(20_000) { done.await() } != null
            ev(
                file, "render", "lang" to lang, "voice" to voice?.identifier, "finished" to finished, "buffers" to buffers,
                "frames" to frames, "rate" to rate, "seconds" to if (rate > 0) frames / rate else null, "wall" to now() - start,
            )
            Probe.set("speech $lang", "voice=${voice?.identifier} frames=$frames finished=$finished")
        }
    }
}
