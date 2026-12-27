package de.schritt.schritt

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import de.schritt.schritt.wake.Tones
import de.schritt.schritt.wake.WakePlan
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import java.io.FileNotFoundException

object TonePreview {
    private var live: PreviewPlayer? = null

    // geantwortet wird erst, wenn nichts mehr zu hören ist
    fun start(context: Context, id: String, reply: MethodChannel.Result) {
        if (WakePlan.running(context) != null) return reply.success("alarm")
        val player = live ?: PreviewPlayer(context.applicationContext).also { live = it }
        player.play(id, reply)
    }

    // wartet auf nichts, beim Klingeln kommt es vor dem Weckton dran
    fun stop() {
        val old = live ?: return
        live = null
        old.stop()
    }
}

// spielt auf eigenem Thread wie der Weckton: hängt der Player, klingelt der Wecker trotzdem
private class PreviewPlayer(private val app: Context) {
    private val thread = HandlerThread("vorhoeren").apply { start() }
    private val hand = Handler(thread.looper)
    private val audio = app.getSystemService(AudioManager::class.java)
    private val attrs = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
        .build()
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
        .setAudioAttributes(attrs)
        .setOnAudioFocusChangeListener {
            if (it == AudioManager.AUDIOFOCUS_LOSS || it == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) halt()
        }
        .build()
    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = halt()
    }
    private var focused = false
    private var player: MediaPlayer? = null
    private var sources = emptyList<(MediaPlayer) -> Unit>()
    private var asked: MethodChannel.Result? = null

    @Volatile
    private var gone = false

    fun play(id: String, reply: MethodChannel.Result) = go {
        answer("over")
        drop()
        asked = reply
        if (gone) return@go end("over")
        if (!takeFocus()) return@go end("busy")
        sources = sourcesOf(id)
        next()
    }

    fun stop() {
        gone = true
        halt()
        thread.quitSafely()
    }

    private fun halt() = go { end("over") }

    private fun go(job: () -> Unit) {
        hand.post {
            try {
                job()
            } catch (e: Exception) {
                Log.w("schritt", "Vorhören geht nicht: ${e.javaClass.simpleName}")
                end("failed")
            }
        }
    }

    // beim Standardton wie der Wecker: geht er nicht, kommt der Ersatzton
    private fun sourcesOf(id: String): List<(MediaPlayer) -> Unit> {
        if (id == Tones.STANDARD) {
            return listOf(
                { it.setDataSource(app, RingtoneManager.getActualDefaultRingtoneUri(app, RingtoneManager.TYPE_ALARM)) },
                { player -> app.resources.openRawResourceFd(R.raw.wake).use { player.setDataSource(it) } },
            )
        }
        val tones = Tones.of(app)
        val tone = tones.all().find { it.id == id } ?: throw FileNotFoundException()
        return listOf { player -> FileInputStream(tones.file(tone)).use { player.setDataSource(it.fd) } }
    }

    private fun next() {
        drop()
        while (!gone) {
            val source = sources.firstOrNull() ?: return end("failed")
            sources = sources.drop(1)
            try {
                return open(source)
            } catch (e: Exception) {
                Log.w("schritt", "Vorhören geht nicht: ${e.javaClass.simpleName}")
                drop()
            }
        }
    }

    private fun open(source: (MediaPlayer) -> Unit) {
        val fresh = MediaPlayer()
        player = fresh
        fresh.setAudioAttributes(attrs)
        fresh.setOnPreparedListener { ifStill(fresh) { if (!gone) fresh.start() } }
        fresh.setOnErrorListener { _, what, extra ->
            ifStill(fresh) {
                Log.w("schritt", "Vorhören abgebrochen: $what/$extra")
                next()
            }
            true
        }
        fresh.setOnCompletionListener { ifStill(fresh) { end("over") } }
        source(fresh)
        fresh.prepareAsync()
    }

    private fun ifStill(which: MediaPlayer, job: () -> Unit) = go { if (player === which) job() }

    private fun drop() {
        player?.release()
        player = null
    }

    private fun end(word: String) {
        drop()
        leaveFocus()
        answer(word)
    }

    // während eines Anrufs lehnt Android ab
    private fun takeFocus(): Boolean {
        if (focused) return true
        focused = audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        if (focused) app.registerReceiver(unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        return focused
    }

    private fun leaveFocus() {
        if (!focused) return
        focused = false
        app.unregisterReceiver(unplugged)
        audio.abandonAudioFocusRequest(focus)
    }

    private fun answer(word: String) {
        val reply = asked ?: return
        asked = null
        app.mainExecutor.execute { reply.success(word) }
    }
}
