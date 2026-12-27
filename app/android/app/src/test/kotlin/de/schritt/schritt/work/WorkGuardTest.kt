package de.schritt.schritt.work

import de.schritt.schritt.work.WorkGuard.Stand
import de.schritt.schritt.work.WorkGuard.Turn
import de.schritt.schritt.work.WorkPlan.Done
import de.schritt.schritt.work.WorkPlan.Work
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class WorkGuardTest {
    private val min = 60_000L
    private val t0 = 1_798_174_800_000L

    private fun at(m: Number) = t0 + (m.toDouble() * min).toLong()

    // geplant auf Minute 0, 30 Minuten, Foto alle 5
    private val waits = WorkGuard.begin("r", 15, 30, 5, at(-15), 1_000, 41)
    private val start = waits.copy(ringAt = at(0))
    // Vorher-Foto in Minute 2, eins in Minute 7
    private val calm = waits.copy(endAt = at(32), dueAt = at(12), shots = 2, first = "a", latest = "b", last = "B")
    private val photo = calm.copy(ringAt = at(12), misses = 1)
    private val end = calm.copy(dueAt = at(32), ringAt = at(32), misses = 1)

    private fun on(work: Work) = Turn.On(work)

    private fun over(endedAt: Long, full: Boolean, latest: String? = "b") =
        Turn.Over(Done("r", endedAt, 30, full, "a", latest))

    @Test
    fun beginnMitUndOhneVorlauf() {
        assertEquals(Work("r", at(0), 30, 5, at(0), clock = 1_000, boot = 41), waits)
        // Vorlauf 0: erst die Kamera, geklingelt wird nach einem Abstand
        val now = WorkGuard.begin("r", 0, 30, 10, at(0), 1_000, 41)
        assertEquals(at(0) to at(10), now.startAt to now.dueAt)
    }

    @Test
    fun nurErlaubteWerte() {
        for ((lead, minutes, gap) in listOf(Triple(0, 10, 5), Triple(120, 120, 15), Triple(15, 30, 10))) {
            assertTrue(WorkGuard.fits(lead, minutes, gap))
        }
        for ((lead, minutes, gap) in listOf(
            Triple(-1, 30, 5), Triple(121, 30, 5), Triple(15, 9, 5), Triple(15, 121, 5), Triple(15, 30, 0), Triple(15, 30, 7),
        )) assertFalse("$lead $minutes $gap", WorkGuard.fits(lead, minutes, gap))
    }

    @Test
    fun standFolgtAusDenZeiten() {
        assertEquals(Stand.WAITS, WorkGuard.stand(waits, at(1)))
        assertEquals(Stand.CALM, WorkGuard.stand(calm, at(8)))
        assertEquals(Stand.START, WorkGuard.stand(start, at(1)))
        assertEquals(Stand.PHOTO, WorkGuard.stand(photo, at(32) - 1))
        assertEquals(Stand.END, WorkGuard.stand(photo, at(32)))
        assertEquals(Stand.END, WorkGuard.stand(end, at(33)))
    }

    @Test
    fun faelligKlingelt() {
        assertEquals(on(start), WorkGuard.due(waits, at(0)))
        assertEquals(on(photo.copy(misses = 0)), WorkGuard.due(calm.copy(misses = 2), at(12)))
        assertEquals(on(end.copy(misses = 0)), WorkGuard.due(calm.copy(dueAt = at(32)), at(32)))
    }

    @Test
    fun zuFruehStelltNurNeu() {
        assertEquals(on(waits), WorkGuard.due(waits, at(0) - 1))
        assertEquals(on(calm), WorkGuard.due(calm, at(9)))
    }

    @Test
    fun faelligWaehrendEsKlingeltAendertNichts() {
        assertEquals(on(start), WorkGuard.due(start, at(5)))
        assertEquals(on(photo), WorkGuard.due(photo, at(17)))
        assertEquals(on(end), WorkGuard.due(end, at(37)))
    }

    @Test
    fun nachZehnMinutenIstSchluss() {
        assertEquals(on(photo), WorkGuard.due(photo, at(22) - 1))
        assertEquals(Turn.Over(null), WorkGuard.due(start, at(10)))
        assertEquals(over(at(22), false), WorkGuard.due(photo, at(22)))
        assertEquals(over(at(42), true), WorkGuard.due(end, at(42)))
        // Stunden später gefunden, etwa nach einem leeren Akku: das Ende zählt trotzdem ab dem Klingeln
        assertEquals(over(at(22), false), WorkGuard.due(photo, at(300)))
    }

    @Test
    fun zuLangeUeberfaelligEndetStill() {
        assertEquals(on(calm.copy(ringAt = at(22) - 1)), WorkGuard.due(calm, at(22) - 1))
        assertEquals(over(at(22), false), WorkGuard.due(calm, at(22)))
        assertEquals(over(at(50), false), WorkGuard.due(calm.copy(dueAt = at(32)), at(50)))
        assertEquals(Turn.Over(null), WorkGuard.due(waits, at(10)))
    }

    @Test
    fun beimOeffnenKlingeltEsNichtPloetzlich() {
        assertEquals(on(waits), WorkGuard.opened(waits, at(-3)))
        // sein Alarm kann noch unterwegs sein
        assertEquals(on(waits), WorkGuard.opened(waits, at(1) - 1))
        assertEquals(on(waits.copy(dueAt = at(9))), WorkGuard.opened(waits, at(4)))
        assertEquals(on(calm.copy(dueAt = at(20))), WorkGuard.opened(calm, at(15)))
        assertEquals(over(at(34), false), WorkGuard.opened(calm.copy(dueAt = at(32)), at(34)))
        assertEquals(on(photo), WorkGuard.opened(photo, at(15)))
        assertEquals(over(at(22), false), WorkGuard.opened(photo, at(22)))
        assertEquals(Turn.Over(null), WorkGuard.opened(waits, at(10)))
    }

    @Test
    fun alarmBeimKlingelnImFestenTakt() {
        assertEquals(at(0), WorkGuard.alarmMs(waits, at(-3)))
        assertEquals(at(12), WorkGuard.alarmMs(calm, at(8)))
        assertEquals(at(17), WorkGuard.alarmMs(photo, at(12)))
        assertEquals(at(17), WorkGuard.alarmMs(photo, at(16)))
        assertEquals(at(22), WorkGuard.alarmMs(photo, at(17)))
        assertEquals(at(22), WorkGuard.alarmMs(photo.copy(gapMin = 15), at(12)))
    }

    @Test
    fun vorherFotoStelltDasEnde() {
        val first = waits.copy(endAt = at(32), dueAt = at(7), shots = 1, first = "a", latest = "a", last = "A")
        assertEquals(on(first), WorkGuard.shot(start.copy(misses = 2), "a", "A", at(2)))
        // „Schon anfangen“
        assertEquals(on(first.copy(endAt = at(20), dueAt = at(-5))), WorkGuard.shot(waits, "a", "A", at(-10)))
    }

    @Test
    fun fotoSetztDenAbstandNeu() {
        val next = calm.copy(shots = 3, latest = "c", last = "C")
        assertEquals(on(next.copy(dueAt = at(19))), WorkGuard.shot(photo, "c", "C", at(14)))
        assertEquals(on(next.copy(dueAt = at(14))), WorkGuard.shot(calm, "c", "C", at(9)))
    }

    @Test
    fun fotoBeimSchlussGehtMitInsErgebnis() {
        assertEquals(over(at(33), true, "c"), WorkGuard.shot(end, "c", "C", at(33)))
        assertEquals(over(at(33), true, "c"), WorkGuard.shot(photo.copy(ringAt = at(27)), "c", "C", at(33)))
    }

    @Test
    fun letzteDreiMinutenOhneZwischenfoto() {
        fun next(m: Double) = (WorkGuard.shot(calm, "c", "C", at(m)) as Turn.On).work.dueAt
        assertEquals(at(29), next(24.0))
        assertEquals(at(32), next(24.001))
        assertEquals(at(32), next(30.999))
    }

    @Test
    fun fotoInDerLetztenMinuteBeendetDieRunde() {
        assertEquals(over(at(31), true, "c"), WorkGuard.shot(calm, "c", "C", at(31)))
        assertEquals(over(at(31.5), true, "c"), WorkGuard.shot(photo.copy(ringAt = at(27)), "c", "C", at(31.5)))
        // ohne Foto klingelt der Schluss noch
        assertEquals(on(calm.copy(dueAt = at(32))), WorkGuard.skip(calm, at(31.5)))
    }

    @Test
    fun fehlversuchZaehltNurVorDemSchluss() {
        for ((work, m) in listOf(waits to -3, start to 1, calm to 9, photo to 13)) {
            assertEquals(on(work.copy(misses = work.misses + 1)), WorkGuard.miss(work, at(m)))
        }
        assertEquals(Turn.No, WorkGuard.miss(end, at(33)))
        assertEquals(Turn.No, WorkGuard.miss(photo.copy(ringAt = at(27)), at(32)))
    }

    @Test
    fun abstandLaengerAlsDieDauer() {
        val short = waits.copy(minutes = 10, gapMin = 15)
        assertEquals(at(10), (WorkGuard.shot(short, "a", "A", at(0)) as Turn.On).work.dueAt)
    }

    @Test
    fun ohneFotoWeiter() {
        val blind = waits.copy(endAt = at(32), dueAt = at(7))
        assertEquals(on(blind), WorkGuard.skip(start.copy(misses = 2), at(2)))
        assertEquals(on(blind), WorkGuard.skip(waits, at(2)))
        assertEquals(on(calm.copy(dueAt = at(19))), WorkGuard.skip(photo, at(14)))
        assertEquals(on(calm.copy(dueAt = at(14))), WorkGuard.skip(calm, at(9)))
        assertEquals(Turn.No, WorkGuard.skip(end, at(33)))
        // das nächste Foto ist dann das Vorher-Foto
        val first = WorkGuard.shot(blind, "a", "A", at(7)) as Turn.On
        assertEquals(blind.copy(dueAt = at(12), shots = 1, first = "a", latest = "a", last = "A"), first.work)
    }

    @Test
    fun ausmachenNurZumSchluss() {
        for ((work, m) in listOf(waits to -3, start to 1, calm to 9, photo to 13)) {
            assertEquals("$work", Turn.No, WorkGuard.over(work, at(m)))
        }
        assertEquals(over(at(33), true), WorkGuard.over(end, at(33)))
        assertEquals(over(at(33), true), WorkGuard.over(photo.copy(ringAt = at(27)), at(33)))
    }

    @Test
    fun aufhoerenGehtImmer() {
        assertEquals(Turn.Over(null), WorkGuard.ended(waits, at(-3)))
        assertEquals(Turn.Over(null), WorkGuard.ended(start, at(1)))
        assertEquals(over(at(9), false), WorkGuard.ended(calm, at(9)))
        assertEquals(over(at(13), false), WorkGuard.ended(photo, at(13)))
        assertEquals(over(at(33), true), WorkGuard.ended(end, at(33)))
    }

    @Test
    fun ohneZweiFotosNurEinErgebnisWennDieRundeVollWar() {
        val one = calm.copy(shots = 1, latest = "a")
        assertEquals(Turn.Over(null), WorkGuard.ended(one, at(9)))
        assertEquals(Turn.Over(null), WorkGuard.due(one.copy(ringAt = at(12)), at(22)))
        assertEquals(over(at(33), true, null), WorkGuard.over(end.copy(shots = 1, latest = "a"), at(33)))
        val none = end.copy(shots = 0, first = null, latest = null, last = null)
        assertEquals(Turn.Over(Done("r", at(33), 30, true, null, null)), WorkGuard.over(none, at(33)))
        assertEquals(Turn.Over(Done("r", at(42), 30, true, null, null)), WorkGuard.due(none, at(42)))
    }

    @Test
    fun zuWeitVorausGiltAlsVerloren() {
        val lead = WorkGuard.begin("r", 120, 30, 5, at(0), 1_000, 41)
        val long = calm.copy(minutes = 120, endAt = at(120), dueAt = at(5))
        for (work in listOf(lead, long)) {
            assertFalse(WorkGuard.lost(work, at(0)))
            // so weit darf die Uhr abweichen, ohne dass die Runde mitwandert
            assertFalse(WorkGuard.lost(work, at(0) - 5_000))
            assertTrue(WorkGuard.lost(work, at(0) - 5_001))
        }
        // nach dem Vorher-Foto zählt die eigene Dauer
        assertTrue(WorkGuard.lost(calm, at(1)))
        assertFalse(WorkGuard.lost(calm, at(2)))
    }

    @Test
    fun nachgestellteUhrNachDemNeustartHaeltDieRundeNichtOffen() {
        val days = 3 * 24 * 60 * min
        val booted = WorkGuard.shifted(calm, at(9) - days, 1_000 - days, 42)
        assertTrue(WorkGuard.lost(booted, at(9) - days))
        assertTrue(WorkGuard.lost(WorkGuard.shifted(booted, at(10), 1_000, 42), at(10)))
    }

    @Test
    fun verstellteUhrNimmtAlleZeitenMit() {
        for (work in listOf(waits, start, calm, photo, end)) {
            for (by in listOf(60 * min, -60 * min, 5_001, -5_001)) {
                val moved = WorkGuard.shifted(work, at(1) + by, 1_000 + by, 41)
                val wanted = work.copy(
                    startAt = work.startAt + by, dueAt = work.dueAt + by, endAt = work.endAt?.plus(by),
                    ringAt = work.ringAt?.plus(by), clock = 1_000 + by,
                )
                assertEquals(wanted, moved)
                assertEquals("zweimal gelesen", moved, WorkGuard.shifted(moved, at(1) + by, 1_000 + by, 41))
            }
            for (by in listOf(5_000L, -5_000L)) assertEquals(work, WorkGuard.shifted(work, at(1) + by, 1_000 + by, 41))
        }
    }

    @Test
    fun nachDemNeustartGiltDieUhrzeit() {
        assertEquals(calm.copy(clock = 900_000, boot = 42), WorkGuard.shifted(calm, at(9), 900_000, 42))
        assertEquals(photo.copy(clock = 900_000, boot = 42), WorkGuard.shifted(photo, at(13), 900_000, 42))
        assertEquals(at(11), WorkGuard.shifted(photo, at(11), 900_000, 42).ringAt)
    }

    @Test
    fun ergebnisVerfaelltNachEinemTag() {
        val done = Done("r", at(0), 30, true, "a", "b")
        assertFalse(WorkGuard.stale(done, at(24 * 60)))
        assertTrue(WorkGuard.stale(done, at(24 * 60) + 1))
    }
}
