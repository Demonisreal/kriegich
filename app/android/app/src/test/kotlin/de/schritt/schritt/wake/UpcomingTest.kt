package de.schritt.schritt.wake

import de.schritt.schritt.wake.WakePlan.Ring
import de.schritt.schritt.wake.WakePlan.Slot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId
import kotlin.random.Random

class UpcomingTest {
    private val min = 60_000L
    private val lag = 40L

    private fun at(clock: String, day: Int = 9) =
        LocalDateTime.parse("2026-12-%02dT$clock".format(day)).atZone(ZoneId.of("Europe/Berlin")).toInstant().toEpochMilli()

    private fun single(clock: String, day: Int = 9) = Slot("einzeln $clock", "kaffee", at(clock, day), 5, 1, 5)

    private fun series(clock: String, count: Int, gap: Int, day: Int = 9) =
        Slot("reihe $clock", "kaffee", at(clock, day), 5, count, gap)

    private fun ring(slot: Slot, rung: Int = -1, waiting: List<Slot> = emptyList()): Ring {
        val tone = slot.atMs + (rung + 1).coerceAtMost(slot.count - 1) * slot.gapMin * min + lag
        return Ring(slot, slot.atMs + lag, 3, rung, tone, waiting)
    }

    private fun next(ring: Ring?, slots: List<Slot>, now: Long, alive: Boolean = ring != null) =
        Guard.upcoming(ring, slots, alive, now)

    @Test
    fun einzelweckerEineMinuteVorDemEndeFaelltAus() {
        val plan = listOf(single("06:59"), single("07:00"))
        assertEquals(at("07:00"), next(ring(single("06:30")), plan, at("06:31")))
        assertEquals(at("06:59"), next(null, plan, at("06:31")))
    }

    @Test
    fun gemerkteReiheUebernimmtInDerPauseUndGehtVor() {
        val mark = ring(single("06:20"), waiting = listOf(series("06:30", 3, 60)))
        assertEquals(at("07:30"), next(mark, listOf(single("07:00")), at("06:33")))
    }

    @Test
    fun gemerkteReiheZaehltMitIhremGestelltenAbstand() {
        // läuft bis 06:50; 06:40 geht unter, 06:55 klingelt
        val mark = ring(single("06:20"), waiting = listOf(series("06:25", 5, 15)))
        assertEquals(at("06:55"), next(mark, emptyList(), at("06:33")))
        // endet das Klingeln genau zu einer gemerkten Weckzeit, klingelt sie
        val edge = ring(single("06:20"), waiting = listOf(series("06:30", 3, 10)))
        assertEquals(at("06:50"), next(edge, listOf(single("07:00")), at("06:33")))
    }

    @Test
    fun laufendGemerktUndGeplant() {
        val mark = ring(series("06:20", 3, 60), waiting = listOf(series("06:25", 3, 10)))
        assertEquals(at("07:20"), next(mark, listOf(single("06:50")), at("06:21")))
        // die geplante Reihe wird erst gemerkt und klingelt dann nach dem Einzelwecker
        val plan = listOf(series("06:30", 2, 60), single("06:55"))
        assertEquals(at("07:30"), next(ring(single("06:20")), plan, at("06:21")))
        // bleibt nach dem Ende nichts Gemerktes offen, gilt wieder der Plan
        val gone = ring(single("06:20"), waiting = listOf(series("06:25", 2, 5)))
        assertEquals(at("06:55"), next(gone, listOf(single("06:55")), at("06:26")))
    }

    @Test
    fun inDerPauseDieEigeneNaechste() {
        val mark = ring(series("06:20", 3, 15), rung = 0)
        assertEquals(at("06:35"), next(mark, listOf(single("06:30")), at("06:25")))
    }

    @Test
    fun letzteWeckzeitLaeuft() {
        val mark = ring(series("06:20", 3, 10), rung = 1)
        val plan = listOf(single("06:50"), single("07:10"), single("06:30", 10))
        assertEquals(at("07:10"), next(mark, plan, at("06:41")))
        assertEquals(at("06:30", 10), next(mark, plan - plan[1], at("06:41")))
        assertNull(next(mark, emptyList(), at("06:41")))
    }

