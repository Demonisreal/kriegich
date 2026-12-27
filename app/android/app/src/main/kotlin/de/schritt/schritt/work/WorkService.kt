package de.schritt.schritt.work

import android.app.Notification
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.util.Log
import androidx.core.app.ServiceCompat
import de.schritt.schritt.wake.Guard.Stage
import de.schritt.schritt.wake.RingPlayer
import de.schritt.schritt.wake.WakePlan
import de.schritt.schritt.work.WorkGuard.Stand

class WorkService : Service() {
    companion object {
        private const val LAUNCH_MS = 10_000L

        var current: WorkService? = null
            private set
        private var launchedAt: Long? = null

        val alive get() = current?.stand != null || launchedAt?.let { SystemClock.elapsedRealtime() - it < LAUNCH_MS } == true

        fun launch(context: Context) {
            context.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "schritt:work-start").acquire(LAUNCH_MS)
            launchedAt = SystemClock.elapsedRealtime()
            runCatching { context.startForegroundService(Intent(context, WorkService::class.java)) }.onFailure {
                launchedAt = null
                Log.e("schritt", "Runde klingelt nicht: ${it.javaClass.simpleName}")
            }
        }
    }

    private var lastStart = 0
    private var stand: Stand? = null
    private var tone: RingPlayer? = null
    private var level = 0.1f
    private val handler = Handler(Looper.getMainLooper())
    private val vibrator by lazy { getSystemService(Vibrator::class.java) }
    private val lock by lazy {
        getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "schritt:work")
            .apply { setReferenceCounted(false) }
    }
    private val attrs = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ALARM)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
        .build()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        current = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        launchedAt = null
        lastStart = startId
        val now = System.currentTimeMillis()
        val work = if (WakePlan.running(this, now) == null) WorkPlan.ringing(this, now) else null
        if (work == null) {
            silence()
            front(WorkNotes.empty(this))
            leave()
            return START_NOT_STICKY
        }
        val fresh = stand == null
        stand = WorkGuard.stand(work, now)
        front(WorkNotes.ring(this, work, now, quiet = !fresh, open = WorkBridge.open))
        getSystemService(NotificationManager::class.java).cancel(WorkNotes.CALM)
        if (fresh) sound()
        return START_NOT_STICKY
    }

    private fun sound() {
        lock.acquire(WorkGuard.RING_MS + 60_000)
        if (!WorkNotes.shown(this)) runCatching { startActivity(WorkNotes.screen(this)) }
        vibrate()
        play(Stage.RINGTONE)
        tick()
        Log.i("schritt", "Runde klingelt")
    }

    private fun play(from: Stage) {
        tone?.stop()
        tone = runCatching { RingPlayer(this, attrs, WakePlan.Slot("", "", 0, 0, 1, 0), from, level) }
            .onFailure { Log.e("schritt", "Runde ohne Ton, nur Vibration: ${it.javaClass.simpleName}") }.getOrNull()
    }

    private fun tick() {
        handler.postDelayed({
            val now = System.currentTimeMillis()
            val work = WorkPlan.ringing(this, now) ?: return@postDelayed quit()
            level = minOf(1f, level + 0.03f)
            val playing = tone
            (if (playing == null) Stage.SPARE else playing.replacement)?.let(::play)
            tone?.louder(level)
            if (WorkGuard.stand(work, now) != stand) {
                stand = WorkGuard.stand(work, now)
                post(quiet = true)
                WorkBridge.changed(this, work.id)
            }
            tick()
        }, 1000)
    }

    fun post(quiet: Boolean) {
        if (stand == null) return
        val now = System.currentTimeMillis()
        val work = WorkPlan.ringing(this, now) ?: return
        front(WorkNotes.ring(this, work, now, quiet, WorkBridge.open))
    }

    fun quit() {
        if (stand == null) return
        silence()
        leave()
    }

    private fun silence() {
        if (stand == null) return
        stand = null
        handler.removeCallbacksAndMessages(null)
        tone?.stop()
        tone = null
        level = 0.1f
        vibrator.cancel()
    }

    private fun leave() {
        if (lock.isHeld) lock.release()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf(lastStart)
    }

    override fun onDestroy() {
        silence()
        if (lock.isHeld) lock.release()
        current = null
        super.onDestroy()
    }

    private fun front(note: Notification) = ServiceCompat.startForeground(
        this, WorkNotes.RING, note,
        if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED else 0,
    )

    private fun vibrate() {
        val wave = VibrationEffect.createWaveform(longArrayOf(0, 800, 800), 0)
        if (Build.VERSION.SDK_INT >= 33) {
            vibrator.vibrate(wave, VibrationAttributes.createForUsage(VibrationAttributes.USAGE_ALARM))
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(wave, attrs)
        }
    }
}
