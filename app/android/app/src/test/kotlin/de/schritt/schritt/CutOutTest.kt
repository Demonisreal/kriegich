package de.schritt.schritt

import com.google.android.gms.tasks.RuntimeExecutionException
import com.google.android.gms.tasks.TaskCompletionSource
import com.google.android.gms.tasks.Tasks
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException

class CutOutTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val cloth = 0xFF336699.toInt()

    private fun photo(width: Int, height: Int, on: (Int, Int) -> Boolean) =
        IntArray(width * height) { if (on(it % width, it / width)) cloth else 0 }

    @Test
    fun zuschnittSitztAmTeil() {
        assertEquals(Outline(2, 3, 7, 9), outline(photo(10, 20) { x, y -> x in 2..6 && y in 3..8 }, 10))
        assertEquals(Outline(0, 0, 4, 20), outline(photo(10, 20) { x, _ -> x < 4 }, 10))
        assertEquals(Outline(6, 15, 10, 20), outline(photo(10, 20) { x, y -> x > 5 && y > 14 }, 10))
    }

    @Test
    fun getrennteStueckeGehoerenZusammen() {
        val shoes = photo(20, 10) { x, y -> y in 4..7 && (x in 1..4 || x in 12..17) }
        assertEquals(Outline(1, 4, 18, 8), outline(shoes, 20))
    }

    @Test
    fun durchsichtigerSaumZaehltNicht() {
        val seam = photo(10, 10) { x, y -> x in 3..6 && y in 3..6 }
        seam[0] = 0x7FFFFFFF
        seam[99] = 0x01FFFFFF
        assertEquals(Outline(3, 3, 7, 7), outline(seam, 10))
        seam[0] = 0x80FFFFFF.toInt()
        assertEquals(Outline(0, 0, 7, 7), outline(seam, 10))
    }

    @Test
    fun zuWenigOderZuVielIstNichts() {
        fun covered(count: Int) = outline(photo(20, 50) { x, y -> y * 20 + x < count }, 20)
        assertNull(covered(0))
        assertNull(covered(49))
        assertEquals(Outline(0, 0, 20, 3), covered(50))
        assertEquals(Outline(0, 0, 20, 48), covered(950))
        assertNull(covered(951))
        assertNull(covered(1000))
    }

    @Test
    fun kruemelFallenWegSchuheBleibenZwei() {
        // 20 und 16 Pixel, dazu ein Krümel mit einem
        val shoes = photo(20, 10) { x, y -> y in 4..7 && (x in 1..5 || x in 12..15) || x == 18 && y == 1 }
        dropScraps(shoes, 20)
        assertEquals(Outline(1, 4, 16, 8), outline(shoes, 20))
        assertEquals(36, shoes.count { it != 0 })
    }

    @Test
    fun einZehntelBleibt() {
        fun kept(small: Int): Int {
            val two = photo(30, 10) { x, y -> x < 10 && y < 10 || x == 20 && y < small }
            dropScraps(two, 30)
            return two.count { it != 0 }
        }
        assertEquals(100, kept(9))
        assertEquals(110, kept(10))
    }

    @Test
    fun weicherRandGehtMitSeinerFlaeche() {
        val soft = 0x40336699
        val edged = photo(20, 10) { x, y -> x in 2..7 && y in 2..7 || x == 15 && y == 5 }
        edged[5 * 20 + 8] = soft
        edged[5 * 20 + 16] = soft
        edged[9 * 20 + 19] = soft
        dropScraps(edged, 20)
        assertEquals(soft, edged[5 * 20 + 8])
        assertEquals(37, edged.count { it != 0 })
        dropScraps(IntArray(200), 20)
    }

    @Test
    fun nurSehrHellUndSehrDunkelBekommtEinenSaum() {
        fun hem(color: Long) = needsHem(IntArray(10) { if (it < 5) color.toInt() else 0x10FFFFFF })
        for (color in listOf(0xFFFBFBF9, 0xFFFFFFFF, 0xFF1E1F24, 0xFF000000)) assertTrue(hem(color))
        for (color in listOf(0xFFA9C1DB, 0xFF3F5C82, 0xFFC2AB86, 0xFF6E4630)) assertFalse(hem(color))
        assertFalse(needsHem(IntArray(4)))
    }

    @Test
    fun saumLiegtRundherumUndNichtAufDemTeil() {
        val white = 0xFFFFFFFF.toInt()
        val seam = 0xFF7B7B84.toInt()
        val shirt = IntArray(81) { if (it % 9 in 3..5 && it / 9 in 3..5) white else 0 }
        val done = hemmed(shirt, 9, 2)
        assertEquals(9, done.count { it == white })
        assertEquals(listOf(0, seam, seam, white, white, white, seam, seam, 0), done.slice(36..44))
        assertEquals(0, done[9 + 1])
        // halb durchsichtiges Weiß über dem Saum
        val soft = IntArray(9) { if (it == 4) 0x80FFFFFF.toInt() else 0 }
        assertEquals(191, hemmed(soft, 3, 1)[4] ushr 24)
        assertArrayEquals(IntArray(9), hemmed(IntArray(9), 3, 1))
    }

    @Test
    fun kleineDateiLiegtDaneben() {
        assertEquals(File("/x/abc-lay-s.png"), smallCut(File("/x/abc-lay.png")))
    }

    @Test
    fun laengsteSeite() {
        assertEquals(576 to 768, fitted(1152, 1536, 768))
        assertEquals(768 to 300, fitted(1536, 600, 768))
        assertEquals(400 to 500, fitted(400, 500, 768))
    }

    @Test
    fun haengendePlayDiensteHaltenNichtAuf() {
        assertNull(awaited(TaskCompletionSource<String>().task, seconds = 0))
        assertEquals("da", awaited(Tasks.forResult("da")))
        assertThrows(RuntimeExecutionException::class.java) { awaited(Tasks.forException<String>(IOException())) }
    }

    @Test
    fun nurAusDemKleiderschrank() {
        val files = tmp.newFolder("files")
        val shirt = File(files, "photos/clothes/abc-lay.png")
        assertEquals(shirt.canonicalFile, clothFile(files, shirt.path))
        for (path in listOf(
            "", "abc.jpg", files.path, "${files.path}/photos/clothes", "${files.path}/photos/health/abc.jpg",
            "${files.path}/photos/clothes/../health/abc.jpg", "${files.path}/photos/clothes2/abc.jpg", "/sdcard/abc.jpg",
        )) assertThrows(path, IOException::class.java) { clothFile(files, path) }
    }
}
