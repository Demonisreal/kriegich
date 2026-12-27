package de.schritt.schritt.work

import de.schritt.schritt.work.WorkPlan.Done
import de.schritt.schritt.work.WorkPlan.Work

object WorkGuard {
    const val RING_MS = 10 * 60_000L
    const val KEEP_MS = 24 * 60 * 60_000L
    private const val MIN_MS = 60_000L
    private const val LAST_MS = 3 * MIN_MS
    private const val SLACK_MS = 5_000L
    private const val LONGEST_MIN = 120

    enum class Stand { WAITS, CALM, START, PHOTO, END }

    sealed interface Turn {
        data class On(val work: Work) : Turn
        data class Over(val done: Done?) : Turn
        data object No : Turn
    }

    fun fits(leadMin: Int, minutes: Int, gapMin: Int) =
        leadMin in 0..LONGEST_MIN && minutes in 10..LONGEST_MIN && gapMin in setOf(5, 10, 15)

    fun begin(id: String, leadMin: Int, minutes: Int, gapMin: Int, now: Long, clock: Long, boot: Int): Work {
        val startAt = now + leadMin * MIN_MS
        val dueAt = if (leadMin == 0) now + gapMin * MIN_MS else startAt
        return Work(id, startAt, minutes, gapMin, dueAt, clock = clock, boot = boot)
    }

    fun stand(work: Work, now: Long) = when {
        work.ringAt == null -> if (work.endAt == null) Stand.WAITS else Stand.CALM
        work.endAt == null -> Stand.START
        now < work.endAt -> Stand.PHOTO
        else -> Stand.END
    }

    fun due(work: Work, now: Long): Turn {
        val late = now - (work.ringAt ?: work.dueAt)
        return when {
            late >= RING_MS -> ended(work, now)
            late < 0 || work.ringAt != null -> Turn.On(work)
            else -> Turn.On(work.copy(ringAt = now, misses = 0))
        }
    }

    fun opened(work: Work, now: Long): Turn {
        val late = now - (work.ringAt ?: work.dueAt)
        return when {
            late >= RING_MS -> ended(work, now)
            work.ringAt != null || late < MIN_MS -> Turn.On(work)
            work.endAt == null -> Turn.On(work.copy(dueAt = now + work.gapMin * MIN_MS))
            work.endAt <= now -> ended(work, now)
            else -> Turn.On(calm(work, now))
        }
    }

    fun alarmMs(work: Work, now: Long): Long {
        val ringAt = work.ringAt ?: return work.dueAt
        val gap = work.gapMin * MIN_MS
        return minOf(ringAt + RING_MS, ringAt + ((now - ringAt) / gap + 1) * gap)
    }

    fun shot(work: Work, photo: String, last: String, now: Long): Turn {
        val taken = work.copy(shots = work.shots + 1, first = work.first ?: photo, latest = photo, last = last)
        val closing = work.endAt != null && now >= work.endAt - MIN_MS
        return if (closing) Turn.Over(done(taken, now, full = true)) else Turn.On(calm(taken, now))
    }

    fun miss(work: Work, now: Long): Turn =
        if (stand(work, now) == Stand.END) Turn.No else Turn.On(work.copy(misses = work.misses + 1))

    fun skip(work: Work, now: Long): Turn =
        if (stand(work, now) == Stand.END) Turn.No else Turn.On(calm(work, now))

    fun over(work: Work, now: Long): Turn =
        if (stand(work, now) == Stand.END) ended(work, now) else Turn.No

    fun ended(work: Work, now: Long): Turn.Over {
        val heardTo = work.ringAt?.let { minOf(now, it + RING_MS) }
        val full = heardTo != null && work.endAt != null && heardTo >= work.endAt
        return Turn.Over(done(work, heardTo ?: now, full))
    }

    private fun done(work: Work, endedAt: Long, full: Boolean) =
        if (!full && work.shots < 2) null
        else Done(work.id, endedAt, work.minutes, full, work.first, work.latest.takeIf { work.shots > 1 })

    fun shifted(work: Work, now: Long, clock: Long, boot: Int): Work {
        if (boot != work.boot) return work.copy(ringAt = work.ringAt?.coerceAtMost(now), clock = clock, boot = boot)
        val by = clock - work.clock
        if (by in -SLACK_MS..SLACK_MS) return work
        return work.copy(
            startAt = work.startAt + by,
            dueAt = work.dueAt + by,
            endAt = work.endAt?.plus(by),
            ringAt = work.ringAt?.plus(by),
            clock = clock,
        )
    }

    fun lost(work: Work, now: Long): Boolean {
        val longest = if (work.endAt == null) LONGEST_MIN else work.minutes
        return (work.endAt ?: work.dueAt) - now > longest * MIN_MS + SLACK_MS
    }

    fun stale(done: Done, now: Long) = now - done.endedAt > KEEP_MS

    private fun calm(work: Work, now: Long): Work {
        val endAt = work.endAt ?: (now + work.minutes * MIN_MS)
        val next = now + work.gapMin * MIN_MS
        return work.copy(endAt = endAt, dueAt = if (next > endAt - LAST_MS) endAt else next, ringAt = null, misses = 0)
    }
}
