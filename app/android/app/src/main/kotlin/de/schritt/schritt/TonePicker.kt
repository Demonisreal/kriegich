package de.schritt.schritt

import android.content.Context
import android.content.Intent
import android.media.MediaCodecList
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaPlayer
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import de.schritt.schritt.wake.Guard
import de.schritt.schritt.wake.Tones
import de.schritt.schritt.wake.WakePlan
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class TonePicker(activity: ComponentActivity) {
    companion object {
        // einer für alle, sonst schreiben zwei Aufrufe dieselbe Liste
        private val worker = Executors.newSingleThreadExecutor()
        // nur für die Wahl je Wecker, das Speichern soll nicht auf ein Kopieren warten
        private val desk = Executors.newSingleThreadExecutor()
        private const val MIN_LENGTH_MS = 10_000
    }

    private class AudioFiles : ActivityResultContracts.OpenMultipleDocuments() {
        override fun createIntent(context: Context, input: Array<String>) =
            super.createIntent(context, input).addCategory(Intent.CATEGORY_OPENABLE).setType("audio/*")
                .putExtra(Intent.EXTRA_LOCAL_ONLY, true)
    }

    private val app by lazy { activity.applicationContext }
    private val tones by lazy { Tones.of(app) }
    private var waiting: MethodChannel.Result? = null
    private var picked = emptyList<Uri>()
    private val picker = activity.registerForActivityResult(AudioFiles()) { uris ->
        val reply = waiting
        waiting = null
        if (reply != null) {
            picked = uris
            reply.success(uris.size)
        } else {
            // nach einem Prozessende wartet niemand mehr, kopiert wird trotzdem
            work(null) { add(uris) }
        }
    }

    fun answer(call: MethodCall, reply: MethodChannel.Result) {
        when (call.method) {
            "tones" -> {
                // nicht über worker, sonst wartet die Liste, bis ein laufendes Kopieren fertig ist
                try {
                    reply.success(tones.all().map(::entry))
                } catch (e: IOException) {
                    return reply.error("failed", e.javaClass.simpleName, null)
                }
                work(null) { tones.tidy(System.currentTimeMillis()) }
                val busy = locked().map { it.alarmId }.toSet()
                work(null, desk) { tones.tidyChoices(System.currentTimeMillis(), busy) }
            }
            "pickTones" -> {
                waiting?.success(0)
                waiting = reply
                try {
                    picker.launch(arrayOf("audio/*"))
                } catch (e: RuntimeException) {
                    waiting = null
                    throw e
                }
            }
            "addTones" -> {
                val uris = picked
                picked = emptyList()
                work(reply) { add(uris) }
            }
            "removeTone" -> work(reply) {
                tones.remove(call.arguments as String, System.currentTimeMillis())
                null
            }
            "restoreTone" -> work(reply) { tones.restore(call.arguments as String) }
            "toneChoices" -> work(reply, desk) { tones.choices() }
            "chooseTones" -> {
                val alarmId = call.argument<String>("alarmId")!!
                val locked = locked().filter { it.alarmId == alarmId }.map { it.atMs }
                work(reply, desk) {
                    tones.choose(alarmId, call.argument<List<String>>("tones").orEmpty(), locked)
                    null
                }
            }
            "dropChoice" -> work(reply, desk) {
                tones.drop(call.arguments as String, System.currentTimeMillis())
                null
            }
            "restoreChoice" -> work(reply, desk) {
                tones.bringBack(call.arguments as String)
                null
            }
            "hearTone" -> TonePreview.start(app, call.arguments as String, reply)
            "hushTone" -> {
                TonePreview.stop()
                reply.success(null)
            }
            else -> reply.notImplemented()
        }
    }

    // ein unlesbarer Klingelplan sperrt nichts, arm() ersetzt ihn
    private fun locked() = runCatching {
        val now = System.currentTimeMillis()
        WakePlan.held(app, now) + Guard.locked(WakePlan.slots(app), now)
    }.getOrDefault(emptyList())

    private fun work(reply: MethodChannel.Result?, on: Executor = worker, job: () -> Any?) = on.execute {
        try {
            val done = job()
            app.mainExecutor.execute { reply?.success(done) }
        } catch (e: Exception) {
            Log.w("schritt", "Weckmusik: ${e.javaClass.simpleName}")
            app.mainExecutor.execute { reply?.error("failed", e.javaClass.simpleName, null) }
        }
    }

    private fun entry(tone: Tones.Tone) = mapOf("id" to tone.id, "name" to tone.name, "bytes" to tone.bytes)

    private fun add(uris: List<Uri>): Map<String, Any> {
        val added = mutableListOf<Map<String, Any>>()
        val failed = mutableListOf<Map<String, String>>()
        for (uri in uris) {
            val name = name(uri)
            try {
                added += entry(tones.add(name, { app.contentResolver.openInputStream(uri) ?: throw IOException() }, ::flaw))
            } catch (e: Tones.Refused) {
                Log.i("schritt", "Lied nicht übernommen: ${e.why} ${e.cause?.javaClass?.simpleName.orEmpty()}")
                failed += mapOf("name" to name, "why" to e.why.name)
            }
        }
        return mapOf("added" to added, "failed" to failed)
    }

    private fun name(uri: Uri): String = runCatching {
        app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull() ?: "Lied"

    private fun flaw(file: File): Tones.Why? {
        val ms = runCatching { if (hasSound(file)) lengthMs(file) else null }.getOrNull()
        return if (ms == null) Tones.Why.unplayable else if (ms < MIN_LENGTH_MS) Tones.Why.tooShort else null
    }

    private fun hasSound(file: File): Boolean {
        val tracks = MediaExtractor()
        try {
            FileInputStream(file).use { tracks.setDataSource(it.fd) }
            return (0 until tracks.trackCount).any {
                val track = tracks.getTrackFormat(it)
                track.getString(MediaFormat.KEY_MIME).orEmpty().startsWith("audio/") && decodable(track)
            }
        } finally {
            tracks.release()
        }
    }

    // nur der Typ, so wählt auch der Player; mit Abtastrate fiele etwa AAC mit 96 kHz durch
    private fun decodable(track: MediaFormat): Boolean {
        val asked = MediaFormat()
        asked.setString(MediaFormat.KEY_MIME, track.getString(MediaFormat.KEY_MIME))
        return MediaCodecList(MediaCodecList.REGULAR_CODECS).findDecoderForFormat(asked) != null
    }

    private fun lengthMs(file: File): Int? {
        val ready = CountDownLatch(1)
        var intact = false
        // ohne Looper auf diesem Thread kommen die Meldungen auf dem Hauptthread an
        val player = MediaPlayer()
        try {
            player.setOnPreparedListener {
                intact = true
                ready.countDown()
            }
            player.setOnErrorListener { _, _, _ ->
                ready.countDown()
                true
            }
            FileInputStream(file).use { player.setDataSource(it.fd) }
            player.prepareAsync()
            return if (ready.await(10, TimeUnit.SECONDS) && intact) player.duration.takeIf { it > 0 } else null
        } finally {
            player.release()
        }
    }
}
