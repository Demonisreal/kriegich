package de.schritt.schritt.wake

import de.schritt.schritt.wake.Guard.Phase
import de.schritt.schritt.wake.WakePlan.Plan
import de.schritt.schritt.wake.WakePlan.Ring
import de.schritt.schritt.wake.WakePlan.Slot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId
import kotlin.random.Random

class GuardTest {
    private val berlin = ZoneId.of("Europe/Berlin")
    private val now = ms("2026-12-09T05:30")
    private val min = 60_000L

    private fun ms(local: String) = LocalDateTime.parse(local).atZone(berlin).toInstant().toEpochMilli()

    private fun slot(at: Long, alarm: String = "a", target: String = "kaffee", escape: Int = 5) =
        Slot(alarm, target, at, escape, 1, 5)

    private fun series(at: Long, count: Int, gap: Int, alarm: String = "reihe") = Slot(alarm, "kaffee", at, 5, count, gap)

    private fun phase(at: Long, count: Int, gap: Int, rung: Int, toneAt: Long, now: Long) =
        Guard.phase(at, count, gap, rung, toneAt, now)

    @Test
    fun kontingentZaehltNurDenMonat() {
        val now = ms("2027-02-09T05:30")
        assertEquals(2, Guard.emergencyLeft(emptyList(), now, berlin))
        assertEquals(1, Guard.emergencyLeft(listOf(ms("2027-02-01T00:00")), now, berlin))
        assertEquals(0, Guard.emergencyLeft(listOf(ms("2027-02-01T00:00"), ms("2027-02-08T06:00")), now, berlin))
        val three = listOf(ms("2027-02-01T00:00"), ms("2027-02-08T06:00"), ms("2027-02-09T05:00"))
        assertEquals(0, Guard.emergencyLeft(three, now, berlin))
        assertEquals(2, Guard.emergencyLeft(listOf(ms("2027-01-31T23:59")), now, berlin))
    }

    @Test
    fun monatsgrenzeInOrtszeit() {
        val lastMinute = ms("2027-01-31T23:59")
        val firstMinute = ms("2027-02-01T00:00")
        assertEquals(1, Guard.emergencyLeft(listOf(lastMinute), lastMinute, berlin))
        assertEquals(2, Guard.emergencyLeft(listOf(lastMinute, lastMinute), firstMinute, berlin))
        assertEquals(0, Guard.emergencyLeft(listOf(lastMinute, lastMinute), lastMinute, berlin))
        // 00:30 in Berlin ist in UTC noch Januar
        val february = ms("2027-02-01T00:30")
        assertEquals(1, Guard.emergencyLeft(listOf(february), ms("2027-02-15T12:00"), berlin))
        assertEquals(2, Guard.emergencyLeft(listOf(february), ms("2027-02-15T12:00"), ZoneId.of("UTC")))
    }

    @Test
    fun fensterLeer() {
        assertEquals(emptyList<Slot>(), Guard.locked(emptyList(), now))
        val later = listOf(slot(now + 90 * min), slot(now + 24 * 60 * min))
        assertEquals(emptyList<Slot>(), Guard.locked(later, now))
        val fresh = listOf(slot(now + 2 * 60 * min, "b"))
        assertEquals(fresh, Guard.freeze(later, fresh, now))
    }

    @Test
    fun fensterGrenzen() {
        val atNow = slot(now)
        val edge = slot(now + 60 * min)
        val past = slot(now + 60 * min + 1)
        assertEquals(listOf(edge), Guard.locked(listOf(atNow, edge, past), now))
        val other = slot(now + 60 * min, "b")
        assertEquals(listOf(edge, other.copy(free = true)), Guard.freeze(listOf(edge), listOf(other), now))
        assertEquals(listOf(past.copy(alarmId = "b")), Guard.freeze(emptyList(), listOf(past.copy(alarmId = "b")), now))
    }

    @Test
    fun keinUpdateKurzVorDemWecker() {
        assertFalse(Guard.wakeSoon(emptyList(), now))
        assertTrue(Guard.wakeSoon(listOf(slot(now + 1)), now))
        assertTrue(Guard.wakeSoon(listOf(slot(now + 60 * min)), now))
        assertFalse(Guard.wakeSoon(listOf(slot(now + 60 * min + 1)), now))
        assertTrue(Guard.wakeSoon(listOf(slot(now + 24 * 60 * min), slot(now + 5 * min)), now))
    }

    @Test
    fun faelligerTerminOhneAlarmHaeltDasUpdateAuf() {
        assertTrue(Guard.wakeSoon(listOf(slot(now)), now))
        assertTrue(Guard.wakeSoon(listOf(slot(now - 30 * min + 1)), now))
        assertFalse(Guard.wakeSoon(listOf(slot(now - 30 * min)), now))
    }

    @Test
    fun geaenderterTerminImFensterBleibtAlt() {
        val old = slot(now + 30 * min)
        val changed = slot(now + 30 * min, target = "kuehlschrank", escape = 10)
        assertEquals(listOf(old), Guard.freeze(listOf(old), listOf(changed), now))
    }

    @Test
    fun neuerWeckerInDerStundeGiltSofort() {
        val fresh = slot(now + 20 * min, "neu")
        val tomorrow = slot(now + 24 * 60 * min, "neu")
        assertEquals(listOf(fresh.copy(free = true), tomorrow), Guard.freeze(emptyList(), listOf(fresh, tomorrow), now))
        // von später vorgezogen oder für heute dazugenommen: im alten Plan steht er erst außerhalb der Stunde
        val later = slot(now + 3 * 60 * min, "neu")
        assertEquals(listOf(fresh.copy(free = true)), Guard.freeze(listOf(later), listOf(fresh), now))
    }

    @Test
    fun nebenEinemFremdenGesperrtenGiltDerNeue() {
        val old = slot(now + 40 * min)
        val earlier = slot(now + 30 * min, "neu")
        assertEquals(listOf(earlier.copy(free = true), old), Guard.freeze(listOf(old), listOf(earlier, old), now))
        // in derselben Minute kommt der gesperrte zuerst
        val same = slot(now + 40 * min, "neu")
        assertEquals(listOf(old, same.copy(free = true)), Guard.freeze(listOf(old), listOf(same, old), now))
    }

    @Test
    fun gesperrterWeckerBekommtInDerStundeKeinenZweitenTermin() {
        val old = slot(now + 30 * min)
        val moved = slot(now + 50 * min)
        assertEquals(listOf(old), Guard.freeze(listOf(old), listOf(moved), now))
        assertEquals(listOf(moved), Guard.refused(listOf(old), listOf(moved), now))
        assertEquals(emptyList<Slot>(), Guard.refused(listOf(old), listOf(old, slot(now + 61 * min)), now))
        // nach dem Klingeln gilt weiter, was der Editor gesagt hat
        val after = now + 31 * min
        assertEquals(emptyList<Slot>(), Guard.freeze(emptyList(), listOf(moved), after, dropped = listOf(moved)))
        val again = slot(now + 55 * min)
        assertEquals(listOf(again.copy(free = true)), Guard.freeze(emptyList(), listOf(again), after, dropped = listOf(moved)))
    }

