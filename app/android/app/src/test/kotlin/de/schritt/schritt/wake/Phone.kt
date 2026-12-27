package de.schritt.schritt.wake

import de.schritt.schritt.wake.Guard.Phase
import de.schritt.schritt.wake.WakePlan.Plan
import de.schritt.schritt.wake.WakePlan.Ring
import de.schritt.schritt.wake.WakePlan.Slot
import kotlin.random.Random

// spielt Dienst und Empfänger nach, jeder Handler und jeder Alarm kommt ein wenig zu spät
class Phone(var plan: Plan, private val dice: Random) {
    var ring: Ring? = null
    var alive = false
    var now = 0L
    val tones = mutableListOf<Long>()
    val begun = mutableListOf<Slot>()
    // ausgelöst, während schon ein anderer klingelte
    val behind = mutableListOf<Pair<Slot, Slot>>()
    var taken = 0
    private var sounding: Pair<Slot, Int>? = null
    private var wakeAt: Long? = null
    private var over: Int? = null
    private var fireAt: Pair<Slot, Long>? = null
    // 7109: holt eine Reihe zurück, wenn der Prozess weg ist
    private var relayAt: Long? = null

    private fun late() = dice.nextLong(5, 400)

    private fun step() {
        val live = ring?.let { Guard.aside(it, now) } ?: return
        when (val phase = live.phase(now)) {
            is Phase.Tone -> if (Guard.heard(live, phase) to phase.rung != sounding) {
                sounding = Guard.heard(live, phase) to phase.rung
                ring = if (phase.beside) live else live.copy(toneAt = phase.toneAt)
                val slot = Guard.heard(live, phase)
                val tone = slot.atMs + phase.rung * slot.gapMin * 60_000L
                // in jeder Pause klingelt der Extra-Wecker weiter, seine Weckzeit zählt einmal
                if (!slot.extra || tone !in tones) tones += tone
                over = phase.rung.takeIf { !phase.beside }
                wakeAt = phase.until + late()
            }
            is Phase.Quiet -> {
                sounding = null
                ring = live.copy(rung = phase.rung)
                over = null
                wakeAt = phase.until + late()
            }
            Phase.Over -> missed()
        }
    }

    private fun missed() = launch(Guard.afterMissed(ring!!, now, 3))

    private fun launch(next: Ring?) {
        ring = next?.let { Guard.revived(it, now) }
        alive = next != null
        sounding = null
        over = null
        wakeAt = null
        if (next != null) step()
    }

    private fun fire(slot: Slot) {
        step()
        if (ring?.let { Guard.yields(it, slot.atMs, now) } == true) missed()
        val before = ring?.takeIf { Guard.running(it, alive, now) }?.let { if (alive) Guard.aside(it, now) else it }
        val takes = before != null && slot.outranks(before.slot)
        val begins = (before == null || takes) && !Guard.tooOld(slot, now)
        if (begins) {
            val next = if (takes) Guard.over(before!!, slot, now, 3) else Guard.begin(ring, slot, now, now, 3, now)
            begun += slot
            if (takes) taken++
            launch(next)
        }
        prune()
    }

    private fun prune() {
        val rings = ring?.let { Guard.running(it, alive, now) } == true
        val pruned = Guard.prune(plan.slots, ring?.slot, rings, now)
        if (rings) (plan.slots - pruned.ahead.toSet() - pruned.missed.toSet()).filter { !it.sameAs(ring!!.slot) }.forEach { behind += it to ring!!.slot }
        plan = Guard.passed(plan, pruned.ahead, now)
        ring = ring?.let { Guard.joined(it, pruned.skipped, now) }
        if (alive && pruned.skipped.isNotEmpty()) step()
    }

    val held get() = Guard.held(ring, alive, now)

    fun arm(slots: List<Slot>) {
        prune()
        plan = Guard.replan(plan, slots, now, held)
    }

    fun off(slot: Slot) {
        plan = Guard.skip(plan, Guard.removable(plan.slots, slot.atMs, slot.alarmId, now)!!, now, held)
        prune()
    }

    fun back(slot: Slot) {
        plan = Guard.back(plan, slot.atMs, slot.alarmId, now)!!
        prune()
    }

    fun release(alarmId: String?) {
        plan = Guard.release(plan, alarmId, now, held)
    }

    fun photo() {
        ring = null
        launch(null)
    }

    fun kill() {
        alive = false
        sounding = null
        over = null
        wakeAt = null
        relayAt = ring?.let { Guard.relayMs(it, now) }?.let { it + late() }
    }

    // Alarme hängen an der Uhrzeit, die Handler des Dienstes nicht
    fun shift(ms: Long) {
        now += ms
        wakeAt = wakeAt?.plus(ms)
    }

    // wie readLog beim Öffnen der App
    fun cleanup() {
        val dead = ring ?: return
        if (alive) return
        relayAt = null
        launch(if (Guard.open(dead, now)) dead else Guard.afterKilled(dead, now, 3))
    }

    // wie WakeBootReceiver, davor war das Handy seit dem letzten kill aus
    fun boot(at: Long) {
        now = at
        val missed = Guard.missed(ring, plan.slots, now)
        when {
            missed != null -> launch(Guard.begin(ring, missed, missed.atMs, if (missed.count > 1) now else missed.atMs, 3, now))
            ring?.let { it.own(now) != Phase.Over } == true -> launch(ring)
            else -> cleanup()
        }
        prune()
    }

    fun runTo(until: Long) {
        while (true) {
            val first = plan.slots.firstOrNull()
            // wie setAlarmClock: gestellt bleibt gestellt, bis der erste Termin ein anderer ist
            if (fireAt?.first != first) fireAt = first?.let { it to maxOf(it.atMs, now) + late() }
            val relay = relayAt.takeIf { !alive && ring != null }
            val next = listOfNotNull(fireAt?.second, wakeAt, relay).minOrNull()
            if (next == null || next > until) break
            now = maxOf(now, next)
            if (next == fireAt?.second) {
                fireAt = null
                fire(first!!)
                continue
            }
            if (next == relay) {
                cleanup()
                continue
            }
            wakeAt = null
            over?.let { ring = ring?.copy(rung = it) }
            sounding = null
            step()
        }
        now = until
    }
}
