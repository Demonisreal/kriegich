package de.schritt.schritt.work

import android.app.AlarmManager
import android.app.KeyguardManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.os.UserManager
import android.provider.Settings
import android.util.Log
import de.schritt.schritt.MainActivity
import de.schritt.schritt.wake.WakePlan
import de.schritt.schritt.work.WorkGuard.Turn
import org.json.JSONObject
import java.io.File
import java.util.Base64

object WorkPlan {
    const val DUE = "de.schritt.schritt.work.DUE"
    const val STOP = "de.schritt.schritt.work.STOP"
    const val OVER = "de.schritt.schritt.work.OVER"
    const val REPOST = "de.schritt.schritt.work.REPOST"

    data class Work(
        val id: String,
        val startAt: Long,
        val minutes: Int,
        val gapMin: Int,
        val dueAt: Long,
        val endAt: Long? = null,
        val ringAt: Long? = null,
        val shots: Int = 0,
        val misses: Int = 0,
        val first: String? = null,
        val latest: String? = null,
        val last: String? = null,
        val clock: Long,
        val boot: Int,
    )

    data class Done(
        val id: String,
        val endedAt: Long,
        val minutes: Int,
        val full: Boolean,
        val first: String?,
        val latest: String?,
    )

    data class Chosen(val leadMin: Int, val minutes: Int, val gapMin: Int)

    internal fun json(work: Work) = JSONObject()
        .put("id", work.id)
        .put("startAt", work.startAt)
        .put("minutes", work.minutes)
        .put("gapMin", work.gapMin)
        .put("dueAt", work.dueAt)
        .putOpt("endAt", work.endAt)
        .putOpt("ringAt", work.ringAt)
        .put("shots", work.shots)
        .put("misses", work.misses)
        .putOpt("first", work.first)
        .putOpt("latest", work.latest)
        .putOpt("last", work.last)
        .put("clock", work.clock)
        .put("boot", work.boot)
        .toString()

    internal fun readWork(json: String): Work {
        val w = JSONObject(json)
        return Work(
            w.getString("id"), w.getLong("startAt"), w.getInt("minutes"), w.getInt("gapMin"), w.getLong("dueAt"),
            w.ms("endAt"), w.ms("ringAt"), w.getInt("shots"), w.getInt("misses"),
            w.text("first"), w.text("latest"), w.text("last"), w.getLong("clock"), w.getInt("boot"),
        )
    }

    internal fun json(done: Done) = JSONObject()
        .put("id", done.id)
        .put("endedAt", done.endedAt)
        .put("minutes", done.minutes)
        .put("full", done.full)
        .putOpt("first", done.first)
        .putOpt("latest", done.latest)
        .toString()

    internal fun readDone(json: String): Done {
        val d = JSONObject(json)
        return Done(
            d.getString("id"), d.getLong("endedAt"), d.getInt("minutes"), d.getBoolean("full"),
            d.text("first"), d.text("latest"),
        )
    }

    internal fun json(chosen: Chosen) = JSONObject()
        .put("leadMin", chosen.leadMin)
        .put("minutes", chosen.minutes)
        .put("gapMin", chosen.gapMin)
        .toString()

    internal fun readChosen(json: String): Chosen {
        val c = JSONObject(json)
        return Chosen(c.getInt("leadMin"), c.getInt("minutes"), c.getInt("gapMin"))
    }

    private fun JSONObject.ms(key: String) = if (isNull(key)) null else getLong(key)

    private fun JSONObject.text(key: String) = if (isNull(key)) null else getString(key)

    private fun prefs(context: Context) = context.getSharedPreferences("work_plan", Context.MODE_PRIVATE)

    private fun <T : Any> stored(context: Context, key: String, read: (String) -> T): T? =
        runCatching { prefs(context).getString(key, null)?.let(read) }.getOrElse {
            Log.w("schritt", "Runde unlesbar, $key wird entfernt: ${it.javaClass.simpleName}")
            prefs(context).edit().remove(key).apply()
            if (key == "work") disarm(context)
            null
        }

    private fun saved(context: Context) = stored(context, "work", ::readWork)

