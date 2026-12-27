package de.schritt.schritt

import android.graphics.Bitmap
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickMultipleVisualMedia
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.time.DateTimeException
import java.time.LocalDateTime
import kotlin.concurrent.thread

// so viele wie outingPhotosMost in outing_pages.dart und flyerImagesMost in flyer_reading.dart
private const val MOST = 12

class PhotoPick(private val activity: ComponentActivity) {
    private class Waiting(val targets: List<File>, val side: Int, val reply: MethodChannel.Result)

    private val app by lazy { activity.applicationContext }
    private var waiting: Waiting? = null
    private var turn = 0
    private val picker = activity.registerForActivityResult(PickVisualMedia()) { uri ->
        // nach einem Neustart der Activity wartet niemand mehr, dann wählt Mika noch mal
        val asked = waiting ?: return@registerForActivityResult
        waiting = null
        if (uri == null) asked.reply.success(null) else fetch(uri, asked)
    }
    private val several = activity.registerForActivityResult(PickMultipleVisualMedia(MOST)) { uris ->
        val asked = waiting ?: return@registerForActivityResult
        waiting = null
        val chosen = chosen(uris, asked.targets.size)
        if (chosen == null) asked.reply.success(null) else fetchAll(chosen, asked)
    }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "schritt/photopick").setMethodCallHandler { call, reply ->
            when (call.method) {
                "pick" -> {
                    val asked = call.arguments as Map<*, *>
                    pick(picker, listOf(asked["path"] as String), asked["side"] as Int, reply)
                }
                "pickMany" -> {
                    val asked = call.arguments as Map<*, *>
                    pick(several, (asked["paths"] as List<*>).map { it as String }, asked["side"] as Int, reply)
                }
                else -> reply.notImplemented()
            }
        }
    }

    private fun pick(
        from: ActivityResultLauncher<PickVisualMediaRequest>,
        paths: List<String>,
        side: Int,
        reply: MethodChannel.Result,
    ) {
        val photos = File(app.filesDir, "photos")
        val targets = paths.map { inside(photos, it) ?: return reply.error("notSaved", null, null) }
        waiting?.reply?.success(null)
        waiting = Waiting(targets, side, reply)
        try {
            from.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly))
        } catch (e: RuntimeException) {
            waiting = null
            throw e
        }
    }

    private fun fetch(uri: Uri, asked: Waiting) {
        val mine = ++turn
        val target = asked.targets.single()
        thread(name = "monatsfoto") { load(uri, asked, target, File("${target.path}.$mine"), mine) }
    }

    private fun fetchAll(uris: List<Uri>, asked: Waiting) {
        val mine = ++turn
        thread(name = "ausflugsfotos") {
            val targets = asked.targets.take(uris.size)
            val parts = targets.map { File("${it.path}.$mine") }
            val read = try {
                writeAll(parts) { i, part -> readable { decode(uris[i], asked.side) }?.let { write(it, part) } != null }
            } catch (e: Exception) {
                Log.w("schritt", "Fotos nicht geholt: ${e.javaClass.simpleName}")
                null
            }
            app.mainExecutor.execute {
                when {
                    read == null -> asked.reply.error("notSaved", null, null)
                    mine != turn || activity.isDestroyed -> {
                        parts.forEach(File::delete)
                        asked.reply.success(null)
                    }
                    moveAll(parts, targets, read) -> asked.reply.success(read)
                    else -> asked.reply.error("notSaved", null, null)
                }
            }
        }
    }

    private fun <T> readable(open: () -> T): T? = try {
        open()
    } catch (e: Exception) {
        Log.w("schritt", "Foto nicht lesbar: ${e.javaClass.simpleName}")
        null
    }

    private fun load(uri: Uri, asked: Waiting, target: File, part: File, mine: Int) {
        var why = "unreadable"
        try {
            val taken = takenDay(stamp(uri), LocalDateTime.now())
            val photo = decode(uri, asked.side)
            why = "notSaved"
            target.parentFile?.mkdirs()
            write(photo, part)
            app.mainExecutor.execute {
                when {
                    // hing der Anbieter, ist inzwischen ein anderes Foto gewählt oder die Seite weg
                    mine != turn || activity.isDestroyed -> {
                        part.delete()
                        asked.reply.success(null)
                    }
                    part.renameTo(target) -> asked.reply.success(taken)
                    else -> {
                        part.delete()
                        asked.reply.error(why, null, null)
                    }
                }
            }
        } catch (e: Exception) {
            part.delete()
            // die Meldung nennt Datei und Adresse
            Log.w("schritt", "Foto nicht geholt: $why ${e.javaClass.simpleName}")
            app.mainExecutor.execute { asked.reply.error(why, null, null) }
        }
    }

    private fun stamp(uri: Uri) = runCatching {
        app.contentResolver.openInputStream(uri)?.use { ExifInterface(it).getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL) }
    }.getOrNull()

    // ImageDecoder dreht nach EXIF und liest auch HEIC, dekodiert wird gleich verkleinert
    private fun decode(uri: Uri, side: Int) =
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(app.contentResolver, uri)) { decoder, info, _ ->
            val (width, height) = fitted(info.size.width, info.size.height, side)
            decoder.setTargetSize(width, height)
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        }

    private fun write(photo: Bitmap, part: File) {
        // die Zusatzebene von Ultra-HDR käme sonst samt Metadaten mit
        if (Build.VERSION.SDK_INT >= 34) photo.gainmap = null
        FileOutputStream(part).use {
            if (!photo.compress(Bitmap.CompressFormat.JPEG, 85, it)) throw IOException()
            it.fd.sync()
        }
    }
}

