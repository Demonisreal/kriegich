package de.schritt.schritt

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SpotsTest {
    @Test
    fun ohneGenauigkeitZaehltKeiner() {
        assertTrue(usable(accurate = true, ageMs = 0))
        assertFalse(usable(accurate = false, ageMs = 0))
    }

    @Test
    fun aelterAlsDreissigSekundenZaehltNicht() {
        assertTrue(usable(accurate = true, ageMs = 30_000))
        assertFalse(usable(accurate = true, ageMs = 30_001))
    }

    @Test
    fun ohneGenauesRechtNieGps() {
        assertEquals("gps", spotProvider(fused = false, fine = true))
        assertEquals("network", spotProvider(fused = false, fine = false))
        assertEquals("fused", spotProvider(fused = true, fine = true))
        assertEquals("fused", spotProvider(fused = true, fine = false))
    }

    @Test
    fun ausgeschaltetGehtVorUngefaehr() {
        assertEquals("denied", walkRight(fine = false, coarse = false, on = false))
        assertEquals("denied", walkRight(fine = false, coarse = false, on = true))
        assertEquals("off", walkRight(fine = false, coarse = true, on = false))
        assertEquals("off", walkRight(fine = true, coarse = true, on = false))
        assertEquals("coarse", walkRight(fine = false, coarse = true, on = true))
        assertEquals("ready", walkRight(fine = true, coarse = true, on = true))
    }

    // LocationManager gibt es im Test nicht, der Weg hat einen eigenen Zuhörer
    @Test
    fun meldetNurDenEigenenZuhoererAb() {
        val code = File("src/main/kotlin/de/schritt/schritt/Spots.kt").readText()
        assertEquals(listOf("removeUpdates(ears)"), Regex("removeUpdates\\([^)]*\\)").findAll(code).map { it.value }.toList())
        assertFalse(code.contains("WalkService"))
    }
}
