package de.schritt.schritt.jam

import de.schritt.schritt.wake.Guard.clock
import java.time.ZoneId
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot

private const val MIN = 60_000L

data class Spot(val lat: Double, val lon: Double)

// slow: es stockt, aber ohne lesbare Minuten; toward: Fahrtrichtung in Worten, leer, wenn ihr nicht zu trauen ist
data class Report(
    val id: String,
    val road: String,
    val minutes: Int,
    val shut: Boolean,
    val line: List<Spot>,
    val slow: Boolean = false,
    val toward: String = "",
) {
    val tells get() = minutes > 0 || shut || slow
}

// Losgehen ohne Stau, so wie die App sie rechnet
data class Way(
    val id: String,
    val leaveMs: Long,
    val atMs: Long,
    val roads: List<String>,
    val from: Spot?,
    val to: Spot?,
) {
    fun same(other: Way) = id == other.id && leaveMs == other.leaveMs && roads == other.roads && from == other.from && to == other.to
}

// roads ohne minutes: zu wenig zum Rechnen; vague: auf dem Weg, aber ohne Minuten; unsure: ob es auf dem Weg liegt, ist nicht zu sagen
data class Look(
    val minutes: Int = 0,
    val roads: List<String> = emptyList(),
    val shut: List<String> = emptyList(),
    val vague: List<String> = emptyList(),
    val unsure: List<String> = emptyList(),
) {
    val shift get() = if (minutes <= Jam.MOST_MIN) minutes else 0
    val stuck get() = shut.isNotEmpty() || minutes > Jam.MOST_MIN
    val empty get() = minutes == 0 && shut.isEmpty() && vague.isEmpty() && unsure.isEmpty()
}

data class Trip(
    val way: Way,
    // bis hierhin sind Prüfzeiten erledigt
    val sinceMs: Long,
    val triedMs: Long = 0,
    val seenMs: Long = 0,
    val look: Look? = null,
    // so viele Minuten hat eine Meldung schon genannt
    val told: Int = 0,
    // weniger werden es nicht mehr, sobald sich die App einmal gemeldet hat
    val kept: Int? = null,
    // Sperrung oder sehr langer Stau ist gesagt
    val warned: Boolean = false,
    // „In 20 Minuten geht es los.“ ist durch
    val left: Boolean = false,
)

enum class Word { SOON, LATE, EARLIER, NOW, SHUT, STUCK }

// hint: Sperrung oder sehr langer Stau, der gerade auch gilt
data class Note(val tripId: String, val word: Word, val minutes: Int, val leaveMs: Long, val atMs: Long, val hint: Word? = null)

object Jam {
    const val MOST_MIN = 90
    const val MOST_ROADS = 5
    const val APART_MS = 10 * MIN
    private const val HOLDS_MS = 45 * MIN
    const val AHEAD_MS = 20 * MIN
    private const val LEAST_MIN = 5
    private const val MORE_MIN = 10
    // Orte sind auf rund 10 km gerundet, darunter ist die Richtung geraten
    private const val NEAR_KM = 20
    private const val SAME_KM = 0.5
    // im Kreis sagt die Richtung nichts
    private val RINGS = setOf("A10", "A100")

    fun km(a: Spot, b: Spot) =
        hypot((b.lon - a.lon) * cos(Math.toRadians((a.lat + b.lat) / 2)), b.lat - a.lat) * 111.195

    // null: nicht zu sagen
    private fun goes(line: List<Spot>, from: Spot, to: Spot): Boolean? {
        if (line.isEmpty() || line.first() == line.last()) return null
        val (first, last) = line.first() to line.last()
        // manche Linie wendet und läuft auf der Gegenseite zurück
        if (km(first, last) < line.zipWithNext(::km).sum() / 2) return null
        val wide = cos(Math.toRadians(first.lat)).let { it * it }
        return (last.lon - first.lon) * (to.lon - from.lon) * wide + (last.lat - first.lat) * (to.lat - from.lat) > 0
    }

