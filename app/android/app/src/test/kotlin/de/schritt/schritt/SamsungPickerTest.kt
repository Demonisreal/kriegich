package de.schritt.schritt

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

class SamsungPickerTest {
    private val sleep = "com.samsung.shealth.sleep.20260102030405.csv"
    private val stages = "com.samsung.health.sleep_stage.20260102030405.csv"
    private val folder = "samsunghealth_name_20260102030405/"

    private fun zip(vararg files: Pair<String, ByteArray>): ByteArray {
        val whole = ByteArrayOutputStream()
        ZipOutputStream(whole).use {
            for ((name, body) in files) {
                it.putNextEntry(ZipEntry(name))
                it.write(body)
            }
        }
        return whole.toByteArray()
    }

    private fun text(found: Map<String, ByteArray>) = found.mapValues { String(it.value) }

    @Test
    fun nurDieZweiTabellen() {
        assertEquals("sleep", tableOf(sleep))
        assertEquals("stages", tableOf(stages))
        for (other in listOf(
            "com.samsung.shealth.sleep_combined.20260102030405.csv",
            "com.samsung.shealth.sleep_data.20260102030405.csv",
            "com.samsung.shealth.sleep_goal.20260102030405.csv",
            "com.samsung.shealth.sleep_raw_data.20260102030405.csv",
            "com.samsung.shealth.sleep_snoring.20260102030405.csv",
            "com.samsung.health.sleep_apnea.20260102030405.csv",
            "com.samsung.health.sleep.20260102030405.csv",
            "com.samsung.shealth.sleep.csv",
            "com.samsung.shealth.sleep.20260102030405.csv.json",
            "x$sleep",
            "comXsamsung.shealth.sleep.20260102030405.csv",
            "",
        )) {
            assertNull(other, tableOf(other))
        }
    }

    @Test
    fun vonZweiStaendenGiltDerJuengere() {
        val older = sleep.replace("2026", "2025")
        assertEquals(mapOf("sleep" to sleep, "stages" to stages), newest(listOf(sleep, "jsons", stages, older)))
        assertEquals(emptyMap<String, String>(), newest(listOf("jsons")))
    }

    @Test
    fun tabellenAusDerZip() {
        val noise = List(3000) { "${folder}jsons/com.samsung.shealth.sleep_data/$it.json" to "{}".toByteArray() }
        val inside = zip(*noise.toTypedArray(), folder + stages to "p".toByteArray(), folder + sleep to "s".toByteArray())
        assertEquals(mapOf("stages" to "p", "sleep" to "s"), text(zipTables(inside.inputStream())))
        // ohne Ordner und ohne Phasen
        val bare = zip("com.samsung.shealth.sleep_data.1.csv" to "falsch".toByteArray(), sleep to "s".toByteArray())
        assertEquals(mapOf("sleep" to "s"), text(zipTables(bare.inputStream())))
        assertTrue(zipTables(zip("a.txt" to ByteArray(3)).inputStream()).isEmpty())
        assertTrue(zipTables("keine ZIP".byteInputStream()).isEmpty())
    }

    @Test
    fun vonZweiStaendenInDerZipGiltDerJuengere() {
        val old = sleep.replace("2026", "2025") to "alt".toByteArray()
        val new = sleep to "neu".toByteArray()
        val phases = stages to "p".toByteArray()
        for (order in listOf(listOf(old, phases, new), listOf(new, phases, old))) {
            assertEquals(mapOf("sleep" to "neu", "stages" to "p"), text(zipTables(zip(*order.toTypedArray()).inputStream())))
        }
        // der Ordner davor zählt nicht
        val nested = zip("z/${old.first}" to old.second, "a/$sleep" to new.second)
        assertEquals(mapOf("sleep" to "neu"), text(zipTables(nested.inputStream())))
    }

    @Test
    fun abgeschnitteneZipNenntDieTabelle() {
        val body = ByteArray(200_000) { (it * 31 % 251).toByte() }
        val whole = zip(sleep to body)
        val e = assertThrows(Refused::class.java) { zipTables(whole.copyOf(whole.size / 2).inputStream()) }
        assertEquals("unreadable" to "sleep", e.why to e.table)
    }

    @Test
    fun zuGrossHoertBeimLesenAuf() {
        val e = assertThrows(Refused::class.java) { zipTables(zip(stages to ByteArray(1001)).inputStream(), max = 1000) }
        assertEquals("tooBig" to "stages", e.why to e.table)
        assertArrayEquals(ByteArray(1000), capped(ByteArray(1000).inputStream(), "sleep", max = 1000))
    }

    @Test
    fun abbrechenGreiftMittendrin() {
        val whole = zip("a" to ByteArray(1), "b" to ByteArray(1), sleep to ByteArray(1))
        var asked = 0
        assertThrows(IOException::class.java) { zipTables(whole.inputStream(), stopped = { ++asked == 2 }) }
        assertEquals(2, asked)
    }
}