    @Test
    fun freierTerminLaesstSichBisZumKlingelnAendern() {
        val free = slot(now + 20 * min).copy(free = true)
        assertEquals(emptyList<Slot>(), Guard.locked(listOf(free), now))
        assertEquals(emptyList<Slot>(), Guard.freeze(listOf(free), emptyList(), now))
        val moved = slot(now + 25 * min)
        assertEquals(listOf(moved.copy(free = true)), Guard.freeze(listOf(free), listOf(moved), now))
        assertEquals(emptyList<Slot>(), Guard.refused(listOf(free), listOf(moved), now))
        // ein Update kurz davor hielte ihn trotzdem auf
        assertTrue(Guard.wakeSoon(listOf(free), now))
        val begun = series(now - min, 4, 5).copy(free = true)
        assertEquals(listOf(begun), Guard.locked(listOf(begun), now))
    }

    @Test
    fun ausgelassenerTerminKommtNichtWieder() {
        val gone = slot(now + 30 * min)
        val tomorrow = slot(now + 24 * 60 * min)
        assertEquals(
            listOf(tomorrow),
            Guard.freeze(listOf(tomorrow), listOf(gone, tomorrow), now, dropped = listOf(gone)),
        )
    }

    @Test
    fun laufendeReiheNimmtKeinenZweitenTerminAn() {
        val running = series(now - 10 * min, 4, 10)
        val moved = slot(now + 15 * min, "reihe")
        val other = slot(now + 15 * min, "neu")
        assertEquals(
            listOf(other.copy(free = true)),
            Guard.freeze(emptyList(), listOf(moved, other), now, held = listOf(running)),
        )
        assertEquals(listOf(moved), Guard.refused(emptyList(), listOf(moved, other), now, listOf(running)))
    }

    @Test
    fun geradeFaelligGehtBeimPlanenNichtVerloren() {
        // Dart hat Sekunden vorher gerechnet, der Alarm ist noch nicht ausgelöst
        val due = slot(now - 2_000)
        assertEquals(listOf(due.copy(free = true)), Guard.freeze(emptyList(), listOf(due), now))
        assertEquals(listOf(due), Guard.freeze(listOf(due), emptyList(), now))
        assertEquals(listOf(due), Guard.prune(listOf(due), null, false, now).ahead)
        assertEquals(emptyList<Slot>(), Guard.freeze(emptyList(), listOf(due), now, held = listOf(due)))
        assertEquals(emptyList<Slot>(), Guard.prune(listOf(due), due, true, now).ahead)
        assertEquals(emptyList<Slot>(), Guard.freeze(emptyList(), listOf(slot(now - min)), now))
    }

    @Test
    fun unlesbarerAlterPlanSperrtNichts() {
        val soon = slot(now + 30 * min)
        val later = slot(now + 90 * min, "b")
        assertEquals(listOf(soon, later), Guard.freeze(null, listOf(later, slot(now - min), soon), now))
    }

    @Test
    fun geloeschterTerminImFensterBleibt() {
        val old = slot(now + 20 * min)
        assertEquals(listOf(old), Guard.freeze(listOf(old), emptyList(), now))
    }

    @Test
    fun terminDanachWirdErsetzt() {
        val locked = slot(now + 50 * min)
        val tomorrow = slot(now + 24 * 60 * min)
        val moved = slot(now + 24 * 60 * min + 15 * min, target = "kuehlschrank")
        assertEquals(
            listOf(locked, moved),
            Guard.freeze(listOf(locked, tomorrow), listOf(moved, slot(now + 10 * min)), now),
        )
    }

    @Test
    fun vergangeneTermineFallenWeg() {
        val gone = slot(now - 5 * min)
        val next = slot(now + 2 * 60 * min)
        assertEquals(listOf(next), Guard.freeze(listOf(gone), listOf(gone, next), now))
    }

    @Test
    fun hoechstdauerZaehltDieReiheMit() {
        assertEquals(30 * min, Guard.maxMs(1, 5))
        assertEquals(30 * min, Guard.maxMs(1, 60))
        assertEquals(45 * min, Guard.maxMs(4, 5))
        assertEquals(150 * min, Guard.maxMs(25, 5))
        assertEquals(150 * min, Guard.maxMs(3, 60))
    }

    @Test
    fun reiheKlingeltZweiMinutenDannPause() {
        val at = now
        assertEquals(Phase.Tone(0, at, at + 2 * min), phase(at, 4, 5, -1, at, at))
        assertEquals(Phase.Tone(0, at, at + 2 * min), phase(at, 4, 5, -1, at, at + 2 * min - 1))
        assertEquals(Phase.Quiet(0, at + 5 * min), phase(at, 4, 5, -1, at, at + 2 * min))
        assertEquals(Phase.Quiet(0, at + 5 * min), phase(at, 4, 5, 0, at, at + 5 * min - 1))
        assertEquals(Phase.Tone(1, at + 5 * min, at + 7 * min), phase(at, 4, 5, 0, at, at + 5 * min))
    }

    @Test
    fun letzteWeckzeitKlingeltEineHalbeStunde() {
        val last = now + 15 * min
        assertEquals(Phase.Tone(3, last, last + 30 * min), phase(now, 4, 5, 2, now + 10 * min, last))
        assertEquals(Phase.Tone(3, last, last + 30 * min), phase(now, 4, 5, 2, last, last + 30 * min - 1))
        assertEquals(Phase.Over, phase(now, 4, 5, 2, last, last + 30 * min))
        assertEquals(Phase.Over, phase(now, 4, 5, 3, last, last + min))
        // nie gehört und die Höchstdauer ist um
        assertEquals(Phase.Over, phase(now, 4, 5, 2, now + 10 * min, now + 45 * min))
        assertEquals(Phase.Over, phase(now, 4, 5, 0, now, now + 3 * 24 * 60 * min))
    }

    @Test
    fun uhrZurueckgestelltKlingeltTrotzdem() {
        val early = now - 60 * min
        assertEquals(Phase.Tone(0, early, early + 2 * min), phase(now, 4, 5, -1, now, early))
        assertEquals(Phase.Tone(0, early, early + 30 * min), phase(now, 1, 5, -1, now, early))
        // was schon geklingelt hat, kommt nicht noch einmal
        assertEquals(Phase.Quiet(0, now + 5 * min), phase(now, 4, 5, 0, now, now + min))
        assertEquals(Phase.Quiet(1, now + 10 * min), phase(now, 4, 5, 1, now + 5 * min, early))
    }

    @Test
    fun spaeterBeginnBeiGrossemAbstand() {
        val late = now + 3 * min
        assertEquals(Phase.Tone(0, late, late + 2 * min), phase(now, 3, 60, -1, late, late))
        assertEquals(Phase.Quiet(0, now + 60 * min), phase(now, 3, 60, -1, late, late + 2 * min))
    }

