package de.schritt.schritt

import android.speech.SpeechRecognizer
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DictationTest {
    private val said = Said()

    @Test
    fun zwischenergebnisWirdErsetzt() {
        said.guess("Kleine")
        said.guess("Kleine Schritte")
        assertEquals("Kleine Schritte", said.text)
        said.keep("Kleine Schritte zählen.")
        assertEquals("Kleine Schritte zählen.", said.text)
    }

    @Test
    fun naechsterSatzHaengtMitLeerzeichenDran() {
        said.keep("Kleine Schritte zählen.")
        said.guess(" Morgen rufe ich an ")
        assertEquals("Kleine Schritte zählen. Morgen rufe ich an", said.text)
        said.keep("Morgen rufe ich an.")
        assertEquals("Kleine Schritte zählen. Morgen rufe ich an.", said.text)
    }

    @Test
    fun ohneEndgueltigesBleibtDasLetzteZwischenergebnis() {
        said.guess("Ich darf Nein sagen")
        said.keep()
        said.guess("und Pause machen")
        said.keep("")
        said.keep(null)
        assertEquals("Ich darf Nein sagen und Pause machen", said.text)
    }

    @Test
    fun leeresZwischenergebnisLoeschtNichts() {
        said.guess("Ich darf Nein sagen")
        said.guess("")
        said.guess(null)
        assertEquals("Ich darf Nein sagen", said.text)
    }

    @Test
    fun neuerSatzOhneAbschnittLaesstDenAltenStehen() {
        said.guess("Ich darf auch mal Nein sagen")
        said.guess("Ich")
        said.guess("Ich rufe morgen an")
        assertEquals("Ich darf auch mal Nein sagen Ich rufe morgen an", said.text)
        said.guess("Pause")
        said.keep("Pausen sind wichtig.")
        assertEquals("Ich darf auch mal Nein sagen Ich rufe morgen an Pausen sind wichtig.", said.text)
    }

    @Test
    fun andererSatzOhneGemeinsamesWortZaehltAuchFastGleichLang() {
        said.guess("Kleine Schritte zählen")
        said.guess("Morgen rufe")
        assertEquals("Kleine Schritte zählen Morgen rufe", said.text)
    }

    @Test
    fun verbessertesZwischenergebnisBleibtEinSatz() {
        said.guess("Kleiner Schritt")
        said.guess("Kleinschritt")
        assertEquals("Kleinschritt", said.text)
        said.guess("Kleine Schritte zählen an")
        said.guess("Kleine Schritte zählen")
        assertEquals("Kleine Schritte zählen", said.text)
    }

    @Test
    fun kommtAllesNochMalStehtNichtsDoppelt() {
        said.guess("ich darf auch mal nein sagen")
        said.guess("morgen")
        said.keep("Ich darf auch mal Nein sagen. Morgen rufe ich an.")
        assertEquals("Ich darf auch mal Nein sagen. Morgen rufe ich an.", said.text)
    }

    @Test
    fun solangeDerWeckerKlingeltBleibtEsAus() {
        assertEquals("alarm", micRefusal(able = true, ringing = true, front = true, calling = false))
        assertEquals("away", micRefusal(able = true, ringing = false, front = false, calling = false))
        assertEquals("busy", micRefusal(able = true, ringing = false, front = true, calling = true))
        assertEquals("failed", micRefusal(able = false, ringing = false, front = true, calling = false))
        assertNull(micRefusal(able = true, ringing = false, front = true, calling = false))
        val code = File("src/main/kotlin/de/schritt/schritt/Dictation.kt").readText()
        assertTrue(code.contains("ringing = WakePlan.running(activity) != null"))
    }

    @Test
    fun ohneEinWortIstEsLeer() {
        said.keep()
        assertEquals("", said.text)
    }

    @Test
    fun stilleIstKeinFehler() {
        assertNull(micOff(SpeechRecognizer.ERROR_NO_MATCH))
        assertNull(micOff(SpeechRecognizer.ERROR_SPEECH_TIMEOUT))
    }

    @Test
    fun jederAndereFehlerMachtDasMikrofonAus() {
        assertEquals("busy", micOff(SpeechRecognizer.ERROR_RECOGNIZER_BUSY))
        assertEquals("busy", micOff(SpeechRecognizer.ERROR_TOO_MANY_REQUESTS))
        assertEquals("failed", micOff(SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS))
        assertEquals("failed", micOff(SpeechRecognizer.ERROR_AUDIO))
        assertEquals("failed", micOff(SpeechRecognizer.ERROR_SERVER_DISCONNECTED))
        assertEquals("failed", micOff(999))
    }

    @Test
    fun nurDeutschAusDeutschlandZaehlt() {
        assertEquals("ready", germanState(installed = listOf("en-US", "de-DE"), pending = emptyList(), loadable = emptyList()))
        assertEquals("loading", germanState(installed = listOf("en-US"), pending = listOf("de-DE"), loadable = listOf("de-DE")))
        assertEquals("unloaded", germanState(installed = listOf("en-US"), pending = emptyList(), loadable = listOf("de-DE")))
        assertEquals("none", germanState(installed = listOf("en-US", "de-AT"), pending = emptyList(), loadable = listOf("fr-FR")))
    }

    // den Netzdienst darf es hier nie geben, und nichts Gesprochenes im Log oder in einer Datei
    @Test
    fun nurErkennungAufDemGeraet() {
        val code = File("src/main/kotlin/de/schritt/schritt/Dictation.kt").readText()
        assertTrue(code.contains("createOnDeviceSpeechRecognizer("))
        for (word in listOf("createSpeechRecognizer(", "ACTION_WEB_SEARCH", "Log.", "println", "File(", "getSharedPreferences")) {
            assertFalse(word, code.contains(word))
        }
    }

    @Test
    fun hintergrundUndWeckerMachenDasMikrofonAus() {
        val screen = File("src/main/kotlin/de/schritt/schritt/MainActivity.kt").readText()
        assertTrue(screen.substringAfter("override fun onPause()").substringBefore("super.onPause()").contains("Dictation.stop()"))
        val ring = File("src/main/kotlin/de/schritt/schritt/wake/RingService.kt").readText()
        assertTrue(ring.substringAfter("private fun start(").substringBefore("WakePlan.restoreVolume").contains("Dictation.stop()"))
    }
}
