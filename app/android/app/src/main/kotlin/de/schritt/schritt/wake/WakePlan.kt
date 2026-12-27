package de.schritt.schritt.wake

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.media.AudioManager
import android.util.Log
import de.schritt.schritt.MainActivity
import org.json.JSONArray
import org.json.JSONObject
import java.time.ZoneId
import java.util.UUID

// alles hier liegt im geräteverschlüsselten Speicher, damit es auch vor dem ersten Entsperren lesbar ist
object WakePlan {
    const val FIRE = "de.schritt.schritt.wake.FIRE"
    const val NEXT = "de.schritt.schritt.wake.NEXT"
    const val ESCAPE = "de.schritt.schritt.wake.ESCAPE"
    const val REPOST = "de.schritt.schritt.wake.REPOST"
    const val PRE = "de.schritt.schritt.wake.PRE"
    const val OFF = "de.schritt.schritt.wake.OFF"
    const val ON = "de.schritt.schritt.wake.ON"
    const val EMERGENCY = "de.schritt.schritt.wake.EMERGENCY"
    private const val STAMP_MS = 40 * 24 * 60 * 60_000L

    data class Slot(
        val alarmId: String,
        val targetId: String,
        val atMs: Long,
        val escapeMin: Int,
        val count: Int,
        val gapMin: Int,
        // kam erst in der letzten Stunde dazu und lässt sich bis zum Klingeln noch ändern
        val free: Boolean = false,
        // Name des Gegenstands, steht erst beim Klingeln da; null aus einem älteren Plan
        val name: String? = null,
        val extra: Boolean = false,
    ) {
        val lastMs get() = atMs + (count - 1) * gapMin * 60_000L
        val maxMs get() = Guard.maxMs(count, gapMin)

        fun sameAs(other: Slot) = alarmId == other.alarmId && atMs == other.atMs

        // sonst hielte ein kurz vorher gestellter Wecker den gesperrten auf
        fun outranks(other: Slot) = if (extra == other.extra) !free && other.free else other.extra

        fun toMap() = mapOf(
            "alarmId" to alarmId,
            "targetId" to targetId,
            "atMs" to atMs,
            "escapeMin" to escapeMin,
            "count" to count,
            "gapMin" to gapMin,
            "free" to free,
            "extra" to extra,
        ) + listOfNotNull(name?.let { "name" to it })
    }

    // fired: gerade ausgelöst, sonst nähme ein spätes Planen sie noch einmal auf
    data class Plan(
        val slots: List<Slot>,
        val dropped: List<Slot> = emptyList(),
        val refused: List<Slot> = emptyList(),
        val fired: List<Slot> = emptyList(),
    )

    data class Ring(
        val slot: Slot,
        val startedAt: Long,
        val volume: Int,
        val rung: Int,
        val toneAt: Long,
        val waiting: List<Slot>,
        val beside: Ring? = null,
    ) {
        fun own(now: Long) = Guard.phase(slot.atMs, slot.count, slot.gapMin, rung, toneAt, now)

        fun phase(now: Long) = Guard.phase(this, now)

        fun toMap() =
            slot.toMap() + mapOf("startedAt" to startedAt, "volume" to volume, "rung" to rung, "toneAt" to toneAt)
    }

    private fun prefs(context: Context) =
        context.createDeviceProtectedStorageContext().getSharedPreferences("wake_plan", Context.MODE_PRIVATE)

    fun slots(context: Context) = readSlots(prefs(context).getString("slots", null) ?: "[]")

    internal fun readSlots(json: String): List<Slot> {
        val arr = JSONArray(json)
        return List(arr.length()) { readSlot(arr.getJSONObject(it)) }
    }

    private fun readSlot(s: JSONObject, atMs: Long = s.getLong("atMs")) =
        Slot(
            s.getString("alarmId"), s.getString("targetId"), atMs, s.getInt("escapeMin"),
            s.optInt("count", 1), s.optInt("gapMin", 5), s.optBoolean("free"),
            s.optString("name").ifEmpty { null }, s.optBoolean("extra"),
        )

