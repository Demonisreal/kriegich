package de.schritt.schritt

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.io.InputStream
import kotlin.concurrent.thread

class BackupPicker(activity: ComponentActivity) {
    private class AnyFile : ActivityResultContracts.OpenDocument() {
        // für .db melden die Anbieter verschiedene Typen
        override fun createIntent(context: Context, input: Array<String>) =
            super.createIntent(context, input).addCategory(Intent.CATEGORY_OPENABLE)
    }

    private class Refused(val why: String) : Exception()

    private val app by lazy { activity.applicationContext }
    private var waiting: Pair<File, MethodChannel.Result>? = null
    private var turn = 0
    private val picker = activity.registerForActivityResult(AnyFile()) { uri ->
        // nach einem Prozessende wartet niemand mehr, dann wählt Mika noch mal
        val (target, reply) = waiting ?: return@registerForActivityResult
        waiting = null
        if (uri == null) reply.success(null) else fetch(uri, target, reply)
    }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "schritt/backup").setMethodCallHandler { call, reply ->
            when (call.method) {
                "pick" -> pick(call.arguments as String, reply)
                "keepKeys" -> thread(name = "backup") {
                    val kept = keyFiles.map { app.getSharedPreferences(it, Context.MODE_PRIVATE).edit().commit() }.all { it }
                    app.mainExecutor.execute { reply.success(kept) }
                }
                else -> reply.notImplemented()
            }
        }
    }

    private fun pick(path: String, reply: MethodChannel.Result) {
        val target = inside(File(app.filesDir, "einspielen"), path) ?: return reply.error("unreadable", null, null)
        waiting?.second?.success(null)
        waiting = target to reply
        try {
            picker.launch(arrayOf("*/*"))
        } catch (e: RuntimeException) {
            waiting = null
            throw e
        }
    }

    private fun fetch(uri: Uri, target: File, reply: MethodChannel.Result) {
        val mine = ++turn
        val part = File("${target.path}.$mine")
        thread(name = "backup") { load(uri, part, target, mine, reply) }
    }

    private fun load(uri: Uri, part: File, target: File, mine: Int, reply: MethodChannel.Result) {
        try {
            val (name, size) = describe(uri)
            // Auswahl, Journal beim Umschlüsseln und Kopie vor dem Umstellen
            if (size != null && app.filesDir.usableSpace < 3 * size + (20 shl 20)) throw Refused("noSpace")
            target.parentFile?.mkdirs()
            (app.contentResolver.openInputStream(uri) ?: throw IOException()).use { copy(it, part) }
            app.mainExecutor.execute {
                when {
                    // hing der Anbieter, ist inzwischen vielleicht eine andere Datei gewählt
                    mine != turn -> {
                        part.delete()
                        reply.success(null)
                    }
                    part.renameTo(target) -> reply.success(name)
                    else -> reply.error("unreadable", null, null)
                }
            }
        } catch (e: Exception) {
            part.delete()
            val why = when {
                e is Refused -> e.why
                noSpace(e) -> "noSpace"
                else -> "unreadable"
            }
            // die Meldung nennt Datei und Adresse
            Log.w("schritt", "Sicherung nicht geholt: $why ${e.javaClass.simpleName}")
            app.mainExecutor.execute { reply.error(why, null, null) }
        }
    }

    private fun copy(from: InputStream, target: File) {
        val head = head(from)
        if (head.isEmpty()) throw Refused("empty")
        if (!isBackup(head)) throw Refused("notBackup")
        target.outputStream().use {
            it.write(head)
            from.copyTo(it, 1 shl 16)
        }
    }

    private fun describe(uri: Uri): Pair<String, Long?> = runCatching {
        app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
            if (it.moveToFirst()) (it.getString(0) ?: "Sicherung") to (if (it.isNull(1)) null else it.getLong(1)) else null
        }
    }.getOrNull() ?: ("Sicherung" to null)
}

// Einträge, verpackter Schlüssel und Verfahren von flutter_secure_storage, das schreibt nur mit apply()
private val keyFiles =
    listOf("FlutterSecureStorage", "FlutterSecureKeyStorage", "FlutterSecureStorageConfiguration:FlutterSecureStorage")

private const val HEAD = 24

// Seitengröße und Ränder stehen auch in der verschlüsselten Datei im Klartext
private val layout = byteArrayOf(0x10, 0, 1, 1, 0x20, 0x40, 0x20, 0x20)

internal fun head(from: InputStream): ByteArray {
    val head = ByteArray(HEAD)
    var got = 0
    while (got < HEAD) {
        val n = from.read(head, got, HEAD - got)
        if (n < 0) break
        got += n
    }
    return head.copyOf(got)
}

internal fun isBackup(head: ByteArray) = head.size == HEAD && head.copyOfRange(16, HEAD).contentEquals(layout)
