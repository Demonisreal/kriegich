package de.schritt.schritt.jam

import android.content.Intent
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class JamPlanTest {
    private val min = 60_000L
    private val leave = 600 * min
    private val way = Way("a", leave, leave + 35 * min, listOf("A7"), Spot(50.9, 9.0), Spot(50.4, 9.6))

    private class Desk : JamDesk {
        var clock = 0L
        var trips = emptyList<Trip>()
        var unreadable = false
        var full = false
        var bells = emptyList<Long>()
        var ringing = false
        var haul = Haul(emptyList(), emptySet())
        var fetched = 0
        val posted = mutableListOf<Note>()
        val gone = mutableListOf<String>()
        var alarm: Pair<Long, Carry>? = null
        var retry: Pair<Long, Carry>? = null
        override fun now() = clock
        override fun read() = if (unreadable) throw IOException("kaputt") else trips
        // löschen geht auch bei vollem Speicher
        override fun write(trips: List<Trip>) = if (full && trips.isNotEmpty()) throw IOException("voll") else this.trips = trips
        override fun bells() = bells
        override fun quota() = emptyList<Long>()
        override fun ringing() = ringing
        override fun fetch(roads: List<String>) = haul.also { fetched++ }
        override fun post(note: Note) { posted += note }
        override fun cancel(tripId: String) { gone += tripId }
        override fun arm(atMs: Long?, carry: Carry) { alarm = atMs?.let { it to carry }.also { retry = null } }
        override fun again(atMs: Long, carry: Carry) { retry = atMs to carry }
    }

    private val desk = Desk()
    private val plan = JamPlan(desk)

    private fun jam(minutes: Int, shut: Boolean = false) = Haul(
        listOf(Report("s", "A7", minutes, shut, listOf(Spot(50.8, 9.1), Spot(50.7, 9.2), Spot(50.6, 9.3)))), emptySet(),
    )

    // Minuten vor dem Losgehen
    private fun before(at: Int) = leave - at * min

    // löst den gestellten Alarm aus, die Uhr steht danach auf ihm
    private fun fire() {
        val (at, carry) = listOfNotNull(desk.alarm, desk.retry).minBy { it.first }
        if (desk.retry?.first == at) desk.retry = null else desk.alarm = null
        desk.clock = at
        plan.wake(carry)
    }

    private fun words() = desk.posted.map { it.word }

    @Test
    fun jederAlarmTraegtDieMeldungZumLosgehen() {
        plan.give(listOf(way))
        val seen = mutableListOf<Long>()
        while (desk.alarm != null) {
            seen += (leave - desk.alarm!!.first) / min
            if (seen.last() >= 20) assertEquals("a" to leave, desk.alarm!!.second.note?.let { it.tripId to it.leaveMs })
            fire()
        }
        assertEquals(listOf(60L, 35L, 20L, 10L), seen)
        assertEquals(listOf(Word.SOON), words())
        assertEquals(3, desk.fetched)
    }

    @Test
    fun kaputteDateiOderVollerSpeicherVerschluckenDieMeldungNicht() {
        for (broken in listOf<Desk.() -> Unit>({ unreadable = true }, { full = true })) {
            desk.apply { unreadable = false; full = false; clock = 0; posted.clear() }
            plan.give(listOf(way))
            desk.broken()
            var fired = 0
            while ((desk.alarm != null || desk.retry != null) && fired < 30) fire().also { fired++ }
            assertEquals(listOf(Word.SOON), words())
            assertEquals(before(20), desk.posted.single().leaveMs - Jam.AHEAD_MS)
            assertTrue(fired in 7..20)
        }
    }

    @Test
    fun hakeltEsNurKurzGehtEsNormalWeiter() {
        plan.give(listOf(way))
        desk.unreadable = true
        fire()
        assertEquals(before(58), desk.alarm!!.first)
        desk.unreadable = false
        fire()
        assertEquals(1, desk.fetched)
        assertEquals(before(35), desk.alarm!!.first)
        assertEquals(0, desk.alarm!!.second.tries)
    }

    @Test
    fun schonGesagtesKommtNachDerPanneNichtNochMal() {
        plan.give(listOf(way))
        desk.unreadable = true
        desk.clock = before(20)
        plan.wake(desk.alarm!!.second)
        assertEquals(listOf(Word.SOON), words())
        desk.unreadable = false
        while (desk.alarm != null || desk.retry != null) fire()
        assertEquals(listOf(Word.SOON), words())
    }

    @Test
    fun nachDemNeustartBegrenztNeuVersuchen() {
        desk.unreadable = true
        plan.wake(Carry())
        var tries = 0
        while (desk.retry != null && tries < 30) fire().also { tries++ }
        assertEquals(JamPlan.MOST_TRIES, tries)
        assertEquals(emptyList<Note>(), desk.posted)
    }

    @Test
    fun uhrstellenMitPanneLaesstDenAltenAlarmStehen() {
        plan.give(listOf(way))
        val before = desk.alarm
        desk.unreadable = true
        plan.wake(Carry())
        assertEquals(before, desk.alarm)
        assertEquals(JamPlan.AGAIN_MS, desk.retry!!.first)
        var fired = 0
        while ((desk.alarm != null || desk.retry != null) && fired < 30) fire().also { fired++ }
        assertEquals(listOf(Word.SOON), words())
    }

    @Test
    fun andereWegeKommenNachDerPanneAuchDran() {
        plan.give(listOf(way, way.copy(id = "b", leaveMs = leave + 300 * min, atMs = leave + 330 * min)))
        desk.unreadable = true
        desk.clock = before(20)
        plan.wake(desk.alarm!!.second)
        desk.unreadable = false
        while (desk.alarm != null || desk.retry != null) fire()
        assertEquals(listOf("a", "b"), desk.posted.map { it.tripId })
    }

    @Test
    fun kannNichtGesichertWerdenStelltDartUndHierNichts() {
        plan.give(listOf(way))
        desk.full = true
        assertThrows(IOException::class.java) { plan.give(listOf(way.copy(leaveMs = leave + min))) }
        assertNull(desk.alarm)
        assertEquals(listOf("a"), desk.gone)
        // nach einem Neustart käme sonst die alte Zeit
        assertEquals(emptyList<Trip>(), desk.trips)
        plan.wake(Carry())
        assertNull(desk.alarm)
    }

    @Test
    fun nachDerPanneGiltFuerDenVerschobenenWegNichtsAltes() {
        plan.give(listOf(way))
        desk.unreadable = true
        plan.wake(Carry(said = "a"))
        assertEquals("a", desk.retry!!.second.said)
        desk.unreadable = false
        plan.give(listOf(way.copy(leaveMs = leave + min)))
        while (desk.alarm != null || desk.retry != null) fire()
        assertEquals(listOf(Word.SOON), words())
    }

    @Test
    fun derWeckerHatVorrang() {
        // Aufstehen genau eine Stunde vor dem Losgehen
        desk.bells = listOf(before(60))
        plan.give(listOf(way))
        assertEquals(before(70), desk.alarm!!.first)
        // kam der Alarm zu spät, wird neben dem Klingeln nicht abgerufen
        desk.clock = before(60) - 30_000
        plan.wake(desk.alarm!!.second)
        assertEquals(0, desk.fetched)
        assertEquals(desk.clock + JamPlan.AGAIN_MS, desk.alarm!!.first)
        desk.ringing = true
        fire()
        assertEquals(0, desk.fetched)
        desk.ringing = false
        fire()
        assertEquals(1, desk.fetched)
    }

    @Test
    fun beimKlingelnWartetDieMeldungZweiMinuten() {
        plan.give(listOf(way))
        desk.clock = before(50)
        desk.haul = jam(15)
        desk.ringing = true
        plan.look(listOf("a")) { false }
        assertEquals(emptyList<Note>(), desk.posted)
        assertEquals(before(48), desk.alarm!!.first)
        desk.ringing = false
        fire()
        assertEquals(listOf(Word.EARLIER), words())
        assertEquals(before(35), desk.alarm!!.first)
    }

    @Test
    fun auchNachEinerPanneWartetSieAufDenWecker() {
        plan.give(listOf(way))
        desk.unreadable = true
        desk.ringing = true
        desk.clock = before(20)
        plan.wake(desk.alarm!!.second.copy(tries = JamPlan.MOST_TRIES))
        assertEquals(emptyList<Note>(), desk.posted)
        desk.ringing = false
        fire()
        assertEquals(listOf(Word.LATE), words())
    }

    @Test
    fun verschobenerOderGeloeschterWegRaeumtSeineMeldung() {
        plan.give(listOf(way))
        plan.give(listOf(way.copy(atMs = way.atMs + min)))
        assertEquals(emptyList<String>(), desk.gone)
        plan.give(listOf(way.copy(leaveMs = leave + min)))
        assertEquals(listOf("a"), desk.gone)
        plan.give(emptyList())
        assertEquals(listOf("a", "a"), desk.gone)
        assertNull(desk.alarm)
    }

    private class Fired(private val extras: Map<String, Any>) : Intent() {
        override fun getStringExtra(name: String?) = extras[name] as String?
        override fun getLongExtra(name: String?, defaultValue: Long) = extras[name] as Long? ?: defaultValue
        override fun getIntExtra(name: String?, defaultValue: Int) = extras[name] as Int? ?: defaultValue
    }

    @Test
    fun alarmMitUndOhneAngaben() {
        assertEquals(Carry(), readCarry(Fired(emptyMap())))
        assertEquals(
            Carry(Note("a", Word.SOON, 0, 5, 9), 2, "b"),
            readCarry(Fired(mapOf("id" to "a", "leaveMs" to 5L, "atMs" to 9L, "tries" to 2, "said" to "b"))),
        )
    }
}
