package de.schritt.schritt.wake

import de.schritt.schritt.wake.WakePlan.Plan
import de.schritt.schritt.wake.WakePlan.Slot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

// was gesperrt oder angesagt ist, klingelt, außer Mika macht es vorher ausdrücklich aus
class PromiseTest {
    private val min = 60_000L
    private val day = 24 * 60 * min

    private data class Alarm(val id: String, val time: Int, val count: Int, val gap: Int, val on: Boolean = true)

    private class Mika(val dice: Random, val begin: Long) {
        private val min = 60_000L
        val phone = Phone(Plan(emptyList()), dice).apply { now = begin }
        var alarms = listOf<Alarm>()
        var said = emptySet<Slot>()
        private var sent = listOf<Slot>()
        val locked = mutableMapOf<Pair<String, Long>, Slot>()
        val skipped = mutableSetOf<Pair<String, Long>>()
        val live = mutableSetOf<Pair<String, Long>>()
        private var changed = begin
        var lifted = 0

        fun key(s: Slot) = s.alarmId to s.atMs

        private fun slotsOf(a: Alarm) = (0..2).map {
            Slot(a.id, "kaffee", begin + it * 24 * 60 * min + a.time * min, 5, a.count, a.gap)
        }.filter { it.atMs > changed }

        private fun silent(s: Slot, locked: List<Slot>): Boolean {
            if ((phone.plan.dropped + phone.plan.refused).any { it.sameAs(s) }) return true
            val own = locked.filter { it.alarmId == s.alarmId }
            return own.isNotEmpty() && s.atMs <= phone.now + Guard.LOCK_MS && own.none { it.sameAs(s) }
        }

        // wie armWake: je Minute ein Wecker, ein stummer macht Platz
        fun plan(lag: Long) {
            changed = phone.now - lag
            val before = sent
            val refused = phone.plan.refused
            val due = phone.plan.slots.filter { it.atMs <= phone.now && Guard.fresh(it, phone.now) }
            val frozen = phone.held + Guard.locked(phone.plan.slots, phone.now)
            val all = alarms.filter { it.on }.flatMap(::slotsOf)
            sent = all.groupBy { it.atMs }.toSortedMap().values.flatMap { same ->
                val loud = same.filterNot { silent(it, frozen) }.maxByOrNull { it.count }
                same.filter { silent(it, frozen) } + listOfNotNull(loud)
            }
            phone.arm(sent)
            // neu abgelehnt wird nur neben einem gesperrten, klingelnden oder gerade fälligen desselben Weckers
            val stays = { r: Slot -> refused.any { it.sameAs(r) } && before.any { it.sameAs(r) } }
            val wrong = phone.plan.refused.filter { r -> !stays(r) && (frozen + due).none { it.alarmId == r.alarmId } }
            assertTrue("ohne Grund abgelehnt $wrong", wrong.isEmpty())
            val far = sent.filter { s -> s.atMs > phone.now + Guard.LOCK_MS && phone.plan.slots.none { it.sameAs(s) } }
                .filter { s -> phone.plan.dropped.none { it.sameAs(s) } }
            assertTrue("mehr als eine Stunde hin und nicht gestellt $far", far.isEmpty())
            val gone = phone.plan.dropped + phone.plan.refused + phone.plan.fired
            said = sent.filter { s -> gone.none { it.sameAs(s) } && phone.held.none { it.sameAs(s) } }.toSet()
            note()
        }

        fun note() {
            Guard.locked(phone.plan.slots, phone.now).filter { !it.free }.forEach { locked[key(it)] = it }
            // läuft beim Zurückstellen der Uhr schon und klingelt mit den übrigen Weckzeiten weiter
            phone.ring?.slot?.takeIf { it.atMs <= phone.now }?.let { live += key(it) }
        }

        fun pass(ms: Long) {
            // jede Minute nachsehen, was inzwischen gesperrt ist
            val until = phone.now + ms
            while (phone.now < until) {
                phone.runTo(minOf(phone.now + min, until))
                note()
            }
        }

