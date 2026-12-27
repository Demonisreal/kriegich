package de.schritt.schritt.cook

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import de.schritt.schritt.MainActivity
import de.schritt.schritt.cook.CookGuard.Stove
import de.schritt.schritt.cook.CookGuard.Timer
import de.schritt.schritt.wake.WakePlan
import de.schritt.schritt.work.WorkGuard
import de.schritt.schritt.work.WorkPlan
import de.schritt.schritt.work.WorkService
import org.json.JSONArray
import org.json.JSONObject

object CookPlan {
    const val DUE = "de.schritt.schritt.cook.DUE"
    const val DONE = "de.schritt.schritt.cook.DONE"
    const val LONGER = "de.schritt.schritt.cook.LONGER"

    // off: beim Klingeln kommt die Platte aus; next sagt Dart, was danach drankommt
    // over: in der Meldung mit „Fertig“ beendet, mit ihrem Ende, bis der Ablauf in der App davon weiß
    data class Pots(
        val stove: Stove, val off: Set<String> = emptySet(), val next: Map<String, String> = emptyMap(),
        val over: Map<String, Long> = emptyMap(),
    )

    internal fun json(pots: Pots) = JSONObject()
        .put("clock", pots.stove.clock)
        .put("boot", pots.stove.boot)
        .put("timers", JSONArray(pots.stove.timers.map {
            JSONObject()
                .put("id", it.id)
                .put("name", it.name)
                .put("minutes", it.minutes)
                .put("endAt", it.endAt)
                .putOpt("dueAt", it.dueAt)
                .put("rings", it.rings)
        }))
        .put("off", JSONArray(pots.off.toList()))
        .put("next", JSONObject(pots.next))
        .put("over", JSONObject(pots.over))
        .toString()

    internal fun read(json: String): Pots {
        val p = JSONObject(json)
        val timers = p.getJSONArray("timers")
        val off = p.getJSONArray("off")
        val next = p.getJSONObject("next")
        val over = p.optJSONObject("over") ?: JSONObject()
        return Pots(
            Stove(
                List(timers.length()) {
                    val t = timers.getJSONObject(it)
                    Timer(
                        t.getString("id"), t.getString("name"), t.getInt("minutes"), t.getLong("endAt"),
                        if (t.isNull("dueAt")) null else t.getLong("dueAt"), t.getInt("rings"),
                    )
                },
                p.getLong("clock"), p.getInt("boot"),
            ),
            List(off.length()) { off.getString(it) }.toSet(),
            next.keys().asSequence().associateWith { next.getString(it) },
            over.keys().asSequence().associateWith { over.getLong(it) },
        )
    }

    private fun prefs(context: Context) = context.getSharedPreferences("cook_plan", Context.MODE_PRIVATE)