    // manche Meldung ist nur ein Punkt, dann hilft eine andere mit derselben Richtung in Worten
    internal fun onWay(report: Report, all: List<Report>, from: Spot, to: Spot): Boolean? {
        val mid = report.line.getOrNull(report.line.size / 2) ?: return null
        val direct = km(from, to)
        if (km(from, mid) + km(mid, to) > direct + minOf(0.3 * direct, 45.0) + 15) return false
        if (report.road in RINGS || direct < NEAR_KM) return null
        return goes(report.line, from, to) ?: all
            .filter { report.toward.isNotEmpty() && it.road == report.road && it.toward == report.toward }
            .mapNotNull { goes(it.line, from, to) }.distinct().singleOrNull()
    }

    private fun off(spot: Spot, line: List<Spot>) = line.zipWithNext { a, b ->
        val wide = cos(Math.toRadians(spot.lat))
        val (x, y) = (b.lon - a.lon) * wide to b.lat - a.lat
        val along = if (a == b) 0.0 else ((spot.lon - a.lon) * wide * x + (spot.lat - a.lat) * y) / (x * x + y * y)
        val t = along.coerceIn(0.0, 1.0)
        km(spot, Spot(a.lat + t * (b.lat - a.lat), a.lon + t * (b.lon - a.lon)))
    }.minOrNull() ?: km(spot, line.first())

    // aneinander grenzen reicht nicht, der Anfang des einen muss im anderen liegen
    internal fun overlap(a: Report, b: Report): Boolean {
        fun inside(spot: Spot, line: List<Spot>) = off(spot, line) <= SAME_KM && km(spot, line.last()) > SAME_KM
        val (one, two) = a.line.first() to b.line.first()
        return a.road == b.road && (km(one, two) <= SAME_KM || inside(one, b.line) || inside(two, a.line))
    }

    fun weigh(all: List<Report>, from: Spot?, to: Spot?): Look {
        val once = all.filter { it.tells }.distinctBy { it.id }
        if (from == null || to == null) return Look(unsure = once.map { it.road }.distinct())
        val placed = once.map { it to onWay(it, all, from, to) }
        val mine = placed.filter { it.second == true }.map { it.first }
        // derselbe Stau steht oft bei zwei Quellen, dann gilt der größte Wert
        val counted = mine.filter { it.minutes > 0 }.sortedByDescending { it.minutes }
            .fold(emptyList<Report>()) { kept, next -> if (kept.any { overlap(it, next) }) kept else kept + next }
        val sum = counted.sumOf { it.minutes }.takeIf { it >= LEAST_MIN } ?: 0
        return Look(
            minutes = (sum + 4) / 5 * 5,
            roads = counted.map { it.road }.distinct(),
            shut = mine.filter { it.shut }.map { it.road }.distinct(),
            vague = mine.filter { it.slow && counted.none { jam -> overlap(jam, it) } }.map { it.road }.distinct(),
            unsure = placed.filter { it.second == null }.map { it.first.road }.distinct(),
        )
    }

    private fun clear(point: Long, taken: List<Long>): Long =
        taken.filter { abs(it - point) < APART_MS }.minOrNull()?.let { clear(it - APART_MS, taken) } ?: point

    // taken: Klingeln, Vorstufen des Fotoweckers und Medikamente, die gehen vor
    fun points(way: Way, taken: List<Long>): List<Long> =
        listOf(60, 35, 10).map { clear(way.leaveMs - it * MIN, taken) }.sorted()
            .foldRight(emptyList()) { point, kept -> if (kept.isEmpty() || kept.first() - point >= APART_MS) listOf(point) + kept else kept }

    // nach einer zurückgestellten Uhr läge sinceMs in der Zukunft
    private fun open(trip: Trip, taken: List<Long>, now: Long) =
        points(trip.way, taken).filter { it > minOf(trip.sinceMs, now) }

    fun due(trip: Trip, taken: List<Long>, now: Long) = now < trip.way.leaveMs && open(trip, taken, now).any { it <= now }

    fun shift(trip: Trip, now: Long): Int {
        val fresh = trip.look?.takeIf { now - trip.seenMs in 0 until HOLDS_MS }?.shift ?: 0
        return maxOf(fresh, trip.kept ?: 0)
    }

    fun leave(trip: Trip, now: Long) = trip.way.leaveMs - shift(trip, now) * MIN

    fun until(trip: Trip) = if (trip.kept != null) trip.way.atMs else trip.seenMs + HOLDS_MS

