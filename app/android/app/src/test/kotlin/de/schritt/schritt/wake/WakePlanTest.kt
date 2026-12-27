package de.schritt.schritt.wake

import de.schritt.schritt.wake.WakePlan.Ring
import de.schritt.schritt.wake.WakePlan.Slot
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

// eingefroren, nie anpassen: so liegt der Klingelplan nach einem Update auf dem Handy
class WakePlanTest {
    private val slotsV1 =
        """[{"alarmId":"a1","targetId":"kaffee","atMs":1798174800000,"escapeMin":5},""" +
            """{"alarmId":"b2","targetId":"kuehlschrank","atMs":1798261200000,"escapeMin":10}]"""
    private val ringV1 =
        """{"alarmId":"a1","targetId":"kaffee","startedAt":1798174801234,"escapeMin":5,"volume":3,"atMs":1798174800000}"""
    private val ringOhneTermin =
        """{"alarmId":"a1","targetId":"kaffee","startedAt":1798174801234,"escapeMin":5,"volume":3}"""

    // eingefroren aus der ersten Fassung mit Weckerreihe
    private val slotsV2 =
        """[{"alarmId":"a1","targetId":"kaffee","atMs":1798174800000,"escapeMin":5,"count":4,"gapMin":10}]"""
    private val ringV2 =
        """{"alarmId":"a1","targetId":"kaffee","startedAt":1798174801234,"escapeMin":5,"volume":3,"atMs":1798174800000,""" +
            """"count":4,"gapMin":10,"rung":1,"toneAt":1798176000456,"waiting":[{"alarmId":"b2","targetId":"kuehlschrank",""" +
            """"atMs":1798175100000,"escapeMin":10,"count":3,"gapMin":60}]}"""

    @Test
    fun termineAusCode1() {
        assertEquals(
            listOf(Slot("a1", "kaffee", 1798174800000, 5, 1, 5), Slot("b2", "kuehlschrank", 1798261200000, 10, 1, 5)),
            WakePlan.readSlots(slotsV1),
        )
        assertEquals(emptyList<Slot>(), WakePlan.readSlots("[]"))
    }

    @Test
    fun klingelnAusCode1() {
        val slot = Slot("a1", "kaffee", 1798174800000, 5, 1, 5)
        assertEquals(Ring(slot, 1798174801234, 3, -1, 1798174801234, emptyList()), WakePlan.readRing(ringV1))
    }

    @Test
    fun klingelnOhneTerminNimmtDenBeginn() {
        val slot = Slot("a1", "kaffee", 1798174801234, 5, 1, 5)
        assertEquals(Ring(slot, 1798174801234, 3, -1, 1798174801234, emptyList()), WakePlan.readRing(ringOhneTermin))
    }

    @Test
    fun reiheAusDerZweitenFassung() {
        val slot = Slot("a1", "kaffee", 1798174800000, 5, 4, 10)
        val waits = Slot("b2", "kuehlschrank", 1798175100000, 10, 3, 60)
        val ring = Ring(slot, 1798174801234, 3, 1, 1798176000456, listOf(waits))
        assertEquals(listOf(slot), WakePlan.readSlots(slotsV2))
        assertEquals(ring, WakePlan.readRing(ringV2))
        assertEquals(listOf(slot, waits), WakePlan.readSlots(WakePlan.json(listOf(slot, waits))))
        assertEquals(ring, WakePlan.readRing(WakePlan.json(ring)))
    }

    @Test
    fun kaputtGemerktesNimmtDieReiheNichtMit() {
        val ring = WakePlan.readRing(ringV2.replace(""""alarmId":"b2",""", ""))
        assertEquals(1, ring.rung)
        assertEquals(emptyList<Slot>(), ring.waiting)
    }

    @Test
    fun ohneReihenfelderVonDartEinEinzelwecker() {
        val sent = mapOf("alarmId" to "a1", "targetId" to "kaffee", "atMs" to 1798174800000, "escapeMin" to 5)
        assertEquals(Slot("a1", "kaffee", 1798174800000, 5, 1, 5), WakePlan.readSlot(sent))
        assertEquals(
            Slot("a1", "kaffee", 1798174800000, 5, 4, 10),
            WakePlan.readSlot(sent + mapOf("count" to 4, "gapMin" to 10)),
        )
    }

    @Test
    fun kaputteEintraegeFallenEinzelnRaus() {
        assertEquals(listOf(5L, 7L), WakePlan.readList("[5,\"x\",7]") { getLong(it) })
        assertEquals(emptyList<Long>(), WakePlan.readList("kein json") { getLong(it) })
        assertEquals(emptyList<Long>(), WakePlan.readList(null) { getLong(it) })
        val heil = """{"id":"k1","alarmId":"a1","startedAt":1,"endedAt":2,"how":"photo"}"""
        assertEquals(listOf("k1"), WakePlan.readLog("""["x",{"id":"halb"},$heil]""").map { it["id"] })
    }

    @Test
    fun freierTerminUeberstehtDenSpeicher() {
        val free = Slot("a", "kaffee", 1_000, 5, 4, 10, free = true)
        assertEquals(listOf(free), WakePlan.readSlots(WakePlan.json(listOf(free))))
    }

    @Test
    fun extraWeckerUeberstehtSpeicherUndKlingeln() {
        val extra = Slot("a", "kaffee", 1_000, 5, 1, 5, extra = true)
        assertEquals(listOf(extra), WakePlan.readSlots(WakePlan.json(listOf(extra))))
        val ring = Ring(extra, 1_050, 3, -1, 1_050, listOf(extra))
        assertEquals(ring, WakePlan.readRing(WakePlan.json(ring)))
        val under = Ring(extra.copy(alarmId = "b"), 2_000, 3, -1, 2_000, emptyList(), ring)
        assertEquals(under, WakePlan.readRing(WakePlan.json(under)))
        assertEquals(extra, WakePlan.readSlot(extra.toMap()))
        assertFalse(WakePlan.readSlot(extra.toMap() - "extra").extra)
    }

    @Test
    fun klingelnderMerktSichObErFreiWar() {
        val ring = Ring(Slot("a", "kaffee", 1_000, 5, 1, 5, free = true), 1_050, 3, -1, 1_050, emptyList())
        assertEquals(ring, WakePlan.readRing(WakePlan.json(ring)))
    }

    @Test
    fun nameUeberstehtSpeicherUndKlingeln() {
        val slot = Slot("a", "kocher", 1_000, 5, 1, 5, name = "Wasserkocher")
        assertEquals(listOf(slot), WakePlan.readSlots(WakePlan.json(listOf(slot))))
        val ring = Ring(slot, 1_050, 3, -1, 1_050, listOf(slot))
        assertEquals(ring, WakePlan.readRing(WakePlan.json(ring)))
        val sent = mapOf("alarmId" to "a", "targetId" to "kocher", "atMs" to 1_000, "escapeMin" to 5, "name" to "Wasserkocher")
        assertEquals(slot, WakePlan.readSlot(sent))
    }

    @Test
    fun ohneNamenStehtKeinNull() {
        val slot = Slot("a", "kocher", 1_000, 5, 1, 5)
        assertFalse("name" in slot.toMap())
        assertEquals(null, WakePlan.readSlots(WakePlan.json(listOf(slot))).single().name)
        assertEquals(null, WakePlan.readSlot(slot.toMap() + ("name" to null)).name)
    }
}
