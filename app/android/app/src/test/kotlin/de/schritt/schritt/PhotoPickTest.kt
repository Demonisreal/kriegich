package de.schritt.schritt

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.time.LocalDateTime

class PhotoPickTest {
    @get:Rule
    val folder = TemporaryFolder()

    private fun targets(count: Int) = List(count) { File(folder.root, "month/$it.jpg") }
    private fun parts(targets: List<File>) = targets.map { File("${it.path}.1") }
    private fun left() = File(folder.root, "month").list().orEmpty().sorted()

    @Test
    fun mehrAlsPfadeFallenWegAbgebrochenIstNull() {
        assertEquals(listOf("a", "b"), chosen(listOf("a", "b", "c"), 2))
        assertEquals(listOf("a"), chosen(listOf("a"), 2))
        assertEquals(null, chosen(emptyList<String>(), 2))
    }

    @Test
    fun mehrereLiegenInDerReihenfolgeDa() {
        val targets = targets(3)
        val parts = parts(targets)
        val read = writeAll(parts) { i, part -> part.writeText("$i"); true }
        assertEquals(listOf("0.jpg.1", "1.jpg.1", "2.jpg.1"), left())
        assertTrue(moveAll(parts, targets, read))
        assertEquals(listOf("0", "1", "2"), targets.map { it.readText() })
        assertEquals(listOf("0.jpg", "1.jpg", "2.jpg"), left())
    }

    @Test
    fun einUnlesbaresFotoHaeltDieAnderenNichtAuf() {
        val targets = targets(3)
        val parts = parts(targets)
        val read = writeAll(parts) { i, part -> (i != 1).also { if (it) part.writeText("$i") } }
        assertEquals(listOf(true, false, true), read)
        assertTrue(moveAll(parts, targets, read))
        assertEquals(listOf("0.jpg", "2.jpg"), left())
    }

    @Test
    fun istDerSpeicherVollBleibtKeinsLiegen() {
        val parts = parts(targets(3))
        assertThrows(IOException::class.java) {
            writeAll(parts) { i, part ->
                part.writeText("$i")
                if (i == 1) throw IOException() else true
            }
        }
        assertEquals(emptyList<String>(), left())
    }

    @Test
    fun scheitertDasUmbenennenBleibtKeinsLiegen() {
        val targets = targets(3)
        val parts = parts(targets)
        val read = writeAll(parts) { i, part -> part.writeText("$i"); true }
        // dort liegt schon ein Ordner mit Inhalt
        File(targets[1], "x").mkdirs()
        assertFalse(moveAll(parts, targets, read))
        assertEquals(listOf("1.jpg"), left())
    }

    private val now = LocalDateTime.of(2026, 12, 22, 18, 0)

    private fun day(stamp: String?, now: LocalDateTime = this.now) = takenDay(stamp, now)

    @Test
    fun langeKantePasstGenau() {
        assertEquals(1600 to 1200, fitted(16320, 12240, 1600))
        assertEquals(1200 to 1600, fitted(12240, 16320, 1600))
        assertEquals(1600 to 1199, fitted(1601, 1200, 1600))
        assertEquals(1600 to 1600, fitted(3000, 3000, 1600))
    }

    @Test
    fun kleineBleibenWieSieSind() {
        assertEquals(1600 to 900, fitted(1600, 900, 1600))
        assertEquals(640 to 480, fitted(640, 480, 1600))
        assertEquals(1 to 1, fitted(1, 1, 1600))
    }

    @Test
    fun langeBildschirmfotosWerdenNichtGestaucht() {
        assertEquals(1080 to 2340, fitted(1080, 2340, 6900))
        assertEquals(1080 to 6480, fitted(1080, 6480, 6900))
        // zu lang bleibt zu lang, das sagt dann die App
        assertEquals(745 to 6900, fitted(1080, 10_000, 6900))
    }

    @Test
    fun schmaleBehaltenMindestensEinenPunkt() {
        assertEquals(1600 to 1, fitted(20_000, 3, 1600))
        assertEquals(1 to 1600, fitted(3, 20_000, 1600))
        // Breite mal Kante passt hier nicht mehr in 32 Bit
        assertEquals(1600 to 1600, fitted(2_000_000, 2_000_000, 1600))
    }

    @Test
    fun aufnahmetag() {
        assertEquals("2026-12-05", day("2026:12:05 14:30:12"))
        assertEquals("2024-02-29", day("2024:02:29 12:00:00"))
        assertEquals("2026-12-05", day("2026-12-05T14:30:12+01:00"))
    }

    @Test
    fun vorVierUhrZaehltDerVortag() {
        assertEquals("2026-12-04", day("2026:12:05 00:00:00"))
        assertEquals("2026-12-04", day("2026:12:05 03:59:59"))
        assertEquals("2026-12-05", day("2026:12:05 04:00:00"))
        assertEquals("2025-12-31", day("2026:01:01 01:15:00"))
        assertEquals("2024-02-29", day("2024:03:01 02:00:00"))
    }

    @Test
    fun unsinnigeAngabenZaehlenNicht() {
        for (stamp in listOf(
            null, "", "    :  :     :  :  ", "0000:00:00 00:00:00", "2026:13:01 10:00:00", "2026:02:30 10:00:00",
            "2025:02:29 10:00:00", "2026:12:05 24:00:00", "2026:12:05 10:60:00", "2026:12:05", "gestern",
        )) assertEquals("$stamp", "", day(stamp))
    }

    @Test
    fun zurueckgesetzteUhrDerKameraZaehltNicht() {
        assertEquals("", day("1970:01:01 12:00:00"))
        assertEquals("", day("1980:01:01 00:00:00"))
        assertEquals("", day("1994:12:31 23:00:00"))
        assertEquals("1995-01-01", day("1995:01:01 12:00:00"))
    }

    @Test
    fun ausDerZukunftGibtEsKeins() {
        assertEquals("2026-12-22", day("2026:12:22 23:59:00"))
        assertEquals("2026-12-22", day("2026:12:23 03:00:00"))
        assertEquals("", day("2026:12:23 04:00:00"))
        // um 2 Uhr nachts ist in der App noch gestern
        val night = LocalDateTime.of(2026, 12, 23, 2, 0)
        assertEquals("2026-12-22", day("2026:12:23 01:30:00", night))
        assertEquals("", day("2026:12:23 09:00:00", night))
    }
}
