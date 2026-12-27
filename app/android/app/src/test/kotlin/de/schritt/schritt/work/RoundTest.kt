package de.schritt.schritt.work

import de.schritt.schritt.work.WorkGuard.Stand
import de.schritt.schritt.work.WorkGuard.Turn
import de.schritt.schritt.work.WorkPlan.Work
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

// gewürfelte Runden: sie enden immer, klingeln nie zu lange und bleiben zwischen zwei Fotos nie zu lange still
class RoundTest {
    private val min = 60_000L
    // so weit darf die Uhr abweichen, ohne dass die Runde mitwandert
    private val slack = 5_000L

    // real läuft gleichmäßig, die Uhr darf springen
    private inner class Phone(val dice: Random) {
        var real = 0L
        private var offset = 1_798_174_800_000L
        private var bootReal = 0L
        private var boot = 41
        var work: Work? = null
        var alarm: Long? = null
        private var alive = false
        private var ringing = 0L
        var longest = 0L
        var rang = 0
        var early: String? = null
        // frühestens dann darf es wieder klingeln, unabhängig von der Uhr gerechnet
        private var nextReal = 0L
        private var endReal = 0L
        // falsch, sobald die Uhr bei einem Neustart sprang, dann gilt die Uhrzeit
        var steady = true
            private set
        val log = mutableListOf<String>()
        val now get() = real + offset
        private val clock get() = offset + bootReal

        fun note(what: String) {
            log += "${real / 1000}s $what, $work, Alarm in ${alarm?.minus(now)?.div(1000)}s, Dienst $alive"
        }

        fun begin() {
            val gap = listOf(5, 10, 15).random(dice)
            val lead = if (dice.nextInt(4) == 0) 0 else dice.nextInt(121)
            work = WorkGuard.begin("r", lead, dice.nextInt(10, 121), gap, now, clock, boot)
            nextReal = real + (if (lead == 0) gap else lead) * min
            arm()
        }

        private fun arm() {
            alarm = work?.let { WorkGuard.alarmMs(it, now) }
        }

        private fun hush() {
            if (alive) longest = maxOf(longest, real - ringing)
            alive = false
        }

        private fun read(): Work? {
            work = WorkGuard.shifted(work ?: return null, now, clock, boot)
            work?.takeIf { WorkGuard.lost(it, now) }?.let { take(WorkGuard.ended(it, now)) }
            return work
        }

        // Foto oder „Trotzdem weiter“: ab hier zählt der Abstand neu
        private fun shoot(turn: Turn) {
            val first = work?.endAt == null
            take(turn)
            val live = (turn as? Turn.On)?.work ?: return
            nextReal = real + live.gapMin * min
            if (first) endReal = real + live.minutes * min
            steady = first || steady
        }

        private fun ringOk(live: Work) {
            val from = if (WorkGuard.stand(live, now) == Stand.END) endReal else nextReal
            if (steady && real < from - slack) early = "zu früh, ${(from - real) / 1000}s vor der Zeit"
        }

        private fun take(turn: Turn) {
            val rung = work?.ringAt != null
            work = when (turn) {
                is Turn.On -> turn.work
                is Turn.Over -> null
                Turn.No -> return
            }
            if (work?.ringAt == null) hush() else if (!rung) {
                ringing = real
                rang++
                work?.let(::ringOk)
            }
            arm()
        }

        private fun fire() {
            take(WorkGuard.due(read() ?: return, now))
            alive = work?.ringAt != null
        }

        fun runTo(until: Long) {
            var turns = 0
            while (true) {
                assertTrue("dreht sich im Kreis, $work", turns++ < 1_000)
                // der Dienst sieht jede Sekunde nach, der Alarm kommt auch ohne ihn
                val over = work?.ringAt?.takeIf { alive }?.plus(WorkGuard.RING_MS)
                val next = maxOf(real, (listOfNotNull(alarm, over).minOrNull() ?: break) - offset)
                if (next > until) break
                real = next
                fire()
            }
            real = until
        }

        private fun jump() =
            if (dice.nextInt(3) == 0) listOf(-3, 3).random(dice) * 24 * 60 * min
            else dice.nextLong(-3 * 60 * min, 3 * 60 * min)

        fun event() {
            val live = read()
            when (dice.nextInt(14)) {
                0, 1, 2, 3 -> live?.let { shoot(WorkGuard.shot(it, "f$real", "v", now)) }.also { note("Foto") }
                4 -> live?.let { shoot(WorkGuard.skip(it, now)) }.also { note("ohne Foto") }
                5 -> live?.let { take(WorkGuard.over(it, now)) }.also { note("Ausmachen") }
                6, 7 -> live?.let { take(WorkGuard.opened(it, now)) }.also { note("App auf") }
                8, 9 -> hush().also { note("Dienst weg") }
                10 -> {
                    offset += jump()
                    // manchmal ist der Alarm schneller als TIME_SET
                    if (dice.nextBoolean()) runTo(real)
                    read()?.let { take(Turn.On(it)) }
                    note("Uhr")
                }
                11 -> {
                    hush()
                    alarm = null
                    real += dice.nextLong(20_000, 15 * min)
                    bootReal = real
                    boot++
                    if (dice.nextBoolean()) {
                        offset += jump()
                        steady = false
                        ringing = real
                    }
                    fire()
                    note("Neustart")
                }
                12 -> if (dice.nextInt(4) == 0) {
                    live?.let { take(WorkGuard.ended(it, now)) }
                    note("Aufhören")
                    assertNull(work)
                    assertNull(alarm)
                }
                13 -> live?.let { take(WorkGuard.miss(it, now)) }.also { note("zu dunkel") }
            }
        }
    }

