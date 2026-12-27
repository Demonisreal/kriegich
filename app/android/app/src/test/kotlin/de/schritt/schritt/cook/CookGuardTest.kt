package de.schritt.schritt.cook

import de.schritt.schritt.cook.CookGuard.Bell
import de.schritt.schritt.cook.CookGuard.Stove
import de.schritt.schritt.cook.CookGuard.Timer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CookGuardTest {
    private val min = 60_000L
    private val t0 = 1_798_174_800_000L

    private fun at(m: Number) = t0 + (m.toDouble() * min).toLong()

    private val cold = Stove(emptyList(), 1_000, 41)
    private val rice = Timer("reis", "Reis", 15, at(15), at(15))
    private val chili = Timer("chili", "Chili", 30, at(30), at(30))
    private val lentils = Timer("linsen", "Linsen", 25, at(25), at(25))

    private fun on(vararg timers: Timer) = Stove(timers.toList(), 1_000, 41)

    private fun Stove.of(id: String) = timers.single { it.id == id }

    // folgt den Alarmen bis zum Schluss: Minute, wer gemeldet wird, ob laut
    private fun heard(from: Stove, wake: (Long) -> Boolean = { false }): List<Triple<Double, String, Boolean>> {
        var stove = from
        return buildList {
            while (true) {
                val now = CookGuard.alarmMs(stove) ?: break
                val bell = CookGuard.due(stove, now, wake(now))
                add(Triple((now - t0) / min.toDouble(), bell.told.joinToString("+") { it.id }, bell.loud))
                stove = bell.stove
            }
        }
    }

    @Test
    fun startStelltDasEnde() {
        val stove = CookGuard.start(cold, "reis", "Reis", 15, at(0))
        assertEquals(on(rice), stove)
        assertEquals(on(rice, chili), CookGuard.start(stove, "chili", "Chili", 30, at(0)))
    }

    @Test
    fun zweiterTippStartetNichtNeu() {
        assertEquals(on(rice), CookGuard.start(on(rice), "reis", "Reis", 15, at(1)))
        val rung = on(rice.copy(dueAt = at(17), rings = 1))
        assertEquals("klingelt noch", rung, CookGuard.start(rung, "reis", "Reis", 15, at(16)))
    }

    @Test
    fun ausgeklingeltLaesstSichNeuStarten() {
        val again = rice.copy(endAt = at(45), dueAt = at(45))
        val rung = on(rice.copy(dueAt = null, rings = 3), chili)
        assertEquals(on(chili, again), CookGuard.start(rung, "reis", "Reis", 15, at(30)))
        // gestern liegen geblieben, sein Alarm kam nie an
        val next = CookGuard.start(on(rice), "reis", "Reis", 15, at(24 * 60))
        assertEquals(at(24 * 60 + 15), CookGuard.alarmMs(next))
    }

    @Test
    fun nurErlaubteMinuten() {
        for (minutes in listOf(1, 15, 600)) assertTrue("$minutes", CookGuard.fits(minutes))
        for (minutes in listOf(-1, 0, 601)) assertFalse("$minutes", CookGuard.fits(minutes))
    }

    @Test
    fun derFruehesteStelltDenAlarm() {
        assertNull(CookGuard.alarmMs(cold))
        assertEquals(at(15), CookGuard.alarmMs(on(chili, rice, lentils)))
        assertEquals(at(25), CookGuard.alarmMs(on(chili, rice.copy(dueAt = null, rings = 3), lentils)))
        assertNull(CookGuard.alarmMs(on(rice.copy(dueAt = null, rings = 3))))
    }

    @Test
    fun dreimalDannRuhe() {
        assertEquals(
            listOf(Triple(15.0, "reis", true), Triple(17.0, "reis", true), Triple(20.0, "reis", true)),
            heard(on(rice)),
        )
        val last = CookGuard.due(on(rice.copy(dueAt = at(20), rings = 2)), at(20), false)
        assertEquals("die Meldung bleibt stehen", on(rice.copy(dueAt = null, rings = 3)), last.stove)
    }

    @Test
    fun zuFruehKlingeltNichts() {
        assertEquals(Bell(on(rice, chili), emptyList(), emptyList(), false), CookGuard.due(on(rice, chili), at(15) - 1, false))
        assertEquals(Bell(cold, emptyList(), emptyList(), false), CookGuard.due(cold, at(15), false))
    }

    @Test
    fun fastGleichzeitigKlingeltZusammen() {
        val beside = lentils.copy(endAt = at(15) + 10_000, dueAt = at(15) + 10_000)
        val bell = CookGuard.due(on(rice, beside, chili), at(15), false)
        assertEquals(listOf(rice, beside) to true, bell.told to bell.loud)
        assertEquals(
            on(rice.copy(dueAt = at(17), rings = 1), beside.copy(dueAt = at(17), rings = 1), chili), bell.stove,
        )
        val later = lentils.copy(endAt = at(15) + 10_001, dueAt = at(15) + 10_001)
        assertEquals(listOf(rice), CookGuard.due(on(rice, later), at(15), false).told)
    }

    @Test
    fun kurzerTimerWirdNichtVorgezogen() {
        val stove = CookGuard.start(on(rice), "eier", "Eier", 1, at(15) - 5_000)
        assertEquals(listOf(rice), CookGuard.due(stove, at(15), false).told)
        assertEquals(at(16) - 5_000, stove.of("eier").dueAt)
    }

    @Test
    fun jederTopfZaehltFuerSich() {
        val soon = lentils.copy(endAt = at(18), dueAt = at(18))
        assertEquals(
            listOf(15.0 to "reis", 17.0 to "reis", 18.0 to "linsen", 20.0 to "reis+linsen", 23.0 to "linsen"),
            heard(on(rice, soon)).map { it.first to it.second },
        )
    }

    @Test
    fun weckerGehtVorUndDerVersuchZaehltNicht() {
        val bell = CookGuard.due(on(rice), at(15), true)
        assertEquals(Bell(on(rice.copy(dueAt = at(20))), listOf(rice), emptyList(), false), bell)
        // Weckerreihe von Minute 10 bis 32, danach alle drei Versuche
        assertEquals(
            listOf(15.0 to false, 20.0 to false, 25.0 to false, 30.0 to false, 35.0 to true, 37.0 to true, 40.0 to true),
            heard(on(rice)) { it in at(10)..at(32) }.map { it.first to it.third },
        )
    }

    @Test
    fun weckerZwischenZweiVersuchen() {
        assertEquals(
            listOf(15.0 to true, 17.0 to false, 22.0 to true, 25.0 to true),
            heard(on(rice)) { it in at(16)..at(18) }.map { it.first to it.third },
        )
    }

    @Test
    fun beimWeckerWirdNichtsVorgezogen() {
        val beside = lentils.copy(endAt = at(15) + 5_000, dueAt = at(15) + 5_000)
        val bell = CookGuard.due(on(rice, beside), at(15), true)
        assertEquals(listOf(rice), bell.told)
        assertEquals(beside, bell.stove.of("linsen"))
    }

    @Test
    fun handyWarAus() {
        val bell = CookGuard.due(on(rice, chili), at(27), false)
        assertEquals(listOf(rice) to true, bell.told to bell.loud)
        assertEquals(12L, CookGuard.lateMin(bell.told.single(), at(27)))
        assertEquals(on(rice.copy(dueAt = at(29), rings = 1), chili), bell.stove)
        assertEquals(0L, CookGuard.lateMin(rice, at(14)))
    }

    @Test
    fun laengstAbgelaufenBleibtStill() {
        val edge = at(15 + 6 * 60)
        val justIn = CookGuard.due(on(rice), edge, false)
        assertEquals(listOf(rice) to emptyList<Timer>(), justIn.told to justIn.missed)
        val quiet = on(rice.copy(dueAt = null))
        assertEquals(Bell(quiet, emptyList(), listOf(rice), false), CookGuard.due(on(rice), edge + 1, false))
        assertEquals("nur einmal", Bell(quiet, emptyList(), emptyList(), false), CookGuard.due(quiet, edge + 2, false))
        // am nächsten Morgen ist auch der zweite Versuch vorbei
        val rung = rice.copy(dueAt = at(17), rings = 1)
        assertNull(CookGuard.alarmMs(CookGuard.due(on(rung), at(12 * 60), false).stove))
    }

    @Test
    fun alterTimerHaeltDenNeuenNichtAuf() {
        val fresh = chili.copy(endAt = at(600), dueAt = at(600))
        val bell = CookGuard.due(on(rice, fresh), at(600), false)
        assertEquals(listOf(fresh) to listOf(rice), bell.told to bell.missed)
        assertTrue(bell.loud)
        assertNull(bell.stove.of("reis").dueAt)
    }

    @Test
    fun abgebrochenKlingeltNicht() {
        assertEquals(on(chili), CookGuard.stop(on(rice, chili), "reis"))
        assertEquals(at(30), CookGuard.alarmMs(CookGuard.stop(on(rice, chili), "reis")))
        // der alte Alarm kann noch unterwegs sein
        assertEquals(emptyList<Timer>(), CookGuard.due(CookGuard.stop(on(rice, chili), "reis"), at(15), false).told)
        assertEquals(on(chili), CookGuard.stop(on(chili), "reis"))
    }

    @Test
    fun fuenfMinutenLaenger() {
        val more = rice.copy(minutes = 20, endAt = at(20), dueAt = at(20))
        assertEquals(on(more, chili), CookGuard.longer(on(rice, chili), "reis", at(3)))
        assertEquals(emptyList<Timer>(), CookGuard.due(on(more), at(15), false).told)
        assertEquals(on(chili), CookGuard.longer(on(chili), "reis", at(3)))
    }

    @Test
    fun laengerNachDemKlingelnZaehltAbJetzt() {
        for (rung in listOf(rice.copy(dueAt = at(17), rings = 1), rice.copy(dueAt = null, rings = 3))) {
            val more = CookGuard.longer(on(rung), "reis", at(22))
            assertEquals(on(rice.copy(minutes = 20, endAt = at(27), dueAt = at(27))), more)
            assertEquals(listOf(27.0, 29.0, 32.0), heard(more).map { it.first })
        }
    }

    @Test
    fun verstellteUhrNimmtAlleTimerMit() {
        val stove = on(rice.copy(dueAt = at(17), rings = 1), chili, lentils.copy(dueAt = null, rings = 3))
        for (by in listOf(600 * min, -600 * min, 5_001, -5_001)) {
            val moved = CookGuard.shifted(stove, at(16) + by, 1_000 + by, 41)
            val wanted = stove.timers.map { it.copy(endAt = it.endAt + by, dueAt = it.dueAt?.plus(by)) }
            assertEquals(Stove(wanted, 1_000 + by, 41), moved)
            assertEquals("zweimal gelesen", moved, CookGuard.shifted(moved, at(16) + by, 1_000 + by, 41))
        }
        for (by in listOf(5_000L, -5_000L)) {
            assertEquals(stove, CookGuard.shifted(stove, at(16) + by, 1_000 + by, 41))
        }
    }

    @Test
    fun nachDemNeustartGiltDieUhrzeit() {
        val stove = on(rice.copy(dueAt = at(17), rings = 1), chili, lentils.copy(dueAt = null, rings = 3))
        assertEquals(stove.copy(clock = 900_000, boot = 42), CookGuard.shifted(stove, at(16), 900_000, 42))
    }

    @Test
    fun uhrNachDemNeustartZurueckKlingeltSofort() {
        val now = at(-60)
        val booted = CookGuard.shifted(on(rice, chili), now, 900_000, 42)
        assertEquals(now, CookGuard.alarmMs(booted))
        assertEquals(listOf("reis", "chili"), CookGuard.due(booted, now, false).told.map { it.id })
        // ein zweiter Versuch liegt nie mehr als fünf Minuten voraus
        val rung = CookGuard.shifted(on(rice.copy(dueAt = at(17), rings = 1)), at(5), 900_000, 42)
        assertEquals(rice.copy(endAt = at(5), dueAt = at(5), rings = 1), rung.of("reis"))
    }

    @Test
    fun verlaengertUeberstehtDenNeustart() {
        val more = CookGuard.longer(on(rice), "reis", at(0))
        assertEquals(more.timers, CookGuard.shifted(more, at(0), 900_000, 42).timers)
    }
}
