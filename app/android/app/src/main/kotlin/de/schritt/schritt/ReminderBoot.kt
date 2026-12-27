package de.schritt.schritt

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver
import org.json.JSONArray
import org.json.JSONObject
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId

// Name der Datei und des Eintrags in flutter_local_notifications
private const val STORE = "scheduled_notifications"
private const val MINUTE = 60_000L
private const val INTAKE = 4

// das Paket stellt nach dem Einschalten auch Vergangenes neu, das käme dann alles auf einmal
class ReminderBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        runCatching {
            val store = context.getSharedPreferences(STORE, Context.MODE_PRIVATE)
            val stored = store.getString(STORE, null) ?: return@runCatching
            store.edit().putString(STORE, stillDue(stored, System.currentTimeMillis(), ZoneId.systemDefault())).apply()
        }.onFailure { Log.e("schritt", "Vergangene Erinnerungen nicht aussortiert: ${it.javaClass.simpleName}") }
        ScheduledNotificationBootReceiver().onReceive(context, intent)
    }
}

// wann Medikamente gemeldet werden, jam/ hält davon Abstand
internal fun intakeTimes(context: Context) =
    intakeTimes(context.getSharedPreferences(STORE, Context.MODE_PRIVATE).getString(STORE, null) ?: "[]")

internal fun intakeTimes(stored: String): List<Long> =
    JSONArray(stored).let { all -> List(all.length()) { all.getJSONObject(it) } }.filter { rank(it) >= INTAKE }.map(::dueMs)

// alles Künftige, dazu ein Termin oder Weg, solange er bevorsteht, und das Wichtigste, was heute noch offen ist
internal fun stillDue(stored: String, now: Long, zone: ZoneId): String {
    val notes = JSONArray(stored).let { all -> List(all.length()) { all.getJSONObject(it) } }
    val dayStart = dayOf(now, zone).atTime(4, 0).atZone(zone).toInstant().toEpochMilli()
    val missed = notes.filter { dueMs(it) in dayStart..now && untilMs(it, zone) == null }
    val open = missed.maxWithOrNull(compareBy(::rank, ::dueMs))
    if (open != null && rank(open) >= INTAKE) gather(open, missed.filter { rank(it) >= INTAKE }.sortedBy(::dueMs))
    return JSONArray(notes.filter { dueMs(it) > now || it === open || (untilMs(it, zone) ?: 0L) > now }).toString()
}

// was nicht mehr offen war, hat replan() in planner.dart schon aus dem Speicher genommen
private fun gather(open: JSONObject, intakes: List<JSONObject>) {
    fun rows(note: JSONObject) = note.optString("payload").removePrefix("row:").split(',').filter(String::isNotEmpty)
    val own = rows(open)
    val ids = (intakes.flatMap(::rows).filter { it.startsWith("med-") } + own).distinct()
    // höchstens zehn wie in pingPayload
    open.put("payload", "row:" + ids.take(10).joinToString(","))
    val added = ids.size - own.size
    if (added > 0) {
        val more = Regex("\\d+").find(open.optString("subText"))?.value?.toInt() ?: 0
        open.put("subText", "und ${more + added} weitere")
    }
    // sonst stünde da „Leise, weil gerade Ruhezeit ist.“
    if (open.getString("channelId") == "meds_quiet") open.put("body", "Da wartet etwas auf dich.")
}

private fun dueMs(note: JSONObject) =
    LocalDateTime.parse(note.getString("scheduledDateTime"))
        .atZone(ZoneId.of(note.getString("timeZoneName")))
        .toInstant()
        .toEpochMilli()

// bis wann eine verpasste Meldung noch stimmt, null: den ganzen App-Tag
private fun untilMs(note: JSONObject, zone: ZoneId): Long? {
    val at = dueMs(note)
    return when (note.getString("channelId")) {
        // hinter dem @ steht der Beginn, siehe pingPayload in notifier.dart
        "prep" -> note.optString("payload").substringAfter('@', "").toLongOrNull() ?: (at + 120 * MINUTE)
        // 870 sagt „Morgen hast du etwas vor“, die anderen „In 20 Minuten“
        "trips" ->
            if (note.getInt("id") % 1000 != 870) at + 20 * MINUTE
            else Instant.ofEpochMilli(at).atZone(zone).toLocalDate().plusDays(1).atStartOfDay(zone).toInstant().toEpochMilli()
        // bis der App-Tag um vier wechselt, neben der einen anderen
        "focus" -> dayOf(at, zone).plusDays(1).atTime(4, 0).atZone(zone).toInstant().toEpochMilli()
        else -> null
    }
}

private fun dayOf(at: Long, zone: ZoneId) =
    Instant.ofEpochMilli(at).atZone(zone).toLocalDateTime().minusHours(4).toLocalDate()

private fun rank(note: JSONObject) = when (note.getString("channelId")) {
    "meds" -> if (note.getInt("id") % 1000 == 999) 2 else 5
    "meds_quiet" -> INTAKE
    "evening" -> 3
    "reminders" -> 1
    else -> 0
}
