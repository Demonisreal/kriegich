package de.schritt.schritt

import de.schritt.schritt.wake.Tones
import de.schritt.schritt.wake.Tones.Tone
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.IOException

class BathSongsTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private var chosen = list(1, 2, 3)

    private fun list(vararg nrs: Int) = nrs.map { Tone("id$it", "lied$it", 1, it) }

    private fun songs(last: Int = 0) = BathSongs({ chosen }, last).apply { reload() }

    private fun BathSongs.play(count: Int) = List(count) { next()?.nr }

    @Test
    fun einLiedNachDemAnderenUndVonVorn() {
        assertEquals(listOf(1, 2, 3, 1), songs().play(4))
        assertEquals(listOf(3, 1), songs(last = 2).play(2))
        chosen = list(7)
        assertEquals(listOf(7, 7), songs(last = 7).play(2))
    }

    @Test
    fun einTippGehtVomLetztenLiedAusWeiter() {
        val songs = songs()
        songs.play(2)
        songs.reload()
        assertEquals(3, songs.next()?.nr)
    }

    @Test
    fun ohneLiederFehlenSie() {
        chosen = emptyList()
        val songs = songs()
        assertNull(songs.next())
        assertEquals("noSongs", songs.lack)
        chosen = list(4)
        songs.reload()
        assertEquals(4, songs.next()?.nr)
    }

    @Test
    fun jedesKaputteLiedKommtNurEinmalDran() {
        val songs = songs(last = 1)
        val tried = generateSequence { songs.next()?.also(songs::failed)?.nr }.take(10).toList()
        assertEquals(listOf(2, 3, 1), tried)
        assertEquals("failed", songs.lack)
    }

    @Test
    fun sofortVerstummteLiederLaufenNichtImKreis() {
        val songs = songs()
        val tried = generateSequence { songs.next()?.also { songs.ended(it, 200) }?.nr }.take(10).toList()
        assertEquals(listOf(1, 2, 3), tried)
        assertEquals("failed", songs.lack)
    }

    @Test
    fun beimNaechstenTippBekommtEinKaputtesNochEineChance() {
        chosen = list(1)
        val songs = songs()
        songs.failed(songs.next()!!)
        assertNull(songs.next())
        songs.reload()
        assertEquals(1, songs.next()?.nr)
    }

    @Test
    fun geloeschteUndNeueLiederGeltenAbDemNaechstenTipp() {
        val songs = songs()
        assertEquals(1, songs.next()?.nr)
        chosen = list(1, 3, 4)
        songs.reload()
        assertEquals(listOf(3, 4, 1), songs.play(3))
    }

    @Test
    fun unlesbareListeZaehltNichtAlsLeer() {
        val songs = BathSongs({ throw IOException() }, 0)
        assertThrows(IOException::class.java) { songs.reload() }
    }

    @Test
    fun derStandDesWeckersBleibt() {
        val tones = Tones(tmp.root) { 10_000_000_000L }
        repeat(3) { tones.add("lied$it", { ByteArrayInputStream(ByteArray(9)) }) { null } }
        tones.keepStand(2)
        val songs = BathSongs(tones::all, 0).apply { reload() }
        val first = songs.next()!!
        songs.ended(first, 60_000)
        songs.failed(songs.next()!!)
        assertEquals(1, first.nr)
        assertEquals(2, tones.stand())
    }
}