// die Dateiauswahl alter Geräte kennt keine Obergrenze; null heißt abgebrochen
internal fun <T> chosen(photos: List<T>, most: Int): List<T>? = photos.take(most).ifEmpty { null }

// write sagt, ob das Foto lesbar war; wirft es, bleibt keins liegen
internal fun writeAll(parts: List<File>, write: (Int, File) -> Boolean): List<Boolean> = try {
    parts.first().parentFile?.mkdirs()
    parts.mapIndexed(write)
} catch (e: Exception) {
    parts.forEach(File::delete)
    throw e
}

// alle lesbaren oder keins
internal fun moveAll(parts: List<File>, targets: List<File>, read: List<Boolean>): Boolean {
    val pairs = parts.zip(targets).filterIndexed { i, _ -> read[i] }
    val moved = pairs.takeWhile { (part, target) -> part.renameTo(target) }
    if (moved.size == pairs.size) return true
    moved.forEach { (_, target) -> target.delete() }
    parts.forEach(File::delete)
    return false
}

internal fun fitted(width: Int, height: Int, side: Int): Pair<Int, Int> {
    val long = maxOf(width, height)
    if (long <= side) return width to height
    fun scaled(edge: Int) = maxOf(1, (edge.toLong() * side / long).toInt())
    return scaled(width) to scaled(height)
}

private val exifTime = Regex("""^(\d{4})\D(\d\d)\D(\d\d)\D(\d\d)\D(\d\d)""")

// leer, wenn die Angabe fehlt oder nicht stimmen kann; eine zurückgesetzte Kamera nennt 1970 oder 1980
internal fun takenDay(stamp: String?, now: LocalDateTime): String {
    val (year, month, day, hour, minute) = exifTime.find(stamp.orEmpty())?.destructured ?: return ""
    val taken = try {
        LocalDateTime.of(year.toInt(), month.toInt(), day.toInt(), hour.toInt(), minute.toInt())
    } catch (e: DateTimeException) {
        return ""
    }
    // der Tag der App beginnt um 04:00
    val on = taken.minusHours(4).toLocalDate()
    return if (on.year < 1995 || on > now.minusHours(4).toLocalDate()) "" else "$on"
}