    fun readSlot(s: Map<*, *>) =
        Slot(
            s["alarmId"] as String,
            s["targetId"] as String,
            (s["atMs"] as Number).toLong(),
            (s["escapeMin"] as Number).toInt(),
            (s["count"] as Number?)?.toInt() ?: 1,
            (s["gapMin"] as Number?)?.toInt() ?: 5,
            name = s["name"] as String?,
            extra = s["extra"] == true,
        )

    fun readSlot(intent: Intent) =
        Slot(
            intent.getStringExtra("alarmId").orEmpty(),
            intent.getStringExtra("targetId").orEmpty(),
            intent.getLongExtra("atMs", System.currentTimeMillis()),
            intent.getIntExtra("escapeMin", 5),
            intent.getIntExtra("count", 1),
            intent.getIntExtra("gapMin", 5),
            intent.getBooleanExtra("free", false),
            intent.getStringExtra("name"),
            intent.getBooleanExtra("extra", false),
        )

    internal fun json(slots: List<Slot>) = JSONArray(slots.map { JSONObject(it.toMap()) }).toString()

    fun save(context: Context, slots: List<Slot>) = prefs(context).edit().putString("slots", json(slots)).commit()

    private fun notes(context: Context, key: String) =
        readList(prefs(context).getString(key, null)) { readSlot(getJSONObject(it)) }

    private fun plan(context: Context, slots: List<Slot>) =
        Plan(slots, notes(context, "dropped"), notes(context, "refused"), notes(context, "fired"))

    private fun SharedPreferences.Editor.putPlan(plan: Plan) =
        putString("slots", json(plan.slots))
            .putString("dropped", json(plan.dropped))
            .putString("refused", json(plan.refused))
            .putString("fired", json(plan.fired))

    // Termine, die trotz Datenbank nicht klingeln: vorher ausgemacht oder neben einem gesperrten abgelehnt
    fun dropped(context: Context, now: Long) =
        notes(context, "dropped").filter { Guard.off(it, now) } + notes(context, "refused").filter { Guard.silenced(it, now) }

    private fun replanned(context: Context, slots: List<Slot>, now: Long, old: List<Slot>?) =
        Guard.replan(plan(context, old.orEmpty()), slots, now, held(context, now), readable = old != null)

    fun replace(context: Context, slots: List<Slot>) {
        val now = System.currentTimeMillis()
        val old = runCatching { prune(context, now) }.getOrElse {
            Log.w("schritt", "alter Klingelplan unlesbar, wird ersetzt: ${it.javaClass.simpleName}")
            null
        }
        val saved = prefs(context).edit().putPlan(replanned(context, slots, now, old)).commit()
        armNext(context)
        // Speicher voll: der nächste Termin steht, nach einem Neustart gälte aber wieder der alte Plan
        check(saved) { "Klingelplan nicht gespeichert" }
    }

    private fun prune(context: Context, now: Long, begun: Boolean = false): List<Slot> {
        val all = slots(context)
        val ring = ring(context)
        val ringing = ring != null && (begun || running(context, now) != null)
        val pruned = Guard.prune(all, ring?.slot, ringing, now)
        if (pruned.ahead.size == all.size) return pruned.ahead
        val edit = prefs(context).edit().putPlan(Guard.passed(plan(context, all), pruned.ahead, now))
        if (ring != null && pruned.skipped.isNotEmpty()) {
            edit.putString("ring", json(Guard.joined(ring, pruned.skipped, now)))
            Log.i("schritt", "${pruned.skipped.size} Wecker gemerkt, es klingelt schon")
        }
        if (pruned.missed.isNotEmpty()) {
            edit.putString("log", logWith(context, pruned.missed.map { entry(it.alarmId, it.atMs, it.atMs, "missed") }))
            Log.i("schritt", "${pruned.missed.size} Termine nie ausgelöst, als verpasst eingetragen")
        }
        edit.commit()
        if (pruned.skipped.isNotEmpty()) {
            armRelay(context)
            RingService.current?.step()
        }
        return pruned.ahead
    }