    private fun boot(context: Context) = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, 0)

    // immer schon auf die jetzige Uhr geschoben
    private fun pots(context: Context, now: Long): Pots {
        val clock = now - SystemClock.elapsedRealtime()
        val saved = runCatching { prefs(context).getString("pots", null)?.let(::read) }.getOrElse {
            Log.w("schritt", "Kochtimer unlesbar, werden entfernt: ${it.javaClass.simpleName}")
            null
        } ?: return Pots(Stove(emptyList(), clock, boot(context)))
        return saved.copy(stove = CookGuard.shifted(saved.stove, now, clock, boot(context)))
    }

    // wirft, wenn Speichern oder Stellen scheitert, sonst hieße es in der App „Der Timer läuft“
    internal fun keep(
        context: Context, pots: Pots, armed: (Long?) -> Boolean = { arm(context, it) },
    ): Map<String, Long> {
        val ids = pots.stove.timers.map { it.id }.toSet()
        val left = Pots(pots.stove, pots.off.intersect(ids), pots.next.filterKeys { it in ids }, pots.over - ids)
        val edit = if (ids.isEmpty() && left.over.isEmpty()) prefs(context).edit().clear() else prefs(context).edit().putString("pots", json(left))
        val saved = edit.commit()
        val set = armed(CookGuard.alarmMs(left.stove))
        check(saved) { "Kochtimer nicht gespeichert" }
        check(set) { "Kochtimer nicht gestellt" }
        // nie in der Zukunft, sonst klingelte er nach dem Zurückstellen der Uhr noch einmal
        val now = System.currentTimeMillis()
        return left.over.mapValues { minOf(it.value, now) } + left.stove.timers.associate { it.id to it.endAt }
    }

    internal fun done(pots: Pots, id: String): Pots {
        val timer = pots.stove.timers.find { it.id == id } ?: return pots
        return pots.copy(stove = CookGuard.stop(pots.stove, id), over = pots.over + (id to timer.endAt))
    }

    @Synchronized
    fun done(context: Context, id: String) {
        CookNotes.cancel(context, id)
        keep(context, done(pots(context, System.currentTimeMillis()), id))
    }

    @Synchronized
    fun ends(context: Context) = keep(context, pots(context, System.currentTimeMillis()))

    @Synchronized
    fun start(context: Context, id: String, name: String, minutes: Int, off: Boolean): Map<String, Long> {
        require(CookGuard.fits(minutes)) { "Minuten" }
        val now = System.currentTimeMillis()
        val pots = pots(context, now)
        CookNotes.cancel(context, id)
        return keep(
            context,
            pots.copy(
                stove = CookGuard.start(pots.stove, id, name, minutes, now),
                off = if (off) pots.off + id else pots.off - id,
            ),
        )
    }

    @Synchronized
    fun longer(context: Context, id: String): Map<String, Long> {
        val now = System.currentTimeMillis()
        val pots = pots(context, now)
        CookNotes.cancel(context, id)
        return keep(context, pots.copy(stove = CookGuard.longer(pots.stove, id, now), over = pots.over - id))
    }

    @Synchronized
    fun stop(context: Context, ids: List<String>): Map<String, Long> {
        val pots = pots(context, System.currentTimeMillis())
        ids.forEach { CookNotes.cancel(context, it) }
        return keep(context, pots.copy(stove = ids.fold(pots.stove, CookGuard::stop), over = pots.over - ids.toSet()))
    }

    @Synchronized
    fun then(context: Context, next: Map<String, String>) {
        val pots = pots(context, System.currentTimeMillis())
        if (pots.stove.timers.isNotEmpty()) keep(context, pots.copy(next = next))
    }

    @Synchronized
    fun clear(context: Context) {
        val timers = pots(context, System.currentTimeMillis()).stove.timers
        timers.forEach { CookNotes.cancel(context, it.id) }
        keep(context, Pots(Stove(emptyList(), 0, 0)))
    }

    // auch nach Neustart, Update und verstellter Uhr
    @Synchronized
    fun ring(context: Context) {
        val now = System.currentTimeMillis()
        val pots = pots(context, now)
        if (pots.stove.timers.isEmpty()) return
        val bell = CookGuard.due(pots.stove, now, busy(context, now))
        // zuerst melden: scheitert danach das Stellen, hat es wenigstens geklingelt
        try {
            for (timer in bell.missed) CookNotes.missed(context, timer, now)
            for (timer in bell.told) CookNotes.post(context, timer, pots, now, bell.loud)
        } finally {
            keep(context, pots.copy(stove = bell.stove))
        }
    }

    fun nextMs(context: Context) = prefs(context).getString("pots", null)?.let { CookGuard.alarmMs(read(it).stove) }

    // ein Wecker, der gleich anfängt, geht auch schon vor; im Zweifel lieber laut
    private fun busy(context: Context, now: Long) = runCatching {
        WakePlan.running(context, now) != null || WorkService.alive ||
            WakePlan.slots(context).any { it.atMs in now..now + 60_000 } || roundSoon(context, now)
    }.getOrDefault(false)

    private fun roundSoon(context: Context, now: Long): Boolean {
        val work = context.getSharedPreferences("work_plan", Context.MODE_PRIVATE).getString("work", null) ?: return false
        return WorkGuard.alarmMs(WorkPlan.readWork(work), now) in now..now + 60_000
    }

    private fun arm(context: Context, atMs: Long?) = runCatching {
        val alarms = context.getSystemService(AlarmManager::class.java)
        val due = PendingIntent.getBroadcast(
            context, 7401, Intent(context, CookReceiver::class.java).setAction(DUE),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        if (atMs == null) {
            alarms.cancel(due)
        } else {
            val show = PendingIntent.getActivity(
                context, 7402, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE
            )
            alarms.setAlarmClock(AlarmManager.AlarmClockInfo(atMs, show), due)
        }
    }.onFailure { Log.e("schritt", "Kochtimer nicht gestellt: ${it.javaClass.simpleName}") }.isSuccess
}
