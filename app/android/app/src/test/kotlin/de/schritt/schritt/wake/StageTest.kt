package de.schritt.schritt.wake

import de.schritt.schritt.wake.Guard.Phase
import de.schritt.schritt.wake.Guard.Stage
import de.schritt.schritt.wake.WakePlan.Ring
import de.schritt.schritt.wake.WakePlan.Slot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class StageTest {
    private val min = 60_000L

    private fun ring(atMs: Long, count: Int) = Ring(Slot("a", "kaffee", atMs, 5, count, 5), atMs, 3, -1, atMs, emptyList())

    // sieht wie der Dienst jede Sekunde nach; null: in einer halben Stunde kein Ton
    private fun firstToneMs(prepareMs: Map<Stage, Long>): Long? {
        var stage = Stage.SONGS
        var since = 0L
        for (now in 1_000L..30 * min step 1_000) {
            prepareMs[stage]?.let { if (since + it <= now) return since + it }
            Guard.nextStage(stage, now - since, false)?.let {
                stage = it
                since = now
            }
        }
        return null
    }

    @Test
    fun langsamerMediendienstKlingeltTrotzdem() {
        assertEquals(200L, firstToneMs(Stage.entries.associateWith { 200L }))
        // Lied und Standardton je 4 Sekunden aufgegeben, der Ersatzton darf 5 brauchen
        assertEquals(13_000L, firstToneMs(Stage.entries.associateWith { 5_000L }))
        assertEquals(23_000L, firstToneMs(Stage.entries.associateWith { 15_000L }))
    }

    @Test
    fun haengendeStufenWerdenDerReiheNachAufgegeben() {
        assertEquals(4_200L, firstToneMs(mapOf(Stage.RINGTONE to 200L, Stage.SPARE to 200L)))
        assertEquals(8_200L, firstToneMs(mapOf(Stage.SPARE to 200L)))
        assertNull(Guard.nextStage(Stage.SONGS, 3_000, false))
        assertEquals(Stage.RINGTONE, Guard.nextStage(Stage.SONGS, 3_001, false))
        assertEquals(Stage.SPARE, Guard.nextStage(Stage.RINGTONE, 3_001, false))
        assertNull(Guard.nextStage(Stage.SPARE, 15_000, false))
        assertEquals(Stage.SPARE, Guard.nextStage(Stage.SPARE, 15_001, false))
    }

    @Test
    fun echterFehlerWartetNicht() {
        assertEquals(Stage.SPARE, Guard.nextStage(Stage.SPARE, 0, true))
        assertEquals(Stage.RINGTONE, Guard.nextStage(Stage.SONGS, 0, true))
    }

    @Test
    fun nurBewegungZaehltAlsTon() {
        for (stage in listOf(Stage.SONGS, Stage.RINGTONE)) {
            assertTrue(Guard.audible(stage, 1_000, 1_500, 20_000, true))
            // die Schleife fängt vorn an
            assertTrue(Guard.audible(stage, 19_900, 300, 20_000, true))
            assertFalse(Guard.audible(stage, 1_000, 1_000, 20_000, true))
            // Länge unbekannt
            assertFalse(Guard.audible(stage, 1_000, 1_000, -1, true))
        }
        assertFalse(Guard.audible(Stage.SONGS, 0, 0, 2_000, true))
        assertTrue(Guard.audible(Stage.SPARE, 0, 0, 2_000, true))
        assertFalse(Guard.audible(Stage.SPARE, 0, 0, 2_000, false))
    }

    @Test
    fun kurzeKlingeltoeneGeltenNieAlsStehend() {
        for (length in 50..6_000 step 50) {
            var position = 0
            for (now in 500..20_000 step 500) {
                val at = now % length
                assertTrue("$length ms bei $now", Guard.audible(Stage.RINGTONE, position, at, length, true))
                position = at
            }
        }
        assertFalse(Guard.audible(Stage.RINGTONE, 0, 0, 500, false))
    }

    @Test
    fun letzteWeckzeitWechseltNachDreiMinutenZumStandardton() {
        val single = ring(0, 1)
        val tone = Phase.Tone(0, 1_000, 31 * min)
        assertEquals(3 * min, Guard.songsLeftMs(single, tone, 1_000))
        // nach einem Prozessende zählt der alte Beginn
        assertEquals(min, Guard.songsLeftMs(single, tone, 1_000 + 2 * min))
        assertEquals(0L, Guard.songsLeftMs(single, tone, 1_000 + 10 * min))
        val reihe = ring(0, 4)
        assertNull(Guard.songsLeftMs(reihe, Phase.Tone(2, 10 * min, 12 * min), 10 * min))
        val under = reihe.copy(beside = single)
        assertEquals(3 * min, Guard.songsLeftMs(under, tone.copy(beside = true), 1_000))
        assertEquals(3 * min, Guard.songsLeftMs(reihe, Phase.Tone(3, 15 * min, 45 * min), 15 * min))
    }

    @Test
    fun lautstaerkeSteigtErstLangsamDannSchneller() {
        for ((sec, loud) in listOf(-5 to 0.1f, 0 to 0.1f, 30 to 0.3f, 60 to 0.5f, 75 to 0.7071f, 90 to 1f, 200 to 1f)) {
            assertEquals("$sec s", loud, Guard.loudness(sec * 1_000L, false), 0.001f)
        }
        // genau voll, nicht knapp darunter
        assertEquals(1f, Guard.loudness(90_000, false), 0f)
        val steps = (0L..100_000L step 500).map { Guard.loudness(it, false) }
        assertEquals(steps.sorted(), steps)
        for (ms in listOf(-5_000L, 0L, 30_000L, 200_000L)) assertEquals(1f, Guard.loudness(ms, true), 0f)
    }

    @Test
    fun nurDieLetztenZweiWeckzeitenBeginnenLaut() {
        fun sudden(count: Int) = (0 until count).filter { Guard.sudden(it, count) }
        assertEquals(emptyList<Int>(), sudden(1))
        // die erste beginnt immer leise
        assertEquals(listOf(1), sudden(2))
        assertEquals(listOf(1, 2), sudden(3))
        assertEquals(listOf(4, 5), sudden(6))
    }

    @Test
    fun stopGiltNurFuerDenGemeintenTermin() {
        val next = ring(30 * min, 4)
        assertTrue(Guard.meant(next, 30 * min))
        assertFalse(Guard.meant(next, 0))
        assertTrue(Guard.meant(next, null))
    }
}
