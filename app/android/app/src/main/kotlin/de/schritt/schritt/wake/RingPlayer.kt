package de.schritt.schritt.wake

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log
import de.schritt.schritt.R
import de.schritt.schritt.wake.Guard.Stage
import java.io.FileInputStream

// spielt auf eigenem Thread: hängt der Player, bleiben Foto, Notausgang und Weckzeiten bedienbar
class RingPlayer(
    private val context: Context,
    private val attrs: AudioAttributes,
    private val slot: WakePlan.Slot,
    from: Stage,
    private var level: Float,
) {
    private val thread = HandlerThread("weckton").apply { start() }
    private val hand = Handler(thread.looper)
    private val tones = Tones.of(context)
    private var playlist: Playlist? = null
    private var song: Tones.Tone? = null
    private var player: MediaPlayer? = null
    private var startedAt: Long? = null
    private var position = 0
    private var length = 0

    @Volatile
    var stage = from
        private set

    @Volatile
    private var failed = false

    @Volatile
    private var gone = false

    @Volatile
    private var heardAt = SystemClock.elapsedRealtime()

    val replacement get() = Guard.nextStage(stage, SystemClock.elapsedRealtime() - heardAt, failed)

    init {
        hand.post { next() }
        hand.postDelayed({ listen() }, 500)
    }

    fun louder(to: Float) {
        hand.post {
            level = to
            // in der Vorbereitung ist setVolume nicht erlaubt, onPrepared holt es nach
            if (startedAt != null) runCatching { player?.setVolume(to, to) }
        }
    }

    fun stop() {
        gone = true
        hand.removeCallbacksAndMessages(null)
        hand.post { drop() }
        thread.quitSafely()
    }

    private fun drop() {
        startedAt = null
        runCatching { player?.release() }
        player = null
    }

    private fun next() {
        drop()
        while (!gone && stage == Stage.SONGS) {
            val tone = runCatching { songs().next() }
                .onFailure { Log.w("schritt", "Lieder unlesbar: ${it.javaClass.simpleName}") }.getOrNull()
            if (tone == null) {
                enter(Stage.RINGTONE)
                break
            }
            song = tone
            val opened = open(loop = false) { player ->
                FileInputStream(tones.file(tone)).use { player.setDataSource(it.fd) }
            }
            // erst jetzt, das Schreiben soll den ersten Ton nicht aufhalten
            runCatching { songs().let { tones.keepStand(it.stand, it.alarmId) } }
            if (opened) return
            songs().failed(tone)
        }
        if (!gone && stage == Stage.RINGTONE) {
            val opened = open(loop = true) {
                it.setDataSource(context, RingtoneManager.getActualDefaultRingtoneUri(context, RingtoneManager.TYPE_ALARM))
            }
            if (opened) return
            enter(Stage.SPARE)
        }
        if (!gone) {
            failed = !open(loop = true) { player ->
                context.resources.openRawResourceFd(R.raw.wake).use { player.setDataSource(it) }
            }
        }
    }

    private fun songs() = playlist ?: tones.playlist(slot.alarmId, slot.atMs).also { playlist = it }

    private fun enter(to: Stage) {
        // zuerst die Zeit, sonst sieht der Dienst die neue Stufe mit der alten Stille
        heardAt = SystemClock.elapsedRealtime()
        stage = to
    }

    private fun open(loop: Boolean, feed: (MediaPlayer) -> Unit): Boolean = runCatching {
        drop()
        val fresh = MediaPlayer()
        player = fresh
        fresh.setAudioAttributes(attrs)
        fresh.setOnPreparedListener {
            runCatching {
                if (gone) return@setOnPreparedListener
                it.isLooping = loop
                it.setVolume(level, level)
                it.start()
                position = 0
                length = it.duration
                startedAt = SystemClock.elapsedRealtime()
            }.onFailure { e -> broken(fresh, e.javaClass.simpleName) }
        }
        fresh.setOnErrorListener { _, what, extra ->
            broken(fresh, "$what/$extra")
            true
        }
        fresh.setOnCompletionListener { hand.post { over(fresh) } }
        feed(fresh)
        fresh.prepareAsync()
    }.onFailure { Log.w("schritt", "$stage geht nicht: ${it.javaClass.simpleName}") }.isSuccess

    private fun over(which: MediaPlayer) {
        if (gone || player !== which) return
        val played = startedAt?.let { SystemClock.elapsedRealtime() - it } ?: 0
        when (stage) {
            Stage.SONGS -> song?.let { songs().ended(it, played) }
            Stage.RINGTONE -> Unit
            Stage.SPARE -> {
                failed = true
                return drop()
            }
        }
        next()
    }

    private fun broken(which: MediaPlayer, why: String) {
        hand.post {
            if (gone || player !== which) return@post
            Log.w("schritt", "$stage abgebrochen: $why")
            when (stage) {
                Stage.SONGS -> song?.let { songs().failed(it) }
                Stage.RINGTONE -> enter(Stage.SPARE)
                // der Dienst versucht es beim nächsten Nachsehen neu, höchstens einmal je Sekunde
                Stage.SPARE -> {
                    failed = true
                    return@post drop()
                }
            }
            next()
        }
    }

    private fun listen() {
        val live = player
        if (live != null && startedAt != null) {
            runCatching {
                val at = live.currentPosition
                if (Guard.audible(stage, position, at, length, live.isPlaying)) heardAt = SystemClock.elapsedRealtime()
                position = at
            }.onFailure { broken(live, it.javaClass.simpleName) }
        }
        hand.postDelayed({ listen() }, 500)
    }
}