    private fun boot(context: Context) = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, 0)

    private fun Work.shifted(context: Context, now: Long) =
        WorkGuard.shifted(this, now, now - SystemClock.elapsedRealtime(), boot(context))

    fun live(context: Context, now: Long): Work? {
        val saved = saved(context) ?: return null
        val work = saved.shifted(context, now)
        if (WorkGuard.lost(work, now)) {
            end(context, work.id, WorkGuard.ended(work, now).done)
            return null
        }
        if (work != saved) keep(context, work, now)
        return work
    }

    internal fun keep(context: Context, work: Work, now: Long) {
        if (!prefs(context).edit().putString("work", json(work)).commit()) Log.w("schritt", "Runde nicht gespeichert")
        arm(context, WorkGuard.alarmMs(work, now))
    }

    private fun due(context: Context) = Intent(context, WorkReceiver::class.java).setAction(DUE)

    private fun arm(context: Context, atMs: Long) = runCatching {
        val show = PendingIntent.getActivity(
            context, 7124, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE
        )
        context.getSystemService(AlarmManager::class.java).setAlarmClock(
            AlarmManager.AlarmClockInfo(atMs, show),
            PendingIntent.getBroadcast(
                context, 7110, due(context), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            ),
        )
    }.onFailure { Log.e("schritt", "Runde nicht gestellt: ${it.javaClass.simpleName}") }.isSuccess

    private fun disarm(context: Context) {
        runCatching {
            context.getSystemService(AlarmManager::class.java)
                .cancel(PendingIntent.getBroadcast(context, 7110, due(context), PendingIntent.FLAG_IMMUTABLE))
        }.onFailure { Log.e("schritt", "Runde nicht abgesagt: ${it.javaClass.simpleName}") }
    }

    fun start(context: Context, id: String, chosen: Chosen): String {
        val (leadMin, minutes, gapMin) = chosen
        val now = System.currentTimeMillis()
        if (!WorkGuard.fits(leadMin, minutes, gapMin)) return "failed"
        if (WakePlan.running(context, now) != null) return "alarm"
        if (live(context, now) != null) return "busy"
        if (!WorkNotes.heard(context)) return "muted"
        val work = WorkGuard.begin(id, leadMin, minutes, gapMin, now, now - SystemClock.elapsedRealtime(), boot(context))
        if (!begin(context, work, chosen)) return "failed"
        clearPhotos(context)
        show(context, work, now)
        if (leadMin == 0) open(context, id)
        Log.i("schritt", "Runde $id ab ${work.startAt}")
        return "ok"
    }

    internal fun begin(
        context: Context, work: Work, chosen: Chosen, armed: (Long) -> Boolean = { arm(context, it) },
    ): Boolean {
        val before = prefs(context).getString("done", null)
        val saved = prefs(context).edit()
            .putString("work", json(work)).putString("chosen", json(chosen)).remove("done").commit()
        if (saved && armed(work.dueAt)) return true
        prefs(context).edit().remove("work").putString("done", before).apply()
        disarm(context)
        return false
    }

    fun state(context: Context): Map<String, Any?> {
        val now = System.currentTimeMillis()
        live(context, now)?.let {
            val turn = WorkGuard.opened(it, now)
            if (turn == Turn.On(it)) arm(context, WorkGuard.alarmMs(it, now)) else take(context, it, turn, now)
        }
        if (stored(context, "done", ::readDone)?.let { WorkGuard.stale(it, now) } == true) {
            prefs(context).edit().remove("done").commit()
        }
        val work = saved(context)
        val done = stored(context, "done", ::readDone)
        if (work == null && done == null) clearPhotos(context)
        return mapOf(
            "live" to work?.toMap(),
            "done" to done?.let {
                mapOf(
                    "id" to it.id, "endedAt" to it.endedAt, "minutes" to it.minutes, "full" to it.full,
                    "first" to it.first, "latest" to it.latest,
                )
            },
            "chosen" to stored(context, "chosen", ::readChosen)
                ?.let { mapOf("leadMin" to it.leadMin, "minutes" to it.minutes, "gapMin" to it.gapMin) },
        )
    }

    private fun Work.toMap() = mapOf(
        "id" to id, "startAt" to startAt, "minutes" to minutes, "gapMin" to gapMin, "dueAt" to dueAt,
        "endAt" to endAt, "ringing" to (ringAt != null), "shots" to shots,
    )

    fun now(context: Context): Map<String, Any?>? {
        val work = live(context, System.currentTimeMillis()) ?: return null
        val locked = context.getSystemService(KeyguardManager::class.java).isKeyguardLocked
        return work.toMap() - "startAt" + mapOf(
            "misses" to work.misses,
            "last" to work.last?.let(Base64.getDecoder()::decode),
            "latest" to work.latest.takeIf { !locked },
        )
    }

    fun ring(context: Context) {
        val now = System.currentTimeMillis()
        val work = live(context, now) ?: return
        if (WakePlan.running(context, now) != null) return end(context, work.id, WorkGuard.ended(work, now).done)
        take(context, work, WorkGuard.due(work, now), now)
    }

    fun ringing(context: Context, now: Long): Work? {
        val work = live(context, now)?.takeIf { it.ringAt != null } ?: return null
        val over = WorkGuard.due(work, now) as? Turn.Over ?: return work
        end(context, work.id, over.done)
        return null
    }

    fun shot(context: Context, id: String, photo: String, last: ByteArray, told: Boolean): Boolean {
        val before = saved(context)
        val taken = act(context, id, told) { work, now ->
            WorkGuard.shot(work, photo, Base64.getEncoder().encodeToString(last), now)
        }
        if (taken && before != null && before.latest != before.first) {
            before.latest?.let { File(context.filesDir, it).delete() }
        }
        return taken
    }

    fun miss(context: Context, id: String): Int {
        val now = System.currentTimeMillis()
        val work = live(context, now)?.takeIf { it.id == id } ?: return 0
        val missed = (WorkGuard.miss(work, now) as? Turn.On)?.work ?: return work.misses
        keep(context, missed, now)
        return missed.misses
    }

    fun skip(context: Context, id: String, told: Boolean) = act(context, id, told, WorkGuard::skip)

    fun over(context: Context, id: String, told: Boolean) = act(context, id, told, WorkGuard::over)

    fun stop(context: Context, id: String, told: Boolean) = act(context, id, told, WorkGuard::ended)

    fun ack(context: Context, id: String) {
        if (stored(context, "done", ::readDone)?.id != id) return
        prefs(context).edit().remove("done").commit()
        if (saved(context) == null) clearPhotos(context)
    }

    fun open(context: Context, id: String): Boolean {
        if (saved(context)?.id != id) return false
        return runCatching { context.startActivity(WorkNotes.screen(context)) }
            .onFailure { Log.w("schritt", "Foto-Seite nicht geöffnet: ${it.javaClass.simpleName}") }.isSuccess
    }

    fun giveWay(context: Context) {
        if (!context.getSystemService(UserManager::class.java).isUserUnlocked) return
        val now = System.currentTimeMillis()
        val work = saved(context)?.shifted(context, now) ?: return
        end(context, work.id, WorkGuard.ended(work, now).done, wait = false)
    }

    private fun act(context: Context, id: String, told: Boolean, turn: (Work, Long) -> Turn): Boolean {
        val now = System.currentTimeMillis()
        val work = live(context, now)?.takeIf { it.id == id } ?: return false
        return take(context, work, turn(work, now), now, told = told)
    }

    private fun take(context: Context, work: Work, turn: Turn, now: Long, told: Boolean = false): Boolean {
        when (turn) {
            Turn.No -> return false
            is Turn.Over -> end(context, work.id, turn.done, told)
            is Turn.On -> {
                keep(context, turn.work, now)
                show(context, turn.work, now)
            }
        }
        return true
    }

    private fun show(context: Context, work: Work, now: Long) {
        if (work.ringAt == null) {
            WorkService.current?.quit()
            WorkNotes.wait(context, work, now)
        } else if (!WorkService.alive && WorkNotes.heard(context)) {
            WorkService.launch(context)
        }
        WorkBridge.changed(context, work.id)
    }

    private fun end(context: Context, id: String, done: Done?, told: Boolean = false, wait: Boolean = true) {
        runCatching { WorkService.current?.quit() }
        val edit = prefs(context).edit().remove("work")
        if (done != null) edit.putString("done", json(done))
        if (!wait) edit.apply() else if (!edit.commit()) Log.w("schritt", "Ende der Runde nicht gespeichert")
        disarm(context)
        WorkNotes.clear(context)
        WorkBridge.gone(context, id, told)
        Log.i("schritt", "Runde $id vorbei, ${if (done?.full == true) "ganz" else "früher"}")
    }

    private fun clearPhotos(context: Context) {
        File(context.filesDir, "work").listFiles()?.forEach { it.delete() }
    }
}
