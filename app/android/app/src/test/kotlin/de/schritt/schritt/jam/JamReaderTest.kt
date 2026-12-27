package de.schritt.schritt.jam

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

// meldungen.json und sperrungen.json haben den Aufbau der echten Antworten, Orte und Linien sind verändert
class JamReaderTest {
    private fun sample(name: String) = JSONObject(javaClass.getResource("/jam/$name.json")!!.readText())

    private fun warning(change: JSONObject.() -> Unit): List<Report> {
        val entry = sample("meldungen").getJSONArray("warning").getJSONObject(0).apply(change)
        return readReports("A3", JSONObject().put("warning", JSONArray().put(entry)).toString())
    }

    @Test
    fun vollsperrungAnEinerAnschlussstelleSperrtNichtDieAutobahn() {
        // „Kranichsee - Kranichsee“ ist wohl nur eine Auffahrt
        val got = readReports("A71", sample("meldungen").toString()).filter { it.id.startsWith("NLO_2026_000005") }
        assertEquals(listOf(Triple(false, 0, true)), got.map { Triple(it.shut, it.minutes, it.slow) })
        // sie hat nur einen Punkt, eine Richtung ist daraus nicht zu lesen
        assertEquals(1, got.single().line.distinct().size)
    }

    @Test
    fun linienLaufenInFahrtrichtung() {
        val all = sample("meldungen").getJSONArray("warning")
        val heading = List(all.length()) { all.getJSONObject(it) }.associate { entry ->
            val points = entry.getJSONObject("geometry").getJSONArray("coordinates")
            val (first, last) = points.getJSONArray(0) to points.getJSONArray(points.length() - 1)
            entry.getString("subtitle").trim() to
                ((last.getDouble(0) - first.getDouble(0)) to (last.getDouble(1) - first.getDouble(1)))
        }
        assertTrue(heading.getValue("Nürnberg -> Passau").first > 0)
        assertTrue(heading.getValue("Köln -> Frankfurt").first > 0)
        assertTrue(heading.getValue("Frankfurt -> Kassel").second > 0)
        assertTrue(heading.getValue("München -> Salzburg").first > 0)
        assertTrue(heading.getValue("Rosenheim -> Kiefersfelden").second < 0)
    }

    // subtitle sagt „Kassel -> Hannover“, der Text „aus Richtung Quellbrunn … Abfahrt Rehbach“
    @Test
    fun beiInrixGiltDieLinieUndNichtDerSubtitle() {
        val all = sample("meldungen").getJSONArray("warning")
        val crash = List(all.length()) { all.getJSONObject(it) }.single { it.getString("subtitle").trim() == "Kassel -> Hannover" }
        val line = readReports("A7", JSONObject().put("warning", JSONArray().put(crash.put("delayTimeValue", "12"))).toString()).single().line
        assertTrue(line.first().lat > line.last().lat)
    }

    @Test
    fun geplanteSperrungenUndAbfahrtenZaehlenNicht() {
        assertEquals(emptyList<Report>(), readReports("A45", sample("sperrungen").toString()).filter { it.tells })
    }

    @Test
    fun laufendeSperrungZaehlt() {
        val all = sample("sperrungen")
        all.getJSONArray("closure").getJSONObject(0).put("future", false)
        val shut = readReports("A45", all.toString()).single { it.tells }
        assertTrue(shut.shut)
        assertTrue(shut.line.first().lat in 51.0..52.0 && shut.line.first().lon in 7.0..8.0)
    }

    @Test
    fun unfallMitEinerMinute() {
        val crash = readReports("A11", sample("meldungen").toString()).single { it.minutes > 0 }
        assertEquals(1 to false, crash.minutes to crash.slow)
        // „Reisezeitverlust: 1 Minuten“ steht auch im Text
        val all = sample("meldungen").getJSONArray("warning")
        val entry = List(all.length()) { all.getJSONObject(it) }.single { it.has("delayTimeValue") }
        entry.remove("delayTimeValue")
        assertEquals(1, readReports("A11", JSONObject().put("warning", JSONArray().put(entry)).toString()).single().minutes)
        assertEquals("", crash.toward)
    }

    @Test
    fun minutenAusFeldOderSatz() {
        fun minutes(change: JSONObject.() -> Unit) = warning(change).single().minutes.takeIf { it > 0 }
        fun told(line: String): JSONObject.() -> Unit = { getJSONArray("description").put(line) }
        assertEquals(12, minutes { put("delayTimeValue", "12") })
        assertEquals(12, minutes { put("delayTimeValue", 12) })
        assertEquals(8, minutes { put("delayTimeValue", "7.2") })
        assertEquals(20, minutes(told("Verzögerung: 20 Minuten")))
        assertEquals(20, minutes(told("- Zeitverlust: mehr als 20 Min.")))
        assertEquals(70, minutes(told("Zeitverlust: 1 Stunde 10 Minuten")))
        assertEquals(null, minutes(told("Ampel wechselt alle 10 Minuten")))
        for (odd in listOf("", "viel", "-5", "NaN", "99999")) assertEquals(odd, null, minutes { put("delayTimeValue", odd) })
        assertEquals(null, minutes { put("delayTimeValue", JSONObject.NULL) })
        // unlesbar heißt zeigen ohne Minuten, eine Null heißt kein Stau
        for (odd in listOf("viel", "99999", "ab 5")) assertTrue(odd, warning { put("delayTimeValue", odd) }.single().slow)
        assertTrue(warning(told("- Stau")).single().slow)
        assertFalse(warning(told("- Staugefahr")).single().tells)
        assertFalse(warning { put("delayTimeValue", "0") }.single().tells)
        assertEquals(null, minutes { put("delayTimeValue", "12").put("future", true) })
    }

    @Test
    fun gesperrtNurWennEsDasteht() {
        assertTrue(warning { put("isBlocked", "true") }.single().shut)
        assertFalse(warning { put("isBlocked", "false") }.single().tells)
        val full: JSONObject.() -> Unit = { getJSONArray("description").put("- Vollsperrung") }
        assertTrue(warning(full).single().shut)
        fun titled(title: String) = warning { put("title", title).full() }.single().let { it.shut to it.slow }
        assertEquals(false to true, titled("A3 | Bad Camberg - Bad Camberg "))
        assertEquals(true to false, titled("A3 | Köln - Köln-Dellbrück"))
        assertEquals(true to false, titled("A3"))
        assertFalse(warning { getJSONArray("description").put("Nach der Vollsperrung wieder frei") }.single().tells)
    }

    @Test
    fun ohneLinieNurZeigenKaputteAntwortWirft() {
        for (broken in listOf<JSONObject.() -> Unit>(
            { remove("geometry") },
            { getJSONObject("geometry").put("coordinates", JSONArray()) },
            { getJSONObject("geometry").put("coordinates", JSONArray("[[7.1]]")) },
        )) {
            assertEquals(12 to emptyList<Spot>(), warning { put("delayTimeValue", "12").broken() }.single().let { it.minutes to it.line })
        }
        assertTrue(warning { remove("identifier") }.single().id.isNotEmpty())
        assertEquals(emptyList<Report>(), readReports("A7", """{"warning": [null, 3]}"""))
        assertEquals(emptyList<Report>(), readReports("A7", """{"closure": []}"""))
        for (reply in listOf("", "[]", "{}", "<html>", """{"warning": 3}""")) {
            assertThrows(reply, JSONException::class.java) { readReports("A7", reply) }
        }
    }
}
