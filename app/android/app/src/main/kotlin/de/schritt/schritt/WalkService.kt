package de.schritt.schritt

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.location.LocationRequest
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.app.ServiceCompat
import java.io.File
import java.util.concurrent.Executors

// nimmt einen Weg auf; ins Log und in die Meldung gehört kein Ort
class WalkService : Service() {
    companion object {
        private const val STOP = "de.schritt.schritt.WALK_STOP"
        private const val CHECK = "de.schritt.schritt.WALK_CHECK"

        var current: WalkService? = null
            private set
        var listener: (() -> Unit)? = null
        private var asked: ((Boolean) -> Unit)? = null

        fun folder(context: Context) = WalkFolder(File(context.noBackupFilesDir, "walk"))

        // startService statt startForegroundService: scheitert der Start, beendet Android sonst die App samt Wecker
        fun launch(context: Context, id: String, reply: (Boolean) -> Unit) {
            answer(false)
            asked = reply
            runCatching { context.startService(Intent(context, WalkService::class.java).putExtra("id", id)) }.onFailure {
                Log.w("schritt", "Weg nicht begonnen: ${it.javaClass.simpleName}")
                answer(false)
            }
        }

        private fun answer(started: Boolean) {
            val reply = asked
            asked = null
            reply?.invoke(started)
        }
    }

    @Volatile
    var id: String? = null
        private set
    var found = false
        private set

    val failing get() = track?.failing ?: false

    private var track: WalkTrack? = null
    private var end = WalkEnd(0)
    private var lastStart = 0
    private var off = false
    private var said: Pair<String, String?>? = null
    private var blind = false
    private var settledMs: Long? = null
    private var flushing = false
    private var closing = false
    private val ended = mutableListOf<() -> Unit>()
    private val handler = Handler(Looper.getMainLooper())
    private val late = Runnable { close(whole = true) }
    // Verschlüsseln und Schreiben nie auf dem Hauptthread, dort kommt auch der Wecker an
    private val writer = Executors.newSingleThreadExecutor()
    private val places by lazy { getSystemService(LocationManager::class.java) }
    private val alarms by lazy { getSystemService(AlarmManager::class.java) }
    private val provider by lazy {
        if (Build.VERSION.SDK_INT >= 31 && places.hasProvider(LocationManager.FUSED_PROVIDER)) LocationManager.FUSED_PROVIDER
        else LocationManager.GPS_PROVIDER
    }

    private val spots = object : LocationListener {
        override fun onLocationChanged(location: Location) = heard(location)

        override fun onFlushComplete(requestCode: Int) {
            if (flushing) close(whole = true)
        }

        override fun onProviderEnabled(provider: String) = placed(off = false)

        override fun onProviderDisabled(provider: String) = placed(off = true)

        // bis Android 10 hat sie keinen eigenen Rumpf
        @Deprecated("nur für alte Geräte")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        current = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStart = startId
        when (intent?.action) {
            STOP -> finish()
            CHECK -> check()
            else -> intent?.getStringExtra("id")?.let {
                if (id == null) begin(it)
                answer(id == it)
            }
        }
        if (id == null) stopSelf(startId)
        return START_NOT_STICKY
    }

    private fun begin(new: String) {
        val raw = folder(this).raw(new)
        off = false
        // vor der Datei, sonst gälte sie einen Moment lang als fertig
        id = new
        try {
            track = WalkTrack { WalkFile(raw, walkKey()) }
            // steht sie von Anfang an da, geht auch eine Aufnahme ohne einen Punkt nicht still verloren
            check(raw.createNewFile())
            getSystemService(NotificationManager::class.java)
                .createNotificationChannel(NotificationChannel("walk", "Weg merken", NotificationManager.IMPORTANCE_LOW))
            ServiceCompat.startForeground(
                this, NOTE, notification(noteText(off = false, failing = false)),
                if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0,
            )
            listen()
        } catch (e: Exception) {
            Log.w("schritt", "Weg nicht begonnen: ${e.javaClass.simpleName}")
            places.removeUpdates(spots)
            id = null
            track = null
            if (raw.length() == 0L) raw.delete()
            stopForeground(STOP_FOREGROUND_REMOVE)
            return
        }
        end = WalkEnd(SystemClock.elapsedRealtime())
        lookLater()
        listener?.invoke()
    }

