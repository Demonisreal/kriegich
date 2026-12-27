package de.schritt.schritt

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset

class ReminderBootTest {
    private val berlin = ZoneId.of("Europe/Berlin")

    private fun ms(at: String) = LocalDateTime.parse(at).atZone(berlin).toInstant().toEpochMilli()

    // so legt das Paket sie ab, die Zeit immer in UTC
    private fun note(id: Int, channel: String, at: String, payload: String = "") = JSONObject()
        .put("id", id)
        .put("title", "Schau kurz in Kriegich.")
        .put("channelId", channel)
        .put("payload", payload)
        .put("scheduleMode", "exactAllowWhileIdle")
        .put("timeZoneName", "UTC")
        .put("scheduledDateTime", "${LocalDateTime.ofEpochSecond(ms(at) / 1000, 0, ZoneOffset.UTC)}")

    private fun kept(now: String, vararg notes: JSONObject): List<JSONObject> {
        val kept = JSONArray(stillDue(JSONArray(notes.toList()).toString(), ms(now), berlin))
        return List(kept.length()) { kept.getJSONObject(it) }
    }

    private fun left(now: String, vararg notes: JSONObject) = kept(now, *notes).map { it.getInt("id") }.sorted()

    @Test
    fun nachZweiTagenAusNurEineVonHeuteUndAllesKuenftige() {
        val ids = left(
            "2026-12-23T12:00",
            note(354000, "reminders", "2026-12-21T09:00"),
            note(354900, "meds", "2026-12-21T08:00"),
            note(355900, "meds", "2026-12-22T08:00"),
            note(355005, "evening", "2026-12-22T20:00"),
            note(356900, "meds", "2026-12-23T08:00"),
            note(356901, "meds", "2026-12-23T08:30"),
            note(356000, "reminders", "2026-12-23T09:00"),
            note(356001, "reminders", "2026-12-23T11:30"),
            note(356890, "deadlines", "2026-12-23T12:00"),
            note(356002, "reminders", "2026-12-23T14:00"),
            note(356906, "meds", "2026-12-23T20:00"),
            note(357900, "meds", "2026-12-24T08:00"),
        )
        assertEquals(listOf(356002, 356901, 356906, 357900), ids)
    }

    @Test
    fun heuteNichtsVerpasst() {
        assertEquals(
            listOf(356900),
            left("2026-12-23T07:00", note(355900, "meds", "2026-12-22T20:00"), note(356900, "meds", "2026-12-23T08:00")),
        )
        assertEquals(emptyList<Int>(), left("2026-12-23T07:00"))
    }

    @Test
    fun zeitenDerMedikamenteOhneBestandUndAnderes() {
        val notes = listOf(
            note(356900, "meds", "2026-12-23T08:00"),
            note(356901, "meds_quiet", "2026-12-23T23:00"),
            note(356999, "meds", "2026-12-23T09:00"),
            note(356871, "trips", "2026-12-23T09:05"),
        )
        assertEquals(listOf(ms("2026-12-23T08:00"), ms("2026-12-23T23:00")), intakeTimes(JSONArray(notes).toString()))
    }

    @Test
    fun rangfolgeWieImBuendel() {
        val ranked = listOf(
            note(356900, "meds", "2026-12-23T08:00"),
            note(356906, "meds_quiet", "2026-12-23T08:10"),
            note(356005, "evening", "2026-12-23T20:00"),
            note(356999, "meds", "2026-12-23T09:00"),
            note(356001, "reminders", "2026-12-23T20:30"),
            note(356890, "deadlines", "2026-12-23T20:40"),
        )
        for (i in ranked.indices) {
            assertEquals(listOf(ranked[i].getInt("id")), left("2026-12-23T21:00", *ranked.drop(i).toTypedArray()))
        }
    }

    @Test
    fun derTagBeginntUmVier() {
        val evening = note(355900, "meds", "2026-12-22T22:00")
        assertEquals(listOf(355900), left("2026-12-23T03:59", evening))
        assertEquals(emptyList<Int>(), left("2026-12-23T04:00", evening))
        assertEquals(listOf(356900), left("2026-12-23T04:00", note(356900, "meds", "2026-12-23T04:00")))
    }

    @Test
    fun terminBisErBeginnt() {
        // wegen der Ruhezeit schon am Vorabend
        val early = note(355880, "prep", "2026-12-22T21:59", "prep:a@${ms("2026-12-23T09:00")}")
        assertEquals(listOf(355880), left("2026-12-23T07:00", early))
        assertEquals(emptyList<Int>(), left("2026-12-23T09:00", early))
        val old = note(356880, "prep", "2026-12-23T12:00", "prep:a")
        assertEquals(listOf(356880), left("2026-12-23T13:59", old))
        assertEquals(emptyList<Int>(), left("2026-12-23T14:00", old))
    }

