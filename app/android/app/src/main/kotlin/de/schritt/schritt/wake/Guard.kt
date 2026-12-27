package de.schritt.schritt.wake

import de.schritt.schritt.wake.WakePlan.Plan
import de.schritt.schritt.wake.WakePlan.Ring
import de.schritt.schritt.wake.WakePlan.Slot
import java.time.Instant
import java.time.YearMonth
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle
import java.time.temporal.ChronoUnit
import java.util.Locale
import kotlin.math.pow

object Guard {
    const val PER_MONTH = 2
    const val LOCK_MS = 60 * 60_000L
    const val OFF_MS = 6 * LOCK_MS
    const val TAP_MS = 2_000L
    const val LAST_MS = 30 * 60_000L
    private const val TONE_MS = 2 * 60_000L
    private const val MIN_MS = 60_000L
    private const val LAG_MS = 100L
    private const val SONGS_MS = 3 * 60_000L
    private const val HALF_MS = 60_000L
    private const val FULL_MS = 90_000L

    sealed interface Phase {
        data class Tone(val rung: Int, val toneAt: Long, val until: Long, val beside: Boolean = false) : Phase
        data class Quiet(val rung: Int, val until: Long) : Phase
        data object Over : Phase
    }

    // patienceMs: so lange darf eine Stufe still sein; nach SPARE kommt nichts mehr, darum mehr Zeit
    enum class Stage(val patienceMs: Long) { SONGS(3_000), RINGTONE(3_000), SPARE(15_000) }

    data class Pruned(val ahead: List<Slot>, val skipped: List<Slot>, val missed: List<Slot>)

    fun month(ms: Long, zone: ZoneId): YearMonth = YearMonth.from(Instant.ofEpochMilli(ms).atZone(zone))

    fun clock(ms: Long, zone: ZoneId): String =
        DateTimeFormatter.ofPattern("HH:mm").format(Instant.ofEpochMilli(ms).atZone(zone))

    fun greeting(ms: Long, zone: ZoneId) =
        if (Instant.ofEpochMilli(ms).atZone(zone).hour in 4..10) "Guten Morgen. " else ""

    fun title(slot: Slot, zone: ZoneId) =
        if (slot.count == 1) "Wecker um ${clock(slot.atMs, zone)}"
        else "Wecker ${clock(slot.atMs, zone)} bis ${clock(slot.lastMs, zone)}"

    fun name(slot: Slot, zone: ZoneId) =
        if (slot.count == 1) "der Wecker um ${clock(slot.atMs, zone)}" else "die Reihe ab ${clock(slot.atMs, zone)}"

    private fun stillLine(slot: Slot, zone: ZoneId) = "${name(slot, zone).replaceFirstChar(Char::uppercase)} klingelt noch."

    private fun days(from: Long, to: Long, zone: ZoneId) =
        ChronoUnit.DAYS.between(day(from, zone), day(to, zone))

    private fun day(ms: Long, zone: ZoneId) = Instant.ofEpochMilli(ms).atZone(zone).toLocalDate()

    // kurz vor Mitternacht gehört der nächste Wecker schon zu morgen
    fun offLabel(slot: Slot, now: Long, zone: ZoneId) =
        if (days(now, slot.atMs, zone) == 0L) "Für heute ausmachen" else "Für morgen ausmachen"

    // slots: was nach dem Ausmachen von slot noch gestellt ist
    fun rest(slot: Slot, slots: List<Slot>, now: Long, zone: ZoneId): String? {
        near(slots, now).firstOrNull()?.let { return stillLine(it, zone) }
        val again = slots.firstOrNull { it.alarmId == slot.alarmId && it.atMs > now } ?: return null
        val weekday = day(again.atMs, zone).dayOfWeek.getDisplayName(TextStyle.FULL, Locale.GERMAN)
        val day = when (days(now, again.atMs, zone)) {
            0L -> "heute"
            1L -> "morgen"
            in 2L..6L -> "am $weekday"
            else -> "nächsten $weekday"
        }
        return "Er klingelt wieder $day um ${clock(again.atMs, zone)}."
    }

    // der Name steht hinten, ein langer verdrängt so weder Uhrzeit noch „Gesucht“
    fun headline(slot: Slot, rung: Int, zone: ZoneId): String {
        val at = "Wecker ${clock(slot.atMs + rung * slot.gapMin * MIN_MS, zone)}"
        return if (slot.name == null) at else "$at · Gesucht: ${slot.name}"
    }

