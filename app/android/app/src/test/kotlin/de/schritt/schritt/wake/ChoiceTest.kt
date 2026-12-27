package de.schritt.schritt.wake

import de.schritt.schritt.wake.Tones.Companion.STANDARD
import de.schritt.schritt.wake.Tones.Tone
import de.schritt.schritt.wake.WakePlan.Plan
import de.schritt.schritt.wake.WakePlan.Slot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.File

class ChoiceTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val min = 60_000L
    private lateinit var dir: File
    private lateinit var tones: Tones
    private lateinit var songs: List<Tone>

    @Before
    fun setUp() {
        dir = File(tmp.root, "wake/tones")
        tones = Tones(dir) { 10_000_000_000L }
        songs = listOf("eins", "zwei", "drei").map(::add)
    }

    private fun add(name: String) = tones.add(name, { ByteArrayInputStream(ByteArray(9)) }) { null }

    private fun Tones.choose(alarmId: String, vararg picked: String) = choose(alarmId, picked.toList(), emptyList())

    private fun Playlist.play(count: Int) = List(count) { next()?.name }

    private fun plays(alarmId: String, atMs: Long = 0, count: Int = 3) = Tones(dir).playlist(alarmId, atMs).play(count)

    // eine Klingelphase, so wie RingPlayer sie spielt
    private fun ring(alarmId: String, on: Tones = tones): String? {
        val playlist = on.playlist(alarmId, 0)
        val song = playlist.next()
        on.keepStand(playlist.stand, playlist.alarmId)
        return song?.name
    }

    private val file get() = File(dir, "choices.json")

    @Test
    fun ohneWahlImWechselWieBisher() {
        tones.keepStand(1)
        assertEquals(listOf("zwei", "drei", "eins"), plays("a"))
        tones.choose("a", songs[2].id)
        assertEquals(listOf("zwei", "drei", "eins"), plays("b"))
    }

    @Test
    fun dasFesteLiedFaengtNachDemEndeVonVornAn() {
        tones.choose("a", songs[2].id)
        assertEquals(listOf("drei", "drei", "drei"), plays("a"))
        assertEquals(mapOf("a" to listOf(songs[2].id)), tones.choices())
        tones.choose("a")
        assertEquals(listOf("eins", "zwei", "drei"), plays("a"))
        assertEquals(emptyMap<String, List<String>>(), tones.choices())
    }

    @Test
    fun mehrereLiederWechselnSichTagFuerTagAb() {
        tones.choose("a", songs[2].id, songs[0].id)
        assertEquals("eins", ring("a"))
        assertEquals("drei", ring("a", Tones(dir)))
        assertEquals("eins", ring("a", Tones(dir)))
        assertEquals(listOf("drei", "eins", "drei"), plays("a"))
        assertEquals(mapOf("a" to listOf(songs[2].id, songs[0].id)), tones.choices())
    }

    @Test
    fun jederWeckerHatSeinenEigenenStand() {
        tones.choose("a", songs[0].id, songs[1].id)
        tones.choose("b", songs[1].id, songs[2].id)
        assertEquals("eins", ring("a"))
        assertEquals("zwei", ring("b"))
        assertEquals("zwei", ring("a"))
        // im Wechsel zählt keiner von beiden mit
        assertEquals("eins", ring("c"))
        assertEquals("drei", ring("b"))
        assertEquals("zwei", ring("d"))
        assertEquals(2, tones.stand())
    }

    @Test
    fun kaputterOderFehlenderStandFaengtVornAn() {
        tones.choose("a", songs[1].id, songs[2].id)
        assertEquals("zwei", ring("a"))
        File(dir, "stand-a").writeText("kaputt")
        assertEquals("zwei", ring("a"))
        File(dir, "stand-a").delete()
        assertEquals("zwei", ring("a"))
        // lässt sich gar nicht öffnen
        File(dir, "stand-a").delete()
        File(dir, "stand-a").mkdirs()
        assertEquals(listOf("zwei", "drei"), plays("a", count = 2))
    }

    @Test
    fun standBleibtBeimAufraeumenUndGehtMitDemWecker() {
        tones.choose("a", songs[0].id, songs[1].id)
        tones.choose("b", songs[0].id, songs[1].id)
        ring("a")
        ring("b")
        tones.tidy(0)
        tones.drop("a", 1_000)
        tones.tidyChoices(1_000 + 9 * min, emptySet())
        tones.bringBack("a")
        assertEquals(listOf("zwei", "eins"), plays("a", count = 2))
        tones.drop("a", 1_000)
        tones.tidyChoices(1_000 + 60 * min, setOf("a"))
        assertEquals(true, File(dir, "stand-a").exists())
        tones.tidyChoices(1_000 + 60 * min, emptySet())
        assertEquals(false, File(dir, "stand-a").exists())
        assertEquals(listOf("zwei", "eins"), plays("b", count = 2))
    }

    @Test
    fun kaputteKommenNichtWiederUndNieEinAnderesLied() {
        tones.choose("a", songs[0].id, songs[1].id)
        val playlist = tones.playlist("a", 0)
        playlist.ended(playlist.next()!!, 200)
        assertEquals(listOf("zwei", "zwei"), playlist.play(2))
        playlist.failed(songs[1])
        // danach kommt der Standardton
        assertNull(playlist.next())
    }

    @Test
    fun entferntesLiedFehltNurInDerAuswahl() {
        tones.choose("a", songs[0].id, songs[1].id)
        tones.remove(songs[0].id, 1_000)
        assertEquals(listOf("zwei", "zwei"), plays("a", count = 2))
        assertEquals(mapOf("a" to listOf(songs[1].id)), tones.choices())
        // endgültig weg, das andere hält die Wahl
        tones.tidy(1_000 + 60 * min)
        tones.tidyChoices(1_000 + 60 * min, emptySet())
        assertEquals(mapOf("a" to listOf(songs[1].id)), tones.choices())
        tones.remove(songs[1].id, 0)
        assertEquals(listOf("drei", "drei"), plays("a", count = 2))
    }

    @Test
    fun fehlendesLiedGehtImWechselWeiter() {
        tones.choose("a", songs[1].id)
        tones.remove(songs[1].id, 1_000)
        assertEquals(listOf("eins", "drei", "eins"), plays("a"))
        assertEquals(emptyMap<String, List<String>>(), tones.choices())
        // „Rückgängig“ stellt beides her
        tones.restore(songs[1].id)
        assertEquals(listOf("zwei", "zwei", "zwei"), plays("a"))
        assertEquals(mapOf("a" to listOf(songs[1].id)), tones.choices())
    }

    @Test
    fun standardtonSpieltNieEinLied() {
        tones.choose("a", STANDARD)
        assertNull(tones.playlist("a", 0).next())
        assertEquals(mapOf("a" to listOf(STANDARD)), tones.choices())
        assertEquals("eins", tones.playlist("b", 0).next()?.name)
    }

    @Test
    fun standardtonGehtAuchOhneLieder() {
        val empty = Tones(File(tmp.root, "leer"))
        empty.choose("a", STANDARD)
        assertEquals(mapOf("a" to listOf(STANDARD)), empty.choices())
        assertNull(empty.playlist("a", 0).next())
        assertNull(empty.playlist("b", 0).next())
    }

    @Test
    fun unlesbareWahlZaehltAlsImWechselUndLaesstSichNeuTreffen() {
        for (junk in listOf("", "{", "[]", "{\"a\":5}", "{\"a\":{\"tone\":\"weg\"}}", "{\"a\":{\"tones\":5}}", "{\"a\":{\"tones\":[null]}}", "\u0000\u0000")) {
            tones.choose("a", songs[2].id)
            assertEquals(listOf("drei", "drei"), plays("a", count = 2))
            file.writeText(junk)
            assertEquals(junk, listOf("eins", "zwei", "drei"), plays("a"))
            assertEquals(junk, emptyMap<String, List<String>>(), tones.choices())
        }
        file.delete()
        // lässt sich gar nicht öffnen
        file.mkdirs()
        assertEquals(listOf("eins", "zwei", "drei"), plays("a"))
    }

    @Test
    fun gesperrterTerminKlingeltMitDerAltenWahl() {
        val locked = 100 * min
        tones.choose("a", songs[0].id)
        tones.choose("a", listOf(songs[1].id), listOf(locked))
        assertEquals("eins", tones.playlist("a", locked).next()?.name)
        assertEquals("zwei", tones.playlist("a", locked + min).next()?.name)
        assertEquals(mapOf("a" to listOf(songs[1].id)), tones.choices())
        // noch einmal geändert, der gesperrte bleibt trotzdem bei der ersten
        tones.choose("a", listOf(STANDARD), listOf(locked))
        assertEquals("eins", tones.playlist("a", locked).next()?.name)
        assertNull(tones.playlist("a", locked + min).next())
        // am nächsten Tag sperrt der nächste, dann zählt die Wahl von inzwischen
        tones.choose("a", listOf(songs[2].id), listOf(locked + 1_440 * min))
        assertNull(tones.playlist("a", locked + 1_440 * min).next())
        assertEquals("drei", tones.playlist("a", locked + 2_880 * min).next()?.name)
    }

    @Test
    fun gesperrterTerminBehaeltMehrereLieder() {
        val locked = 100 * min
        tones.choose("a", songs[0].id, songs[1].id)
        tones.choose("a", listOf(songs[2].id), listOf(locked))
        assertEquals(listOf("eins", "zwei", "eins"), plays("a", locked))
        assertEquals(listOf("drei", "drei"), plays("a", locked + min, 2))
    }

    @Test
    fun ausDemWechselHerausBleibtDerGesperrteImWechsel() {
        tones.choose("a", listOf(songs[2].id), listOf(100 * min))
        assertEquals(listOf("eins", "zwei"), plays("a", 100 * min, 2))
        assertEquals(listOf("drei", "drei"), plays("a", 101 * min, 2))
        tones.choose("b", songs[2].id)
        tones.choose("b", emptyList(), listOf(100 * min))
        assertEquals(listOf("drei", "drei"), plays("b", 100 * min, 2))
        tones.tidyChoices(0, setOf("b"))
        assertEquals(listOf("drei", "drei"), plays("b", 100 * min, 2))
        assertEquals(listOf("eins", "zwei"), plays("b", 101 * min, 2))
    }

    @Test
    fun freigegebenerTerminVorDemGesperrtenKlingeltMitDerNeuenWahl() {
        tones.choose("a", songs[0].id)
        // um 06:20 von 07:00 auf 06:50, danach fällt 07:00 per Notabschaltung aus
        tones.choose("a", listOf(songs[1].id), listOf(420 * min))
        assertEquals("zwei", tones.playlist("a", 410 * min).next()?.name)
        assertEquals("eins", tones.playlist("a", 420 * min).next()?.name)
    }

    @Test
    fun laufenderUndGesperrterBehaltenJeIhreWahl() {
        val first = Slot("a", "kaffee", 30 * min, 5, 3, 5)
        val moved = first.copy(atMs = 85 * min)
        val plan = Guard.replan(Plan(listOf(first)), listOf(moved), 0, emptyList())
        assertEquals(listOf(first, moved), plan.slots)
        assertEquals(listOf(moved), Guard.locked(plan.slots - first, 31 * min))

        tones.choose("a", songs[0].id)
        tones.choose("a", listOf(songs[1].id), listOf(first.atMs))
        tones.choose("a", listOf(songs[2].id), listOf(first.atMs, moved.atMs))
        assertEquals("eins", tones.playlist("a", first.atMs).next()?.name)
        assertEquals("zwei", tones.playlist("a", moved.atMs).next()?.name)
        assertEquals("drei", tones.playlist("a", moved.atMs + 1_440 * min).next()?.name)
    }

    @Test
    fun geloeschterWeckerZeigtKeineWahlMehr() {
        tones.choose("a", songs[2].id)
        tones.drop("a", 1_000)
        assertEquals(emptyMap<String, List<String>>(), tones.choices())
        tones.choose("a", songs[2].id)
        tones.tidyChoices(1_000 + 60 * min, emptySet())
        assertEquals(mapOf("a" to listOf(songs[2].id)), tones.choices())
    }

    @Test
    fun geloeschterWeckerVerliertDieWahlErstNachDemRueckgaengig() {
        tones.choose("a", songs[2].id)
        tones.choose("b", STANDARD)
        tones.drop("a", 1_000)
        tones.tidyChoices(1_000 + 9 * min, emptySet())
        tones.bringBack("a")
        tones.tidyChoices(1_000 + 60 * min, emptySet())
        assertEquals(mapOf("a" to listOf(songs[2].id), "b" to listOf(STANDARD)), tones.choices())

        tones.drop("a", 1_000)
        // sein gesperrter Termin klingelt noch
        tones.tidyChoices(1_000 + 60 * min, setOf("a"))
        assertEquals("drei", tones.playlist("a", 0).next()?.name)
        tones.tidyChoices(1_000 + 60 * min, emptySet())
        assertEquals(mapOf("b" to listOf(STANDARD)), tones.choices())
        tones.drop("unbekannt", 0)
        tones.bringBack("unbekannt")
        assertEquals(mapOf("b" to listOf(STANDARD)), tones.choices())
    }

    @Test
    fun aufraeumenLaesstDieWahlStehen() {
        tones.choose("a", songs[2].id)
        tones.choose("b", songs[0].id)
        tones.tidy(0)
        assertEquals(setOf("a", "b"), tones.choices().keys)
        tones.remove(songs[0].id, 0)
        tones.tidyChoices(9 * min, emptySet())
        tones.restore(songs[0].id)
        assertEquals(setOf("a", "b"), tones.choices().keys)
        // ist das Lied endgültig weg, geht die Wahl mit
        tones.remove(songs[0].id, 0)
        tones.tidy(10 * min)
        tones.tidyChoices(10 * min, emptySet())
        assertEquals(setOf("a"), tones.choices().keys)
        assertEquals(false, file.readText().contains(songs[0].id))
    }

    @Test
    fun alteEinzelwahlBleibtLesbar() {
        file.writeText(
            """{"a":{"tone":"${songs[1].id}"},"b":{"tone":"standard","locked":{"5000":"${songs[0].id}","6000":""}},"c":{"locked":{}}}"""
        )
        assertEquals(mapOf("a" to listOf(songs[1].id), "b" to listOf(STANDARD)), tones.choices())
        assertEquals(listOf("eins", "eins"), plays("b", 5_000, 2))
        assertEquals(listOf("eins", "zwei"), plays("b", 6_000, 2))
        assertNull(tones.playlist("b", 5_001).next())
        // neu gespeichert gilt der gesperrte weiter
        tones.choose("b", listOf(songs[2].id), listOf(5_000))
        assertEquals(listOf("eins", "eins"), plays("b", 5_000, 2))
        assertEquals(listOf("drei", "drei"), plays("b", 5_001, 2))
        assertEquals(listOf("zwei", "zwei"), plays("a", count = 2))
    }

    @Test
    fun lesbareWahlInDerFassungVonHeute() {
        val (one, two, three) = songs.map { it.id }
        file.writeText("""{"a":{"tones":["$one","$three"],"locked":{"5000":["$two"],"6000":[],"7000":["standard"]}}}""")
        assertEquals(mapOf("a" to listOf(one, three)), tones.choices())
        assertEquals(listOf("eins", "drei", "eins"), plays("a"))
        assertEquals(listOf("zwei", "zwei"), plays("a", 5_000, 2))
        assertEquals(listOf("eins", "zwei"), plays("a", 6_000, 2))
        assertNull(tones.playlist("a", 7_000).next())
    }
}
