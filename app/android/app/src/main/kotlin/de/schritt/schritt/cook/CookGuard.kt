package de.schritt.schritt.cook

object CookGuard {
    const val AGAIN_MS = 5 * 60_000L
    const val OLD_MS = 6 * 60 * 60_000L
    private const val MIN_MS = 60_000L
    private const val BESIDE_MS = 10_000L
    private const val SLACK_MS = 5_000L
    private const val LONGEST_MIN = 600
    private const val MORE_MIN = 5
    private val GAPS_MS = listOf(2 * MIN_MS, 3 * MIN_MS)

    data class Timer(
        val id: String,
        val name: String,
        val minutes: Int,
        val endAt: Long,
        val dueAt: Long?,
        val rings: Int = 0,
    )

    data class Stove(val timers: List<Timer>, val clock: Long, val boot: Int)

    data class Bell(val stove: Stove, val told: List<Timer>, val missed: List<Timer>, val loud: Boolean)

    fun fits(minutes: Int) = minutes in 1..LONGEST_MIN

    fun start(stove: Stove, id: String, name: String, minutes: Int, now: Long): Stove {
        if (stove.timers.any { it.id == id && it.dueAt != null && !it.old(now) }) return stove
        val endAt = now + minutes * MIN_MS
        return stove.copy(timers = stop(stove, id).timers + Timer(id, name, minutes, endAt, endAt))
    }

    fun longer(stove: Stove, id: String, now: Long) = stove.each {
        val endAt = maxOf(it.endAt, now) + MORE_MIN * MIN_MS
        if (it.id == id) Timer(id, it.name, it.minutes + MORE_MIN, endAt, endAt) else it
    }

    fun stop(stove: Stove, id: String) = stove.copy(timers = stove.timers.filter { it.id != id })

    fun alarmMs(stove: Stove) = stove.timers.mapNotNull { it.dueAt }.minOrNull()

    fun due(stove: Stove, now: Long, wake: Boolean): Bell {
        val missed = stove.timers.filter { it.old(now) }
        val fresh = stove.each { if (it in missed) it.copy(dueAt = null) else it }
        val first = alarmMs(fresh)
        if (first == null || first > now) return Bell(fresh, emptyList(), missed, false)
        val until = if (wake) now else now + BESIDE_MS
        val told = fresh.timers.filter { it.dueAt != null && it.dueAt <= until }
        val next = fresh.each {
            when {
                it !in told -> it
                wake -> it.copy(dueAt = now + AGAIN_MS)
                else -> it.copy(dueAt = GAPS_MS.getOrNull(it.rings)?.plus(now), rings = it.rings + 1)
            }
        }
        return Bell(next, told, missed, !wake)
    }

    fun lateMin(timer: Timer, now: Long) = ((now - timer.endAt) / MIN_MS).coerceAtLeast(0)

    fun shifted(stove: Stove, now: Long, clock: Long, boot: Int): Stove {
        if (boot != stove.boot) return stove.each { booted(it, now) }.copy(clock = clock, boot = boot)
        val by = clock - stove.clock
        if (by in -SLACK_MS..SLACK_MS) return stove
        return stove.each { it.copy(endAt = it.endAt + by, dueAt = it.dueAt?.plus(by)) }.copy(clock = clock)
    }

    private fun booted(timer: Timer, now: Long): Timer {
        val longest = if (timer.dueAt == timer.endAt) timer.minutes * MIN_MS else AGAIN_MS
        if (timer.dueAt == null || timer.dueAt - now <= longest + SLACK_MS) return timer
        return timer.copy(endAt = minOf(timer.endAt, now), dueAt = now)
    }

    private fun Timer.old(now: Long) = dueAt != null && now - dueAt > OLD_MS

    private fun Stove.each(turn: (Timer) -> Timer) = copy(timers = timers.map(turn))
}