    fun hint(slot: Slot, until: Long?, unlocked: Boolean, now: Long, zone: ZoneId) = when {
        until != null -> "Nächster Wecker um ${clock(until, zone)}." + if (unlocked) " Ein Foto beendet die Reihe." else ""
        slot.name == null -> "${greeting(now, zone)}Zeit fürs Foto."
        unlocked -> "Tipp hier, dann geht die Kamera auf."
        else -> "Entsperr dein Handy, dann geht die Kamera auf."
    }

    fun emergencyLeft(stamps: List<Long>, now: Long, zone: ZoneId): Int {
        val month = month(now, zone)
        return maxOf(0, PER_MONTH - stamps.count { month(it, zone) == month })
    }

    fun maxMs(count: Int, gapMin: Int) = (count - 1) * gapMin * MIN_MS + LAST_MS

    private fun rungAt(atMs: Long, count: Int, gapMin: Int, at: Long) =
        ((at - atMs) / (gapMin * MIN_MS)).coerceIn(0L, count - 1L).toInt()

    private fun rungAt(slot: Slot, at: Long) = rungAt(slot.atMs, slot.count, slot.gapMin, at)

    fun phase(atMs: Long, count: Int, gapMin: Int, rung: Int, toneAt: Long, now: Long): Phase {
        if (rung >= count - 1) return Phase.Over
        val current = rungAt(atMs, count, gapMin, now)
        if (current <= rung) return Phase.Quiet(rung, atMs + (rung + 1) * gapMin * MIN_MS)
        val heard = rungAt(atMs, count, gapMin, toneAt) >= current
        val from = if (heard && toneAt <= now) toneAt else now
        if (current == count - 1) {
            val over = now >= from + LAST_MS || !heard && now >= atMs + maxMs(count, gapMin)
            return if (over) Phase.Over else Phase.Tone(current, from, from + LAST_MS)
        }
        val next = atMs + (current + 1) * gapMin * MIN_MS
        val until = minOf(from + TONE_MS, next)
        return if (now < until) Phase.Tone(current, from, until) else Phase.Quiet(current, next)
    }

    fun phase(ring: Ring, now: Long): Phase {
        val own = ring.own(now) as? Phase.Quiet ?: return ring.own(now)
        return when (val beside = ring.beside?.phase(now)) {
            is Phase.Tone -> beside.copy(until = minOf(own.until, beside.until), beside = true)
            is Phase.Quiet -> own.copy(until = minOf(own.until, beside.until))
            else -> own
        }
    }

    fun over(ring: Ring, now: Long): Boolean =
        ring.own(now) == Phase.Over && ring.beside?.let { over(it, now) } != false

    fun nextMs(slot: Slot, now: Long, rung: Int = -1): Long? =
        (rung + 1 until slot.count).map { slot.atMs + it * slot.gapMin * MIN_MS }.firstOrNull { it > now }

    private fun ownNextMs(ring: Ring, now: Long) = nextMs(ring.slot, now, maxOf(ring.rung, 0))

    fun relayMs(ring: Ring, now: Long): Long? {
        val own = ownNextMs(ring, now) ?: ring.waiting.mapNotNull { nextMs(it, now) }.minOrNull()
        return listOfNotNull(own, ring.beside?.let { relayMs(it, now) }).minOrNull()
    }

    fun toneBroken(ring: Ring): Boolean =
        rungAt(ring.slot, ring.toneAt) > ring.rung || ring.beside?.let(::toneBroken) == true

    fun open(ring: Ring, now: Long): Boolean {
        if (ownNextMs(ring, now) != null) return true
        val phase = ring.own(now)
        return phase is Phase.Tone && phase.rung > rungAt(ring.slot, ring.toneAt)
    }

    fun running(ring: Ring, alive: Boolean, now: Long) = open(ring, now) || alive && !over(ring, now)

    fun held(ring: Ring?, alive: Boolean, now: Long): List<Slot> =
        if (ring == null) emptyList()
        else listOfNotNull(ring.takeIf { running(it, alive, now) }?.slot) + ring.waiting.filter { it.lastMs > now } +
            held(ring.beside, alive, now)