    private fun show(context: Context) =
        PendingIntent.getActivity(context, 7105, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)

    fun armRelay(context: Context) {
        val ring = ring(context)
        val next = ring?.let { Guard.relayMs(it, System.currentTimeMillis()) }
        val alarms = context.getSystemService(AlarmManager::class.java)
        val intent = Intent(context, WakeReceiver::class.java).setAction(NEXT)
        if (next == null) {
            alarms.cancel(PendingIntent.getBroadcast(context, 7109, intent, PendingIntent.FLAG_IMMUTABLE))
            return
        }
        intent.putExtra("atMs", ring.slot.atMs)
        runCatching {
            alarms.setAlarmClock(
                AlarmManager.AlarmClockInfo(next, show(context)),
                PendingIntent.getBroadcast(
                    context, 7109, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                ),
            )
        }.onFailure { Log.e("schritt", "nächste Weckzeit nicht gestellt: ${it.javaClass.simpleName}") }
    }

    fun armNext(context: Context, begun: Boolean = false) {
        armRelay(context)
        val now = System.currentTimeMillis()
        val ahead = prune(context, now, begun)
        val next = ahead.firstOrNull()
        val alarms = context.getSystemService(AlarmManager::class.java)
        val fire = Intent(context, WakeReceiver::class.java).setAction(FIRE)
        if (next == null) {
            alarms.cancel(PendingIntent.getBroadcast(context, 7101, fire, PendingIntent.FLAG_IMMUTABLE))
            warn(context, alarms, null, now)
            return
        }
        fire.putExtra("alarmId", next.alarmId)
            .putExtra("targetId", next.targetId)
            .putExtra("escapeMin", next.escapeMin)
            .putExtra("atMs", next.atMs)
            .putExtra("count", next.count)
            .putExtra("gapMin", next.gapMin)
            .putExtra("free", next.free)
            .putExtra("name", next.name)
            .putExtra("extra", next.extra)
        alarms.setAlarmClock(
            AlarmManager.AlarmClockInfo(next.atMs, show(context)),
            PendingIntent.getBroadcast(context, 7101, fire, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT),
        )
        warn(context, alarms, Guard.warned(ahead, now), now)
    }