    @Test
    fun spaeterTonEndetVorDerNaechstenWeckzeit() {
        val late = now + 4 * min
        assertEquals(Phase.Tone(0, late, now + 5 * min), phase(now, 4, 5, -1, late, late))
        assertEquals(Phase.Tone(1, now + 5 * min, now + 7 * min), phase(now, 4, 5, 0, late, now + 5 * min))
    }

    @Test
    fun prozessendeNachZehnSekunden() {
        // nach einer Minute zurück klingelt der Rest, nach drei ist Pause, danach die nächste Weckzeit ganz
        assertEquals(Phase.Tone(0, now, now + 2 * min), phase(now, 4, 5, -1, now, now + min))
        assertEquals(Phase.Quiet(0, now + 5 * min), phase(now, 4, 5, -1, now, now + 3 * min))
        val back = now + 6 * min
        assertEquals(Phase.Tone(1, back, back + 2 * min), phase(now, 4, 5, -1, now, back))
    }

    @Test
    fun einzelweckerKlingeltAbTonbeginn() {
        val late = now + 29 * min
        assertEquals(Phase.Tone(0, late, late + 30 * min), phase(now, 1, 5, -1, late, late))
        assertEquals(Phase.Tone(0, late, late + 30 * min), phase(now, 1, 5, -1, late, late + 29 * min))
        assertEquals(Phase.Tone(0, now, now + 30 * min), phase(now, 1, 5, -1, now, late))
        assertEquals(Phase.Over, phase(now, 1, 5, -1, now, now + 30 * min))
    }

    private fun ring(slot: Slot, rung: Int = -1, toneAt: Long = slot.atMs, waiting: List<Slot> = emptyList()) =
        Ring(slot, slot.atMs, 3, rung, toneAt, waiting)

    @Test
    fun offeneWeckzeitWirdFortgesetzt() {
        val reihe = series(now, 4, 5)
        assertTrue(Guard.open(ring(reihe), now + min))
        assertTrue(Guard.open(ring(reihe, 0), now + 3 * min))
        // die letzte hat noch nicht angefangen
        assertTrue(Guard.open(ring(reihe, 2, now + 10 * min), now + 15 * min))
        assertTrue(Guard.open(ring(reihe, 2, now + 10 * min), now + 44 * min))
        assertFalse(Guard.open(ring(reihe, 2, now + 10 * min), now + 45 * min))
        assertFalse(Guard.open(ring(reihe, 2, now + 15 * min), now + 16 * min))
        assertFalse(Guard.open(ring(reihe, 3, now + 15 * min), now + 20 * min))
    }

    @Test
    fun einzelweckerIstNieOffen() {
        val single = ring(slot(now))
        for (at in listOf(now - 60 * min, now, now + min, now + 31 * min)) assertFalse(Guard.open(single, at))
        assertNull(Guard.relayMs(single, now - 60 * min))
    }

    @Test
    fun lautstaerkeNurNachAbgebrochenemTonZurueck() {
        val reihe = series(now, 4, 5)
        assertTrue(Guard.toneBroken(ring(slot(now))))
        assertTrue(Guard.toneBroken(ring(reihe, 0, now + 5 * min)))
        assertFalse(Guard.toneBroken(ring(reihe, 0, now + min)))
        assertFalse(Guard.toneBroken(ring(reihe, 3, now + 15 * min)))
    }

    @Test
    fun naechsteWeckzeit() {
        val reihe = series(now, 3, 5)
        assertEquals(now, Guard.nextMs(reihe, now - 1))
        assertEquals(now + 5 * min, Guard.nextMs(reihe, now))
        assertEquals(now + 10 * min, Guard.nextMs(reihe, now + 5 * min))
        assertNull(Guard.nextMs(reihe, now + 10 * min))
        // Uhr zurückgestellt: die erste hat schon geklingelt
        assertEquals(now + 5 * min, Guard.relayMs(ring(reihe, 0), now - 60 * min))
    }

    @Test
    fun gemerkteWeckzeitWirdGestelltWennDieEigenenUmSind() {
        val waits = series(now + 10 * min, 3, 60, "b")
        val sooner = series(now + 12 * min, 2, 45, "c")
        val single = ring(slot(now), waiting = listOf(waits, sooner))
        assertEquals(now + 57 * min, Guard.relayMs(single, now + 15 * min))
        assertEquals(now + 70 * min, Guard.relayMs(single, now + 57 * min))
        val reihe = ring(series(now, 4, 5), waiting = listOf(waits))
        assertEquals(now + 5 * min, Guard.relayMs(reihe, now + min))
        assertEquals(now + 70 * min, Guard.relayMs(reihe, now + 15 * min))
    }

    @Test
    fun verschlafenerWeckerGibtAnDieReiheAb() {
        // 06:20 klingelt durch bis 06:50, die Reihe 06:30, 07:30, 08:30 macht um 07:30 weiter
        val reihe = series(now + 10 * min, 3, 60)
        val end = now + 30 * min
        val next = Guard.successor(ring(slot(now), waiting = listOf(reihe)), end, end - min, 4)!!
        assertEquals(Ring(reihe, end, 4, 0, now + 10 * min, emptyList()), next)
        assertEquals(Phase.Quiet(0, now + 70 * min), next.phase(end))
        assertEquals(now + 70 * min, Guard.relayMs(next, end))
        assertEquals(Phase.Tone(1, now + 70 * min, now + 72 * min), next.phase(now + 70 * min))
    }

    @Test
    fun weckzeitGenauAmEndeKlingelt() {
        // das alte Klingeln endet ein paar Millisekunden nach der letzten gemerkten Weckzeit
        val reihe = series(now + 10 * min, 3, 10)
        val end = now + 30 * min + 120
        val next = Guard.successor(ring(slot(now), waiting = listOf(reihe)), end, end - min, 3)!!
        assertEquals(Phase.Tone(2, end, end + 30 * min), next.phase(end))
    }

    @Test
    fun ersteWeckzeitGenauAmEndeKlingelt() {
        val reihe = series(now + 30 * min, 2, 60)
        val end = now + 30 * min + 60
        val next = Guard.successor(ring(slot(now), waiting = listOf(reihe)), end, end - min, 3)!!
        assertEquals(Phase.Tone(0, end, end + 2 * min), next.phase(end))
        assertEquals(now + 90 * min, Guard.relayMs(next, end))
    }

    @Test
    fun abgebrochenerWeckerGibtAnDieReiheAb() {
        val reihe = series(now + 10 * min, 2, 10)
        val single = ring(slot(now), waiting = listOf(reihe))
        assertEquals(Phase.Quiet(0, now + 20 * min), Guard.successor(single, now + 12 * min, now, 3)!!.phase(now + 12 * min))
        val fire = now + 20 * min + 50
        assertEquals(Phase.Tone(1, fire, fire + 30 * min), Guard.successor(single, fire, now, 3)!!.phase(fire))
    }

