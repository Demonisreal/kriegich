package de.schritt.schritt

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.nio.file.Files

class UpdateTest {
    @get:Rule
    val tmp = TemporaryFolder()

    @Test
    fun nurDateienAusDemZwischenspeicher() {
        val cache = tmp.newFolder("cache")
        val apk = File(cache, "update/schritt-2.apk")
        assertEquals(apk.canonicalFile, inside(cache, apk.path))
        assertNull(inside(cache, cache.path))
        assertNull(inside(cache, "${cache.path}/../files/schritt-2.apk"))
        assertNull(inside(cache, "${cache.path}2/schritt-2.apk"))
        assertNull(inside(cache, ""))
    }

    @Test
    fun verknuepfungNachDraussenZaehltNicht() {
        val cache = tmp.newFolder("cache")
        val outside = tmp.newFile("fremd.apk")
        val link = Files.createSymbolicLink(File(cache, "schritt-2.apk").toPath(), outside.toPath())
        assertNull(inside(cache, link.toString()))
    }

    @Test
    fun statusVonAndroid() {
        assertEquals("success", outcome(0))
        assertEquals("failed", outcome(1))
        assertEquals("blocked", outcome(2))
        assertEquals("aborted", outcome(3))
        assertEquals("failed", outcome(4))
        assertEquals("failed", outcome(5))
        assertEquals("noSpace", outcome(6))
        assertEquals("failed", outcome(7))
        assertEquals("failed", outcome(8))
        assertEquals("failed", outcome(99))
    }

    @Test
    fun platzmangel() {
        assertTrue(noSpace(IOException("write failed", IOException("write failed: ENOSPC (No space left on device)"))))
        assertTrue(noSpace(IOException("Requested internal only, but not enough space")))
        assertTrue(noSpace(IOException("Failed to allocate 48211002 because only 1024 allocatable")))
        assertFalse(noSpace(IOException("write failed: EIO (I/O error)")))
        assertFalse(noSpace(IllegalStateException("Failed to allocate session ID")))
        assertFalse(noSpace(IOException()))
    }
}
