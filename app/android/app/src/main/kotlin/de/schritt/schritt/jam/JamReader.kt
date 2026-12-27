package de.schritt.schritt.jam

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import kotlin.math.ceil

private val SLOWER = Regex("Verzögerung|Zeitverlust|Fahrzeitverlängerung", RegexOption.IGNORE_CASE)
private val STUCK = Regex("\\bStau\\b|stockend", RegexOption.IGNORE_CASE)
private val SPELLED = Regex("(?:(\\d{1,2})\\s*(?:Std|Stunden?)\\D{0,6})?(\\d{1,3})\\s*Min", RegexOption.IGNORE_CASE)
private val ONE_EXIT = Regex("\\|\\s*(.+?)\\s+-\\s+\\1\\s*$")

// auch was weder Zeit kostet noch sperrt, seine Linie zeigt die Richtung; eine kaputte Antwort wirft JSONException
fun readReports(road: String, json: String): List<Report> {
    val reply = JSONObject(json)
    val all = reply.optJSONArray("warning") ?: reply.optJSONArray("closure") ?: throw JSONException("keine Meldungen")
    return List(all.length()) { all.optJSONObject(it) }.filterNotNull().map { read(road, it) }
}

// fehlt ein Feld oder sieht es anders aus, wird die Meldung nur gezeigt und rechnet nicht mit
private fun read(road: String, entry: JSONObject): Report {
    val ahead = entry.optString("future") == "true"
    val lines = entry.optJSONArray("description")?.let { all -> List(all.length()) { all.optString(it).trim(' ', '-') } }.orEmpty()
    val minutes = entry.optString("delayTimeValue").toDoubleOrNull()?.takeIf { it in 0.0..1440.0 }?.let { ceil(it).toInt() }
        ?: spelled(lines)
    val jam = !entry.isNull("delayTimeValue") || !entry.isNull("abnormalTrafficType") ||
        lines.any { SLOWER.containsMatchIn(it) || STUCK.containsMatchIn(it) }
    val full = lines.any { it.startsWith("Vollsperrung") }
    // „Schmücke - Schmücke“: gesperrt ist wohl nur eine Auffahrt
    val ramp = full && ONE_EXIT.containsMatchIn(entry.optString("title"))
    // bei inrix passt subtitle nicht immer zur Linie, eine Auf- oder Abfahrt läuft irgendwohin
    val odd = entry.optString("source") == "inrix" || entry.optString("display_type") == "CLOSURE_ENTRY_EXIT"
    return Report(
        id = entry.optString("identifier").ifEmpty { entry.toString() },
        road = road,
        minutes = if (ahead) 0 else minutes ?: 0,
        shut = !ahead && shut(entry, full && !ramp),
        line = runCatching { line(entry) }.getOrDefault(emptyList()),
        slow = !ahead && (jam || ramp) && minutes == null,
        toward = if (odd) "" else entry.optString("subtitle").trim(),
    )
}

private fun spelled(lines: List<String>): Int? {
    val (hours, minutes) = lines.filter { SLOWER.containsMatchIn(it) }.firstNotNullOfOrNull { SPELLED.find(it) }?.destructured
        ?: return null
    return (hours.toIntOrNull() ?: 0) * 60 + minutes.toInt()
}

// isBlocked steht auch bei „Vollsperrung“ auf false; CLOSURE_ENTRY_EXIT sperrt nur eine Auf- oder Abfahrt
private fun shut(entry: JSONObject, full: Boolean) = when (entry.optString("display_type")) {
    "CLOSURE_ENTRY_EXIT" -> false
    "CLOSURE" -> true
    else -> entry.optString("isBlocked") == "true" || full
}

// die Länge steht vor der Breite
private fun line(entry: JSONObject): List<Spot> {
    val points = entry.getJSONObject("geometry").getJSONArray("coordinates")
    return List(points.length()) { i -> points.getJSONArray(i).let { Spot(it.finite(1), it.finite(0)) } }
}

private fun JSONArray.finite(i: Int) = getDouble(i).also { check(it.isFinite()) }