    // endet das Klingeln in derselben Minute, in der der nächste Wecker beginnt, macht es ihm Platz
    fun yields(ring: Ring, atMs: Long, now: Long): Boolean {
        val phase = ring.own(now)
        return phase is Phase.Tone && phase.rung == ring.slot.count - 1 && phase.until <= atMs + MIN_MS
    }

    fun tooOld(slot: Slot, now: Long) = slot.atMs <= now - slot.maxMs

    // eine Weckzeit in der letzten Minute gilt noch nicht als gehört
    fun afterMissed(ring: Ring, now: Long, volume: Int) =
        successor(ring, now, now - MIN_MS, volume, ring.beside?.let { advanced(it, now) })

    fun afterKilled(ring: Ring, now: Long, volume: Int): Ring? =
        successor(ring, now, ring.startedAt, volume, ring.beside?.let { if (over(it, now)) afterKilled(it, now, volume) else it })

    fun successor(ring: Ring, now: Long, covered: Long, volume: Int, beside: Ring? = null): Ring? {
        val next = ring.waiting.mapNotNull { slot ->
            val rung = rungAt(slot, covered)
            val heard = Ring(slot, now, volume, rung, slot.atMs + rung * slot.gapMin * MIN_MS, ring.waiting - slot)
            val next = if (now - slot.atMs in 0 until MIN_MS) heard.copy(rung = -1, toneAt = now) else heard
            when (val phase = next.phase(now)) {
                is Phase.Tone -> next to now
                is Phase.Quiet -> next to phase.until
                Phase.Over -> null
            }
        }.minWithOrNull(compareBy({ (next, _) -> next.slot.free }, { (_, start) -> start }))?.first
        return next?.copy(beside = beside) ?: beside?.copy(startedAt = now, volume = volume)
    }

    // der freie wartet, solange er noch Weckzeiten hat
    fun over(ring: Ring, slot: Slot, now: Long, volume: Int, toneAt: Long = now) =
        if (ring.slot.extra != slot.extra) Ring(slot, now, volume, -1, toneAt, emptyList(), ring)
        else Ring(slot, now, volume, -1, toneAt, ring.waiting + listOf(ring.slot).filter { it.lastMs > now }, ring.beside)

    fun begin(old: Ring?, slot: Slot, startedAt: Long, toneAt: Long, volume: Int, now: Long): Ring {
        val ring = Ring(slot, startedAt, volume, -1, toneAt, emptyList())
        if (old == null) return ring
        if (slot.outranks(old.slot)) return over(old, slot, startedAt, volume, toneAt)
        if (slot.extra == old.slot.extra) return ring.copy(waiting = old.waiting, beside = old.beside)
        val under = old.beside
        val extra = if (under == null || over(under, now)) ring.copy(waiting = under?.waiting.orEmpty()) else besides(under, slot, now)
        return afterKilled(old.copy(beside = null), now, volume)?.copy(beside = extra) ?: extra
    }

    private fun advanced(extra: Ring, now: Long): Ring? {
        val rung = rungAt(extra.slot, now)
        val ring = if (rung <= rungAt(extra.slot, extra.toneAt)) extra
        else extra.copy(rung = rung - 1, toneAt = extra.slot.atMs + rung * extra.slot.gapMin * MIN_MS)
        return when (val phase = ring.phase(now)) {
            is Phase.Tone -> if (phase.until - now > 1_000) ring else advanced(ring.copy(rung = phase.rung), now)
            is Phase.Quiet -> ring.copy(rung = phase.rung)
            Phase.Over -> afterMissed(ring, minOf(now, ring.toneAt + LAST_MS), ring.volume)?.let { advanced(it, now) }
        }
    }

    fun missed(ring: Ring?, slots: List<Slot>, now: Long): Slot? {
        if (ring != null && !ring.slot.extra && ring.own(now) != Phase.Over) return null
        val due = slots.filter { it.atMs > now - it.maxMs && it.atMs <= now }
        return due.firstOrNull { !it.extra } ?: due.firstOrNull().takeIf { ring == null || over(ring, now) }
    }

    fun aside(ring: Ring, now: Long) = ring.copy(beside = ring.beside?.let { advanced(it, now) })

    fun revived(ring: Ring, now: Long): Ring {
        val extra = ring.beside?.let { if (over(it, now)) afterKilled(it, now, it.volume) else it }
        val phase = extra?.phase(now) as? Phase.Tone ?: return ring.copy(beside = extra)
        return ring.copy(beside = extra.copy(toneAt = phase.toneAt))
    }

