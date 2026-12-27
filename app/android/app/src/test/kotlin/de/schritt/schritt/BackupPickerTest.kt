package de.schritt.schritt

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream

class BackupPickerTest {
    private val vault = File("../../test/assets/db")

    // wie ein Cloud-Anbieter, der jeden Aufruf mit einem einzelnen Byte beantwortet
    private class Dripping(private val from: InputStream) : InputStream() {
        override fun read() = from.read()

        override fun read(b: ByteArray, off: Int, len: Int) = from.read(b, off, minOf(1, len))
    }

    @Test
    fun jedeAusgelieferteSicherungWirdErkannt() {
        for (version in listOf(1, 3, 4)) {
            assertTrue("$version", File(vault, "sicherung-v$version.db").inputStream().use { isBackup(head(it)) })
        }
    }

    @Test
    fun anderesNicht() {
        val plain = "SQLite format 3\u0000".toByteArray() + byteArrayOf(0x10, 0, 1, 1, 0, 0x40, 0x20, 0x20)
        assertEquals(24, plain.size)
        assertFalse(isBackup(plain))
        assertFalse(isBackup(ByteArray(24) { 7 }))
        assertFalse(isBackup(ByteArray(0)))
        val whole = File(vault, "sicherung-v4.db").readBytes()
        assertFalse(isBackup(whole.copyOf(23)))
    }

    @Test
    fun kopfKommtAuchInHaeppchenGanzAn() {
        val whole = File(vault, "sicherung-v4.db").readBytes().copyOf(100)
        val from = Dripping(ByteArrayInputStream(whole))
        assertArrayEquals(whole.copyOf(24), head(from))
        // der Rest kommt danach ohne Lücke
        assertArrayEquals(whole.copyOfRange(24, 100), from.readBytes())
        assertEquals(3, head(ByteArrayInputStream(ByteArray(3))).size)
        assertEquals(0, head(ByteArrayInputStream(ByteArray(0))).size)
    }
}
