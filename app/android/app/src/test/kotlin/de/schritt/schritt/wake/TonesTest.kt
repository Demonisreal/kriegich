package de.schritt.schritt.wake

import de.schritt.schritt.wake.Tones.Refused
import de.schritt.schritt.wake.Tones.Tone
import de.schritt.schritt.wake.Tones.Why
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream

class TonesTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val song = ByteArray(200_000) { it.toByte() }
    private var free = 10_000_000_000L
    private lateinit var dir: File
    private lateinit var tones: Tones

    @Before
    fun setUp() {
        dir = File(tmp.root, "wake/tones")
        tones = Tones(dir) { free }
    }

    private fun add(name: String, source: InputStream = ByteArrayInputStream(song), flaw: (File) -> Why? = { null }) =
        tones.add(name, { source }, flaw)

    private fun refused(name: String, source: InputStream = ByteArrayInputStream(song), flaw: (File) -> Why? = { null }) =
        assertThrows(Refused::class.java) { add(name, source, flaw) }.why

    private fun names() = tones.all().map { it.name }

    private fun files() = dir.list().orEmpty().filter { it != "tones.json" && it != "stand" }

    private fun list(vararg nrs: Int) = nrs.map { Tone("id$it", "lied$it", 1, it) }

    private fun Playlist.play(count: Int) = List(count) { next()?.nr }

    @Test
    fun jedeWeckzeitNimmtDasNaechsteLied() {
        assertEquals(1, Playlist(list(1, 2, 3), 0).next()?.nr)
        assertEquals(2, Playlist(list(1, 2, 3), 1).next()?.nr)
        assertEquals(1, Playlist(list(1, 2, 3), 3).next()?.nr)
        assertNull(Playlist(emptyList(), 0).next())
    }

    @Test
    fun nachDemEndeFolgtDasNaechste() {
        assertEquals(listOf(3, 1, 2, 3), Playlist(list(1, 2, 3), 2).play(4))
        assertEquals(listOf(1, 1), Playlist(list(1), 1).play(2))
    }

    @Test
    fun geloeschteUndNeueLiederVerschiebenDenStandNicht() {
        assertEquals(3, Playlist(list(1, 3), 2).next()?.nr)
        assertEquals(1, Playlist(list(1, 2), 3).next()?.nr)
        assertEquals(4, Playlist(list(1, 2, 4), 3).next()?.nr)
    }

    @Test
    fun durchgefalleneKommenInDieserPhaseNichtMehrDran() {
        val playlist = Playlist(list(1, 2, 3), 0)
        playlist.failed(playlist.next()!!)
        assertEquals(listOf(2, 3, 2), playlist.play(3))
        playlist.failed(list(2).single())
        assertEquals(3, playlist.next()?.nr)
        playlist.failed(list(3).single())
        assertNull(playlist.next())
    }

    @Test
    fun zuKurzGespieltZaehltAlsFehler() {
        val playlist = Playlist(list(1, 2), 0)
        playlist.ended(playlist.next()!!, 4_999)
        assertEquals(listOf(2, 2), playlist.play(2))
        playlist.ended(list(2).single(), 5_000)
        assertEquals(2, playlist.next()?.nr)
    }

    @Test
    fun hinzufuegenKopiertUndMerktDieReihenfolge() {
        val first = add("eins.mp3")
        add("zwei.mp3")
        assertEquals(listOf("eins.mp3", "zwei.mp3"), names())
        assertEquals(song.size.toLong(), first.bytes)
        assertArrayEquals(song, tones.file(first).readBytes())
        assertEquals(listOf(1, 2), Tones(dir).all().map { it.nr })
        assertEquals(2, files().size)
    }

    @Test
    fun geprueftWirdDieKopie() {
        var seen: ByteArray? = null
        add("eins.mp3") { seen = it.readBytes(); null }
        assertArrayEquals(song, seen)
        assertEquals(Why.unplayable, refused("notiz.txt") { Why.unplayable })
        assertEquals(Why.tooShort, refused("ping.mp3") { Why.tooShort })
        assertEquals(listOf("eins.mp3"), names())
        assertEquals(1, files().size)
    }

    @Test
    fun unterDerPlatzgrenzeWirdNichtsKopiert() {
        free = 500_000_000 - 1
        assertEquals(Why.noSpace, refused("gross.flac"))
        assertEquals(emptyList<String>(), files())
        free = 500_000_000
        add("passt.mp3")
        // die Grenze wird erst mitten im Kopieren erreicht
        val draining = object : InputStream() {
            override fun read() = 1

            override fun read(b: ByteArray, off: Int, len: Int): Int {
                free -= len
                return len
            }
        }
        free = 501_000_000
        assertEquals(Why.noSpace, refused("endlos.wav", draining))
        assertEquals(listOf("passt.mp3"), names())
        assertEquals(1, files().size)
    }

    @Test
    fun abgebrochenesLesenLaesstNichtsZurueck() {
        val torn = object : InputStream() {
            var left = 3

            override fun read() = 1

            override fun read(b: ByteArray, off: Int, len: Int) = if (left-- > 0) len else throw IOException("weg")
        }
        assertEquals(Why.unreadable, refused("cloud.mp3", torn))
        assertEquals(Why.unreadable, assertThrows(Refused::class.java) {
            tones.add("weg.mp3", { throw SecurityException() }) { null }
        }.why)
        assertEquals(emptyList<String>(), files())
        assertEquals(emptyList<String>(), names())
    }

    @Test
    fun entfernenUndZurueckholen() {
        val (a, b) = listOf(add("a"), add("b"))
        tones.remove(a.id, 1_000)
        assertEquals(listOf("b"), names())
        assertTrue(tones.file(a).exists())
        assertTrue(tones.restore(a.id))
        assertEquals(listOf("a", "b"), names())
        tones.remove(b.id, 1_000)
        tones.tidy(1_000 + 9 * 60_000)
        assertTrue(tones.restore(b.id))
        tones.remove(b.id, 1_000)
        tones.tidy(1_000 + 10 * 60_000)
        assertFalse(tones.restore(b.id))
        assertEquals(listOf(a.id), files())
        assertFalse(tones.restore("unbekannt"))
    }

    @Test
    fun aufraeumenLoeschtNurReste() {
        val a = add("a")
        File(dir, "halb.part").writeText("x")
        File(dir, "verwaist").writeText("x")
        tones.keepStand(1)
        tones.tidy(0)
        assertEquals(listOf(a.id), files())
        assertEquals(1, tones.stand())
        assertEquals(listOf("a"), names())
    }

    @Test
    fun zerstoerteListeZaehltAlsLeerUndLaesstSichNeuFuellen() {
        add("a")
        for (junk in listOf("", "{", "[{\"id\":1}]", "\u0000\u0000")) {
            File(dir, "tones.json").writeText(junk)
            assertEquals(junk, emptyList<String>(), names())
        }
        add("b")
        assertEquals(listOf("b"), names())
        tones.tidy(0)
        assertEquals(1, files().size)
    }

    @Test
    fun ohneOrdnerIstDieListeLeer() {
        assertEquals(emptyList<Tone>(), tones.all())
        assertEquals(0, tones.stand())
        tones.tidy(0)
        tones.remove("x", 0)
    }

    @Test
    fun standUeberlebtDenNeustartUndMuell() {
        add("a")
        tones.keepStand(7)
        assertEquals(7, Tones(dir).stand())
        // eine Nummer über dem Stand, sonst wäre das neue Lied schon übersprungen
        assertEquals(8, add("b").nr)
        File(dir, "stand").writeText("kaputt")
        assertEquals(0, tones.stand())
    }

    @Test
    fun lesbareListeInDerFassungVonHeute() {
        dir.mkdirs()
        File(dir, "tones.json").writeText(
            """[{"id":"x","name":"Morgen.mp3","bytes":4200000,"nr":3},{"id":"y","name":"b","bytes":1,"nr":4,"removedAt":5}]"""
        )
        assertEquals(listOf(Tone("x", "Morgen.mp3", 4_200_000, 3)), tones.all())
    }
}
