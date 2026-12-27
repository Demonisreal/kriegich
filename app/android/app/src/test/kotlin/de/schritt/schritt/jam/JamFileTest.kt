package de.schritt.schritt.jam

import java.io.File
import java.nio.file.Files
import java.security.GeneralSecurityException
import javax.crypto.spec.SecretKeySpec
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Test

class JamFileTest {
    private val dir: File = Files.createTempDirectory("stau").toFile()
    private val path = File(dir, "stau")
    private val key = SecretKeySpec(ByteArray(32) { it.toByte() }, "AES")
    private val plain = Trip(Way("a", 2, 3, listOf("A7"), null, null), sinceMs = 4)
    private val full = Trip(
        Way("b", 2, 3, listOf("A7", "A3"), Spot(50.9, 9.0), Spot(50.4, 9.6)),
        4, 5, 6, Look(15, listOf("A7"), listOf("A3"), listOf("A1"), listOf("A7")), 15, 0, warned = true, left = true,
    )

    @After
    fun aufraeumen() {
        dir.deleteRecursively()
    }

    @Test
    fun hinUndZurueckUndNichtImKlartext() {
        val file = JamFile(path) { key }
        assertEquals(emptyList<Trip>(), file.read())
        file.write(listOf(plain, full))
        assertEquals(listOf(plain, full), file.read())
        assertFalse(path.readBytes().toString(Charsets.ISO_8859_1).contains("roads"))
        assertEquals(listOf("stau"), dir.list()!!.toList())
        file.write(emptyList())
        assertFalse(path.exists())
        file.write(emptyList())
    }

    @Test
    fun fremderSchluesselUndHalbeDateiWerfen() {
        JamFile(path) { key }.write(listOf(full))
        val other = SecretKeySpec(ByteArray(32) { 9 }, "AES")
        assertThrows(GeneralSecurityException::class.java) { JamFile(path) { other }.read() }
        path.writeBytes(ByteArray(3))
        assertThrows(Exception::class.java) { JamFile(path) { key }.read() }
    }
}