    @Test
    fun nachfolgerNimmtDieFruehesteUndBehaeltDenRest() {
        val b = series(now + 5 * min, 3, 60, "b")
        val c = series(now + 10 * min, 3, 30, "c")
        val gone = series(now + 6 * min, 3, 5, "weg")
        val end = now + 30 * min
        val next = Guard.successor(ring(slot(now), waiting = listOf(b, c, gone)), end, end - min, 3)!!
        assertEquals(c, next.slot)
        assertEquals(listOf(b, gone), next.waiting)
        assertNull(Guard.successor(ring(slot(now), waiting = listOf(gone)), end, end - min, 3))
        assertNull(Guard.successor(ring(slot(now)), end, end - min, 3))
    }

    @Test
    fun uebersprungeneReiheWirdGemerkt() {
        val rings = slot(now)
        val reihe = series(now + 10 * min, 3, 60)
        val single = slot(now + 12 * min, "b")
        val later = slot(now + 24 * 60 * min)
        val at = now + 13 * min
        assertEquals(
            Guard.Pruned(listOf(later), listOf(reihe), emptyList()),
            Guard.prune(listOf(rings, reihe, single, later), rings, true, at),
        )
    }

    @Test
    fun nieAusgeloesteReiheBleibtImPlan() {
        val reihe = series(now, 4, 5)
        val later = slot(now + 24 * 60 * min)
        val plan = listOf(reihe, later)
        assertEquals(Guard.Pruned(plan, emptyList(), emptyList()), Guard.prune(plan, null, false, now + 3 * min))
        assertEquals(plan, Guard.freeze(plan, listOf(later), now + 3 * min))
        assertEquals(Guard.Pruned(listOf(later), emptyList(), emptyList()), Guard.prune(plan, null, false, now + 15 * min))
        assertEquals(Guard.Pruned(listOf(later), emptyList(), emptyList()), Guard.prune(plan, null, false, now + 44 * min))
        assertEquals(Guard.Pruned(listOf(later), emptyList(), listOf(reihe)), Guard.prune(plan, null, false, now + 45 * min))
    }

    @Test
    fun klingelnderTerminVerlaesstDenPlan() {
        val reihe = series(now, 4, 5)
        assertEquals(Guard.Pruned(emptyList(), emptyList(), emptyList()), Guard.prune(listOf(reihe), reihe, true, now + 1))
        assertEquals(Guard.Pruned(emptyList(), emptyList(), emptyList()), Guard.prune(listOf(reihe), reihe, false, now + 50 * min))
    }

    @Test
    fun einzelweckerFallenWieBisherAusDemPlan() {
        val gone = slot(now - 30 * min, "a")
        val due = slot(now - 30 * min + 1, "b")
        val next = slot(now + 1, "c")
        assertEquals(Guard.Pruned(listOf(next), emptyList(), listOf(gone)), Guard.prune(listOf(gone, due, next), null, false, now))
    }

    @Test
    fun laufendeReiheHaeltDasUpdateAuf() {
        val reihe = series(now, 4, 5)
        assertTrue(Guard.wakeSoon(listOf(reihe), now + 45 * min - 1))
        assertFalse(Guard.wakeSoon(listOf(reihe), now + 45 * min))
        assertTrue(Guard.wakeSoon(listOf(reihe), now - 60 * min))
    }

    @Test
    fun vorabTitel() {
        val at = ms("2026-12-09T06:30")
        assertEquals("Wecker um 06:30", Guard.title(slot(at), berlin))
        assertEquals("Wecker 06:30 bis 06:45", Guard.title(series(at, 4, 5), berlin))
        // 29.03.2026: 01:50 plus 15 echte Minuten ist 03:05
        assertEquals("Wecker 01:50 bis 03:05", Guard.title(series(ms("2026-03-29T01:50"), 4, 5), berlin))
    }

    private fun plan(vararg slots: Slot) = WakePlan.Plan(slots.toList())

    @Test
    fun ausmachenNachDemVerschiebenLaesstDenNeuenKlingeln() {
        val old = slot(now + 30 * min)
        val moved = slot(now + 50 * min)
        val after = Guard.replan(plan(old), listOf(moved), now, emptyList())
        assertEquals(listOf(old), after.slots)
        assertEquals(listOf(moved), after.refused)
        val skipped = Guard.skip(after, old, now + 5 * min)
        assertEquals(listOf(moved.copy(free = true)), skipped.slots)
        assertEquals(listOf(old), skipped.dropped)
        assertEquals(emptyList<Slot>(), skipped.refused)
        // und bleibt nach dem nächsten Planen, der abgeschaltete kommt auch dann nicht wieder
        assertEquals(skipped, Guard.replan(skipped, listOf(moved), now + 6 * min, emptyList()))
        assertEquals(skipped.slots, Guard.replan(skipped, listOf(old, moved), now + 6 * min, emptyList()).slots)
        // schon vorbei heißt vorbei
        val early = Guard.replan(plan(old), listOf(slot(now + 10 * min)), now, emptyList())
        assertEquals(emptyList<Slot>(), Guard.skip(early, old, now + 10 * min + 5).slots)
    }

    @Test
    fun zurueckgenommeneAenderungIstVergessen() {
        val old = slot(now + 30 * min)
        val moved = slot(now + 50 * min)
        val tried = Guard.replan(plan(old), listOf(moved), now, emptyList())
        val back = Guard.replan(tried, listOf(old), now + min, emptyList())
        assertEquals(emptyList<Slot>(), back.refused)
        // 06:30 hat geklingelt, dann bewusst neu gestellt
        val rang = Guard.passed(back, emptyList(), now + 31 * min)
        assertEquals(listOf(moved.copy(free = true)), Guard.replan(rang, listOf(moved), now + 32 * min, emptyList()).slots)
        // nie zurückgenommen bleibt es bei der Ansage „danach morgen“
        val kept = Guard.passed(tried, emptyList(), now + 31 * min)
        assertEquals(emptyList<Slot>(), Guard.replan(kept, listOf(moved), now + 32 * min, emptyList()).slots)
    }

    @Test
    fun geradeAusgeloestesKlingeltKeinZweitesMal() {
        val due = slot(now)
        val rang = Guard.passed(plan(due), emptyList(), now + 100)
        // mit Foto beendet, eine Änderung von kurz vorher wird erst jetzt geplant
        assertEquals(emptyList<Slot>(), Guard.replan(rang, listOf(due), now + 40_000, emptyList()).slots)
        assertEquals(emptyList<Slot>(), Guard.replan(rang, listOf(due), now + 40_000, emptyList(), readable = false).slots)
        // nie ausgelöst: klingelt noch
        assertEquals(listOf(due.copy(free = true)), Guard.replan(plan(), listOf(due), now + 58_000, emptyList()).slots)
    }

    @Test
    fun abgeschalteterKommtAuchInSeinerMinuteNichtWieder() {
        val old = slot(now + 10_000)
        val skipped = Guard.skip(plan(old), old, now)
        assertEquals(emptyList<Slot>(), Guard.replan(skipped, listOf(old), now + 30_000, emptyList()).slots)
        assertEquals(emptyList<Slot>(), Guard.replan(skipped, emptyList(), now + 71_000, emptyList()).dropped)
    }