    @Test
    fun nachNeustart() {
        val reihe = series("06:20", 4, 10)
        // Dienst weg, die Reihe hat noch offene Weckzeiten
        assertEquals(at("06:40"), next(ring(reihe), listOf(single("06:35")), at("06:33"), alive = false))
        // nie ausgelöst: sie klingelt sofort, die nächste ist die danach
        assertEquals(at("06:40"), next(null, listOf(reihe), at("06:33")))
        // abgebrochener Einzelwecker gibt an die gemerkte Reihe ab
        val mark = ring(single("06:20"), waiting = listOf(series("06:25", 3, 15)))
        assertEquals(at("06:40"), next(mark, listOf(single("06:50")), at("06:33"), alive = false))
        assertEquals(at("06:50"), next(ring(single("06:20")), listOf(single("06:50")), at("06:33"), alive = false))
        // die letzte war noch nicht zu hören und klingelt jetzt bis 07:21
        val plan = listOf(single("07:00"), single("07:30"))
        assertEquals(at("07:30"), next(ring(reihe, rung = 1), plan, at("06:51"), alive = false))
    }

    @Test
    fun gesperrterUnterbrichtDenFreien() {
        val free = series("06:29", 4, 10).copy(free = true)
        val locked = single("06:35")
        assertEquals(at("06:35"), next(ring(free), listOf(locked), at("06:30")))
        // in der Pause des freien genauso, umgekehrt nie
        assertEquals(at("06:35"), next(ring(free, rung = 0), listOf(locked), at("06:32")))
        assertEquals(at("06:39"), next(ring(free), listOf(single("06:45")), at("06:30")))
        assertNull(next(ring(single("06:29")), listOf(locked.copy(free = true)), at("06:30")))
    }

    @Test
    fun extraWeckerVorDemUeblichenEinzelwecker() {
        val extra = single("08:20").copy(extra = true)
        val plan = listOf(single("08:45"), single("08:45", 10))
        assertEquals(at("08:20"), next(null, listOf(extra) + plan, at("08:10")))
        assertEquals(at("08:45"), next(null, plan, at("08:25")))
        assertEquals(at("08:45"), next(ring(extra), plan, at("08:21")))
    }

    @Test
    fun extraWeckerVorDerUeblichenReihe() {
        val extra = single("08:20").copy(extra = true)
        val plan = listOf(series("08:45", 4, 5), series("08:45", 4, 5, 10))
        assertEquals(at("08:45"), next(null, plan, at("08:25")))
        assertEquals(at("08:45"), next(ring(extra), plan, at("08:21")))
    }

    @Test
    fun ueberMitternacht() {
        val mark = ring(single("23:50"), waiting = listOf(series("23:55", 3, 30)))
        assertEquals(at("00:25", 10), next(mark, listOf(single("00:10", 10)), at("23:56")))
        assertEquals(at("00:20", 10), next(ring(single("23:50")), listOf(single("00:19", 10), single("00:20", 10)), at("23:56")))
    }

    @Test
    fun vorhersageStimmtMitDemAblauf() {
        val dice = Random(20261222)
        val begin = at("23:00")
        var foretold = 0
        repeat(20_000) { round ->
            val spread = dice.nextInt(20, 240)
            val plan = List(dice.nextInt(1, 7)) { begin + dice.nextInt(1, spread) * min }.distinct().sorted().mapIndexed { i, ms ->
                val count = if (dice.nextInt(3) == 0) 1 else dice.nextInt(2, 6)
                Slot("w$i", "kaffee", ms, 5, count, if (dice.nextBoolean()) dice.nextInt(1, 7) * 5 else dice.nextInt(3, 31), dice.nextInt(3) == 0, extra = dice.nextInt(3) == 0)
            }
            val phone = Phone(WakePlan.Plan(plan), dice)
            phone.now = begin
            // nicht in der ersten Sekunde einer Minute, dort ist der Alarm vielleicht noch unterwegs
            val ask = begin + dice.nextInt(0, spread + 60) * min + dice.nextLong(5_000, 55_000)
            phone.runTo(ask)
            if (dice.nextInt(5) == 0) phone.kill()
            val slots = phone.plan.slots
            val ring = phone.ring
            val said = Guard.upcoming(ring, slots, phone.alive, ask)
            phone.cleanup()
            val before = phone.tones.size
            phone.runTo(ask + 24 * 60 * min)
            val real = phone.tones.drop(before).firstOrNull { it > ask }
            assertEquals("Runde $round um ${(ask - begin) / min}: $ring, Plan $slots", real, said)
            if (ring != null && real != null) foretold++
        }
        assertTrue("zu selten lief gerade etwas: $foretold", foretold > 4_000)
    }
}
