package de.schritt.schritt.work

import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.SharedPreferences
import android.os.Bundle
import de.schritt.schritt.wake.WakePlan
import de.schritt.schritt.work.WorkPlan.Chosen
import de.schritt.schritt.work.WorkPlan.Done
import de.schritt.schritt.work.WorkPlan.Work
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.Serializable
import java.lang.reflect.Proxy

// ohne Android dahinter: Alarm und Meldung gibt es hier nicht, der Speicher schon
class WorkStoreTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val notes = mutableMapOf<String, String?>()
    private var full = false

    // wie auf dem Handy: auch ein gescheitertes commit() steht danach im Arbeitsspeicher
    private val editor: SharedPreferences.Editor = proxy { own, name, args ->
        when (name) {
            "putString" -> own.also { if (args[1] == null) notes -= args[0] as String else notes[args[0] as String] = args[1] as String }
            "remove" -> own.also { notes -= args[0] as String }
            else -> !full
        }
    }
    private val prefs: SharedPreferences =
        proxy { _, name, args -> if (name == "edit") editor else notes[args[0]] ?: args[1] }

    private inline fun <reified T> proxy(crossinline call: (Any, String, Array<Any?>) -> Any?) =
        Proxy.newProxyInstance(T::class.java.classLoader, arrayOf(T::class.java)) { own, method, args ->
            call(own, method.name, args ?: emptyArray())
        } as T

    private val phone = object : ContextWrapper(null) {
        override fun createDeviceProtectedStorageContext(): Context = this
        override fun getSharedPreferences(name: String?, mode: Int) = prefs
        override fun getFilesDir(): File = folder.root
        override fun getApplicationContext(): Context = this
    }

    private class Asked(private val what: String) : Intent() {
        override fun getAction() = what
        override fun getStringExtra(name: String?) = "r1"
    }

    private val now = System.currentTimeMillis()
    private val work = Work("r1", now, 30, 5, now, clock = now, boot = 0)
    private val done = Done("r1", now - 60_000, 30, true, "work/a.jpg", "work/b.jpg")

    private fun photo(name: String) = File(folder.root, "work").apply { mkdirs() }.resolve(name).apply { writeText("x") }

    @Test
    fun vollerSpeicherStartetNichts() {
        full = true
        val armed = mutableListOf<Long>()
        assertFalse(WorkPlan.begin(phone, work, Chosen(0, 30, 5), armed::add))
        assertNull(notes["work"])
        assertEquals(emptyList<Long>(), armed)
    }

    @Test
    fun gestarteteRundeStehtImSpeicherUndDasAlteErgebnisIstWeg() {
        notes["done"] = WorkPlan.json(done)
        val armed = mutableListOf<Long>()
        assertTrue(WorkPlan.begin(phone, work, Chosen(0, 30, 5), armed::add))
        assertEquals(work, WorkPlan.readWork(notes["work"]!!))
        assertEquals(Chosen(0, 30, 5), WorkPlan.readChosen(notes["chosen"]!!))
        assertNull(notes["done"])
        assertEquals(listOf(work.dueAt), armed)
    }

    @Test
    fun ohneAlarmStartetNichtsUndDasErgebnisBleibt() {
        notes["done"] = WorkPlan.json(done)
        assertFalse(WorkPlan.begin(phone, work, Chosen(0, 30, 5)))
        assertNull(notes["work"])
        assertEquals(done, WorkPlan.readDone(notes["done"]!!))
    }

    @Test
    fun ergebnisBleibtEinenTagMitFotos() {
        val shot = photo("a.jpg")
        notes["done"] = WorkPlan.json(done)
        assertNotNull(WorkPlan.state(phone)["done"])
        assertTrue(shot.exists())
        notes["done"] = WorkPlan.json(done.copy(endedAt = now - WorkGuard.KEEP_MS - 60_000))
        assertNull(WorkPlan.state(phone)["done"])
        assertFalse(shot.exists())
    }

    @Test
    fun geseheneFotosSindWeg() {
        val shot = photo("a.jpg")
        notes["done"] = WorkPlan.json(done)
        WorkPlan.ack(phone, "andere")
        assertTrue(shot.exists())
        WorkPlan.ack(phone, "r1")
        assertFalse(shot.exists())
        assertNull(notes["done"])
    }

    @Test
    fun unlesbareRundeVerschwindet() {
        notes["work"] = "{kaputt"
        assertNull(WorkPlan.state(phone)["live"])
        assertNull(notes["work"])
    }

    @Test
    fun fremdeKennungAendertNichts() {
        notes["work"] = WorkPlan.json(work)
        val before = notes["work"]
        assertFalse(WorkPlan.stop(phone, "alt", told = false))
        assertFalse(WorkPlan.skip(phone, "alt", told = false))
        assertEquals(0, WorkPlan.miss(phone, "alt"))
        assertEquals(before, notes["work"])
        assertEquals(1, WorkPlan.miss(phone, "r1"))
    }

    @Test
    fun inDerPauseEinerWeckerreiheKlingeltDieRundeNicht() {
        notes["work"] = WorkPlan.json(work)
        notes["ring"] = WakePlan.json(WakePlan.Ring(WakePlan.Slot("w", "kaffee", now, 5, 3, 5), now, 3, 0, now, emptyList()))
        assertEquals("alarm", WorkPlan.start(phone, "r2", Chosen(0, 30, 5)))
        WorkReceiver().onReceive(phone, Asked(WorkPlan.DUE))
        assertNull(notes["work"])
        assertNotNull(notes["ring"])
    }

    @Test
    fun empfaengerReisstDenProzessNieMit() {
        for (what in listOf(WorkPlan.DUE, WorkPlan.STOP, WorkPlan.OVER, WorkPlan.REPOST, Intent.ACTION_BOOT_COMPLETED)) {
            notes["work"] = WorkPlan.json(work)
            WorkReceiver().onReceive(phone, Asked(what))
        }
    }

    @Test
    fun spaeterAlarmNachDemEndeTutNichts() {
        notes["done"] = WorkPlan.json(done)
        val before = notes.toMap()
        WorkPlan.ring(phone)
        assertNull(WorkPlan.ringing(phone, now))
        assertEquals(before, notes)
    }

    @Test
    fun verloreneRundeEndetBeimLesen() {
        val far = now + 3 * 24 * 60 * 60_000L
        notes["work"] = WorkPlan.json(work.copy(dueAt = far, endAt = far, shots = 2, first = "work/a.jpg", latest = "work/b.jpg"))
        // Speichern und Absagen gehen, erst die Meldungen gibt es hier nicht
        assertThrows(NullPointerException::class.java) { WorkPlan.live(phone, now) }
        assertNull(notes["work"])
        assertFalse(WorkPlan.readDone(notes["done"]!!).full)
    }

    @Test
    fun fehlversucheWerdenGemerkt() {
        notes["work"] = WorkPlan.json(work)
        assertEquals(1, WorkPlan.miss(phone, "r1"))
        assertEquals(2, WorkPlan.miss(phone, "r1"))
        assertEquals(2, WorkPlan.readWork(notes["work"]!!).misses)
        // im Schluss-Klingeln zählt nichts mehr
        notes["work"] = WorkPlan.json(work.copy(ringAt = now, endAt = now - 1, misses = 1))
        assertEquals(1, WorkPlan.miss(phone, "r1"))
    }

    @Test
    fun antwortenAnDieFotoSeitePassenInEinBundle() {
        notes["work"] = WorkPlan.json(work)
        assertNull(WorkBridge.answer(phone, "shown", "", Bundle()))
        for (method in listOf("shot", "miss", "skip", "over", "stop")) {
            assertTrue(method, WorkBridge.answer(phone, method, "alt", Bundle()) is Serializable)
        }
    }

    @Test
    fun falscheGrenzenStartenNicht() {
        assertEquals("failed", WorkPlan.start(phone, "r2", Chosen(-1, 30, 5)))
        assertTrue(notes.isEmpty())
    }
}