    @Test
    fun gesperrterUebernimmtVomFreien() {
        val free = slot(now, "neu", "bad").copy(free = true)
        val locked = slot(now + min, escape = 7)
        assertTrue(locked.outranks(free))
        assertFalse(free.outranks(locked))
        assertFalse(locked.outranks(slot(now, "b")))
        assertFalse(free.outranks(free))
        val at = now + min + 50
        // läuft der freie, bleibt der fällige gesperrte im Plan, auch als Einzelwecker
        assertEquals(listOf(locked), Guard.prune(listOf(locked), free, true, at).ahead)
        assertEquals(listOf(locked), Guard.prune(listOf(locked), free, true, now + 5 * min).ahead)
        assertEquals(emptyList<Slot>(), Guard.prune(listOf(free), slot(now - min), true, at).ahead)
        assertEquals(Ring(locked, at, 3, -1, at, emptyList()), Guard.over(ring(free), locked, at, 3))
        // eine freie Reihe wartet dann wie jede andere
        val reihe = series(now, 4, 5).copy(free = true)
        assertEquals(listOf(reihe), Guard.over(ring(reihe), locked, at, 3).waiting)
    }

    @Test
    fun nachfolgerNimmtZuerstDenGesperrten() {
        val free = series(now + min, 6, 10, "neu").copy(free = true)
        val locked = series(now + 2 * min, 3, 20)
        val end = now + 30 * min + 50
        assertEquals(locked, Guard.successor(ring(slot(now), waiting = listOf(free, locked)), end, end - min, 3)!!.slot)
    }

    @Test
    fun gutenMorgenNurVormittags() {
        assertEquals("", Guard.greeting(ms("2026-12-09T03:59"), berlin))
        assertEquals("Guten Morgen. ", Guard.greeting(ms("2026-12-09T04:00"), berlin))
        assertEquals("Guten Morgen. ", Guard.greeting(ms("2026-12-09T10:59"), berlin))
        assertEquals("", Guard.greeting(ms("2026-12-09T16:52"), berlin))
    }

    @Test
    fun uhrZurueckVergisstWasNochKommt() {
        val today = Slot("a", "kaffee", ms("2026-12-10T06:30"), 5, 1, 5)
        val back = ms("2026-12-09T20:00")
        val none = emptyList<Slot>()
        for (plan in listOf(Plan(none, fired = listOf(today)), Plan(none, dropped = listOf(today)), Plan(none, refused = listOf(today)))) {
            assertEquals("$plan", listOf(today), Guard.replan(plan, listOf(today), back, none).slots)
        }
        assertEquals(none, Guard.passed(Plan(none, fired = listOf(today)), none, back).fired)
        assertFalse(Guard.silenced(today, back))
        // ein paar Sekunden zurück, etwa vom Netz gestellt: klingelt kein zweites Mal
        val soon = today.atMs - 20_000
        assertEquals(none, Guard.replan(Plan(none, fired = listOf(today)), listOf(today), soon, none).slots)
        assertEquals(none, Guard.replan(Plan(none, dropped = listOf(today)), listOf(today), today.atMs - Guard.LOCK_MS, none).slots)
    }

    @Test
    fun benachrichtigungNenntUhrzeitUndGegenstand() {
        val slot = Slot("a", "kocher", ms("2026-12-10T06:30"), 5, 3, 10, name = "Wasserkocher")
        assertEquals("Wecker 06:30 · Gesucht: Wasserkocher", Guard.headline(slot, 0, berlin))
        assertEquals("Wecker 06:50 · Gesucht: Wasserkocher", Guard.headline(slot, 2, berlin))
        assertEquals("Wecker 06:30", Guard.headline(slot.copy(name = null), 0, berlin))
        val now = slot.atMs
        assertEquals("Tipp hier, dann geht die Kamera auf.", Guard.hint(slot, null, true, now, berlin))
        assertEquals("Entsperr dein Handy, dann geht die Kamera auf.", Guard.hint(slot, null, false, now, berlin))
        assertEquals("Guten Morgen. Zeit fürs Foto.", Guard.hint(slot.copy(name = null), null, true, now, berlin))
        val until = ms("2026-12-10T06:40")
        assertEquals("Nächster Wecker um 06:40. Ein Foto beendet die Reihe.", Guard.hint(slot, until, true, now, berlin))
        assertEquals("Nächster Wecker um 06:40.", Guard.hint(slot, until, false, now, berlin))
        // davor verrät nichts, was dran ist
        assertEquals("Wecker 06:30 bis 06:50", Guard.title(slot, berlin))
    }

    @Test
    fun gesperrterBehaeltSeinenNamen() {
        val old = Slot("a", "kocher", ms("2026-12-10T06:30"), 5, 1, 5, name = "Kocher")
        val new = old.copy(name = "Wasserkocher")
        val now = ms("2026-12-10T06:00")
        assertEquals(listOf(old), Guard.replan(Plan(listOf(old)), listOf(new), now, emptyList()).slots)
        val free = old.copy(free = true)
        assertEquals(listOf(new.copy(free = true)), Guard.replan(Plan(listOf(free)), listOf(new), now, emptyList()).slots)
    }

    private fun off(plan: Plan, slot: Slot, at: Long) = Guard.skip(plan, Guard.removable(plan.slots, slot.atMs, slot.alarmId, at)!!, at)

    @Test
    fun ausmachenGehtBisZumKlingeln() {
        val six = slot(now + 6 * 60 * min)
        val near = slot(now + 1).copy(free = true)
        val reihe = series(now + 50 * min, 4, 60)
        for (own in listOf(six, near, reihe)) {
            assertEquals(own, Guard.removable(listOf(own), own.atMs, own.alarmId, now))
        }
        // klingelt schon oder jeden Moment, auch in der Pause einer Reihe
        assertNull(Guard.removable(listOf(slot(now)), now, "a", now))
        assertNull(Guard.removable(listOf(series(now - min, 4, 5)), now - min, "reihe", now))
        assertNull(Guard.removable(listOf(reihe), reihe.atMs + 60 * min, "reihe", now))
        assertNull(Guard.removable(listOf(near), near.atMs, "b", now))
        // so früh wäre es vergessen, bevor er klingelt
        val far = slot(now + 24 * 60 * min)
        assertNull(Guard.removable(listOf(far), far.atMs, "a", now))
    }

    @Test
    fun ausgemachterKlingeltHeuteNichtAberMorgen() {
        val today = slot(now + 6 * 60 * min)
        val tomorrow = slot(today.atMs + 24 * 60 * min)
        val both = listOf(today, tomorrow)
        var plan = off(plan(today, tomorrow), today, now)
        assertEquals(listOf(tomorrow), plan.slots)
        // Dart kennt ihn weiter und schickt ihn jedes Mal mit, bis seine Minute vorbei ist
        for (later in listOf(1L, 60, 5 * 60, 6 * 60)) {
            plan = Guard.replan(plan, both, now + later * min, emptyList())
            assertEquals(listOf(tomorrow), plan.slots)
            assertEquals(listOf(today), plan.dropped)
        }
        assertEquals(emptyList<Slot>(), Guard.replan(plan, both, now + 6 * 60 * min + min, emptyList()).dropped)
    }