        // was nach dem Zurückstellen wieder bevorsteht, ist noch nicht gewesen; was übersprungen wurde, fällt aus
        fun turnClock() {
            val ms = when (dice.nextInt(3)) {
                0 -> dice.nextLong(-90_000, 90_000)
                1 -> dice.nextLong(-3 * 60 * min, 3 * 60 * min)
                else -> dice.nextLong(-24 * 60 * min, 24 * 60 * min)
            }
            phone.shift(ms)
            // vor und wieder zurück: was Kotlin schon vergessen hat, klingelt lieber noch einmal
            fun forgotten(s: Slot, notes: List<Slot>) = s.atMs > phone.now && notes.none { it.sameAs(s) }
            val again = { s: Slot -> s.atMs > phone.now + min || forgotten(s, phone.plan.fired) }
            phone.begun.removeAll(again)
            live.removeAll { it.second > phone.now }
            phone.behind.removeAll { again(it.first) }
            locked.values.removeAll { again(it) || it.lastMs <= phone.now && !Guard.fresh(it, phone.now) }
            skipped.removeAll { k -> k.second > phone.now + Guard.OFF_MS + Guard.LOCK_MS || k.second > phone.now && phone.plan.dropped.none { key(it) == k } }
            said = emptySet()
            pass(1_000)
            if (dice.nextBoolean()) plan(0)
        }

        // die Sekunden um einen Termin sind die heikelsten
        fun toEdge() {
            val at = phone.plan.slots.firstOrNull { it.atMs > phone.now }?.atMs ?: return
            val off = if (dice.nextBoolean()) dice.nextLong(-20_000, 0) else dice.nextLong(0, 300)
            pass(maxOf(1, at + off - phone.now))
        }

        fun change() {
            val a = alarms.randomOrNull(dice)
            val near = ((phone.now - begin) / min).toInt() + dice.nextInt(0, 100)
            val time = near % (24 * 60)
            alarms = when {
                a == null || alarms.size < 4 && dice.nextInt(4) == 0 ->
                    alarms + Alarm("w${dice.nextInt(1_000_000)}", time, 1, 5).series()
                dice.nextInt(6) == 0 -> alarms - a
                dice.nextInt(3) == 0 -> alarms - a + a.copy(on = !a.on)
                else -> alarms - a + a.copy(time = time)
            }
            // fehlt die Freigabe, etwa weil die App dazwischen stirbt, klingelt der gesperrte weiter
            val freed = a != null && dice.nextInt(4) > 0
            if (freed) release(a!!.id)
            // manchmal wird erst kurz danach geplant
            if (dice.nextInt(4) == 0) {
                val lag = dice.nextLong(0, 58_000)
                pass(lag)
                if (dice.nextBoolean()) phone.photo()
                plan(lag)
            } else {
                plan(0)
                if (freed) rings(a!!.id)
            }
        }

        private fun busy(alarmId: String) =
            (phone.held + phone.plan.slots.filter { it.atMs <= phone.now }).any { it.alarmId == alarmId }

        // was Mika zuletzt eingeschaltet oder verstellt hat, steht im Plan, außer sein Wecker klingelt gerade
        private fun rings(alarmId: String) {
            if (busy(alarmId)) return
            // nach einer zurückgestellten Uhr kann er in dieser Minute schon geklingelt haben
            val stands = phone.plan.slots + phone.plan.fired
            val still = sent.filter { s -> s.alarmId == alarmId && s.atMs > phone.now && stands.none { it.sameAs(s) } }
            assertTrue("eingeschaltet und bleibt still $still, ${phone.plan}", still.isEmpty())
        }

        private fun release(alarmId: String?) {
            phone.release(alarmId)
            lifted += skipped.count { k -> (alarmId == null || k.first == alarmId) && k.second > phone.now }
            // was gerade klingelt, hält auch das Ausgemachte fest
            skipped.removeAll { k ->
                (alarmId == null || k.first == alarmId) && k.second > phone.now && phone.held.none { it.alarmId == k.first }
            }
            locked.values.removeAll { (alarmId == null || it.alarmId == alarmId) && it.atMs > phone.now }
        }

        // „Wecker in Kriegich“ aus und wieder an
        fun master() {
            val before = alarms
            release(null)
            alarms = emptyList()
            plan(0)
            assertTrue("noch gestellt ${phone.plan}", phone.plan.slots.none { it.atMs > phone.now })
            if (dice.nextBoolean()) pass(dice.nextLong(1_000, 5 * min))
            alarms = before
            release(null)
            plan(0)
            before.forEach { rings(it.id) }
        }