    @Test
    fun losgehenBisZumLosgehenUndPackenBisMitternacht() {
        val leave = note(356871, "trips", "2026-12-23T09:00", "trip:a")
        assertEquals(listOf(356871), left("2026-12-23T09:19", leave))
        assertEquals(emptyList<Int>(), left("2026-12-23T09:20", leave))
        val pack = note(356870, "trips", "2026-12-23T19:00", "trip:a")
        assertEquals(listOf(356870), left("2026-12-23T23:59", pack))
        assertEquals(emptyList<Int>(), left("2026-12-24T00:00", pack))
    }

    @Test
    fun terminUndLosgehenKommenNebenDerEinen() {
        assertEquals(
            listOf(356871, 356880, 356900),
            left(
                "2026-12-23T09:10",
                note(356871, "trips", "2026-12-23T09:00"),
                note(356880, "prep", "2026-12-23T08:00", "prep:a@${ms("2026-12-23T10:00")}"),
                note(356900, "meds", "2026-12-23T08:00"),
                note(356000, "reminders", "2026-12-23T09:05"),
            ),
        )
    }

    @Test
    fun fokusPingKommtNebenDerEinenBisZumTagWechsel() {
        val over = note(356888, "focus", "2026-12-23T14:32")
        val med = note(356900, "meds", "2026-12-23T08:00")
        val deadline = note(356890, "deadlines", "2026-12-23T12:00")
        assertEquals(listOf(356888), left("2026-12-23T15:00", over))
        assertEquals(listOf(356888, 356900), left("2026-12-23T15:00", over, med, deadline))
        assertEquals(listOf(356888, 356890), left("2026-12-23T15:00", over, deadline))
        assertEquals(listOf(356888), left("2026-12-23T14:00", over))

        val late = note(356888, "focus", "2026-12-23T23:50")
        assertEquals(listOf(356888), left("2026-12-24T00:30", late))
        assertEquals(listOf(356888), left("2026-12-24T03:59", late))
        assertEquals(emptyList<Int>(), left("2026-12-24T04:00", late))
        val night = note(356888, "focus", "2026-12-24T00:20")
        assertEquals(emptyList<Int>(), left("2026-12-24T09:00", night, late))
    }

    @Test
    fun eineMeldungFuehrtZuAllenVerpasstenMitteln() {
        val x = note(356900, "meds", "2026-12-23T08:00", "row:med-x")
        val y = note(356906, "meds", "2026-12-23T12:00", "row:med-y,a,b").put("subText", "und 2 weitere")
        val one = kept(
            "2026-12-23T13:00",
            y,
            note(355900, "meds", "2026-12-22T08:00", "row:med-alt"),
            note(356901, "meds", "2026-12-23T08:30", "row:med-x,c"),
            x,
            note(356999, "meds", "2026-12-23T09:00", "stock:med-leer"),
            note(356000, "reminders", "2026-12-23T09:30", "row:d"),
        ).single()
        assertEquals(356906, one.getInt("id"))
        assertEquals("row:med-x,med-y,a,b", one.getString("payload"))
        assertEquals("und 3 weitere", one.getString("subText"))
    }

    @Test
    fun hoechstensZehnZeilenUndOhneBuendelZaehltDasAndereMittel() {
        val many = (0..11).map { note(356900 + it * 6, "meds", "2026-12-23T08:%02d".format(it), "row:med-$it") }
        val one = kept("2026-12-23T09:00", *many.toTypedArray()).single()
        assertEquals("row:" + (0..9).joinToString(",") { "med-$it" }, one.getString("payload"))
        assertEquals("und 11 weitere", one.getString("subText"))
        val alone = kept("2026-12-23T09:00", many[0], note(356901, "meds", "2026-12-23T08:30", "row:med-0")).single()
        assertEquals("row:med-0", alone.getString("payload"))
        assertEquals(false, alone.has("subText"))
    }

    @Test
    fun verpassteLeiseEinnahmeSprichtNichtVonDerRuhezeit() {
        val quiet = note(356900, "meds_quiet", "2026-12-23T06:00", "row:med-x").put("body", "Leise, weil gerade Ruhezeit ist.")
        assertEquals("Da wartet etwas auf dich.", kept("2026-12-23T09:00", quiet).single().getString("body"))
        assertEquals("Leise, weil gerade Ruhezeit ist.", kept("2026-12-23T05:00", quiet).single().getString("body"))
    }

    @Test
    fun wasBleibtIstUnveraendert() {
        val stored = JSONArray(listOf(note(356900, "meds", "2026-12-23T08:00", "row:med-ä/1"))).toString()
        assertEquals(JSONArray(stored).toString(), stillDue(stored, ms("2026-12-23T09:00"), berlin))
        assertThrows(JSONException::class.java) { stillDue("[{", 0, berlin) }
    }
}
