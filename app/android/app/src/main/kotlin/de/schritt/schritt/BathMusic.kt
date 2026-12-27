package de.schritt.schritt

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import android.view.WindowManager
import de.schritt.schritt.wake.Tones
import de.schritt.schritt.wake.WakePlan
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream

object BathMusic {
    private var player: BathPlayer? = null
    private var last = 0

    fun attach(activity: Activity, messenger: BinaryMessenger) {
        var songs: EventChannel.EventSink? = null
        EventChannel(messenger, "schritt/bath/songs").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(args: Any?, sink: EventChannel.EventSink) {
                songs = sink
            }

            override fun onCancel(args: Any?) {
                songs = null
            }
        })
        fun play(skip: Boolean, reply: MethodChannel.Result) {
            if (WakePlan.running(activity) != null) return reply.success("alarm")
            val live = player ?: BathPlayer(activity.applicationContext, last) { tone ->
                tone?.let { last = it.nr }
                songs?.success(tone?.name)
            }.also { player = it }
            live.play(skip, reply)
        }
        MethodChannel(messenger, "schritt/bath").setMethodCallHandler { call, reply ->
            when (call.method) {
                "awake" -> {
                    val on = if (call.arguments == true) WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON else 0
                    activity.window.setFlags(on, WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    reply.success(null)
                }
                "start" -> play(skip = false, reply)
                "next" -> play(skip = true, reply)
                "pause" -> {
                    player?.pause()
                    reply.success(null)
                }
                "stop" -> {
                    stop()
                    reply.success(null)
                }
                else -> reply.notImplemented()
            }
        }
    }

    // wartet auf nichts, beim Klingeln kommt es vor dem Weckton dran
    fun stop() {
        val live = player ?: return
        player = null
        live.stop()
    }
}

// spielt auf eigenem Thread wie der Weckton: hängt der Player, klingelt der Wecker trotzdem
private class BathPlayer(private val app: Context, last: Int, private val tell: (Tones.Tone?) -> Unit) {
    private val thread = HandlerThread("badmusik").apply { start() }
    private val hand = Handler(thread.looper)
    private val tones = Tones.of(app)
    private val songs = BathSongs(tones::all, last)
    private val audio = app.getSystemService(AudioManager::class.java)
    private val attrs = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
        .build()
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
        .setAudioAttributes(attrs)
        .setOnAudioFocusChangeListener {
            // für kurze Töne dazwischen macht Android die Musik selbst leiser
            if (it == AudioManager.AUDIOFOCUS_LOSS || it == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) pause()
        }
        .build()
    private val unplugged = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) = pause()
    }
    private var focused = false
    private var player: MediaPlayer? = null
    private var song: Tones.Tone? = null
    private var ready = false
    private var wanted = false
    private var since: Long? = null
    private var playedMs = 0L
    private var asked: MethodChannel.Result? = null

    @Volatile
    private var gone = false

    fun play(skip: Boolean, reply: MethodChannel.Result) = go {
        // schnell zweimal getippt: über die Musik entscheidet der zweite Tipp
        answer("playing")
        asked = reply
        wanted = true
        if (skip || player == null) {
            songs.reload()
            next()
        } else if (ready) {
            sing()
        }
    }

    fun pause() = go {
        wanted = false
        // vor dem ersten start() wäre pause() für den MediaPlayer ein Fehler
        since?.let {
            player?.pause()
            playedMs += SystemClock.elapsedRealtime() - it
        }
        since = null
        // ohne Liedname zeigt die Runde „Musik an“, auch wenn das Lied noch gar nicht lief
        rest("playing")
    }

    fun stop() {
        gone = true
        go {
            drop()
            rest("playing")
        }
        thread.quitSafely()
        tell(null)
    }

    private fun go(job: () -> Unit) {
        hand.post {
            try {
                job()
            } catch (e: Exception) {
                Log.w("schritt", "Musik im Bad geht nicht: ${e.javaClass.simpleName}")
                drop()
                rest("failed")
            }
        }
    }

    private fun next() {
        drop()
        while (!gone) {
            val tone = songs.next() ?: return rest(songs.lack)
            try {
                return open(tone)
            } catch (e: Exception) {
                Log.w("schritt", "Lied im Bad geht nicht: ${e.javaClass.simpleName}")
                songs.failed(tone)
                drop()
            }
        }
    }

    private fun open(tone: Tones.Tone) {
        val fresh = MediaPlayer()
        player = fresh
        song = tone
        fresh.setAudioAttributes(attrs)
        fresh.setOnPreparedListener {
            ifStill(fresh) {
                ready = true
                if (wanted) sing()
            }
        }
        fresh.setOnErrorListener { _, what, extra ->
            ifStill(fresh) {
                Log.w("schritt", "Lied im Bad abgebrochen: $what/$extra")
                songs.failed(tone)
                next()
            }
            true
        }
        fresh.setOnCompletionListener {
            ifStill(fresh) {
                songs.ended(tone, playedMs + (since?.let { SystemClock.elapsedRealtime() - it } ?: 0))
                next()
            }
        }
        FileInputStream(tones.file(tone)).use { fresh.setDataSource(it.fd) }
        fresh.prepareAsync()
    }

    private fun ifStill(which: MediaPlayer, job: () -> Unit) = go { if (player === which) job() }

    private fun sing() {
        if (gone) return
        if (!takeFocus()) {
            wanted = false
            return rest("failed")
        }
        player?.start()
        since = since ?: SystemClock.elapsedRealtime()
        say(song)
        answer("playing")
    }

    private fun drop() {
        player?.release()
        player = null
        ready = false
        since = null
        playedMs = 0
    }

    private fun rest(word: String) {
        leaveFocus()
        say(null)
        answer(word)
    }

    // während eines Anrufs lehnt Android ab
    private fun takeFocus(): Boolean {
        if (focused) return true
        app.registerReceiver(unplugged, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        focused = audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        if (!focused) app.unregisterReceiver(unplugged)
        return focused
    }

    private fun leaveFocus() {
        if (!focused) return
        focused = false
        app.unregisterReceiver(unplugged)
        audio.abandonAudioFocusRequest(focus)
    }

    private fun say(tone: Tones.Tone?) = app.mainExecutor.execute { if (!gone) tell(tone) }

    private fun answer(word: String) {
        val reply = asked ?: return
        asked = null
        app.mainExecutor.execute { reply.success(word) }
    }
}
