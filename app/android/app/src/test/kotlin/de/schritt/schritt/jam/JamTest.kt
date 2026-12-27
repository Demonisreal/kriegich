package de.schritt.schritt.jam

import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class JamTest {
    private val berlin = ZoneId.of("Europe/Berlin")
    private val min = 60_000L
    private val start = Spot(50.9, 9.0)
    private val goal = Spot(50.4, 9.6)

    private fun at(time: String) = LocalDateTime.parse(time).atZone(berlin).toInstant().toEpochMilli()

    private fun clock(ms: Long) = Instant.ofEpochMilli(ms).atZone(berlin).toLocalTime().toString()

    // los um 09:25
    private fun way(
        leave: String = "2027-01-12T09:25", id: String = "a",
        roads: List<String> = listOf("A7"), from: Spot? = start, to: Spot? = goal,
    ) = at(leave).let { Way(id, it, it + 35 * min, roads, from, to) }

    private fun report(
        minutes: Int, id: String = "s1", road: String = "A7", shut: Boolean = false,
        line: List<Spot> = listOf(Spot(50.8, 9.1), Spot(50.7, 9.2), Spot(50.6, 9.3)),
        slow: Boolean = false, toward: String = "",
    ) = Report(id, road, minutes, shut, line, slow, toward)

    private fun onWay(line: List<Spot>, from: Spot, to: Spot, road: String = "A7") =
        Jam.onWay(report(9, road = road, line = line), emptyList(), from, to)

    // ein Stück der Strecke, vom Start aus gezählt in Zehnteln
    private fun piece(from: Double, to: Double) =
        listOf(from, to).map { Spot(50.9 - it * 0.05, 9.0 + it * 0.06) }

    private fun haul(vararg reports: Report) = Haul(reports.toList(), emptySet())

    private fun weigh(vararg reports: Report) = Jam.weigh(reports.toList(), start, goal)

    @Test
    fun aufDemWegNurInDerEigenenRichtungUndInDerNaehe() {
        val there = listOf(Spot(50.8, 9.1), Spot(50.7, 9.2), Spot(50.6, 9.3))
        assertEquals(true, onWay(there, start, goal))
        assertEquals(false, onWay(there.reversed(), start, goal))
        // Offenberg liegt weit hinter dem Ziel
        assertEquals(false, onWay(listOf(Spot(48.86, 12.86), Spot(48.74, 13.11)), start, goal))
        assertNull(onWay(listOf(Spot(50.7, 9.2), Spot(50.7, 9.2)), start, goal))
        assertNull(onWay(emptyList(), start, goal))
        // 14 km, dafür sind die Orte zu grob
        assertNull(onWay(listOf(Spot(50.9, 9.02), Spot(50.9, 9.08)), start, Spot(50.9, 9.2)))
        assertEquals(true, onWay(listOf(Spot(50.9, 9.02), Spot(50.9, 9.08)), start, Spot(50.9, 9.4)))
        assertNull(onWay(listOf(Spot(50.9, 9.0), Spot(50.91, 9.0)), start, start))
    }

    // A8 von Pforzheim bis Leonberg und auf der Gegenseite zurück, 8 Minuten
    @Test
    fun eineLinieHinUndZurueckHatKeineRichtung() {
        val there = listOf(Spot(48.908, 8.672), Spot(48.924, 8.752), Spot(48.866, 8.792), Spot(48.820, 8.903), Spot(48.788, 8.980))
        val back = listOf(Spot(48.825, 8.885), Spot(48.877, 8.789), Spot(48.924, 8.749), Spot(48.922, 8.738))
        val (karlsruhe, stuttgart) = Spot(49.0, 8.4) to Spot(48.8, 9.2)
        assertEquals(true, onWay(there, karlsruhe, stuttgart, "A8"))
        assertNull(onWay(there + back, karlsruhe, stuttgart, "A8"))
        assertNull(onWay(there + back, stuttgart, karlsruhe, "A8"))
        val look = Jam.weigh(listOf(report(8, road = "A8", line = there + back)), stuttgart, karlsruhe)
        assertEquals(Look(unsure = listOf("A8")), look)
    }

    @Test
    fun ellipseReichtFuenfzehnKilometerUeberDasZiel() {
        val far = Jam.km(start, goal)
        assertTrue(far in 65.0..75.0)
        fun beyond(lat: Double) = onWay(listOf(Spot(lat, 9.6), Spot(lat - 0.01, 9.61)), start, goal)
        // je Kilometer hinter dem Ziel wächst der Umweg um knapp zwei
        assertEquals(true, beyond(50.3))
        assertEquals(false, beyond(50.0))
    }

    @Test
    fun aufLangenWegenWaechstDerUmwegNichtMit() {
        val munich = Spot(48.1, 11.6)
        fun near(lat: Double, lon: Double) = onWay(listOf(Spot(lat, lon), Spot(lat - 0.05, lon + 0.05)), start, munich, "A3")
        // Würzburg liegt am Weg, Dresden nicht
        assertEquals(true, near(49.8, 9.9))
        assertEquals(false, near(51.0, 13.7))
    }

    @Test
    fun ringeRechnenNie() {
        val there = listOf(Spot(50.8, 9.1), Spot(50.6, 9.3))
        for (ring in listOf("A10", "A100")) assertNull(onWay(there, start, goal, ring))
        assertEquals(Look(unsure = listOf("A10")), weigh(report(20, road = "A10")))
    }

    @Test
    fun einPunktBekommtDieRichtungVonEinerAnderenMeldung() {
        val point = report(20, line = List(2) { Spot(50.7, 9.2) }, toward = "Marburg -> Fulda")
        val there = report(0, id = "bau", toward = "Marburg -> Fulda")
        val back = there.copy(id = "um", line = there.line.reversed())
        assertEquals(20, weigh(point, there).shift)
        assertEquals(Look(), weigh(point, back))
        // widersprechen sie sich, bleibt es offen, ebenso bei anderen Worten, anderer Autobahn und ohne Worte
        val open = Look(unsure = listOf("A7"))
        assertEquals(open, weigh(point, there, back))
        assertEquals(open, weigh(point, there.copy(toward = "Fulda -> Marburg")))
        assertEquals(open, weigh(point, there.copy(road = "A3")))
        assertEquals(open, weigh(point.copy(toward = ""), there.copy(toward = "")))
    }

    @Test
    fun summeZaehltJedeMeldungEinmalUndRundetAuf() {
        assertEquals(15, weigh(report(7, line = piece(1.0, 2.0)), report(4, id = "s2", line = piece(3.0, 4.0)), report(7)).minutes)
        val two = weigh(report(7), report(4, id = "s2", road = "A3"))
        assertEquals(listOf("A7", "A3") to 15, two.roads to two.minutes)
        // zu wenig zum Rechnen, die Seite nennt es „kein größerer Stau“
        assertEquals(Look(roads = listOf("A7")), weigh(report(4)))
        assertEquals(5, weigh(report(5)).shift)
        assertEquals(10, weigh(report(6)).shift)
        assertEquals(90, weigh(report(90)).shift)
        val stuck = weigh(report(91))
        assertEquals(0 to true, stuck.shift to stuck.stuck)
        val shut = weigh(report(20), report(0, id = "s2", shut = true))
        assertEquals(20, shut.shift)
        assertEquals(listOf("A7") to true, shut.shut to shut.stuck)
        assertEquals(0, weigh(report(95, shut = true)).shift)
    }

    @Test
    fun derselbeStauAusZweiQuellenZaehltEinmal() {
        fun sum(vararg pieces: Pair<Int, List<Spot>>) =
            weigh(*pieces.mapIndexed { i, (minutes, line) -> report(minutes, id = "s$i", line = line) }.toTypedArray()).minutes
        assertEquals(20, sum(20 to piece(1.0, 3.0), 10 to piece(2.0, 4.0)))
        assertEquals(20, sum(10 to piece(1.0, 3.0), 20 to piece(1.5, 2.0)))
        assertEquals(20, sum(20 to piece(1.0, 3.0), 20 to piece(1.0, 3.0)))
        // hintereinander sind es zwei
        assertEquals(30, sum(20 to piece(1.0, 3.0), 10 to piece(3.0, 4.0)))
        assertEquals(30, sum(20 to piece(1.0, 2.0), 10 to piece(5.0, 6.0)))
        assertFalse(Jam.overlap(report(5, line = piece(1.0, 3.0)), report(5, road = "A3", line = piece(1.0, 3.0))))
    }

    @Test
    fun ohneMinutenWirdNurGezeigt() {
        assertEquals(Look(vague = listOf("A7")), weigh(report(0, slow = true)))
        assertEquals(Look(), weigh(report(0)))
        assertEquals(Look(unsure = listOf("A7")), weigh(report(20, line = emptyList())))
    }

    @Test
    fun ohneMinutenEntfaelltNebenDemselbenStauMitMinuten() {
        val counted = report(20, line = piece(1.0, 3.0))
        val vague = report(0, id = "s2", line = piece(2.0, 4.0), slow = true)
        assertEquals(weigh(counted), weigh(counted, vague))
        assertEquals(listOf("A7"), weigh(counted, vague.copy(line = piece(5.0, 6.0))).vague)
        assertEquals(listOf("A3"), weigh(counted, vague.copy(road = "A3")).vague)
    }

    @Test
    fun ohneOrtOderRichtungWirdNurGezeigt() {
        assertEquals(Look(unsure = listOf("A7")), Jam.weigh(listOf(report(20)), null, goal))
        assertEquals(Look(unsure = listOf("A7")), Jam.weigh(listOf(report(20)), start, null))
        val point = listOf(Spot(50.7, 9.2), Spot(50.7, 9.2))
        assertEquals(Look(unsure = listOf("A7")), weigh(report(20, line = point)))
        assertEquals(0, weigh(report(20, line = point, shut = true)).shift)
    }

    @Test
    fun pruefzeiten() {
        fun times(vararg taken: String) = Jam.points(way(), taken.map { at("2027-01-12T$it") }).map(::clock)
        assertEquals(listOf("08:25", "08:50", "09:15"), times())
        assertEquals(listOf("08:25", "08:50", "09:15"), times("08:35", "09:00"))
        // neben Wecker-Vorstufe oder Medikament rückt der Punkt nach vorn
        assertEquals(listOf("08:25", "08:45", "09:15"), times("08:55"))
        assertEquals(listOf("08:20", "08:50", "09:15"), times("08:30"))
        assertEquals(listOf("08:20", "09:15"), times("08:30", "08:42", "08:52"))
        // zu nah beieinander: der spätere bleibt
        assertEquals(listOf("08:28", "09:15"), times("08:38", "08:47"))
    }

    @Test
    fun pruefzeitenUeberMitternachtUndZeitumstellung() {
        fun times(leave: String) = Jam.points(way(leave), emptyList()).map(::clock)
        assertEquals(listOf("23:30", "23:55", "00:20"), times("2027-01-13T00:30"))
        // am 28.03.2027 gibt es 02:00 bis 03:00 nicht, eine Stunde vor 03:30 ist 01:30
        assertEquals(listOf("01:30", "01:55", "03:20"), times("2027-03-28T03:30"))
        // am 31.10.2027 gibt es 02:00 bis 03:00 zweimal
        assertEquals(listOf("02:30", "02:55", "03:20"), times("2027-10-31T03:30"))
    }

    @Test
    fun naechsterWeckerUndFaelligkeit() {
        val early = at("2027-01-12T06:00")
        val trips = Jam.given(emptyList(), listOf(way(), way("2027-01-13T09:25", id = "b")), early)
        assertEquals("08:25", clock(Jam.next(trips, emptyList(), early)!!))
        val now = at("2027-01-12T08:25")
        assertEquals(listOf(true, false), trips.map { Jam.due(it, emptyList(), now) })
        val seen = Jam.heard(trips[0], haul(), now)
        assertFalse(Jam.due(seen, emptyList(), now))
        assertEquals("08:50", clock(Jam.next(listOf(seen), emptyList(), now)!!))
        // die Uhr wurde danach auf 08:00 zurückgestellt
        assertEquals("08:25", clock(Jam.next(listOf(seen), emptyList(), at("2027-01-12T08:00"))!!))
        // nach 08:50 kommt zuerst die Meldung um 09:05
        val later = Jam.heard(trips[0], haul(), at("2027-01-12T08:50"))
        assertEquals("09:05", clock(Jam.next(listOf(later), emptyList(), at("2027-01-12T08:50"))!!))
        // das Handy war aus: sofort, aber nach dem Losgehen gar nicht mehr
        assertEquals(at("2027-01-12T09:00"), Jam.next(trips.take(1), emptyList(), at("2027-01-12T09:00")))
        assertNull(Jam.next(trips.take(1), emptyList(), at("2027-01-12T09:25")))
        assertFalse(Jam.due(trips[0], emptyList(), at("2027-01-12T09:25")))
    }

    @Test
    fun nurVorbeiGeplantesKommtNichtMehr() {
        val now = at("2027-01-12T09:10")
        val trip = Jam.given(emptyList(), listOf(way()), now).single()
        assertTrue(trip.left)
        assertEquals("09:15", clock(Jam.next(listOf(trip), emptyList(), now)!!))
        assertEquals(trip to null, Jam.turn(trip, now))
        assertEquals(emptyList<Trip>(), Jam.given(emptyList(), listOf(way()), way().atMs))
    }

    @Test
    fun geaenderterWegFaengtVonVornAn() {
        val now = at("2027-01-12T08:25")
        val seen = Jam.turn(Jam.heard(Trip(way(), 0), haul(report(15)), now), now).first
        assertEquals(15, seen.told)
        assertEquals(seen, Jam.given(listOf(seen), listOf(way()), now).single())
        for (other in listOf(way("2027-01-12T10:00"), way(roads = listOf("A3")), way(to = start))) {
            assertEquals(Trip(other, now), Jam.given(listOf(seen), listOf(other), now).single())
        }
        assertEquals(emptyList<Trip>(), Jam.given(listOf(seen), emptyList(), now))
    }

    @Test
    fun standGiltFuenfundvierzigMinuten() {
        val now = at("2027-01-12T08:05")
        val seen = Jam.heard(Trip(way(), 0), haul(report(12)), now)
        assertEquals("09:10", clock(Jam.leave(seen, now)))
        assertEquals(15, Jam.shift(seen, now + 45 * min - 1))
        assertEquals(0, Jam.shift(seen, now + 45 * min))
        assertEquals(0, Jam.shift(seen, now - 1))
    }

    @Test
    fun ohneAntwortBleibtDerAlteStand() {
        val now = at("2027-01-12T08:05")
        val seen = Jam.heard(Trip(way(roads = listOf("A7", "A3")), 0), haul(report(12)), now)
        val lost = Haul(emptyList(), setOf("A3"))
        val after = Jam.heard(seen, lost, now + 20 * min)
        assertEquals(now to now + 20 * min, after.seenMs to after.triedMs)
        assertEquals(15, Jam.shift(after, now + 20 * min))
        // fehlt nur eine Autobahn, zählt der Stau auf der anderen
        val part = Jam.heard(seen, Haul(listOf(report(22)), setOf("A3")), now + 20 * min)
        assertEquals(25, Jam.shift(part, now + 20 * min))
        // ein kleiner Stau ist so gut wie keiner
        assertEquals(15, Jam.shift(Jam.heard(seen, Haul(listOf(report(3)), setOf("A3")), now + 20 * min), now + 20 * min))
        // eine fremde Autobahn stört nicht
        assertEquals(0, Jam.shift(Jam.heard(seen, Haul(emptyList(), setOf("A9")), now + 20 * min), now + 20 * min))
    }

    @Test
    fun meldungEinmalUndErstWiederAbZehnMehr() {
        fun step(trip: Trip, time: String, minutes: Int) =
            at("2027-01-12T$time").let { Jam.turn(Jam.heard(trip, haul(report(minutes)), it), it) }
        val (first, note) = step(Trip(way(), 0), "08:05", 12)
        assertEquals(
            "Fahr heute früher los." to "Stau auf der Strecke, etwa 15 Minuten mehr. Los um 09:10.",
            Jam.text(note!!, berlin),
        )
        val (second, quiet) = step(first, "08:25", 20)
        assertNull(quiet)
        assertEquals(15, second.told)
        assertEquals(25, step(second, "08:26", 25).second?.minutes)
        // einmal gemeldet, werden es nie weniger, auch nicht ohne Stau und mit altem Stand
        val less = step(second, "08:26", 5).first
        assertEquals("09:05", clock(Jam.leave(less, at("2027-01-12T08:26"))))
        assertEquals("09:05", clock(Jam.leave(less, at("2027-01-12T09:20"))))
        assertNull(Jam.turn(second, at("2027-01-12T08:27")).second)
    }

    @Test
    fun meldungZumLosgehenRuecktMitVor() {
        val seen = Jam.turn(Jam.heard(Trip(way(), 0), haul(report(15)), at("2027-01-12T08:25")), at("2027-01-12T08:25")).first
        assertEquals("08:50", clock(Jam.next(listOf(seen.copy(sinceMs = at("2027-01-12T08:50"))), emptyList(), at("2027-01-12T08:25"))!!))
        val (gone, note) = Jam.turn(seen, at("2027-01-12T08:50"))
        assertEquals("In 20 Minuten geht es los." to "Schau kurz, ob du alles hast.", Jam.text(note!!, berlin))
        assertEquals(15, gone.kept)
        assertNull(Jam.turn(gone, at("2027-01-12T08:51")).second)
        // der Stau ist weg oder der Stand zu alt, die Zeit wird trotzdem nicht mehr später
        val clear = Jam.heard(gone, haul(), at("2027-01-12T08:55"))
        assertEquals("09:10", clock(Jam.leave(clear, at("2027-01-12T08:55"))))
        assertEquals("09:10", clock(Jam.leave(clear, at("2027-01-12T09:50"))))
        assertEquals("09:05", clock(Jam.leave(Jam.heard(gone, haul(report(20)), at("2027-01-12T08:55")), at("2027-01-12T08:55"))))
    }

    @Test
    fun spaeterStauNenntDieZeitOderJetzt() {
        fun word(time: String, minutes: Int) =
            at("2027-01-12T$time").let { Jam.turn(Jam.heard(Trip(way(), 0), haul(report(minutes)), it), it) }
        val (soon, note) = word("08:50", 30)
        assertEquals(Word.EARLIER to "08:55", note!!.word to clock(note.leaveMs))
        assertEquals(30, soon.kept)
        val now = word("08:50", 35).second!!
        assertEquals("Stau auf der Strecke, etwa 35 Minuten mehr. Am besten jetzt los.", Jam.text(now, berlin).second)
        assertNull(word("09:25", 30).second)
    }

    @Test
    fun aufDerSeiteGesehenKommtNichtNochMal() {
        val now = at("2027-01-12T08:25")
        val (seen, note) = Jam.turn(Jam.heard(Trip(way(), 0), haul(report(15)), now), now, front = true)
        assertNull(note)
        assertEquals(15, seen.told)
        assertEquals(Word.SOON, Jam.turn(seen, at("2027-01-12T08:50"), front = true).second?.word)
        val (shut, none) = Jam.turn(Jam.heard(Trip(way(), 0), haul(report(0, shut = true)), now), now, front = true)
        assertNull(none)
        assertNull(Jam.turn(shut, now + min).second)
    }

    @Test
    fun sperrungOhneMinutenKommtEinmal() {
        val now = at("2027-01-12T08:25")
        val (told, note) = Jam.turn(Jam.heard(Trip(way(), 0), haul(report(0, shut = true)), now), now)
        assertEquals("Auf der Strecke ist gesperrt." to "Schau vor dem Losgehen in Google Maps nach.", Jam.text(note!!, berlin))
        assertEquals("09:25", clock(Jam.leave(told, now)))
        assertNull(Jam.turn(told, now + min).second)
        assertEquals(Word.STUCK, Jam.turn(Jam.heard(Trip(way(), 0), haul(report(95)), now), now).second?.word)
        assertEquals("Auf der Strecke ist sehr langer Stau.", Jam.text(Note("a", Word.STUCK, 0, 0, 0), berlin).first)
        // danach ist nur noch Stau, die Zeit zum Losgehen ist schon da
        val open = Jam.heard(told, haul(report(40)), at("2027-01-12T08:50"))
        assertEquals(Word.NOW, Jam.turn(open, at("2027-01-12T08:50")).second?.word)
        // und ohne Stau bleibt es bei 09:05
        assertEquals(Word.LATE, Jam.turn(told, at("2027-01-12T09:15")).second?.word)
    }

    @Test
    fun sperrungMitMinutenRuecktVorUndSagtBeides() {
        val now = at("2027-01-12T08:25")
        val (told, note) = Jam.turn(Jam.heard(Trip(way(), 0), haul(report(20, shut = true)), now), now)
        assertEquals(
            "Fahr heute früher los." to "Stau auf der Strecke, etwa 20 Minuten mehr. Auf der Strecke ist gesperrt. Los um 09:05.",
            Jam.text(note!!, berlin),
        )
        assertEquals("09:05", clock(Jam.leave(told, now)))
        assertNull(Jam.turn(told, now + min).second)
        // der Stau ist schon gesagt, die Sperrung noch nicht
        val jammed = Jam.turn(Jam.heard(Trip(way(), 0), haul(report(20)), now), now).first
        assertEquals(Word.SHUT, Jam.turn(Jam.heard(jammed, haul(report(20, shut = true)), now + min), now + min).second?.word)
    }

    @Test
    fun naechsteMeldungZumLosgehen() {
        val later = Trip(way("2027-01-13T09:25", id = "b"), 0)
        assertEquals("a", Jam.following(listOf(later, Trip(way(), 0)), 0)?.tripId)
        assertEquals("b", Jam.following(listOf(later, Trip(way(), 0, left = true)), 0)?.tripId)
        assertEquals("b", Jam.following(listOf(later, Trip(way(), 0)), at("2027-01-12T09:25"))?.tripId)
        assertNull(Jam.following(emptyList(), 0))
    }

    @Test
    fun verspaetetSagtDieMeldungDieUhrzeit() {
        fun title(time: String) = Jam.turn(Trip(way(), 0), at("2027-01-12T$time")).second?.let { Jam.text(it, berlin).first }
        assertEquals("In 20 Minuten geht es los.", title("09:05"))
        assertEquals("In 20 Minuten geht es los.", title("09:06"))
        assertEquals("Um 09:25 geht es los.", title("09:07"))
    }

    @Test
    fun gueltigeSperrungStehtAuchInDerMeldungZumLosgehen() {
        val now = at("2027-01-12T08:50")
        val told = Jam.turn(Jam.heard(Trip(way(), 0), haul(report(0, shut = true)), now), now).first
        val soon = Jam.turn(told, at("2027-01-12T09:05")).second!!
        assertEquals(
            "In 20 Minuten geht es los." to "Auf der Strecke ist gesperrt. Schau vor dem Losgehen in Google Maps nach.",
            Jam.text(soon, berlin),
        )
        val late = Jam.turn(Jam.heard(Trip(way(), 0), haul(report(95)), at("2027-01-12T09:10")), at("2027-01-12T09:10")).second!!
        assertEquals(
            "Um 09:25 geht es los." to "Auf der Strecke ist sehr langer Stau. Schau vor dem Losgehen in Google Maps nach.",
            Jam.text(late, berlin),
        )
        // der Stand ist zu alt
        val old = Jam.turn(told.copy(seenMs = at("2027-01-12T08:20")), at("2027-01-12T09:05")).second!!
        assertEquals("Schau kurz, ob du alles hast.", Jam.text(old, berlin).second)
        val both = Jam.text(Note("a", Word.EARLIER, 15, way().leaveMs, 0, Word.SHUT), berlin).second
        assertEquals("Stau auf der Strecke, etwa 15 Minuten mehr. Auf der Strecke ist gesperrt. Los um 09:25.", both)
    }

    @Test
    fun meldungenNennenWederZielNochOrtNochAutobahn() {
        for (word in Word.entries) {
            val (title, text) = Jam.text(Note("a", word, 15, 0, 0), berlin)
            assertFalse(Regex("A\\d|Marburg|Fulda").containsMatchIn("$title $text"))
        }
    }

    @Test
    fun standFuerDieSeite() {
        val now = at("2027-01-12T08:25")
        val seen = Jam.heard(Trip(way(), 0), haul(report(15), report(3, id = "p", line = List(2) { Spot(50.7, 9.2) })), now)
        assertEquals(
            mapOf(
                "id" to "a", "shift" to 15, "untilMs" to now + 45 * min, "minutes" to 15, "roads" to listOf("A7"),
                "shut" to emptyList<String>(), "vague" to emptyList<String>(), "unsure" to listOf("A7"), "seenMs" to now, "triedMs" to now,
            ),
            state(listOf(seen), now).single(),
        )
        assertEquals(way().atMs, state(listOf(seen.copy(kept = 15)), now).single()["untilMs"])
    }

    @Test
    fun wegAusDart() {
        val sent = mapOf(
            "id" to "a", "leaveMs" to 2L, "atMs" to 3, "roads" to List(7) { "A$it" },
            "from" to listOf(50.9, 9.0), "to" to null,
        )
        assertEquals(Way("a", 2, 3, List(5) { "A$it" }, start, null), readWay(sent))
    }
}
