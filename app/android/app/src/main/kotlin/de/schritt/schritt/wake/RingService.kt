package de.schritt.schritt.wake

import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.os.UserManager
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.Settings
import android.util.Log
import androidx.core.app.ServiceCompat
import de.schritt.schritt.BathMusic
import de.schritt.schritt.Dictation
import de.schritt.schritt.MainActivity
import de.schritt.schritt.R
import de.schritt.schritt.TonePreview
import de.schritt.schritt.wake.Guard.Phase
import de.schritt.schritt.wake.Guard.Stage
import de.schritt.schritt.work.WorkBridge
import de.schritt.schritt.work.WorkPlan
import java.time.ZoneId

class RingService : Service() {
    companion object {
        private const val LAUNCH_MS = 10_000L
        private const val SCREEN_MS = 2_000L

        var current: RingService? = null
            private set
        private var launchedAt: Long? = null

        // zwischen startForegroundService und onCreate gibt es current noch nicht
        val alive get() = current != null || launchedAt?.let { SystemClock.elapsedRealtime() - it < LAUNCH_MS } == true

        fun launch(context: Context, ring: WakePlan.Ring) {
            // der Alarm-Wakelock endet mit onReceive, bis der Dienst seinen eigenen hält
            context.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "schritt:fire").acquire(LAUNCH_MS)
            launchedAt = SystemClock.elapsedRealtime()
            runCatching {
                context.startForegroundService(Intent(context, RingService::class.java).putExtra("ring", WakePlan.json(ring)))
            }.onFailure {
                launchedAt = null
                Log.e("schritt", "Klingeln nicht gestartet: ${it.javaClass.simpleName}")
            }
        }
    }

    var listener: ((String) -> Unit)? = null
    var quietUntil: Long? = null
        private set
    val escapeOpen
        get() = escaped || ring?.let { System.currentTimeMillis() >= it.startedAt + it.slot.escapeMin * 60_000L } == true

    val loud get() = sounding != null

    private var ring: WakePlan.Ring? = null
    private var sounding: Pair<WakePlan.Slot, Int>? = null
    private var escaped = false
    private var noteId = 7003
    // der Klingel-Bildschirm geht gerade auf oder ist offen, ein Banner läge nur darüber
    private var muted = false
    private var tone: RingPlayer? = null
    private var level = 0f
    private var sudden = false
    private var soundAt = 0L
    private var unlocked: BroadcastReceiver? = null
    private val handler = Handler(Looper.getMainLooper())
    private val phaseHandler = Handler(Looper.getMainLooper())
    private val vibrator by lazy { getSystemService(Vibrator::class.java) }
    private val lock by lazy {
        getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "schritt:ring")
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

    // mit Nummer, sonst nähme stopSelf einen Wecker mit, dessen Start schon wartet
    private var lastStart = 0

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        launchedAt = null
        lastStart = startId
        when (intent?.action) {
            WakePlan.ESCAPE -> stop("escape")
            WakePlan.EMERGENCY -> stop("emergency")
            WakePlan.REPOST -> {
                val open = screenOpen()
                muted = muted && open
                post(quiet = open)
            }
            else -> intent?.getStringExtra("ring")?.let(WakePlan::readRing)?.let {
                if (ring == null) start(it) else takeOver(it.slot)
            }
        }
        // per Benachrichtigung neu gestartet, obwohl nichts mehr klingelt
        if (ring == null) stopSelf(lastStart)
        return START_NOT_STICKY
    }

    private fun start(marked: WakePlan.Ring) {
        runCatching { BathMusic.stop() }
        runCatching { TonePreview.stop() }
        runCatching { Dictation.stop() }
        // solange die Foto-Seite noch zu sehen ist, danach ließe Android ihn ohne Zusatzrecht nicht mehr auf
        runCatching { if (WorkBridge.open && inUse()) openScreen() }
        runCatching { WorkPlan.giveWay(this) }
        val now = System.currentTimeMillis()
        WakePlan.restoreVolume(this, marked)
        ring = marked
        mark(Guard.revived(marked()!!, now))
        escaped = false
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel("wake", "Wecker", NotificationManager.IMPORTANCE_HIGH).apply {
                setSound(null, null)
                enableVibration(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
        )
        handler.postDelayed({ openEscape() }, minOf(marked.startedAt, now) + marked.slot.escapeMin * 60_000L - now)
        if (!isUnlocked()) {
            unlocked = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) = if (loud) raise() else post()
            }
            registerReceiver(unlocked, IntentFilter(Intent.ACTION_USER_UNLOCKED))
        }
        Log.i("schritt", "Wecker ${marked.slot.alarmId} klingelt seit ${marked.startedAt}, Gegenstand ${marked.slot.targetId}")
        if (marked.phase(now) == Phase.Over) front(quiet = true)
        step()
    }

    private fun marked() = ring?.let { own -> WakePlan.ring(this)?.let { own.copy(waiting = it.waiting, beside = it.beside) } ?: own }

    private fun mark(ring: WakePlan.Ring) {
        this.ring = ring
        WakePlan.mark(this, ring)
    }

    fun step() {
        val now = System.currentTimeMillis()
        val ring = marked()?.let { Guard.aside(it, now) } ?: return
        when (val phase = ring.phase(now)) {
            is Phase.Tone -> if (Guard.heard(ring, phase) to phase.rung != sounding) sound(ring, phase, now)
            is Phase.Quiet -> pause(ring, phase, now)
            Phase.Over -> stop("missed")
        }
    }

    fun giveWay(atMs: Long) {
        val ring = marked() ?: return
        if (Guard.yields(ring, atMs, System.currentTimeMillis())) stop("missed")
    }

    private fun sound(ring: WakePlan.Ring, phase: Phase.Tone, now: Long) {
        silence()
        val slot = Guard.heard(ring, phase)
        sounding = slot to phase.rung
        quietUntil = null
        mark(ring.copy(volume = WakePlan.volume(this), toneAt = if (phase.beside) ring.toneAt else phase.toneAt))
        WakePlan.armRelay(this)
        hold(ring.slot, maxOf(ring.slot.lastMs, phase.toneAt), now)
        if (screenOpen()) front(quiet = true) else raise()
        WakePlan.raiseVolume(this)
        phaseHandler.postDelayed({ rungOver(phase) }, phase.until - now)
        vibrate()
        sudden = Guard.sudden(phase.rung, slot.count)
        soundAt = SystemClock.elapsedRealtime()
        level = Guard.loudness(0, sudden)
        louder()
        val songsLeft = Guard.songsLeftMs(ring, phase, now)
        songsLeft?.let { phaseHandler.postDelayed({ songsOver() }, it) }
        runCatching { play(if (songsLeft == 0L) Stage.RINGTONE else Stage.SONGS) }
            .onFailure { Log.e("schritt", "kein Ton, nur Vibration: ${it.javaClass.simpleName}") }
        listener?.invoke("phase")
    }

    // solange das Handy benutzt wird, macht Android aus dem Vollbild nur ein Banner, darum dann selbst öffnen
    private fun raise() {
        val direct = isUnlocked() && inUse() && (MainActivity.front || WorkBridge.open || Settings.canDrawOverlays(this))
        announce(muted = direct)
        if (direct) show()
        phaseHandler.postDelayed({
            if (!direct) show() else if (!RingActivity.drawn) announce(muted = false)
        }, SCREEN_MS)
    }

    // neue ID, sonst öffnet Android das Vollbild wohl nicht noch einmal
    private fun announce(muted: Boolean) {
        val before = noteId
        noteId = if (before == 7001) 7003 else 7001
        this.muted = muted
        front()
        getSystemService(NotificationManager::class.java).cancel(before)
    }

    fun screenShown() {
        if (loud && !muted && inUse()) announce(muted = true)
    }

    // weggewischt, etwa weil er mitten in eine Geste sprang: dann zeigt wenigstens das Banner, was los ist
    fun screenLeft() {
        if (loud && muted && inUse()) announce(muted = false)
    }

    private fun songsOver() {
        if (tone?.stage == Stage.SONGS) runCatching { play(Stage.RINGTONE) }
    }

    private fun rungOver(phase: Phase.Tone) {
        val ring = marked() ?: return
        silence()
        if (!phase.beside) mark(ring.copy(rung = phase.rung))
        step()
    }

    private fun pause(ring: WakePlan.Ring, phase: Phase.Quiet, now: Long) {
        silence()
        mark(ring.copy(rung = phase.rung))
        hold(ring.slot, ring.slot.lastMs, now)
        phaseHandler.postDelayed({ step() }, phase.until - now)
        if (quietUntil == phase.until) return
        quietUntil = phase.until
        front(quiet = true)
        listener?.invoke("phase")
    }

    private fun silence() {
        phaseHandler.removeCallbacksAndMessages(null)
        if (sounding == null) return
        sounding = null
        tone?.stop()
        tone = null
        vibrator.cancel()
        ring?.let { WakePlan.restoreVolume(this, it) }
    }

    private fun hold(slot: WakePlan.Slot, lastMs: Long, now: Long) {
        lock.acquire(minOf(lastMs + Guard.LAST_MS - now, slot.maxMs) + 60_000)
    }

    fun rings(atMs: Long?) = ring?.let { Guard.meant(it, atMs) } != false

    fun stop(how: String): Boolean {
        val ring = marked() ?: return false
        if (how == "escape" && !escapeOpen) return false
        if (how == "emergency" && WakePlan.emergencyLeft(this) == 0) return false
        val now = System.currentTimeMillis()
        end(ring, how, now) { if (how == "missed") Guard.afterMissed(ring, now, WakePlan.volume(this)) else null }
        return true
    }

    fun takeOver(slot: WakePlan.Slot): Boolean {
        val now = System.currentTimeMillis()
        val ring = marked()?.takeIf { slot.outranks(it.slot) }?.let { Guard.aside(it, now) } ?: return false
        end(ring, "missed", now) { Guard.over(ring, slot, now, WakePlan.volume(this)) }
        return true
    }

    private fun end(ring: WakePlan.Ring, how: String, now: Long, follow: () -> WakePlan.Ring?) {
        silence()
        this.ring = null
        quietUntil = null
        handler.removeCallbacksAndMessages(null)
        unlocked?.let(::unregisterReceiver)
        unlocked = null
        // erst nach silence, vorher ist die Lautstärke noch angehoben
        val next = follow()
        WakePlan.finish(this, ring, how, now, next)
        if (how == "emergency") WakePlan.armNext(this)
        listener?.invoke("ended")
        Log.i("schritt", "Wecker ${ring.slot.alarmId} aus: $how")
        if (next != null) {
            start(next)
            return
        }
        if (lock.isHeld) lock.release()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf(lastStart)
    }

    override fun onDestroy() {
        silence()
        current = null
        super.onDestroy()
    }

    // ohne das Recht „Über anderen Apps“ blockt Android das still, außer Kriegich ist gerade offen
    fun show() {
        if (loud && isUnlocked() && !RingActivity.shown) openScreen()
    }

    private fun openScreen() {
        runCatching { startActivity(Intent(this, RingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            .onFailure { Log.w("schritt", "Klingel-Bildschirm nicht geöffnet: ${it.javaClass.simpleName}") }
    }

    private fun inUse() =
        getSystemService(PowerManager::class.java).isInteractive && !getSystemService(KeyguardManager::class.java).isKeyguardLocked

    private fun screenOpen() = RingActivity.shown && getSystemService(PowerManager::class.java).isInteractive

    private fun isUnlocked() = getSystemService(UserManager::class.java).isUserUnlocked

    private fun openEscape() {
        escaped = true
        post(quiet = true)
        listener?.invoke("escapeOpen")
    }

    // quiet: nur der Inhalt ändert sich, sonst legt sich ein Heads-up über den Klingel-Bildschirm
    private fun post(quiet: Boolean = false) {
        if (ring == null) return
        getSystemService(NotificationManager::class.java).notify(noteId, notification(quiet))
    }

    private fun front(quiet: Boolean = false) =
        ServiceCompat.startForeground(
            this, noteId, notification(quiet),
            if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED else 0,
        )

    private fun notification(quiet: Boolean = false): Notification {
        val zone = ZoneId.systemDefault()
        val ring = ring!!
        val builder = Notification.Builder(this, "wake")
            .setSmallIcon(R.drawable.ic_stat_schritt)
            .setContentTitle(Guard.headline(ring.slot, sounding?.takeIf { it.first == ring.slot }?.second ?: maxOf(ring.rung, 0), zone))
            .setContentText(Guard.hint(ring.slot, quietUntil, isUnlocked(), System.currentTimeMillis(), zone))
            .setCategory(Notification.CATEGORY_ALARM)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setOnlyAlertOnce(quiet || quietUntil != null)
            .setDeleteIntent(
                PendingIntent.getService(
                    this, 7103, Intent(this, RingService::class.java).setAction(WakePlan.REPOST), PendingIntent.FLAG_IMMUTABLE
                )
            )
        // sonst hält Android die Benachrichtigung samt Vollbild bis zu 10 Sekunden zurück
        if (Build.VERSION.SDK_INT >= 31) builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        // RingActivity ist nicht directBootAware, vor dem ersten Entsperren bleibt es bei Ton und Benachrichtigung
        if (isUnlocked()) {
            val screen = PendingIntent.getActivity(
                this, 7104,
                Intent(this, RingActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_IMMUTABLE,
            )
            builder.setContentIntent(screen)
            if (quietUntil == null && !muted) builder.setFullScreenIntent(screen, true)
            builder.addAction(Notification.Action.Builder(null, "Foto machen", screen).build())
        }
        if (muted) builder.setGroup("wake").setGroupAlertBehavior(Notification.GROUP_ALERT_SUMMARY)
        if (escapeOpen) {
            val escape = PendingIntent.getService(
                this, 7102, Intent(this, RingService::class.java).setAction(WakePlan.ESCAPE), PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(Notification.Action.Builder(null, "Geht heute nicht", escape).build())
        }
        val left = WakePlan.emergencyLeft(this)
        if (left > 0) {
            val emergency = PendingIntent.getService(
                this, 7108, Intent(this, RingService::class.java).setAction(WakePlan.EMERGENCY), PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(Notification.Action.Builder(null, "Notabschaltung (noch $left)", emergency).build())
        }
        return builder.build()
    }

    private fun play(from: Stage) {
        tone?.stop()
        tone = null
        tone = RingPlayer(this, attrs, sounding!!.first, from, level)
    }

    // die Wecker-Lautstärke des Handys steht dabei auf voll
    private fun louder() {
        phaseHandler.postDelayed({
            level = Guard.loudness(SystemClock.elapsedRealtime() - soundAt, sudden)
            val playing = tone
            val to = if (playing == null) Stage.SPARE else playing.replacement
            if (to != null) {
                Log.w("schritt", "kein Ton von ${playing?.stage}, weiter mit $to")
                runCatching { play(to) }
            }
            tone?.louder(level)
            WakePlan.raiseVolume(this)
            louder()
        }, 1000)
    }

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
