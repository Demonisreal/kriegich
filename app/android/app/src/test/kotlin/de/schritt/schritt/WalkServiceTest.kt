package de.schritt.schritt

import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.security.InvalidKeyException
import java.util.Base64
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class WalkServiceTest {
    private val dir: File = Files.createTempDirectory("walk").toFile()
    private val folder = WalkFolder(File(dir, "walk"))
    private val key = SecretKeySpec(ByteArray(32) { it.toByte() }, "AES")
    private val min = 60_000L
    private val clock = 1_796_000_000_000

    @After
    fun aufraeumen() {
        dir.deleteRecursively()
    }

    private fun walk(id: String, with: SecretKey = key) = WalkFile(folder.raw(id), with)

    // erfundene Gegend, 0,0001 Grad nach Norden sind gut 11 m
    private fun WalkEnd.north(atMin: Long, steps: Int, accuracy: Float = 5f) =
        seen(atMin * min, clock + atMin * min, 10.0 + steps * 0.0001, 20.0, accuracy)

    @Test
    fun endetNachZwanzigMinutenStillstand() {
        val end = WalkEnd(0)
        for (n in 0L..10) end.north(n, n.toInt() * 10)
        // 44 m hin und her sind noch dieselbe Stelle
        for (n in 11L..29) end.north(n, 100 + (n % 2).toInt() * 4)
        assertFalse(end.over(29 * min))
        end.north(30, 100)
        assertTrue(end.over(30 * min))
    }

    @Test
    fun bewegungFaengtVonVornAn() {
        val end = WalkEnd(0)
        for (n in 0L..19) end.north(n, 0)
        // auf 60 Grad wäre ein Längengrad halb so breit, hier zählen gut 54 m nach Osten
        end.seen(19 * min + 1, clock, 10.0, 20.0005, 5f)
        for (n in 20L..38) end.seen(n * min, clock, 10.0, 20.0005, 5f)
        assertFalse(end.over(38 * min))
        end.seen(40 * min, clock, 10.0, 20.0005, 5f)
        assertTrue(end.over(40 * min))
    }

    @Test
    fun seltenePunkteAmSelbenFleckSindStillstand() {
        val end = WalkEnd(0)
        for (n in 0L..18 step 3) end.north(n, 0)
        assertFalse(end.over(20 * min))
        end.north(21, 0)
        assertTrue(end.over(21 * min))
        assertFalse(end.blind(21 * min))
        // nach mehr als zehn Minuten ohne Punkt kann er dazwischen fort gewesen sein
        val away = WalkEnd(0)
        away.north(0, 0)
        for (n in 11L..29 step 3) away.north(n, 0)
        assertFalse(away.over(30 * min))
        away.north(31, 0)
        assertTrue(away.over(31 * min))
    }

    @Test
    fun ohneScharfenPunktEndetSieNachFuenfundvierzigMinuten() {
        val blurred = WalkEnd(0)
        blurred.north(2, 0)
        for (n in 3L..47) blurred.north(n, n.toInt() * 10, accuracy = 31f)
        assertFalse(blurred.over(47 * min - 1))
        assertTrue(blurred.over(47 * min))
        assertTrue(blurred.blind(47 * min))
        assertTrue(WalkEnd(5 * min).over(50 * min))
        assertFalse(WalkEnd(5 * min).over(50 * min - 1))
    }

    @Test
    fun endetSpaetestensNachDreiStunden() {
        val end = WalkEnd(7 * min)
        assertEquals(52 * min, end.next)
        for (n in 1..179) end.north(7L + n, n * 10)
        assertFalse(end.over(187 * min - 1))
        assertTrue(end.over(187 * min))
        assertFalse(end.blind(187 * min))
        assertEquals(187 * min, end.next)
    }

    @Test
    fun merktSichSeitWannErNurNochDasitzt() {
        val end = WalkEnd(0)
        assertNull(end.settledMs)
        for (n in 0L..10) end.north(n, n.toInt() * 10)
        for (n in 11L..14) end.north(n, 100)
        assertNull(end.settledMs)
        end.north(15, 102)
        assertEquals(clock + 10 * min, end.settledMs)
        end.north(16, 200)
        assertNull(end.settledMs)
    }

    @Test
    fun meldungOhneOrtSagtWennEsStockt() {
        assertEquals("Weg wird gemerkt" to null, noteText(off = false, failing = false))
        val stuck = "Weg wird gerade nicht gemerkt"
        assertEquals(stuck to "Der Standort ist aus.", noteText(off = true, failing = false))
        assertEquals(stuck to "Das Speichern klappt nicht.", noteText(off = false, failing = true))
        assertEquals(stuck to "Der Standort ist aus.", noteText(off = true, failing = true))
    }

    // scheiterte startForegroundService, beendete Android die App samt klingelndem Wecker
    @Test
    fun derDienstKommtDemWeckerNichtInDieQuere() {
        val code = File("src/main/kotlin/de/schritt/schritt/WalkService.kt").readText()
        assertTrue(code.contains("context.startService("))
        for (taboo in listOf("startForegroundService(", "AllowWhileIdle(", "setExact(", "setAlarmClock(", "START_STICKY")) {
            assertFalse(taboo, code.contains(taboo))
        }
        assertTrue(code.contains("alarms.setWindow(AlarmManager.ELAPSED_REALTIME_WAKEUP, end.next,"))
        assertTrue(code.contains("NOTE = 7201"))
        assertTrue(code.contains("NotificationChannel(\"walk\""))
        assertFalse(code.contains("VISIBILITY_PUBLIC"))
    }

    @Test
    fun wegMitSchlusszeileOhneUndMitLuecke() {
        val track = WalkTrack { walk("a") }
        track.spot(1, 10.0, 20.0, 5f)
        track.spot(2, 10.001, 20.0, 5f)
        assertEquals(listOf("1,10.0,20.0,5.0", "2,10.001,20.0,5.0"), walk("a").rows())
        track.end()
        assertEquals("ende", walk("a").rows().last())
        track.end(settledMs = 1)
        assertEquals("ende,1", walk("a").rows().last())
        track.end(blind = true, settledMs = 2)
        assertEquals("abbruch,2", walk("a").rows().last())
        assertFalse(folder.raw("a").readText().contains("ende"))
    }

    @Test
    fun unterFuenfMeternKommtNichtsDazu() {
        val track = WalkTrack { walk("a") }
        for (n in 0..4) track.spot(n.toLong(), 10.0 + n * 0.00001, 20.0, 5f)
        assertEquals(1, walk("a").rows().size)
        track.spot(9, 10.00005, 20.0, 5f)
        assertEquals(2, walk("a").rows().size)
    }

    @Test
    fun einUngenauerPunktVerdraengtKeinenGuten() {
        val track = WalkTrack { walk("a") }
        track.spot(1, 10.0, 20.0, 5f)
        track.spot(2, 10.001, 20.0, 31f)
        track.spot(3, 10.00102, 20.0, 30f)
        assertEquals(listOf("1,10.0,20.0,5.0", "2,10.001,20.0,31.0", "3,10.00102,20.0,30.0"), walk("a").rows())
    }

    @Test
    fun schreibfehlerWirdGemerktUndGehtVorbei() {
        val raw = folder.raw("a")
        // ein Ordner an der Stelle der Datei lässt jedes Schreiben scheitern
        raw.mkdirs()
        val track = WalkTrack { walk("a") }
        assertThrows(IOException::class.java) { track.spot(1, 10.0, 20.0, 5f) }
        assertTrue(track.failing)
        raw.delete()
        track.spot(2, 10.0, 20.0, 5f)
        assertFalse(track.failing)
        track.end()
        assertEquals(listOf("2,10.0,20.0,5.0", "luecke"), walk("a").rows())
    }

    @Test
    fun geschriebenUndWiederGelesen() {
        val file = walk("a-1")
        file.add(1_796_000_000_000, 10.5, 20.25, 4.5f)
        file.add(1_796_000_005_000, 0.00001, -20.25, 30f)
        assertEquals(listOf("1796000000000,10.5,20.25,4.5", "1796000005000,1.0E-5,-20.25,30.0"), walk("a-1").rows())
    }

    @Test
    fun nichtsInDerDateiIstLesbar() {
        walk("a").add(1_796_000_000_000, 10.5, 20.25, 4.5f)
        walk("a").add(1_796_000_000_000, 10.5, 20.25, 4.5f)
        val lines = folder.raw("a").readLines().filter { it.isNotEmpty() }
        val bytes = lines.map { Base64.getDecoder().decode(it) }
        for (text in lines + bytes.map { String(it, Charsets.ISO_8859_1) }) {
            for (part in listOf("10.5", "20.25", "17960000")) assertFalse(text.contains(part))
        }
        // derselbe Punkt sieht jedes Mal anders aus
        assertFalse(lines[0] == lines[1])
        assertEquals("1796000000000,10.5,20.25,4.5".length + 12 + 16, bytes[0].size)
    }

    @Test
    fun halbeUndFremdeZeilenFallenWeg() {
        walk("a").add(1, 1.0, 1.0, 1f)
        walk("a", SecretKeySpec(ByteArray(32), "AES")).add(2, 2.0, 2.0, 2f)
        walk("a").add(3, 3.0, 3.0, 3f)
        val file = folder.raw("a")
        val whole = file.readText()
        val half = whole.lines().first { it.isNotEmpty() }
        // fehlt nur das Füllzeichen, ist der Punkt noch ganz
        for (cut in 1 until half.trimEnd('=').length) {
            file.writeText(whole + "\n" + half.take(cut))
            assertEquals("nach $cut Zeichen", listOf("1,1.0,1.0,1.0", "3,3.0,3.0,3.0"), walk("a").rows())
        }
        file.writeText("$whole\n!!!\n")
        assertEquals(2, walk("a").rows().size)
        // nach einer halben Zeile ist der nächste Punkt nicht mit verloren
        file.writeText(whole + "\n" + half.take(20))
        walk("a").add(4, 4.0, 4.0, 4f)
        assertEquals("4,4.0,4.0,4.0", walk("a").rows().last())
    }

    @Test
    fun keineLesbareZeileIstEinFehlerUndKeinLeererWeg() {
        walk("a", SecretKeySpec(ByteArray(32), "AES")).add(2, 2.0, 2.0, 2f)
        assertThrows(Unreadable::class.java) { walk("a").rows() }
        assertTrue(folder.raw("a").exists())
        // gleich nach dem Start beendet, da stand noch nichts
        folder.raw("b").createNewFile()
        assertEquals(emptyList<String>(), walk("b").rows())
    }

    @Test
    fun klemmtDerSchluesselKommtEinFehlerStattEinerLeerenListe() {
        walk("a").add(1, 1.0, 1.0, 1f)
        val broken = object : SecretKey {
            override fun getAlgorithm() = "AES"

            override fun getFormat() = null

            override fun getEncoded() = null
        }
        assertThrows(InvalidKeyException::class.java) { walk("a", broken).rows() }
    }

    @Test
    fun wartendeOhneDieLaufendeUndOhneStrassen() {
        assertEquals(emptyList<String>(), folder.pending { null })
        for ((n, id) in listOf("neu", "alt", "laeuft").withIndex()) {
            walk(id).add(1, 1.0, 1.0, 1f)
            folder.raw(id).setLastModified(1_000_000L * (if (id == "alt") 1 else 5 + n))
        }
        folder.saveStreets(byteArrayOf(1))
        assertEquals(listOf("alt", "neu"), folder.pending { "laeuft" })
        folder.drop("alt")
        folder.drop("alt")
        assertEquals(listOf("neu", "laeuft"), folder.pending { null })
    }

    @Test
    fun keineKennungFuehrtAusDemOrdner() {
        for (id in listOf("../a", "a/b", "", "a.csv", "a".repeat(65))) {
            assertThrows(IllegalArgumentException::class.java) { folder.raw(id) }
        }
    }

    @Test
    fun strassenErsetzenUndEntfernen() {
        assertNull(folder.streets())
        folder.saveStreets(byteArrayOf(1, 2))
        folder.saveStreets(byteArrayOf(3))
        assertArrayEquals(byteArrayOf(3), folder.streets())
        // ein abgebrochenes Laden lässt sonst die Gegend liegen
        File(dir, "walk/strassen.neu").writeText("KRGWEGE")
        folder.dropStreets()
        folder.dropStreets()
        assertNull(folder.streets())
        assertEquals(emptyList<String>(), File(dir, "walk").list()!!.toList())
    }

    @Test
    fun scheitertDasLadenBleibtKeinRest() {
        folder.saveStreets(byteArrayOf(1))
        File(dir, "walk/strassen.kwg").delete()
        // ein voller Ordner an der Zielstelle lässt das Umbenennen scheitern
        File(dir, "walk/strassen.kwg/x").mkdirs()
        assertThrows(IllegalStateException::class.java) { folder.saveStreets(byteArrayOf(2)) }
        assertFalse(File(dir, "walk/strassen.neu").exists())
    }

    @Test
    fun zuGrosseDateiWirdNurBisZurGrenzeGelesen() {
        assertEquals(10, atMost(ByteArrayInputStream(ByteArray(50)), 10).size)
        assertArrayEquals(byteArrayOf(7, 8), atMost(ByteArrayInputStream(byteArrayOf(7, 8)), 10))
    }
}