    // bewusst nicht „allowWhileIdle“, das Kontingent dafür gehört der Vorwarnung des Weckers
    private fun lookLater() =
        alarms.setWindow(AlarmManager.ELAPSED_REALTIME_WAKEUP, end.next, SLACK_MS, command(CHECK, 7202))

    // ohne Mindestabstand: nur so lässt sich Stehenbleiben von schlechtem Empfang unterscheiden
    private fun listen() {
        if (Build.VERSION.SDK_INT >= 31) {
            val wanted = LocationRequest.Builder(EVERY_MS)
                .setQuality(LocationRequest.QUALITY_HIGH_ACCURACY)
                .setMaxUpdateDelayMillis(BUNDLE_MS)
                .build()
            places.requestLocationUpdates(provider, wanted, mainExecutor, spots)
        } else {
            places.requestLocationUpdates(provider, EVERY_MS, 0f, spots, Looper.getMainLooper())
        }
    }

    private fun heard(spot: Location) {
        // ohne Angabe steht 0 da, das gälte als perfekt
        if (!spot.hasAccuracy()) return
        val track = track ?: return
        if (closing) return
        val now = SystemClock.elapsedRealtime()
        end.seen(now, spot.time, spot.latitude, spot.longitude, spot.accuracy)
        val sharp = end.found
        writer.execute {
            try {
                track.spot(spot.time, spot.latitude, spot.longitude, spot.accuracy)
            } catch (e: Exception) {
                Log.w("schritt", "Punkt nicht geschrieben: ${e.javaClass.simpleName}")
            }
            handler.post { written(sharp && !track.failing) }
        }
        if (end.over(now)) stop(now)
    }

    private fun written(sharp: Boolean) {
        if (id == null) return
        val first = sharp && !found
        if (first) found = true
        if (tell() || first) listener?.invoke()
    }

    private fun placed(off: Boolean) {
        this.off = off
        if (id != null && tell()) listener?.invoke()
    }

    // true: es steht jetzt etwas anderes da
    private fun tell(): Boolean {
        val text = noteText(off, failing)
        if (text == said || closing) return false
        getSystemService(NotificationManager::class.java).notify(NOTE, notification(text))
        return true
    }

    private fun check() {
        if (id == null || flushing || closing) return
        val now = SystemClock.elapsedRealtime()
        if (end.over(now)) stop(now) else lookLater()
    }

    private fun stop(now: Long) {
        if (flushing || closing) return
        blind = end.blind(now)
        // jetzt merken, ein Sprung in den letzten Punkten höbe es sonst wieder auf
        settledMs = end.settledMs
        finish()
    }

    fun finish(then: () -> Unit = {}) {
        if (id == null) return then()
        ended += then
        if (flushing || closing) return
        flushing = true
        // die letzten bis zu 30 Sekunden liegen noch gebündelt bei Android
        handler.postDelayed(late, FLUSH_MS)
        if (Build.VERSION.SDK_INT < 31 || runCatching { places.requestFlush(provider, spots, 1) }.isFailure) close(whole = true)
    }

    // fehlt die Schlusszeile, ist die Aufnahme unterwegs abgebrochen
    private fun close(whole: Boolean) {
        if (closing) return
        closing = true
        handler.removeCallbacks(late)
        places.removeUpdates(spots)
        alarms.cancel(command(CHECK, 7202))
        val track = track
        val blind = blind
        val settledMs = settledMs ?: end.settledMs
        writer.execute {
            if (whole) {
                runCatching { track?.end(blind, settledMs) }.onFailure { Log.w("schritt", "Schluss nicht geschrieben: ${it.javaClass.simpleName}") }
            }
            handler.post(::closed)
        }
    }