        // höchstens zwei Stunden lang, wie in Rust
        private fun Alarm.series(): Alarm {
            if (dice.nextBoolean()) return this
            val gap = dice.nextInt(1, 13) * 5
            return copy(count = dice.nextInt(2, minOf(6, 120 / gap + 2)), gap = gap)
        }

        fun off() {
            val slot = Guard.near(phone.plan.slots, phone.now).randomOrNull(dice) ?: return
            phone.off(slot)
            skipped += key(slot)
            said = said.filterNot { it.sameAs(slot) }.toSet()
            // was Mika stattdessen gestellt hat, gilt jetzt, außer der Wecker hat noch einen gesperrten
            val busy = phone.held + Guard.locked(phone.plan.slots, phone.now).filter { !it.free }
            if (busy.none { it.alarmId == slot.alarmId }) said = said + sent.filter { s ->
                s.alarmId == slot.alarmId && s.atMs > phone.now && phone.plan.dropped.none { it.sameAs(s) }
            }
            if (dice.nextBoolean()) plan(0)
        }

        fun back() {
            val slot = phone.plan.dropped.filter { it.atMs > phone.now }.randomOrNull(dice) ?: return
            // solange derselbe Wecker klingelt, bietet es niemand an
            if (busy(slot.alarmId)) return
            phone.back(slot)
            skipped -= key(slot)
            // ab jetzt gilt für ihn, was in der Datenbank steht
            locked -= key(slot)
            said = said + slot
            if (dice.nextBoolean()) {
                plan(0)
                rings(slot.alarmId)
            }
        }
    }

    @Test
    fun gesperrtesUndAngesagtesKlingelt() {
        val dice = Random(20261222)
        var taken = 0
        var short = 0
        var lifted = 0
        repeat(15_000) { round ->
            val mika = Mika(dice, 1_765_000_020_000L / day * day)
            val phone = mika.phone
            val log = mutableListOf<String>()
            repeat(dice.nextInt(3, 25)) {
                val before = mika.said
                val from = phone.now
                when (dice.nextInt(16)) {
                    0, 1, 2, 3 -> mika.change()
                    4, 11 -> mika.off()
                    12 -> mika.back()
                    13 -> mika.master()
                    5 -> phone.photo()
                    6 -> phone.apply { kill() }.cleanup()
                    7, 8 -> mika.toEdge()
                    9 -> phone.kill()
                    10 -> mika.turnClock()
                    else -> mika.pass(dice.nextLong(1_000, 40 * min))
                }
                log += "${(phone.now - from) / 1000}s ${(phone.now % day) / 1000}s ${mika.alarms} ${phone.plan}"
                val why = "Runde $round\n${log.joinToString("\n")}"
                val rang = phone.begun.map(mika::key)
                assertEquals("zweimal geklingelt, $why", rang.distinct(), rang)
                assertTrue("ausgemacht und trotzdem geklingelt, $why", rang.none { it in mika.skipped })
                val heard = rang.toSet() + mika.live + phone.behind.map { mika.key(it.first) }
                // ein laufendes Klingeln darf nur ein ebenfalls gesperrtes aufhalten
                val stopped = phone.behind.filter { (slot, by) -> !slot.free && by.free }
                assertTrue("gesperrter hinter freiem $stopped, $why", stopped.isEmpty())
                val due = { s: Slot -> s.atMs <= phone.now - 1_000 }
                val lost = mika.locked.values.filter { due(it) && mika.key(it) !in heard && mika.key(it) !in mika.skipped }
                assertTrue("gesperrt und still $lost, $why", lost.isEmpty())
                // was beim letzten Planen angesagt war und nicht mehr geändert wurde
                val quiet = mika.said.intersect(before).filter { due(it) && mika.key(it) !in heard && it.atMs > from }
                assertTrue("angesagt und still $quiet, $why", quiet.isEmpty())
                val unplanned = mika.said.filter { s ->
                    s.atMs > phone.now + 1_000 && phone.plan.slots.none { it.sameAs(s) }
                }
                assertTrue("angesagt, aber nicht gestellt $unplanned, $why", unplanned.isEmpty())
            }
            taken += phone.taken
            lifted += mika.lifted
            short += phone.begun.count { it.free }
        }
        assertTrue("zu selten wieder eingeschaltet: $lifted", lifted > 500)
        assertTrue("zu selten übernommen: $taken", taken > 50)
        assertTrue("zu selten kurzfristig: $short", short > 1_000)
    }
}
