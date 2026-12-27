package de.schritt.schritt

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors

// zeichnet die Seiten der Vorschau, das PDF kommt als Bytes und bleibt nirgends liegen
object PdfPages {
    // nacheinander, eine Seite braucht als Bild schon fast 20 MB
    private val worker = Executors.newSingleThreadExecutor()

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "schritt/pdf").setMethodCallHandler { call, reply ->
            when (call.method) {
                "page" -> {
                    val asked = call.arguments as Map<*, *>
                    worker.execute {
                        try {
                            val drawn = draw(
                                app.cacheDir,
                                asked["pdf"] as ByteArray,
                                asked["page"] as Int,
                                asked["width"] as Int,
                            )
                            app.mainExecutor.execute { reply.success(drawn) }
                        } catch (e: Throwable) {
                            // für ein Bild dieser Größe kann der Speicher fehlen
                            if (e !is Exception && e !is OutOfMemoryError) throw e
                            Log.w("schritt", "PDF-Seite nicht gezeichnet: ${e.javaClass.simpleName}")
                            app.mainExecutor.execute { reply.error("unreadable", null, null) }
                        }
                    }
                }
                else -> reply.notImplemented()
            }
        }
    }

    private fun draw(cache: File, pdf: ByteArray, page: Int, width: Int): Map<String, Any> =
        PdfRenderer(opened(cache, pdf)).use { pages ->
            pages.openPage(page).use { sheet ->
                val shot = Bitmap.createBitmap(width, width * sheet.height / sheet.width, Bitmap.Config.ARGB_8888)
                // PdfRenderer lässt den Grund durchsichtig, im dunklen Design wäre die Schrift sonst weg
                shot.eraseColor(Color.WHITE)
                sheet.render(shot, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                val png = ByteArrayOutputStream()
                shot.compress(Bitmap.CompressFormat.PNG, 100, png)
                shot.recycle()
                mapOf("count" to pages.pageCount, "png" to png.toByteArray())
            }
        }

    // offen bleibt sie lesbar; stirbt die App vor dem Löschen, räumt clearShared beim nächsten Start auf
    private fun opened(cache: File, pdf: ByteArray): ParcelFileDescriptor {
        val file = File.createTempFile("Kriegich-", ".pdf", cache)
        try {
            file.writeBytes(pdf)
            return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        } finally {
            file.delete()
        }
    }
}