    fun next(trips: List<Trip>, taken: List<Long>, now: Long): Long? = trips.filter { now < it.way.leaveMs }.flatMap { trip ->
        open(trip, taken, now) + listOfNotNull((leave(trip, now) - AHEAD_MS).takeIf { !trip.left })
    }.minOrNull()?.coerceAtLeast(now)

    fun following(trips: List<Trip>, now: Long): Note? = trips.filter { !it.left && now < leave(it, now) }
        .minByOrNull { leave(it, now) }?.let { Note(it.way.id, Word.SOON, 0, leave(it, now), it.way.atMs) }

    fun soonWord(leaveMs: Long, now: Long) = if (now - (leaveMs - AHEAD_MS) > MIN) Word.LATE else Word.SOON

    // wer Zeit oder Strecke ändert, fängt von vorn an
    fun given(old: List<Trip>, ways: List<Way>, now: Long): List<Trip> = ways.filter { it.atMs > now }.map { way ->
        val before = old.find { it.way.same(way) }
        // eine Meldung, deren Zeit beim Planen schon vorbei ist, kommt nicht mehr
        before?.copy(way = way) ?: Trip(way, sinceMs = now, left = now >= way.leaveMs - AHEAD_MS)
    }

    fun heard(trip: Trip, haul: Haul, now: Long): Trip {
        val roads = trip.way.roads
        val tried = trip.copy(sinceMs = now, triedMs = now)
        val look = weigh(haul.reports.filter { it.road in roads }, trip.way.from, trip.way.to)
        if (look.empty && roads.any(haul.missing::contains)) return tried
        return tried.copy(seenMs = now, look = look, kept = trip.kept?.let { maxOf(it, look.shift) })
    }

    // front: Mika sieht es gerade auf der Seite
    fun turn(trip: Trip, now: Long, front: Boolean = false): Pair<Trip, Note?> {
        val way = trip.way
        if (now >= way.leaveMs) return trip.copy(left = true) to null
        val shift = shift(trip, now)
        val leave = leave(trip, now)
        val late = now - (leave - AHEAD_MS)
        val soon = !trip.left && late >= 0
        val jam = trip.look?.takeIf { it.stuck && now - trip.seenMs in 0 until HOLDS_MS }
            ?.let { if (it.shut.isEmpty()) Word.STUCK else Word.SHUT }
        val stuck = jam != null && !trip.warned
        val more = shift > 0 && (trip.told == 0 || shift >= trip.told + MORE_MIN)
        val next = trip.copy(
            told = if (more) shift else trip.told,
            kept = if (soon || stuck || more) shift else trip.kept,
            warned = trip.warned || stuck,
            left = trip.left || soon,
        )
        val earlier = if (leave <= now) Word.NOW else Word.EARLIER
        val word = when {
            soon -> if (more && !front || shift > 0 && late > MIN) earlier else soonWord(leave, now)
            more && !front -> earlier
            stuck && !front -> jam
            else -> return next to null
        }
        return next to Note(way.id, word, shift, leave, way.atMs, jam.takeIf { it != word })
    }

    private fun blocked(word: Word) =
        if (word == Word.SHUT) "Auf der Strecke ist gesperrt." else "Auf der Strecke ist sehr langer Stau."

    fun text(note: Note, zone: ZoneId): Pair<String, String> {
        val more = listOfNotNull("Stau auf der Strecke, etwa ${note.minutes} Minuten mehr.", note.hint?.let(::blocked)).joinToString(" ")
        val maps = "Schau vor dem Losgehen in Google Maps nach."
        val pack = note.hint?.let { "${blocked(it)} $maps" } ?: "Schau kurz, ob du alles hast."
        return when (note.word) {
            Word.SOON -> "In 20 Minuten geht es los." to pack
            Word.LATE -> "Um ${clock(note.leaveMs, zone)} geht es los." to pack
            Word.EARLIER -> "Fahr heute früher los." to "$more Los um ${clock(note.leaveMs, zone)}."
            Word.NOW -> "Fahr heute früher los." to "$more Am besten jetzt los."
            Word.SHUT, Word.STUCK -> blocked(note.word) to maps
        }
    }
}