    @Test
    fun ausgemachtUndUhrEinenTagZurueckKlingeltWieder() {
        val today = slot(now + 40 * min)
        val plan = off(plan(today), today, now)
        assertEquals(emptyList<Slot>(), Guard.replan(plan, listOf(today), now - 3 * 60 * min, emptyList()).slots)
        assertEquals(listOf(today), Guard.replan(plan, listOf(today), now - 24 * 60 * min, emptyList()).slots)
    }

    @Test
    fun zurueckgenommenKlingeltAuchEineMinuteVorher() {
        val today = slot(now + 40 * min)
        val gone = off(plan(today), today, now)
        val last = today.atMs - min
        val back = Guard.back(gone, today.atMs, "a", last)!!
        assertEquals(listOf(today.copy(free = true)), back.slots)
        assertEquals(emptyList<Slot>(), back.dropped)
        assertEquals(back.slots, Guard.replan(back, listOf(today), last, emptyList()).slots)
        assertNull(Guard.back(gone, today.atMs, "a", today.atMs))
        assertNull(Guard.back(gone, today.atMs, "b", last))
        assertNull(Guard.back(back, today.atMs, "a", last))
        val later = slot(now + 3 * 60 * min)
        assertEquals(listOf(later), Guard.back(off(plan(later), later, now), later.atMs, "a", now)!!.slots)
    }

    @Test
    fun zweiAufDerselbenMinuteGehenEinzelnAus() {
        val a = slot(now + 30 * min)
        val b = slot(now + 30 * min, "b")
        val first = off(plan(a, b), a, now)
        assertEquals(listOf(b), first.slots)
        assertEquals(emptyList<Slot>(), off(first, b, now).slots)
        // Dart stellt je Minute nur einen, der andere rückt nach
        assertEquals(listOf(b.copy(free = true)), Guard.replan(off(plan(a), a, now), listOf(a, b), now, emptyList()).slots)
    }

    @Test
    fun freigegebenerFolgtDerAenderungSofort() {
        val old = slot(now + 30 * min)
        val other = slot(now + 40 * min, "b")
        val open = Guard.release(plan(old, other), "a", now, emptyList())
        // stirbt die App jetzt, klingelt er wie bisher
        assertEquals(listOf(old.atMs, other.atMs), open.slots.map { it.atMs })
        assertEquals(listOf(other), Guard.replan(open, listOf(other), now, emptyList()).slots)
        val moved = slot(now + 35 * min)
        assertEquals(
            listOf(moved.copy(free = true), other), Guard.replan(open, listOf(moved, other), now, emptyList()).slots,
        )
        // ein Planen mit altem Stand dazwischen nimmt die Freigabe nicht zurück
        val stale = Guard.replan(open, listOf(old, other), now, emptyList())
        assertEquals(listOf(other), Guard.replan(stale, listOf(other), now, emptyList()).slots)
        // ohne Freigabe fällt weiter nichts aus
        assertEquals(listOf(old, other), Guard.replan(plan(old, other), emptyList(), now, emptyList()).slots)
        val all = Guard.release(plan(old, other), null, now, emptyList())
        assertEquals(emptyList<Slot>(), Guard.replan(all, emptyList(), now, emptyList()).slots)
    }

    @Test
    fun freigabeAendertNichtsAmLaufenden() {
        val due = slot(now)
        assertEquals(plan(due), Guard.release(plan(due), "a", now, emptyList()))
        val running = series(now - 10 * min, 4, 10)
        val moved = slot(now + 15 * min, "reihe")
        val tried = Guard.replan(plan(), listOf(moved), now, listOf(running))
        val open = Guard.release(tried, "reihe", now, listOf(running))
        assertEquals(listOf(moved), open.refused)
        assertEquals(emptyList<Slot>(), Guard.replan(open, listOf(moved), now, listOf(running)).slots)
    }

    @Test
    fun freigabeVergisstWasAbgelehntWar() {
        val old = slot(now + 30 * min)
        val moved = slot(now + 50 * min)
        val tried = Guard.replan(plan(old), listOf(moved), now, emptyList())
        val open = Guard.release(tried, "a", now, emptyList())
        assertEquals(listOf(moved.copy(free = true)), Guard.replan(open, listOf(moved), now, emptyList()).slots)
    }

    @Test
    fun freigabeHebtDasAusmachenAuf() {
        val today = slot(now + 30 * min)
        val tomorrow = slot(today.atMs + 24 * 60 * min)
        val other = slot(now + 40 * min, "b")
        val sent = listOf(today, other, tomorrow)
        val gone = off(off(plan(today, other, tomorrow), today, now), other, now)
        val open = Guard.release(gone, "a", now, emptyList())
        // stirbt die App jetzt, klingelt er lieber
        assertEquals(listOf(today.atMs, tomorrow.atMs), open.slots.map { it.atMs })
        assertEquals(listOf(other), open.dropped)
        assertEquals(listOf(today.copy(free = true), tomorrow), Guard.replan(open, sent, now, emptyList()).slots)
        assertEquals(listOf(tomorrow), Guard.replan(open, listOf(tomorrow), now, emptyList()).slots)
        assertEquals(emptyList<Slot>(), Guard.release(gone, null, now, emptyList()).dropped)
        // klingelt derselbe Wecker gerade, ändert sich nichts
        assertEquals(listOf(today, other), Guard.release(gone, "a", now, listOf(slot(now - min))).dropped)
    }

    @Test
    fun zurueckgenommenerIstAuchNichtMehrAbgelehnt() {
        val today = slot(now + 30 * min)
        val both = off(plan(today), today, now).copy(refused = listOf(today, slot(now + 30 * min, "b")))
        val back = Guard.back(both, today.atMs, "a", now)!!
        assertEquals(listOf("b"), back.refused.map { it.alarmId })
        assertEquals(back.slots, Guard.replan(back, listOf(today), now, emptyList()).slots)
    }

    @Test
    fun vorabMeldetSichDerNaechsteAuchEinFreier() {
        val due = slot(now, "faellig")
        val free = slot(now + 20 * min, "neu").copy(free = true)
        val locked = slot(now + 40 * min)
        assertEquals(free, Guard.warned(listOf(due, free, locked), now))
        assertNull(Guard.warned(listOf(due), now))
    }

    @Test
    fun doppeltippTrifftNichtDenNaechsten() {
        assertTrue(Guard.tapped(now, now + 400))
        assertFalse(Guard.tapped(now, now + Guard.TAP_MS))
        assertFalse(Guard.tapped(0, now))
        // Uhr zurückgestellt
        assertFalse(Guard.tapped(now, now - min))
    }

