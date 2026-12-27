package de.schritt.schritt

import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.util.zip.ZipInputStream
import kotlin.concurrent.thread

// „Persönliche Daten herunterladen“ aus Samsung Health, als Ordner oder als ZIP
class SamsungPicker(activity: ComponentActivity) {
    private val app by lazy { activity.applicationContext }
    private var waiting: MethodChannel.Result? = null

    @Volatile
    private var turn = 0
    private val folder = activity.registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { read(it, ::fromFolder) }
    private val zip = activity.registerForActivityResult(ActivityResultContracts.OpenDocument()) { read(it, ::fromZip) }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "schritt/samsung").setMethodCallHandler { call, reply ->
            when (call.method) {
                "folder" -> pick(folder, null, reply)
                "zip" -> pick(zip, arrayOf("application/zip", "application/x-zip-compressed", "application/octet-stream"), reply)
                "stop" -> {
                    turn++
                    reply.success(null)
                }
                else -> reply.notImplemented()
            }
        }
    }

    private fun <T> pick(picker: ActivityResultLauncher<T>, input: T, reply: MethodChannel.Result) {
        waiting?.success(null)
        waiting = reply
        try {
            picker.launch(input)
        } catch (e: RuntimeException) {
            waiting = null
            throw e
        }
    }

    private fun read(uri: Uri?, tables: (Uri, () -> Boolean) -> Map<String, ByteArray>) {
        // nach einem Prozessende wartet niemand mehr, dann wählt Mika noch mal
        val reply = waiting ?: return
        waiting = null
        if (uri == null) return reply.success(null)
        val mine = ++turn
        thread(name = "samsung") {
            val answer: () -> Unit = try {
                val found = tables(uri) { mine != turn }
                if ("sleep" in found) ({ reply.success(found) }) else ({ reply.error("missing", null, null) })
            } catch (e: Exception) {
                val why = (e as? Refused)?.why ?: "unreadable"
                // die Meldung nennt Datei und Adresse
                Log.w("schritt", "Alte Nächte nicht gelesen: $why ${e.javaClass.simpleName}")
                ({ reply.error(why, null, (e as? Refused)?.table) })
            }
            app.mainExecutor.execute { if (mine == turn) answer() else reply.success(null) }
        }
    }

    // nur die oberste Ebene, in jsons/ liegen Zehntausende Dateien
    private fun fromFolder(tree: Uri, stopped: () -> Boolean): Map<String, ByteArray> {
        val files = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val ids = mutableMapOf<String, String>()
        (app.contentResolver.query(files, arrayOf(Document.COLUMN_DISPLAY_NAME, Document.COLUMN_DOCUMENT_ID), null, null, null)
            ?: throw IOException()).use {
            while (it.moveToNext()) ids[it.getString(0) ?: continue] = it.getString(1)
        }
        return newest(ids.keys).mapValues { (table, name) ->
            val file = DocumentsContract.buildDocumentUriUsingTree(tree, ids.getValue(name))
            (app.contentResolver.openInputStream(file) ?: throw Refused("unreadable", table)).use { capped(it, table, stopped) }
        }
    }

    private fun fromZip(uri: Uri, stopped: () -> Boolean) =
        (app.contentResolver.openInputStream(uri) ?: throw IOException()).use { zipTables(it, stopped) }
}

internal class Refused(val why: String, val table: String) : Exception()

// daneben liegen sleep_data, sleep_combined und andere, die ähnlich heißen
private val tableNames = mapOf(
    "sleep" to Regex("""com\.samsung\.shealth\.sleep\.\d+\.csv"""),
    "stages" to Regex("""com\.samsung\.health\.sleep_stage\.\d+\.csv"""),
)

private const val TABLE_MAX = 64 shl 20

internal fun tableOf(name: String) = tableNames.entries.firstOrNull { it.value.matches(name) }?.key

// liegen zwei Stände im selben Ordner, gilt der jüngere
internal fun newest(names: Iterable<String>): Map<String, String> =
    names.sorted().mapNotNull { name -> tableOf(name)?.let { it to name } }.toMap()

internal fun zipTables(from: InputStream, stopped: () -> Boolean = { false }, max: Int = TABLE_MAX): Map<String, ByteArray> {
    val found = mutableMapOf<String, Pair<String, ByteArray>>()
    val zip = ZipInputStream(from.buffered(1 shl 16))
    // bis zum Ende, der jüngere Stand kann hinten liegen
    while (true) {
        val name = (zip.nextEntry ?: break).name.substringAfterLast('/')
        if (stopped()) throw InterruptedIOException()
        val table = tableOf(name) ?: continue
        if (found[table].let { it == null || it.first < name }) found[table] = name to capped(zip, table, stopped, max)
    }
    return found.mapValues { it.value.second }
}

internal fun capped(from: InputStream, table: String, stopped: () -> Boolean = { false }, max: Int = TABLE_MAX): ByteArray {
    val read = ByteArrayOutputStream()
    val part = ByteArray(1 shl 16)
    while (true) {
        val n = try {
            from.read(part)
        } catch (e: IOException) {
            throw Refused("unreadable", table)
        }
        if (n < 0) return read.toByteArray()
        if (stopped()) throw InterruptedIOException()
        if (read.size() + n > max) throw Refused("tooBig", table)
        read.write(part, 0, n)
    }
}
