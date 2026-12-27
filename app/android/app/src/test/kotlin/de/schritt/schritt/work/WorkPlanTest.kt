package de.schritt.schritt.work

import de.schritt.schritt.work.WorkPlan.Chosen
import de.schritt.schritt.work.WorkPlan.Done
import de.schritt.schritt.work.WorkPlan.Work
import org.json.JSONException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Test

// eingefroren aus der ersten Fassung, nie anpassen: so liegt die Runde nach einem Update auf dem Handy
class WorkPlanTest {
    private val waitsV1 =
        """{"id":"r1","startAt":1798174800000,"minutes":30,"gapMin":5,"dueAt":1798174800000,"shots":0,"misses":0,""" +
            """"clock":1798000000000,"boot":41}"""
    private val ringsV1 =
        """{"id":"r1","startAt":1798174800000,"minutes":30,"gapMin":10,"dueAt":1798175400000,"endAt":1798176600000,""" +
            """"ringAt":1798175400123,"shots":2,"misses":1,"first":"work/a.jpg","latest":"work/b.jpg","last":"AACAPw==",""" +
            """"clock":1798000000000,"boot":41}"""
    private val doneV1 =
        """{"id":"r1","endedAt":1798176601000,"minutes":30,"full":true,"first":"work/a.jpg","latest":"work/b.jpg"}"""

    private val waits =
        Work("r1", 1798174800000, 30, 5, 1798174800000, clock = 1798000000000, boot = 41)
    private val rings = Work(
        "r1", 1798174800000, 30, 10, 1798175400000, 1798176600000, 1798175400123, 2, 1,
        "work/a.jpg", "work/b.jpg", "AACAPw==", 1798000000000, 41,
    )

    @Test
    fun rundeAusDerErstenFassung() {
        assertEquals(waits, WorkPlan.readWork(waitsV1))
        assertEquals(rings, WorkPlan.readWork(ringsV1))
        assertEquals(Done("r1", 1798176601000, 30, true, "work/a.jpg", "work/b.jpg"), WorkPlan.readDone(doneV1))
        assertEquals(Chosen(15, 30, 5), WorkPlan.readChosen("""{"leadMin":15,"minutes":30,"gapMin":5}"""))
    }

    @Test
    fun ergebnisOhneFotos() {
        val bare = Done("r1", 1798176601000, 30, true, null, null)
        assertFalse("first" in WorkPlan.json(bare))
        assertEquals(bare, WorkPlan.readDone("""{"id":"r1","endedAt":1798176601000,"minutes":30,"full":true}"""))
        assertEquals(bare.copy(first = "a"), WorkPlan.readDone(WorkPlan.json(bare.copy(first = "a"))))
    }

    @Test
    fun hinUndZurueck() {
        for (work in listOf(waits, rings)) assertEquals(work, WorkPlan.readWork(WorkPlan.json(work)))
        val done = Done("r1", 5, 30, false, "a", "b")
        assertEquals(done, WorkPlan.readDone(WorkPlan.json(done)))
        assertEquals(Chosen(0, 120, 15), WorkPlan.readChosen(WorkPlan.json(Chosen(0, 120, 15))))
    }

    @Test
    fun ausdruecklichLeerGiltAlsLeer() {
        assertEquals(waits, WorkPlan.readWork(waitsV1.replace("}", ""","endAt":null,"ringAt":null,"last":null}""")))
    }

    @Test
    fun unlesbaresWirdNichtGeraten() {
        for (broken in listOf("", "kein json", "{}", waitsV1.replace("1798174800000", "\"bald\""), waitsV1.dropLast(9))) {
            assertThrows(broken, JSONException::class.java) { WorkPlan.readWork(broken) }
        }
    }
}