    private fun warn(context: Context, alarms: AlarmManager, slot: Slot?, now: Long) {
        val pre = PendingIntent.getBroadcast(
            context, 7106, Intent(context, WakePreReceiver::class.java).setAction(PRE), PendingIntent.FLAG_IMMUTABLE
        )
        alarms.cancel(pre)
        if (slot != null && slot.atMs - Guard.LOCK_MS <= now) {
            WakePreReceiver.post(context, slot, Guard.released(plan(context, slots(context)), slot, now, held(context, now)).firstOrNull())
        } else {
            WakePreReceiver.cancel(context)
            if (slot != null) alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, slot.atMs - Guard.LOCK_MS, pre)
        }
        // zuletzt, Android verwirft bei zu vielen Meldungen auf einmal die späteren
        WakePreReceiver.refresh(context, now)
    }

    // unlesbar zählt als leer: lieber eine Notabschaltung zu viel als ein Wecker, der nicht klingelt
    internal fun <T : Any> readList(json: String?, read: JSONArray.(Int) -> T): List<T> {
        val arr = runCatching { JSONArray(json ?: "[]") }.getOrElse {
            Log.w("schritt", "Liste unlesbar: ${it.javaClass.simpleName}")
            return emptyList()
        }
        return (0 until arr.length()).mapNotNull { runCatching { arr.read(it) }.getOrNull() }
    }

    fun emergency(context: Context) = readList(prefs(context).getString("emergency", null)) { getLong(it) }

    fun emergencyLeft(context: Context) =
        Guard.emergencyLeft(emergency(context), System.currentTimeMillis(), ZoneId.systemDefault())

    private fun stampsWith(context: Context, at: Long) =
        JSONArray(emergency(context).filter { at - it < STAMP_MS } + at).toString()

    // null: klingelt schon oder ist vorbei
    fun turnOff(context: Context, atMs: Long, alarmId: String): Slot? {
        val now = System.currentTimeMillis()
        val before = plan(context, slots(context))
        val slot = Guard.removable(before.slots, atMs, alarmId, now) ?: return null
        prefs(context).edit().putPlan(Guard.skip(before, slot, now, held(context, now))).commit()
        armNext(context)
        Log.i("schritt", "Wecker $alarmId für einen Termin ausgemacht")
        return slot
    }

    fun turnOn(context: Context, atMs: Long, alarmId: String): Boolean {
        val back = Guard.back(plan(context, slots(context)), atMs, alarmId, System.currentTimeMillis()) ?: return false
        prefs(context).edit().putPlan(back).commit()
        armNext(context)
        return true
    }

    fun release(context: Context, alarmId: String?) {
        val now = System.currentTimeMillis()
        val open = Guard.release(plan(context, slots(context)), alarmId, now, held(context, now))
        prefs(context).edit().putPlan(open).commit()
    }

    fun isOff(context: Context, slot: Slot) = notes(context, "dropped").any { it.sameAs(slot) }

    fun off(context: Context, now: Long) = notes(context, "dropped").filter { it.atMs > now && Guard.off(it, now) }

    fun ring(context: Context): Ring? =
        runCatching { prefs(context).getString("ring", null)?.let(::readRing) }.getOrElse {
            Log.w("schritt", "Markierung unlesbar, wird entfernt: ${it.javaClass.simpleName}")
            prefs(context).edit().remove("ring").commit()
            null
        }

    internal fun readRing(json: String): Ring = readRing(JSONObject(json))

    private fun readRing(r: JSONObject): Ring {
        val startedAt = r.getLong("startedAt")
        return Ring(
            readSlot(r, r.optLong("atMs", startedAt)), startedAt, r.getInt("volume"),
            r.optInt("rung", -1), r.optLong("toneAt", startedAt),
            readList(r.optString("waiting", "[]")) { readSlot(getJSONObject(it)) },
            r.optJSONObject("beside")?.let(::readRing),
        )
    }

    internal fun json(ring: Ring) = write(ring).toString()

    private fun write(ring: Ring): JSONObject =
        JSONObject(ring.toMap()).put("waiting", JSONArray(ring.waiting.map { JSONObject(it.toMap()) }))
            .putOpt("beside", ring.beside?.let(::write))

    fun mark(context: Context, ring: Ring) {
        prefs(context).edit().putString("ring", json(ring)).commit()
    }

    fun running(context: Context, now: Long = System.currentTimeMillis()): Ring? =
        ring(context)?.takeIf { Guard.running(it, RingService.alive, now) }

    fun held(context: Context, now: Long): List<Slot> = Guard.held(ring(context), RingService.alive, now)

    // ein unlesbarer Klingelplan sperrt weder das Update, das ihn repariert, noch das Einspielen
    fun soon(context: Context) = runCatching {
        val now = System.currentTimeMillis()
        held(context, now).isNotEmpty() || Guard.wakeSoon(slots(context), now)
    }.getOrDefault(false)

    fun planned(context: Context) = runCatching {
        val now = System.currentTimeMillis()
        slots(context).any { it.lastMs > now }
    }.getOrDefault(false)

    // slots: der Plan aus der Datenbank, vielleicht noch nicht gestellt
    fun upcoming(context: Context, slots: List<Slot>): Long? {
        val now = System.currentTimeMillis()
        val old = runCatching { slots(context) }.getOrNull()
        return Guard.upcoming(ring(context), replanned(context, slots, now, old).slots, RingService.alive, now)
    }

    fun begin(context: Context, slot: Slot, startedAt: Long, toneAt: Long): Ring {
        val old = ring(context)
        old?.let { restoreVolume(context, it) }
        val ring = Guard.begin(old, slot, startedAt, toneAt, volume(context), System.currentTimeMillis())
        if (old == null) mark(context, ring) else killed(context, old, ring)
        return ring
    }

    fun cleanup(context: Context) {
        val ring = ring(context) ?: return
        // läuft der Dienst noch, gehört ihm die Markierung, auch wenn die Uhr gesprungen ist
        if (RingService.alive) return
        val now = System.currentTimeMillis()
        if (Guard.open(ring, now)) {
            armRelay(context)
            RingService.launch(context, ring)
            Log.i("schritt", "Reihe ${ring.slot.alarmId} läuft weiter")
            return
        }
        restoreVolume(context, ring)
        val next = Guard.afterKilled(ring, now, volume(context))
        killed(context, ring, next)
        if (next != null) RingService.launch(context, next)
    }

    private fun killed(context: Context, ring: Ring, next: Ring?) {
        finish(context, ring, "killed", minOf(System.currentTimeMillis(), ring.startedAt + ring.slot.maxMs), next)
        Log.i("schritt", "Wecker ${ring.slot.alarmId} aufgeräumt")
    }

    fun volume(context: Context) =
        context.getSystemService(AudioManager::class.java).getStreamVolume(AudioManager.STREAM_ALARM)

    fun raiseVolume(context: Context) {
        val audio = context.getSystemService(AudioManager::class.java)
        val full = audio.getStreamMaxVolume(AudioManager.STREAM_ALARM)
        if (volume(context) == full) return
        // lehnt Android das ab, klingelt es eben so laut, wie es eingestellt ist
        runCatching { audio.setStreamVolume(AudioManager.STREAM_ALARM, full, 0) }
            .onFailure { Log.w("schritt", "Wecker nicht lauter gestellt: ${it.javaClass.simpleName}") }
    }

    fun restoreVolume(context: Context, ring: Ring) {
        if (Guard.toneBroken(ring) && ring.volume >= 0 && volume(context) != ring.volume) {
            context.getSystemService(AudioManager::class.java).setStreamVolume(AudioManager.STREAM_ALARM, ring.volume, 0)
        }
    }

    // Protokoll und Markierung in einem Commit, sonst steht ein Klingeln nach einem Kill doppelt drin
    fun finish(context: Context, ring: Ring, how: String, endedAt: Long, next: Ring?) {
        val edit = prefs(context).edit()
            .putString("log", logWith(context, listOf(entry(ring.slot.alarmId, ring.startedAt, endedAt, how))))
        if (next == null) edit.remove("ring") else edit.putString("ring", json(next))
        if (how == "emergency") edit.putString("emergency", stampsWith(context, endedAt))
        edit.commit()
        armRelay(context)
    }

    private fun entry(alarmId: String, startedAt: Long, endedAt: Long, how: String) =
        JSONObject()
            .put("id", UUID.randomUUID().toString())
            .put("alarmId", alarmId)
            .put("startedAt", startedAt)
            .put("endedAt", endedAt)
            .put("how", how)

    private fun logWith(context: Context, entries: List<JSONObject>): String {
        val log = readList(prefs(context).getString("log", null)) { getJSONObject(it) }
        return JSONArray(log + entries).toString()
    }

    fun log(context: Context) = readLog(prefs(context).getString("log", null))

    internal fun readLog(json: String?): List<Map<String, Any>> = readList(json) {
        val e = getJSONObject(it)
        mapOf(
            "id" to e.getString("id"),
            "alarmId" to e.getString("alarmId"),
            "startedAt" to e.getLong("startedAt"),
            "endedAt" to e.getLong("endedAt"),
            "how" to e.getString("how"),
        )
    }

    fun ack(context: Context, ids: Collection<String>) {
        val kept = readList(prefs(context).getString("log", null)) { getJSONObject(it) }.filter { it.optString("id") !in ids }
        prefs(context).edit().putString("log", JSONArray(kept).toString()).commit()
    }
}
