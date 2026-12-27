package de.schritt.schritt.wake

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OfferTest {
    @Test
    fun einmalJeOeffnenDerApp() {
        val offer = Offer()
        assertTrue(offer.take())
        // der Klingel-Bildschirm hat Kriegich verdeckt, Home, Kriegich wieder auf
        offer.left(ringShown = true)
        assertFalse(offer.take())
        assertFalse(offer.take())
        // Kriegich selbst verlassen
        offer.left(ringShown = false)
        assertTrue(offer.take())
    }
}