    @Test
    fun gewuerfelteRundenEndenUndKlingelnPuenktlich() {
        val dice = Random(20261224)
        var rang = 0
        var closing = 0
        repeat(20_000) { round ->
            val phone = Phone(dice)
            phone.begin()
            phone.note("Start")
            val why = { "Runde $round\n${phone.log.joinToString("\n")}" }
            repeat(dice.nextInt(2, 30)) {
                phone.event()
                val work = phone.work
                if (work == null) {
                    assertNull("Alarm nach dem Ende, ${why()}", phone.alarm)
                } else {
                    val alarm = phone.alarm
                    assertNotNull("kein Alarm gestellt, ${why()}", alarm)
                    assertTrue("Alarm zu weit weg, ${why()}", alarm!! - phone.now <= 120 * min + slack)
                    val endAt = work.endAt
                    if (endAt != null && work.ringAt == null && phone.steady) {
                        assertTrue("zu lange still, ${why()}", work.dueAt - phone.now <= (work.gapMin + 3) * min + slack)
                        assertTrue("Zwischenfoto kurz vor Schluss, ${why()}", work.dueAt == endAt || work.dueAt <= endAt - 3 * min)
                    }
                    if (WorkGuard.stand(work, phone.now) == Stand.END) closing++
                }
                if (dice.nextInt(3) > 0) phone.runTo(phone.real + dice.nextLong(1_000, 12 * min))
                phone.note("gewartet")
                assertNull(why(), phone.early)
            }
            // ab hier rührt niemand mehr etwas an
            phone.runTo(phone.real + 5 * 60 * min)
            assertNull(why(), phone.early)
            assertNull("endet nie, ${why()}", phone.work)
            assertNull("Alarm bleibt stehen, ${why()}", phone.alarm)
            assertTrue("${phone.longest / 1000}s geklingelt, ${why()}", phone.longest <= WorkGuard.RING_MS + slack)
            rang += phone.rang
        }
        assertTrue("zu selten geklingelt: $rang", rang > 20_000)
        assertTrue("zu selten zum Schluss: $closing", closing > 1_000)
    }
}
