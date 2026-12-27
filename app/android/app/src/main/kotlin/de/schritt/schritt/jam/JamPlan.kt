package de.schritt.schritt.jam

import android.util.Log

// was der Alarm mitträgt: note ist die nächste Meldung zum Losgehen, falls die Datei dann nicht zu lesen ist
data class Carry(val note: Note? = null, val tries: Int = 0, val said: String? = null)

// was das Handy dazu tut, in den Tests ein anderes
interface JamDesk {
    fun now(): Long
    fun read(): List<Trip>
    fun write(trips: List<Trip>)

    // wann Fotowecker und Aufräum-Runde klingeln
    fun bells(): List<Long>

    // Vorstufen des Fotoweckers und Medikamente, sie teilen sich das Kontingent im Ruhezustand
    fun quota(): List<Long>
    fun ringing(): Boolean
    fun fetch(roads: List<String>): Haul
    fun post(note: Note)
    fun cancel(tripId: String)

    // atMs null: kein Alarm mehr; der von again fällt immer weg
    fun arm(atMs: Long?, carry: Carry)

    // neben dem Alarm von arm, nicht statt seiner
    fun again(atMs: Long, carry: Carry)
}

class JamPlan(private val desk: JamDesk) {
    fun give(ways: List<Way>) = synchronized(LOCK) {
        val now = desk.now()
        val old = runCatching { desk.read() }.getOrElse {
            Log.w("schritt", "Wege mit Autobahn unlesbar, werden ersetzt: ${it.javaClass.simpleName}")
            null
        }
        val trips = Jam.given(old.orEmpty(), ways, now)
        old.orEmpty().map { it.way }.filter { was -> trips.none { it.way.same(was) } }.forEach { desk.cancel(it.id) }
        try {
            if (trips != old) desk.write(trips)
            arm(trips, Jam.next(trips, taken(), now), now)
        } catch (e: Exception) {
            // dann stellt Dart die Meldung selbst, zwei wären eine zu viel
            runCatching { desk.write(emptyList()) }
            desk.arm(null, Carry())
            throw e
        }
    }

    fun trips(): List<Trip> = synchronized(LOCK) { desk.read() }

    // von der Seite, dort wartet kein Wecker auf die Antwort
    fun look(ids: Collection<String>, front: () -> Boolean) {
        val asked = trips().filter { it.way.id in ids }
        settle(asked, haul(asked), front())
    }

    fun wake(carry: Carry) {
        try {
            val now = desk.now()
            val taken = taken()
            val asked = if (loud(now)) emptyList() else trips().filter { Jam.due(it, taken, now) }
            settle(asked, haul(asked), said = carry.said)
        } catch (e: Exception) {
            Log.e("schritt", "Stau nicht geprüft: ${e.javaClass.simpleName}")
            rescue(carry)
        }
    }

    // die Datei oder der Schlüssel hakt: bald noch mal, und die Meldung zum Losgehen kommt trotzdem
    private fun rescue(carry: Carry) {
        val now = desk.now()
        val note = carry.note?.takeIf { now < it.leaveMs }
        val due = note != null && now >= note.leaveMs - Jam.AHEAD_MS
        val loud = loud(now)
        if (due && !loud) desk.post(note.copy(word = Jam.soonWord(note.leaveMs, now)))
        val rest = note?.takeIf { !due || loud }
        val again = (now + AGAIN_MS).takeIf { carry.tries < MOST_TRIES || due && loud }
        val leave = rest?.let { it.leaveMs - Jam.AHEAD_MS }?.takeIf { it > now }
        val at = listOfNotNull(again, leave).minOrNull() ?: return
        // bis zum Losgehen ist es oft lange hin, danach zählen die Versuche neu
        val tries = if (at == leave) 0 else carry.tries + 1
        val next = Carry(rest, tries, if (due && !loud) note.tripId else carry.said)
        // nach Neustart, Update oder Uhrstellen steht der alte Alarm samt Meldung vielleicht noch
        if (carry.note == null) desk.again(at, next) else desk.arm(at, next)
    }

    private fun haul(asked: List<Trip>) = if (asked.isEmpty()) null else desk.fetch(asked.flatMap { it.way.roads })

    // auch kurz vor dem Klingeln, ein Abruf hielte sonst den Wecker auf
    private fun loud(now: Long) = desk.ringing() || desk.bells().any { it - now in -BELL_MS..BELL_MS }

    private fun taken() = desk.bells() + desk.quota()

    private fun settle(asked: List<Trip>, haul: Haul?, front: Boolean = false, said: String? = null) = synchronized(LOCK) {
        val now = desk.now()
        val loud = loud(now)
        val ways = asked.map { it.way }
        // während des Abrufs kann sich ein Weg geändert haben, dann gilt die Antwort nicht für ihn
        val turned = desk.read().filter { it.way.atMs > now }
            .map { if (it.way.id == said) it.copy(left = true, kept = it.kept ?: 0) else it }
            .map { if (haul != null && it.way in ways) Jam.heard(it, haul, now) else it }
            .map { it to Jam.turn(it, now, front) }
        val notes = turned.mapNotNull { it.second.second }
        val trips = turned.map { (before, after) -> if (loud) before else after.first }
        // erst sichern, sonst käme nach einem Fehler dieselbe Meldung immer wieder
        desk.write(trips)
        if (!loud) notes.forEach(desk::post)
        val next = Jam.next(trips, taken(), now)
        arm(trips, if (!loud) next else if (notes.isEmpty()) next?.coerceAtLeast(now + AGAIN_MS) else now + AGAIN_MS, now)
    }

    private fun arm(trips: List<Trip>, at: Long?, now: Long) = desk.arm(at, Carry(Jam.following(trips, now)))

    companion object {
        private val LOCK = Any()
        const val AGAIN_MS = 2 * 60_000L
        const val MOST_TRIES = 5
        private const val BELL_MS = 60_000L
    }
}
