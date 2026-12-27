package de.schritt.schritt.jam

import java.io.IOException
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URL
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class JamFetchTest {
    private val asked = ConcurrentLinkedQueue<String>()
    private val agents = ConcurrentLinkedQueue<String>()
    private var answer: OutputStream.(String) -> Unit = { reply("""{"warning": []}""") }
    private val pool = Executors.newCachedThreadPool()
    private val server = ServerSocket(0, 50, InetAddress.getLoopbackAddress()).also { door ->
        pool.execute { runCatching { while (true) door.accept().let { pool.execute { serve(it) } } } }
    }
    private val base = "http://127.0.0.1:${server.localPort}"
    private val fetch = JamFetch(base, withinMs = 400)

    private fun serve(call: Socket) = call.use {
        val head = generateSequence(it.getInputStream().bufferedReader()::readLine).takeWhile(String::isNotEmpty).toList()
        val path = head.first().split(' ')[1]
        asked += path
        agents += head.filter { row -> row.startsWith("User-Agent:") }.joinToString().removePrefix("User-Agent:").trim()
        runCatching { it.getOutputStream().answer(path) }
    }

    private fun OutputStream.head(status: Int, vararg more: String) =
        write((listOf("HTTP/1.1 $status x", "Connection: close") + more + "" + "").joinToString("\r\n").toByteArray())

    private fun OutputStream.reply(text: String, status: Int = 200) {
        head(status, "Content-Length: ${text.length}")
        write(text.toByteArray())
    }

    @After
    fun aus() {
        server.close()
        pool.shutdownNow()
    }

    @Test
    fun holtBeideDiensteOhneKennung() {
        val jam = """{"warning": [{"identifier": "x", "delayTimeValue": "9", "geometry": {"coordinates": [[7.1, 50.8]]}}]}"""
        answer = { reply(if (it.endsWith("A7/services/warning")) jam else """{"closure": []}""") }
        val haul = fetch.reports(listOf("A7", "A3", "A7"))
        assertEquals(listOf(Report("x", "A7", 9, false, listOf(Spot(50.8, 7.1)))), haul.reports)
        assertEquals(emptySet<String>(), haul.missing)
        assertEquals(
            listOf("/A3/services/closure", "/A3/services/warning", "/A7/services/closure", "/A7/services/warning"),
            asked.sorted(),
        )
        assertEquals(setOf(""), agents.toSet())
    }

    @Test
    fun wasKeineAutobahnIstGehtNichtHinaus() {
        val odd = listOf("Köln", "A7/../x", "a7", "")
        assertEquals(Haul(emptyList(), odd.toSet()), fetch.reports(odd))
        assertTrue(asked.isEmpty())
    }

    @Test
    fun eineFehlendeAntwortNimmtDieAnderenNichtMit() {
        answer = { if (it.startsWith("/A3/")) reply("weg", 503) else reply("""{"warning": []}""") }
        assertEquals(Haul(emptyList(), setOf("A3")), fetch.reports(listOf("A7", "A3")))
    }

    @Test
    fun keineWeiterleitungUndNurZweiMegabyte() {
        answer = { if (it == "/neu") reply("{}") else head(302, "Location: $base/neu", "Content-Length: 0") }
        assertThrows(IOException::class.java) { fetch.get(URL("$base/alt")) }
        assertEquals(listOf("/alt"), asked.toList())
        answer = { reply("x".repeat(2 shl 20)) }
        assertEquals(2 shl 20, fetch.get(URL("$base/voll")).length)
        answer = { reply("x".repeat((2 shl 20) + 1)) }
        assertThrows(IOException::class.java) { fetch.get(URL("$base/voll")) }
    }

    @Test
    fun tropfendeAntwortHaeltNichtAuf() {
        answer = {
            head(200)
            repeat(30) {
                write(32)
                Thread.sleep(100)
            }
        }
        val from = System.nanoTime()
        assertEquals(setOf("A7"), fetch.reports(listOf("A7")).missing)
        assertTrue((System.nanoTime() - from) / 1_000_000 < 2_000)
    }

    @Test
    fun ohneNetzStillNichts() {
        server.close()
        assertEquals(Haul(emptyList(), setOf("A7")), fetch.reports(listOf("A7")))
    }
}