    @Test
    fun nahSindDieNaechstenSechsStunden() {
        val edge = slot(now + 6 * 60 * min)
        val free = slot(now + min, "neu").copy(free = true)
        val slots = listOf(slot(now), free, edge, slot(now + 6 * 60 * min + 1, "b"))
        assertEquals(listOf(free, edge), Guard.near(slots, now))
    }

    @Test
    fun knopfUndBestaetigungNennenDenTag() {
        val today = slot(ms("2026-12-09T06:30"))
        val tomorrow = slot(ms("2026-12-10T06:30"))
        val at = ms("2026-12-09T05:35")
        assertEquals("Für heute ausmachen", Guard.offLabel(today, at, berlin))
        assertEquals("Für morgen ausmachen", Guard.offLabel(slot(ms("2026-12-10T00:20")), ms("2026-12-09T23:40"), berlin))
        assertEquals("Er klingelt wieder morgen um 06:30.", Guard.rest(today, listOf(tomorrow), at, berlin))
        val monday = slot(ms("2026-12-14T06:30"))
        assertEquals("Er klingelt wieder am Montag um 06:30.", Guard.rest(today, listOf(monday), at, berlin))
        val week = slot(ms("2026-12-16T06:30"))
        assertEquals("Er klingelt wieder nächsten Mittwoch um 06:30.", Guard.rest(today, listOf(week), at, berlin))
        // ein anderer am selben Morgen geht vor
        val other = slot(ms("2026-12-09T06:50"), "b")
        assertEquals("Der Wecker um 06:50 klingelt noch.", Guard.rest(today, listOf(other, tomorrow), at, berlin))
        assertEquals("Die Reihe ab 06:50 klingelt noch.", Guard.rest(today, listOf(series(other.atMs, 3, 5), tomorrow), at, berlin))
        assertEquals(null, Guard.rest(today, emptyList(), at, berlin))
        assertEquals("Er klingelt wieder morgen um 06:30.", Guard.rest(today, listOf(slot(ms("2026-12-09T20:00"), "b"), tomorrow), at, berlin))
    }

    private fun extra(at: Long) = slot(at, "extra").copy(extra = true)

    private fun morning(usual: (String) -> Slot, free: Boolean = false) =
        Phone(plan(extra(ms("2026-12-09T08:20")).copy(free = free), usual("2026-12-09"), usual("2026-12-10")), Random(7))
            .apply { now = this@GuardTest.now }

    private fun Phone.clocks() = tones.map { Guard.clock(it, berlin) }

    @Test
    fun extraWeckerNebenEinemEinzelwecker() {
        val usual = { day: String -> slot(ms("${day}T08:45"), "ueblich") }
        val answered = morning(usual)
        answered.runTo(ms("2026-12-09T08:25"))
        answered.photo()
        answered.runTo(ms("2026-12-09T08:46"))
        assertEquals(listOf("08:20", "08:45"), answered.clocks())

        val slept = morning(usual)
        slept.runTo(ms("2026-12-09T09:14"))
        assertEquals("ueblich", slept.ring?.slot?.alarmId)
        slept.runTo(ms("2026-12-09T12:00"))
        assertEquals(listOf("08:20", "08:45"), slept.clocks())
        assertNull(slept.ring)
        slept.runTo(ms("2026-12-17T12:00"))
        assertEquals(listOf("08:20", "08:45", "08:45"), slept.clocks())
        assertEquals(1, slept.begun.count { it.alarmId == "extra" })
        // nach der Übernahme beendet ein Foto beide
        val both = morning(usual)
        both.runTo(ms("2026-12-09T08:46"))
        both.photo()
        both.runTo(ms("2026-12-09T12:00"))
        assertEquals(listOf("08:20", "08:45"), both.clocks())
    }

    @Test
    fun extraWeckerNebenEinerReihe() {
        val usual = { day: String -> series(ms("${day}T08:45"), 4, 5) }
        val answered = morning(usual)
        answered.runTo(ms("2026-12-09T08:25"))
        answered.photo()
        answered.runTo(ms("2026-12-09T09:01"))
        assertEquals(listOf("08:20", "08:45", "08:50", "08:55", "09:00"), answered.clocks())

        val slept = morning(usual)
        slept.runTo(ms("2026-12-09T09:01"))
        assertEquals(listOf("08:20", "08:45", "08:50", "08:55", "09:00"), slept.clocks())
        val both = morning(usual)
        both.runTo(ms("2026-12-09T08:46"))
        both.photo()
        both.runTo(ms("2026-12-09T12:00"))
        assertEquals(listOf("08:20", "08:45"), both.clocks())
    }

    private fun Phone.loud(at: Long) = run { runTo(at); ring?.phase(at) is Phase.Tone }

    private fun neverQuieter(case: String, usual: List<Slot>, extras: List<Slot>, begin: Long, seed: Int, off: IntRange? = null): Phone {
        fun morning(slots: List<Slot>) =
            Phone(plan(*slots.sortedBy { it.atMs }.toTypedArray()), Random(seed)).apply { now = begin }
        val (alone, other, both) = listOf(usual, extras, usual + extras).map(::morning)
        for (minute in 0 until 480) {
            val at = begin + minute * min + min / 2
            if (minute == off?.first) listOf(alone, other, both).forEach { it.kill() }
            if (minute == off?.last) listOf(alone, other, both).forEach { it.boot(at - 10_000) }
            if (off != null && minute in off) continue
            val (wanted, also, heard) = listOf(alone, other, both).map { it.loud(at) }
            if (wanted || also) assertTrue("$case, ${Guard.clock(at, berlin)}, aus $off: $usual, extra $extras", heard)
        }
        return both
    }

    @Test
    fun extraWeckerKlingeltInDenPausenWeiter() {
        val begin = ms("2026-12-09T08:00")
        for (gap in listOf(5, 10, 60)) for (count in listOf(1, 2, 4)) for (lead in listOf(-61, -31, -12, -3, -1, 0, 1, 5, 25, 29, 31)) {
            val extra = extra(begin + 80 * min)
            neverQuieter("Abstand $gap, Anzahl $count, Vorlauf $lead", listOf(series(extra.atMs + lead * min, count, gap, "ueblich")), listOf(extra), begin, gap)
        }
    }

    @Test
    fun inDerPauseZaehltWeiterDerUebliche() {
        val usual = { day: String -> series(ms("${day}T08:25"), 2, 60) }
        val slept = morning(usual)
        slept.runTo(ms("2026-12-09T08:26"))
        assertTrue(slept.loud(ms("2026-12-09T08:49")))
        assertEquals("reihe", slept.ring?.slot?.alarmId)
        assertFalse(slept.loud(ms("2026-12-09T08:51")))
        assertTrue(slept.loud(ms("2026-12-09T09:54")))
        slept.runTo(ms("2026-12-09T12:00"))
        assertEquals(listOf("08:20", "08:25", "09:25"), slept.clocks())
        for (at in listOf("08:26", "08:40", "09:00")) {
            val both = morning(usual)
            both.runTo(ms("2026-12-09T$at"))
            both.photo()
            both.runTo(ms("2026-12-09T12:00"))
            assertFalse(at, "09:25" in both.clocks())
            assertNull(at, both.ring)
        }
    }

