package de.schritt.schritt.work

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.io.Serializable
import java.util.concurrent.FutureTask

class WorkProvider : ContentProvider() {
    override fun onCreate() = true

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle? {
        val app = context ?: return null
        val job = FutureTask { WorkBridge.answer(app, method, arg.orEmpty(), extras ?: Bundle.EMPTY) }
        Handler(Looper.getMainLooper()).post(job)
        return runCatching { Bundle().apply { putSerializable("answer", job.get() as Serializable?) } }
            .onFailure { Log.e("schritt", "Runde, $method gescheitert: ${(it.cause ?: it).javaClass.simpleName}") }
            .getOrNull()
    }

    override fun query(uri: Uri, columns: Array<String>?, where: String?, args: Array<String>?, order: String?): Cursor? = null

    override fun getType(uri: Uri): String? = null

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, where: String?, args: Array<String>?) = 0

    override fun update(uri: Uri, values: ContentValues?, where: String?, args: Array<String>?) = 0
}
