package de.schritt.schritt

import org.junit.Assert.assertEquals
import org.junit.Test

class MainActivityTest {
    @Test
    fun einTippAufDieMeldungGiltNurFuerDenErstenStart() {
        assertEquals("SELECT_NOTIFICATION", launchAction("SELECT_NOTIFICATION", rebuilt = false))
        // von Android beendet, danach über das Symbol geöffnet
        assertEquals("android.intent.action.MAIN", launchAction("SELECT_NOTIFICATION", rebuilt = true))
        assertEquals("android.intent.action.VIEW", launchAction("android.intent.action.VIEW", rebuilt = true))
        assertEquals(null, launchAction(null, rebuilt = true))
    }
}
