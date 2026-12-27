package de.schritt.schritt.wake

import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.SharedPreferences
import de.schritt.schritt.wake.WakePlan.Slot
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import java.lang.reflect.Proxy

class WakeReceiverTest {
    private val notes = mutableMapOf<String, String?>()

    private val editor: SharedPreferences.Editor = proxy { own, name, args ->
        when (name) {
            "putString" -> own.also { notes[args[0] as String] = args[1] as String? }
            "remove" -> own.also { notes -= args[0] as String }
            else -> true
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
    }

    private class Fired(slot: Slot) : Intent() {
        private val extras = slot.toMap()
        override fun getAction() = WakePlan.FIRE
        override fun getStringExtra(name: String?) = extras[name] as String?
        override fun getLongExtra(name: String?, defaultValue: Long) = extras[name] as Long
        override fun getIntExtra(name: String?, defaultValue: Int) = extras[name] as Int
        override fun getBooleanExtra(name: String?, defaultValue: Boolean) = extras[name] as Boolean
    }

    // echte Uhr, der Empfänger liest sie selbst
    private val due = Slot("a", "kaffee", System.currentTimeMillis(), 5, 1, 5)

    private fun fire(slot: Slot) = WakeReceiver().onReceive(phone, Fired(slot))

    @Test
    fun geradeAusgemachterKlingeltNichtObwohlSeinAlarmSchonKommt() {
        // so schnell kann der Tipp nach dem letzten Planen kommen, der Alarm trägt noch den alten Stand
        notes["dropped"] = WakePlan.json(listOf(due.copy(free = true, targetId = "kuehlschrank")))
        fire(due)
        assertNull(notes["ring"])
    }

    @Test
    fun nurDerAusgemachteBleibtStill() {
        notes["dropped"] = WakePlan.json(listOf(due.copy(atMs = due.atMs - 60_000), due.copy(alarmId = "b")))
        // bis zum Klingeln kommt er, erst die Lautstärke gibt es hier nicht
        assertThrows(NullPointerException::class.java) { fire(due) }
    }
}
