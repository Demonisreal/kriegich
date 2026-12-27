package de.schritt.schritt

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SchrittAppTest {
    private val text = "checkPidStatus:2206: Attempt to use camera from a different process than original client"

    @Test
    fun `Kamera beim Abbau schon weg`() {
        assertTrue(lostCamera(SecurityException(text), onMain = false))
        assertTrue(lostCamera(SecurityException("Kamera weg", IllegalStateException(text)), onMain = false))
        assertTrue(lostCamera(SecurityException(null, IllegalStateException(text)), onMain = false))
    }

    @Test
    fun `auf dem Hauptthread stürzt es weiter ab`() {
        assertFalse(lostCamera(SecurityException(text), onMain = true))
    }

    @Test
    fun `andere Fehler stürzen weiter ab`() {
        assertFalse(lostCamera(SecurityException("Permission Denial"), onMain = false))
        assertFalse(lostCamera(SecurityException(), onMain = false))
        assertFalse(lostCamera(IllegalStateException(text), onMain = false))
        assertFalse(lostCamera(RuntimeException(SecurityException(text)), onMain = false))
    }
}
