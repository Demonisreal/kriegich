package de.schritt.schritt

import android.Manifest
import android.content.Intent
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.ModelDownloadListener
import android.speech.RecognitionListener
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.withResumed
import de.schritt.schritt.wake.WakePlan
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.launch

private const val GERMAN = "de-DE"
private const val READY_MS = 5_000L
private const val PAUSE_MS = 10_000
private const val QUIET_MS = 60_000L
private const val LAST_WORDS_MS = 3_000L

class Dictation(private val activity: ComponentActivity) {
    companion object {
        private var live: Listening? = null

        fun stop() {
            live?.end("away")
        }
    }

    private val audio by lazy { activity.getSystemService(AudioManager::class.java) }
    private var asking: MethodChannel.Result? = null
    private val asker = activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        val reply = asking
        asking = null
        activity.lifecycleScope.launch { activity.lifecycle.withResumed { reply?.success(granted) } }
    }

    fun attach(messenger: BinaryMessenger) {
        EventChannel(messenger, "schritt/dictation/said").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(args: Any?, sink: EventChannel.EventSink) = listen(sink)

            override fun onCancel(args: Any?) = stop()
        })
        MethodChannel(messenger, "schritt/dictation").setMethodCallHandler { call, reply ->
            when (call.method) {
                "state" -> state(reply)
                "ask" -> ask(reply)
                "load" -> load(reply)
                "finish" -> {
                    live?.finish()
                    reply.success(null)
                }
                else -> reply.notImplemented()
            }
        }
    }

    private fun able() = Build.VERSION.SDK_INT >= 34 && SpeechRecognizer.isOnDeviceRecognitionAvailable(activity)

    private fun listen(sink: EventChannel.EventSink) {
        stop()
        val refusal = micRefusal(
            able = able(),
            ringing = WakePlan.running(activity) != null,
            front = activity.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED),
            calling = audio.mode != AudioManager.MODE_NORMAL,
        )
        if (refusal == null) {
            live = Listening(sink).apply { begin() }
        } else {
            sink.error(refusal, null, null)
            sink.endOfStream()
        }
    }

    private fun ask(reply: MethodChannel.Result) {
        asking?.success(false)
        asking = reply
        try {
            asker.launch(Manifest.permission.RECORD_AUDIO)
        } catch (e: RuntimeException) {
            asking = null
            throw e
        }
    }

    private fun state(reply: MethodChannel.Result) {
        if (!able()) return reply.success("none")
        once(reply, broken = "none") { ears, answer ->
            ears.checkRecognitionSupport(german(), activity.mainExecutor, object : RecognitionSupportCallback {
                override fun onSupportResult(support: RecognitionSupport) = answer(
                    germanState(
                        installed = support.installedOnDeviceLanguages,
                        pending = support.pendingOnDeviceLanguages,
                        loadable = support.supportedOnDeviceLanguages,
                    )
                )

                override fun onError(error: Int) = answer("none")
            })
        }
    }

    private fun load(reply: MethodChannel.Result) = once(reply, broken = "failed") { ears, answer ->
        ears.triggerModelDownload(german(), activity.mainExecutor, object : ModelDownloadListener {
            override fun onProgress(completedPercent: Int) = Unit

            override fun onSuccess() = answer("ready")

            override fun onScheduled() = answer("later")

            override fun onError(error: Int) {
                if (error != SpeechRecognizer.ERROR_CANNOT_LISTEN_TO_DOWNLOAD_EVENTS) return answer("failed")
                ears.triggerModelDownload(german())
                answer("later")
            }
        })
    }

    private fun once(reply: MethodChannel.Result, broken: String, job: (SpeechRecognizer, (String) -> Unit) -> Unit) {
        val ears = SpeechRecognizer.createOnDeviceSpeechRecognizer(activity)
        var answered = false
        val answer = { word: String ->
            if (!answered) {
                answered = true
                ears.destroy()
                reply.success(word)
            }
        }
        ears.setRecognitionListener(object : Ears() {
            override fun onError(error: Int) = answer(broken)
        })
        job(ears, answer)
    }

    private inner class Listening(private val sink: EventChannel.EventSink) : Ears() {
        private val said = Said()
        private val ears = SpeechRecognizer.createOnDeviceSpeechRecognizer(activity)
        private val hand = Handler(Looper.getMainLooper())
        private val calls = AudioManager.OnModeChangedListener { if (it != AudioManager.MODE_NORMAL) end("away") }
        private var told: String? = null
        private var finishing = false
        private var why: String? = null

        fun begin() {
            activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            audio.addOnModeChangedListener(activity.mainExecutor, calls)
            ears.setRecognitionListener(this)
            ears.startListening(german())
            hand.postDelayed({ end("failed") }, READY_MS)
        }

        fun finish(code: String? = null) {
            if (finishing) return
            finishing = true
            why = code
            ears.stopListening()
            later(LAST_WORDS_MS) { end(code) }
        }

        fun end(code: String?) {
            if (live !== this) return
            live = null
            hand.removeCallbacksAndMessages(null)
            audio.removeOnModeChangedListener(calls)
            activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            ears.destroy()
            if (code != null) sink.error(code, null, null)
            sink.endOfStream()
        }

        override fun onReadyForSpeech(params: Bundle?) {
            if (told == null) heard()
        }

        override fun onPartialResults(partialResults: Bundle?) {
            said.guess(partialResults.best())
            heard()
        }

        override fun onSegmentResults(segmentResults: Bundle) {
            said.keep(segmentResults.best())
            heard()
        }

        override fun onResults(results: Bundle?) {
            said.keep(results.best())
            heard()
            again()
        }

        override fun onEndOfSegmentedSession() = again()

        override fun onError(error: Int) {
            val off = micOff(error)
            if (finishing || off == null) again() else end(off)
        }

        private fun again() {
            if (live !== this) return
            if (finishing) return end(why)
            said.keep()
            ears.startListening(german())
        }

        private fun heard() {
            if (live !== this || !tell() || finishing) return
            later(QUIET_MS) { finish("silent") }
        }

        private fun tell(): Boolean {
            val text = said.text
            if (text == told) return false
            told = text
            sink.success(text)
            return true
        }

        private fun later(ms: Long, what: () -> Unit) {
            hand.removeCallbacksAndMessages(null)
            hand.postDelayed(what, ms)
        }
    }
}