    fun joined(ring: Ring, skipped: List<Slot>, now: Long) = skipped.fold(ring) { all, slot ->
        if (slot.extra == all.slot.extra) all.copy(waiting = all.waiting + slot)
        else all.copy(beside = besides(all.beside, slot, now))
    }

    private fun besides(extra: Ring?, slot: Slot, now: Long): Ring {
        val run = extra?.let { advanced(it, now) }
            ?.let { if (yields(it, slot.atMs, now)) afterMissed(it, now, it.volume) else it }
        val toneAt = if (run != null || slot.count > 1 || fresh(slot, now)) now else slot.atMs
        return when {
            run == null || slot.outranks(run.slot) -> begin(run, slot, now, toneAt, -1, now)
            slot.lastMs > now -> run.copy(waiting = run.waiting + slot)
            else -> run
        }
    }

    fun fresh(slot: Slot, now: Long) = slot.atMs > now - MIN_MS

    // weiter weg kann er nur nach einer zurückgestellten Uhr liegen, dann klingelt er wieder
    fun silenced(slot: Slot, now: Long) = fresh(slot, now) && slot.atMs <= now + LOCK_MS

    // mit einer Stunde Luft, sonst klingelte er nach einer nachgestellten Uhr doch
    fun off(slot: Slot, now: Long) = fresh(slot, now) && slot.atMs <= now + OFF_MS + LOCK_MS

    private fun justFired(slot: Slot, now: Long) = fresh(slot, now) && slot.atMs <= now + MIN_MS

    fun prune(slots: List<Slot>, mark: Slot?, running: Boolean, now: Long): Pruned {
        val (due, ahead) = slots.partition { it.atMs <= now }
        val unheard = due.filter { it.alarmId != mark?.alarmId || it.atMs != mark.atMs }
        val missed = unheard.filter { tooOld(it, now) }
        val takes = if (mark == null) emptyList() else unheard.filter { it.outranks(mark) } - missed.toSet()
        val open = unheard.filter { it.lastMs > now || it.extra && mark?.extra == false } - takes.toSet() - missed.toSet()
        // gerade fällig heißt, sein Alarm kommt erst noch; fiele er hier raus, klingelte er nie
        return if (running) Pruned(takes + ahead, open, missed)
        else Pruned(unheard.filter { it.lastMs > now || fresh(it, now) } + ahead, emptyList(), missed)
    }

    // die erste Weckzeit nach now, die wirklich klingelt, wenn niemand etwas beendet
    fun upcoming(mark: Ring?, slots: List<Slot>, alive: Boolean, now: Long): Long? {
        var live = when {
            mark == null || running(mark, alive, now) -> mark
            alive -> afterMissed(mark, now, mark.volume)
            else -> afterKilled(mark, now, mark.volume)
        }
        if (!alive) live = live?.let { revived(it, now) }
        var plan = if (live == null) prune(slots, null, false, now).ahead else slots
        var at = now
        while (true) {
            live = live?.let { settled(it, at) }
            newTone(live, at, now)?.let { return it }
            val turn = when (val phase = live?.phase(at)) {
                is Phase.Tone -> phase.until
                is Phase.Quiet -> phase.until
                else -> Long.MAX_VALUE
            }
            if (live == null && plan.isEmpty()) return null
            at = maxOf(at, minOf(turn, plan.firstOrNull()?.atMs ?: Long.MAX_VALUE)) + LAG_MS
            live = live?.let { settled(it, at) }
            newTone(live, at, now)?.let { return it }
            val due = plan.firstOrNull()?.takeIf { it.atMs <= at } ?: continue
            live?.takeIf { yields(it, due.atMs, at) }?.let { ending ->
                live = afterMissed(ending, at, ending.volume)?.let { settled(it, at) }
            }
            newTone(live, at, now)?.let { return it }
            val running = live
            if (!tooOld(due, at) && (running == null || due.outranks(running.slot))) live = begin(running, due, at, at, 0, at)
            val pruned = prune(plan, live?.slot, live != null, at)
            plan = pruned.ahead
            live = live?.let { joined(it, pruned.skipped, at) }
        }
    }

