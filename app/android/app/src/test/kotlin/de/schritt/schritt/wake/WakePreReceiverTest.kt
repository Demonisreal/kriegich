package de.schritt.schritt.wake

import android.app.NotificationManager.IMPORTANCE_DEFAULT
import android.app.NotificationManager.IMPORTANCE_HIGH
import android.app.NotificationManager.IMPORTANCE_LOW
import android.app.NotificationManager.IMPORTANCE_MIN
import android.app.NotificationManager.IMPORTANCE_NONE
import org.junit.Assert.assertEquals
import org.junit.Test

class WakePreReceiverTest {
    @Test
    fun neuUndUnveraendertStehenObenBeiDenMedikamenten() {
        assertEquals(IMPORTANCE_HIGH, WakePreReceiver.importance(null))
        assertEquals(IMPORTANCE_HIGH, WakePreReceiver.importance(IMPORTANCE_DEFAULT))
        assertEquals(IMPORTANCE_HIGH, WakePreReceiver.importance(IMPORTANCE_HIGH))
    }

    @Test
    fun stummGestellterKanalBleibtStumm() {
        for (own in listOf(IMPORTANCE_NONE, IMPORTANCE_MIN, IMPORTANCE_LOW)) {
            assertEquals(own, WakePreReceiver.importance(own))
        }
    }
}