    private fun closed() {
        id = null
        track = null
        found = false
        said = null
        blind = false
        settledMs = null
        flushing = false
        closing = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf(lastStart)
        ended.toList().also { ended.clear() }.forEach { it() }
        listener?.invoke()
    }

    override fun onDestroy() {
        if (id != null) close(whole = false)
        writer.shutdown()
        current = null
        super.onDestroy()
    }

    private fun command(what: String, code: Int): PendingIntent = PendingIntent.getService(
        this, code, Intent(this, WalkService::class.java).setAction(what), PendingIntent.FLAG_IMMUTABLE
    )

    private fun notification(text: Pair<String, String?>): Notification {
        said = text
        // wie in WakePreReceiver, kommt in Dart als walkPayload an
        val app = Intent(this, MainActivity::class.java)
            .setAction("SELECT_NOTIFICATION").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK).putExtra("payload", "wege")
        val builder = Notification.Builder(this, "walk")
            .setSmallIcon(R.drawable.ic_stat_schritt)
            .setContentTitle(text.first)
            .setContentText(text.second)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setContentIntent(PendingIntent.getActivity(this, 7203, app, PendingIntent.FLAG_IMMUTABLE))
            .addAction(Notification.Action.Builder(null, "Fertig", command(STOP, 7201)).build())
        if (Build.VERSION.SDK_INT >= 31) builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        return builder.build()
    }
}

private const val NOTE = 7201
private const val EVERY_MS = 5_000L
private const val BUNDLE_MS = 30_000L
private const val FLUSH_MS = 2_000L
private const val STILL_MS = 20 * 60_000L
private const val SLACK_MS = 10 * 60_000L
private const val LONGEST_MS = 3 * 60 * 60_000L
private const val SETTLED_MS = 5 * 60_000L
private const val BLIND_MS = 45 * 60_000L
private const val GAP_MS = 10 * 60_000L
private const val MOVED_M = 50
internal const val BLUR_M = 30f

internal fun noteText(off: Boolean, failing: Boolean): Pair<String, String?> = when {
    off -> "Weg wird gerade nicht gemerkt" to "Der Standort ist aus."
    failing -> "Weg wird gerade nicht gemerkt" to "Das Speichern klappt nicht."
    else -> "Weg wird gemerkt" to null
}

// wann eine vergessene Aufnahme von selbst aufhört, Zeiten seit dem Einschalten des Handys
internal class WalkEnd(private val startedAt: Long) {
    private var from: Pair<Double, Double>? = null
    private var stillSince = 0L
    private var stillFromMs = 0L
    private var seenAt = startedAt
    private val still get() = if (found) seenAt - stillSince else 0
    val found get() = from != null

    // dann ist auch ohne neuen Punkt wieder nachzusehen
    val next get() = minOf(seenAt + BLIND_MS, startedAt + LONGEST_MS)

    // Uhrzeit des Punkts, ab dem er nur noch dasaß; null: er war bis zuletzt unterwegs
    val settledMs get() = stillFromMs.takeIf { still >= SETTLED_MS }

    fun over(now: Long) = still >= STILL_MS || now >= next

    fun blind(now: Long) = now >= seenAt + BLIND_MS

    fun seen(now: Long, atMs: Long, lat: Double, lon: Double, accuracy: Float) {
        // ohne scharfe Punkte ist offen, ob Mika steht oder geht
        if (accuracy > BLUR_M) return
        val before = from
        if (before == null || now - seenAt > GAP_MS || meters(before, lat, lon) >= MOVED_M) {
            from = lat to lon
            stillSince = now
            stillFromMs = atMs
        }
        seenAt = now
    }
}
