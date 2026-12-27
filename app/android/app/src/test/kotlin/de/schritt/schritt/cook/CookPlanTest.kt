package de.schritt.schritt.cook

import android.content.ContextWrapper
import android.content.SharedPreferences
import de.schritt.schritt.cook.CookGuard.Stove
import de.schritt.schritt.cook.CookGuard.Timer
import de.schritt.schritt.cook.CookPlan.Pots
import java.lang.reflect.Proxy
import org.json.JSONException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class CookPlanTest {
    // eingefroren aus der ersten Fassung, nie anpassen: so liegen die Timer nach einem Update auf dem Handy
    private val v1 =
        """{"clock":1798000000000,"boot":41,"timers":[""" +
            """{"id":"0:5","name":"Reis","minutes":15,"endAt":1798174800000,"dueAt":1798174920000,"rings":1},""" +
            """{"id":"1:3","name":"Linsensuppe","minutes":25,"endAt":1798174800000,"rings":3}],""" +
            """"off":["0:5"],"next":{"0:5":"Chili abschmecken."}}"""

    private val rice = Timer("0:5", "Reis", 15, 1798174800000, 1798174920000, 1)
    private val lentils = Timer("1:3", "Linsensuppe", 25, 1798174800000, null, 3)
    private val pots = Pots(
        Stove(listOf(rice, lentils), 1798000000000, 41), setOf("0:5"), mapOf("0:5" to "Chili abschmecken."),
    )
    private val min = 60_000L

    @Test
    fun timerAusDerErstenFassung() = assertEquals(pots, CookPlan.read(v1))

    @Test
    fun hinUndZurueck() {
        assertEquals(pots, CookPlan.read(CookPlan.json(pots)))
        val none = Pots(Stove(emptyList(), 5, 1))
        assertEquals(none, CookPlan.read(CookPlan.json(none)))
    }

    @Test
    fun unlesbaresWirdNichtGeraten() {
        for (broken in listOf("", "{}", v1.replace("1798174920000", "\"bald\""), v1.dropLast(9))) {
            assertThrows(broken, JSONException::class.java) { CookPlan.read(broken) }
        }
    }

    @Test
    fun wasInDerMeldungSteht() {
        assertEquals("Die Zeit für Reis ist um", CookNotes.title(rice, rice.endAt))
        assertEquals("Die Zeit für Reis war vor 12 Minuten um", CookNotes.title(rice, rice.endAt + 12 * min + 900))
        assertEquals("Die Zeit für Reis war vor 9 Stunden um", CookNotes.title(rice, rice.endAt + 560 * min))
        assertEquals("Platte aus. Als Nächstes: Chili abschmecken.", CookNotes.text(rice, pots))
        assertEquals("", CookNotes.text(lentils, pots))
    }

    // alles andere aus android.jar antwortet im Test mit null
    private class Phone(private val saves: Boolean) : ContextWrapper(null) {
        override fun getSharedPreferences(name: String, mode: Int) = Proxy.newProxyInstance(
            javaClass.classLoader, arrayOf(SharedPreferences::class.java),
        ) { _, asked, _ -> if (asked.name == "edit") editor() else null } as SharedPreferences

        private fun editor(): SharedPreferences.Editor = Proxy.newProxyInstance(
            javaClass.classLoader, arrayOf(SharedPreferences.Editor::class.java),
        ) { self, asked, _ -> if (asked.name == "commit") saves else self } as SharedPreferences.Editor
    }

    @Test
    fun ohneAlarmOderSpeicherKeinErfolg() {
        val ends = mapOf("0:5" to rice.endAt, "1:3" to lentils.endAt)
        assertEquals(ends, CookPlan.keep(Phone(saves = true), pots) { true })
        assertThrows(IllegalStateException::class.java) { CookPlan.keep(Phone(saves = true), pots) { false } }
        assertThrows(IllegalStateException::class.java) { CookPlan.keep(Phone(saves = false), pots) { true } }
    }

    @Test
    fun fertigInDerMeldungBleibtVorbei() {
        val far = System.currentTimeMillis() + 60 * min
        val done = CookPlan.done(Pots(Stove(listOf(rice.copy(endAt = far), lentils), 0, 1)), "0:5")
        assertEquals(listOf(lentils), done.stove.timers)
        assertEquals(done, CookPlan.read(CookPlan.json(done)))
        // die Uhr steht jetzt vor dem Ende, trotzdem gilt er als abgelaufen
        val ends = CookPlan.keep(Phone(saves = true), done) { true }
        assertTrue(ends.getValue("0:5") <= System.currentTimeMillis())
        assertEquals(lentils.endAt, ends["1:3"])
        assertEquals(done, CookPlan.done(done, "0:5"))
    }

    @Test
    fun jederGrundFuerStilleHatEinenNamen() {
        assertEquals(emptyList<String>(), CookNotes.mute(shown = true, sounds = true, volume = 4, alarms = true))
        assertEquals(listOf("notes"), CookNotes.mute(shown = false, sounds = false, volume = 4, alarms = true))
        assertEquals(
            listOf("channel", "volume", "dnd"), CookNotes.mute(shown = true, sounds = false, volume = 0, alarms = false),
        )
        assertEquals(listOf("dndUnsure"), CookNotes.mute(shown = true, sounds = true, volume = 1, alarms = null))
    }
}