    private fun settled(ring: Ring, now: Long): Ring? {
        val next = aside(ring, now)
        return when (val own = next.own(now)) {
            is Phase.Tone -> next.copy(toneAt = own.toneAt)
            is Phase.Quiet -> next.copy(rung = own.rung)
            Phase.Over -> afterMissed(next, now, ring.volume)?.let { settled(it, now) }
        }
    }

    private fun newTone(ring: Ring?, at: Long, now: Long): Long? {
        val phase = ring?.phase(at) as? Phase.Tone ?: return null
        val slot = heard(ring, phase)
        return (slot.atMs + phase.rung * slot.gapMin * MIN_MS).takeIf { it > now }
    }

    fun heard(ring: Ring, phase: Phase.Tone) = if (phase.beside) ring.beside!!.slot else ring.slot

    fun loudness(sinceMs: Long, full: Boolean): Float = when {
        full || sinceMs >= FULL_MS -> 1f
        sinceMs <= HALF_MS -> 0.1f + 0.4f * maxOf(0, sinceMs) / HALF_MS
        else -> 0.5f * 2f.pow((sinceMs - HALF_MS).toFloat() / (FULL_MS - HALF_MS))
    }

    // die letzten zwei Weckzeiten einer Reihe beginnen gleich mit voller Lautstärke, die erste nie
    fun sudden(rung: Int, count: Int) = rung > 0 && rung >= count - 2

    // null: weiter wie bisher
    fun nextStage(stage: Stage, silentMs: Long, broken: Boolean): Stage? = when {
        !broken && silentMs <= stage.patienceMs -> null
        stage == Stage.SONGS -> Stage.RINGTONE
        else -> Stage.SPARE
    }

    fun audible(stage: Stage, from: Int, to: Int, lengthMs: Int, playing: Boolean) = when {
        to != from -> true
        stage == Stage.SPARE -> playing
        // ein kurzer Ton in der Schleife kann bei jedem Nachsehen an derselben Stelle sein
        else -> stage == Stage.RINGTONE && playing && lengthMs in 1..3_000
    }

    // Rest bis zum Standardton in der letzten Weckzeit, ein stummes Lied fiele sonst nie auf
    fun songsLeftMs(ring: Ring, phase: Phase.Tone, now: Long): Long? =
        if (phase.rung == heard(ring, phase).count - 1) maxOf(0, phase.toneAt + SONGS_MS - now) else null

    // ohne Termin gilt jedes stop, lieber endet der falsche Wecker als keiner
    fun meant(ring: Ring, atMs: Long?) = atMs == null || atMs == ring.slot.atMs

    fun locked(slots: List<Slot>, now: Long) = slots.filter { it.lastMs > now && settled(it, now) }

    // ein freier Termin steht erst fest, wenn er klingelt
    private fun settled(slot: Slot, now: Long) = slot.atMs <= if (slot.free) now else now + LOCK_MS

    fun warned(slots: List<Slot>, now: Long) = slots.firstOrNull { it.atMs > now }

    // so lange vorher steht der Termin oben auf der Wecker-Seite
    fun near(slots: List<Slot>, now: Long) = slots.filter { it.atMs > now && it.atMs <= now + OFF_MS }

    fun wakeSoon(slots: List<Slot>, now: Long) = slots.any { it.atMs > now - it.maxMs && it.atMs <= now + LOCK_MS }

    // klingelt er schon, geht er nur noch mit Foto oder über die Ausgänge aus
    fun removable(slots: List<Slot>, atMs: Long, alarmId: String, now: Long): Slot? =
        slots.find { it.atMs == atMs && it.alarmId == alarmId && it.atMs > now && off(it, now) }

    // nach dem ersten Tipp steht an derselben Stelle schon der nächste Wecker oder „Doch klingeln“
    fun tapped(lastMs: Long, now: Long) = now - lastMs in 0 until TAP_MS

    // steht fest und ändert sich nicht mehr, auch wenn sein Alarm gerade erst unterwegs ist
    private fun kept(old: List<Slot>, now: Long) = old.filter { (it.lastMs > now || fresh(it, now)) && settled(it, now) }

    // was sein eigener Wecker in der Stunde schon gesperrt hat, gilt erst danach
    fun refused(old: List<Slot>, new: List<Slot>, now: Long, held: List<Slot> = emptyList()): List<Slot> {
        val busy = kept(old, now) + held
        return new.filter { slot ->
            slot.atMs <= now + LOCK_MS && busy.any { it.alarmId == slot.alarmId } && busy.none { it.sameAs(slot) }
        }
    }

