package de.schritt.schritt.jam

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

private const val AUTOBAHN = "https://verkehr.autobahn.de/o/autobahn"
private const val MOST_BYTES = 2 shl 20
private val KINDS = listOf("warning", "closure")
private val ROAD = Regex("A\\d{1,3}a?")

// missing: Autobahnen, von denen mindestens eine Antwort fehlt
data class Haul(val reports: List<Report>, val missing: Set<String>)

class JamFetch(private val base: String = AUTOBAHN, private val withinMs: Int = 5_000) {
    fun reports(roads: Collection<String>): Haul {
        val (known, odd) = roads.distinct().partition(ROAD::matches)
        if (known.isEmpty()) return Haul(emptyList(), odd.toSet())
        val asks = known.flatMap { road -> KINDS.map { road to URL("$base/$road/services/$it") } }
        val pool = Executors.newFixedThreadPool(asks.size)
        try {
            val calls = asks.map { (road, url) -> Callable { readReports(road, get(url)) } }
            val replies = pool.invokeAll(calls, withinMs + 1_000L, TimeUnit.MILLISECONDS)
                .map { runCatching { it.get() }.getOrNull() }
            val missing = asks.filterIndexed { i, _ -> replies[i] == null }.map { it.first }
            return Haul(replies.filterNotNull().flatten(), missing.toSet() + odd)
        } finally {
            pool.shutdownNow()
        }
    }

    internal fun get(url: URL): String {
        val until = System.nanoTime() + withinMs * 1_000_000L
        val line = url.openConnection() as HttpURLConnection
        try {
            line.instanceFollowRedirects = false
            line.useCaches = false
            line.connectTimeout = withinMs
            line.readTimeout = withinMs
            // ohne das stünden dort Android-Fassung und Gerätename
            line.setRequestProperty("User-Agent", "")
            if (line.responseCode != HttpURLConnection.HTTP_OK) throw IOException("Status ${line.responseCode}")
            return line.inputStream.use { body(it, until) }
        } finally {
            line.disconnect()
        }
    }

    // die Frist gilt für die ganze Antwort, readTimeout nur für die Pause zwischen zwei Stücken
    private fun body(from: InputStream, until: Long): String {
        val text = ByteArrayOutputStream()
        val piece = ByteArray(16 shl 10)
        while (true) {
            val n = from.read(piece)
            if (n < 0) return text.toString(Charsets.UTF_8.name())
            text.write(piece, 0, n)
            if (text.size() > MOST_BYTES) throw IOException("Antwort ist zu groß")
            if (System.nanoTime() - until > 0) throw IOException("Antwort dauert zu lange")
        }
    }
}