private open class Ears : RecognitionListener {
    override fun onReadyForSpeech(params: Bundle?) = Unit

    override fun onBeginningOfSpeech() = Unit

    override fun onRmsChanged(rmsdB: Float) = Unit

    override fun onBufferReceived(buffer: ByteArray?) = Unit

    override fun onEndOfSpeech() = Unit

    override fun onError(error: Int) = Unit

    override fun onResults(results: Bundle?) = Unit

    override fun onPartialResults(partialResults: Bundle?) = Unit

    override fun onEvent(eventType: Int, params: Bundle?) = Unit
}

private fun german() = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
    .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
    .putExtra(RecognizerIntent.EXTRA_LANGUAGE, GERMAN)
    .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
    .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
    .putExtra(RecognizerIntent.EXTRA_ENABLE_FORMATTING, RecognizerIntent.FORMATTING_OPTIMIZE_QUALITY)
    .putExtra(RecognizerIntent.EXTRA_MASK_OFFENSIVE_WORDS, false)
    .putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS)
    .putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, PAUSE_MS)

private fun Bundle?.best() = this?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()

internal class Said {
    private var sure = ""
    private var past = ""
    private var open = ""

    val text get() = listOf(sure, past, open).filter(String::isNotEmpty).joinToString(" ")

    fun guess(words: String?) {
        if (words.isNullOrBlank()) return
        if (newSentence(bare(open), bare(words))) past = "$past $open".trim()
        open = words.trim()
        val before = bare(past)
        if (bare(open).take(before.size) == before) past = ""
    }

    fun keep(words: String? = null) {
        guess(words)
        sure = text
        past = ""
        open = ""
    }

    private fun bare(words: String) = words.lowercase().split(Regex("[^\\p{L}\\p{N}]+")).filter(String::isNotEmpty)

    private fun newSentence(old: List<String>, now: List<String>) =
        old.size >= 3 && (now.size * 2 <= old.size || now.none { it in old })
}

internal fun micRefusal(able: Boolean, ringing: Boolean, front: Boolean, calling: Boolean) = when {
    !able -> "failed"
    ringing -> "alarm"
    !front -> "away"
    calling -> "busy"
    else -> null
}

internal fun micOff(error: Int) = when (error) {
    SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> null
    SpeechRecognizer.ERROR_RECOGNIZER_BUSY, SpeechRecognizer.ERROR_TOO_MANY_REQUESTS -> "busy"
    else -> "failed"
}

internal fun germanState(installed: List<String>, pending: List<String>, loadable: List<String>) = when {
    GERMAN in installed -> "ready"
    GERMAN in pending -> "loading"
    GERMAN in loadable -> "unloaded"
    else -> "none"
}