    @Test
    fun nachLeeremAkkuKlingeltDieReiheSofort() {
        val reihe = series(ms("2026-12-09T08:45"), 4, 10)
        for (slots in listOf(listOf(reihe), listOf(extra(ms("2026-12-09T08:20")), reihe))) {
            val phone = Phone(plan(*slots.toTypedArray()), Random(7)).apply { now = this@GuardTest.now }
            phone.runTo(ms("2026-12-09T08:30"))
            phone.kill()
            phone.boot(ms("2026-12-09T08:51"))
            assertTrue("${slots.size}", phone.loud(phone.now + min / 2))
            assertEquals("reihe", phone.ring?.slot?.alarmId)
        }
    }

    @Test
    fun nachLeeremAkkuKlingeltAuchDerZweiteExtraWecker() {
        val begin = ms("2026-12-09T08:00")
        val extras = listOf(extra(begin + 20 * min), series(begin + 25 * min, 2, 20, "zweiter").copy(extra = true))
        neverQuieter("zwei Extra-Wecker", listOf(series(begin + 50 * min, 2, 60)), extras, begin, 7, 48..52)
        val phone = Phone(plan(*extras.toTypedArray()), Random(7)).apply { now = begin }
        phone.runTo(begin + 22 * min)
        phone.kill()
        phone.boot(begin + 27 * min)
        assertEquals("extra", phone.ring?.slot?.alarmId)
    }

    // unbeantwortet klingelt es in jeder Minute, in der die üblichen oder die Extra-Wecker allein klingelten
    @Test
    fun extraWeckerKostetNieWeckzeit() {
        val dice = Random(20261223)
        val begin = ms("2026-12-09T05:00")
        var overlapping = 0
        repeat(20_000) { round ->
            fun some(name: String) = series(
                begin + dice.nextInt(1, 200) * min, if (dice.nextBoolean()) 1 else dice.nextInt(2, 6), dice.nextInt(3, 61), name,
            ).copy(free = dice.nextInt(3) == 0)
            val usual = List(dice.nextInt(1, 5)) { some("w$it") }.distinctBy { it.atMs }
            val extras = List(dice.nextInt(1, 3)) { some("x$it").copy(extra = true) }.distinctBy { it.atMs }
            if (neverQuieter("Runde $round", usual, extras, begin, round).taken > 0) overlapping++
            // Akku leer und später wieder an, mit einem Extra-Wecker
            val from = dice.nextInt(20, 220)
            neverQuieter("Runde $round", usual, extras.take(1), begin, round, from..from + dice.nextInt(1, 60))
        }
        assertTrue("zu selten überschnitten: $overlapping", overlapping > 2_000)
    }

    @Test
    fun ausgemachtLaesstDerEineDenAnderenKlingeln() {
        val usual = { day: String -> slot(ms("${day}T08:45"), "ueblich") }
        for (at in listOf("06:00", "08:10")) for (gone in listOf("extra", "ueblich")) {
            val phone = morning(usual)
            phone.runTo(ms("2026-12-09T$at"))
            phone.off(phone.plan.slots.first { it.alarmId == gone })
            phone.runTo(ms("2026-12-09T12:00"))
            assertEquals("$gone um $at", listOf(if (gone == "extra") "08:45" else "08:20"), phone.clocks())
            // am nächsten Tag klingelt der übliche wieder
            phone.runTo(ms("2026-12-10T12:00"))
            assertEquals("$gone um $at", "08:45", phone.clocks().last())
            assertEquals("$gone um $at", 2, phone.tones.size)
        }
    }

    // der Extra-Wecker klingelt schon, erst dann wird der übliche ausgemacht
    @Test
    fun ueblicherAusgemachtWaehrendDerExtraWeckerKlingelt() {
        val phone = morning({ day -> slot(ms("${day}T08:45"), "ueblich") })
        phone.runTo(ms("2026-12-09T08:21"))
        phone.off(phone.plan.slots.first())
        phone.runTo(ms("2026-12-09T08:49"))
        assertEquals("extra", phone.ring?.slot?.alarmId)
        phone.runTo(ms("2026-12-09T12:00"))
        assertEquals(listOf("08:20"), phone.clocks())
    }

    @Test
    fun knappGestellterExtraWeckerMachtDemGesperrtenPlatz() {
        val phone = morning({ day -> slot(ms("${day}T08:45"), "ueblich") }, free = true)
        phone.runTo(ms("2026-12-09T08:46"))
        assertEquals(listOf("08:20", "08:45"), phone.clocks())
        assertEquals("ueblich", phone.ring?.slot?.alarmId)
    }

    @Test
    fun knappGestelltKlingeltDerExtraWeckerImmerZuerst() {
        for (lead in 2..59) for (gap in 1..60) for (count in listOf(1, 4)) for (answered in listOf(true, false)) {
            val case = "Vorlauf $lead, danach $gap, Anzahl $count, beantwortet $answered"
            val extra = extra(now + lead * min)
            val usual = series(extra.atMs + gap * min, count, 5, "ueblich")
            val tomorrow = usual.copy(atMs = usual.atMs + 24 * 60 * min)
            val phone = Phone(plan(usual, tomorrow), Random(lead * 100 + gap)).apply { now = this@GuardTest.now }
            phone.arm(listOf(extra, usual, tomorrow))
            phone.runTo(extra.atMs + min / 2)
            assertEquals(case, listOf(extra.atMs), phone.tones)
            assertEquals(case, "extra", phone.ring?.slot?.alarmId)
            if (answered) phone.photo()
            phone.runTo(usual.lastMs + min / 2)
            assertTrue(case, usual.atMs in phone.tones)
            assertEquals(case, 1, phone.begun.count { it.alarmId == "extra" })
        }
    }

    @Test
    fun extraWeckerUeberstehtNeustartUndUpdate() {
        val extra = extra(ms("2026-12-09T08:20"))
        val usual = slot(ms("2026-12-09T08:45"), "ueblich")
        val read = WakePlan.readSlots(WakePlan.json(listOf(extra, usual)))
        val phone = Phone(plan(*read.toTypedArray()), Random(7)).apply { now = this@GuardTest.now }
        phone.kill()
        phone.runTo(ms("2026-12-09T08:21"))
        assertEquals(listOf("08:20"), phone.clocks())
        // ausgemacht ist er weg, der übliche bleibt
        val off = off(plan(*read.toTypedArray()), extra, ms("2026-12-09T08:00"))
        assertEquals(listOf(usual), off.slots)
        assertEquals("Der Wecker um 08:45 klingelt noch.", Guard.rest(extra, off.slots, ms("2026-12-09T08:00"), berlin))
        assertNull(Guard.rest(extra, emptyList(), ms("2026-12-09T08:00"), berlin))
    }
}