    // old null: der alte Plan ist unlesbar, dann gilt der neue auch in der Sperrfrist
    // dropped: klingeln nicht mehr, auch wenn die Datenbank sie noch kennt
    fun freeze(
        old: List<Slot>?, new: List<Slot>, now: Long, held: List<Slot> = emptyList(), dropped: List<Slot> = emptyList(),
    ): List<Slot> {
        val wanted = new.filter { slot -> fresh(slot, now) && dropped.none { it.sameAs(slot) } }
        if (old == null) return wanted.sortedBy { it.atMs }
        val kept = kept(old, now)
        val busy = (kept + held).map { it.alarmId }.toSet()
        val (soon, later) = wanted.partition { it.atMs <= now + LOCK_MS }
        return (kept + soon.filter { it.alarmId !in busy }.map { it.copy(free = true) } + later).sortedBy { it.atMs }
    }

    fun passed(plan: Plan, ahead: List<Slot>, now: Long) =
        plan.copy(slots = ahead, fired = (plan.fired + (plan.slots - ahead.toSet())).filter { justFired(it, now) })

    fun replan(plan: Plan, new: List<Slot>, now: Long, held: List<Slot>, readable: Boolean = true): Plan {
        val dropped = plan.dropped.filter { off(it, now) }
        val fired = plan.fired.filter { justFired(it, now) }
        // abgelehnt bleibt einer nur, solange Mika ihn nicht wieder zurücknimmt
        val still = new.filter { slot -> silenced(slot, now) && plan.refused.any { it.sameAs(slot) } }
        val refused = (still + refused(plan.slots, new, now, held)).distinctBy { it.alarmId to it.atMs }
        val old = plan.slots.takeIf { readable }
        return Plan(freeze(old, new, now, held, dropped + refused + fired), dropped, refused, fired)
    }

    // fällt slot aus, hält nichts mehr auf, was Mika stattdessen gestellt hat
    fun released(plan: Plan, slot: Slot, now: Long, held: List<Slot>): List<Slot> {
        val busy = locked(plan.slots - slot, now) + held
        if (busy.any { it.alarmId == slot.alarmId }) return emptyList()
        return plan.refused.filter { r -> r.alarmId == slot.alarmId && r.atMs > now && plan.dropped.none { it.sameAs(r) } }
            .map { it.copy(free = true) }
    }

    fun skip(plan: Plan, slot: Slot, now: Long, held: List<Slot> = emptyList()): Plan {
        val back = released(plan, slot, now, held)
        return plan.copy(
            slots = (plan.slots - slot + back).sortedBy { it.atMs },
            dropped = plan.dropped + slot,
            refused = plan.refused.filter { r -> back.none { it.sameAs(r) } },
        )
    }

    // gilt bis zum nächsten Planen als frei, der Wecker kann inzwischen geändert sein
    fun back(plan: Plan, atMs: Long, alarmId: String, now: Long): Plan? {
        val slot = plan.dropped.find { it.atMs == atMs && it.alarmId == alarmId && it.atMs > now } ?: return null
        val again = slot.copy(free = slot.free || slot.atMs <= now + LOCK_MS)
        return plan.copy(
            slots = (plan.slots + again).sortedBy { it.atMs },
            dropped = plan.dropped - slot,
            refused = plan.refused.filterNot { it.sameAs(slot) },
        )
    }

    // danach folgen seine Termine dem nächsten Plan, bis dahin klingeln sie, auch ausgemachte; alarmId null: alle
    fun release(plan: Plan, alarmId: String?, now: Long, held: List<Slot>): Plan {
        val mine = { slot: Slot -> alarmId == null || slot.alarmId == alarmId }
        val quiet = { slot: Slot -> mine(slot) && held.none { it.alarmId == slot.alarmId } }
        val back = plan.dropped.filter { quiet(it) && it.atMs > now }
        return plan.copy(
            slots = (plan.slots + back).map { if (mine(it) && it.atMs > now) it.copy(free = true) else it }
                .sortedBy { it.atMs },
            dropped = plan.dropped - back.toSet(),
            refused = plan.refused.filterNot(quiet),
        )
    }
}
