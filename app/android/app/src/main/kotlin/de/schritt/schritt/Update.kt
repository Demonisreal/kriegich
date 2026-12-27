package de.schritt.schritt

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.content.IntentCompat
import de.schritt.schritt.wake.WakePlan
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.DigestInputStream
import java.security.MessageDigest
import kotlin.concurrent.thread

object Update {
    private var owner: Activity? = null
    private var channel: MethodChannel? = null
    private var front: Activity? = null
    private var confirm: Intent? = null

    @Volatile
    private var session = 0

    fun attach(activity: Activity, messenger: BinaryMessenger) {
        owner = activity
        channel = MethodChannel(messenger, "schritt/update").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "state" ->
                        result.success(
                            mapOf(
                                "code" to activity.packageManager.getPackageInfo(activity.packageName, 0).longVersionCode.toInt(),
                                "mayInstall" to activity.packageManager.canRequestPackageInstalls(),
                                "metered" to activity.getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered,
                                "wakeSoon" to WakePlan.soon(activity),
                            )
                        )
                    "openInstallSetting" -> {
                        activity.startActivity(
                            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}"))
                        )
                        result.success(null)
                    }
                    "install" -> install(
                        activity,
                        call.argument<String>("path").orEmpty(),
                        call.argument<String>("sha256").orEmpty(),
                        result,
                    )
                    else -> result.notImplemented()
                }
            }
        }
    }

    fun detach(activity: Activity) {
        if (owner !== activity) return
        owner = null
        channel = null
    }

    fun resumed(activity: Activity) {
        front = activity
        ask(activity)
        activity.getSystemService(NotificationManager::class.java).cancel(UPDATED)
    }

    fun paused() {
        front = null
    }

    fun arrived(intent: Intent) {
        if (intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, 0) != session) return
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            confirm = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_INTENT, Intent::class.java)
            front?.let(::ask)
            return
        }
        confirm = null
        tell(outcome(status), "$status: ${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}")
    }

    private fun ask(activity: Activity) {
        val dialog = confirm ?: return
        confirm = null
        if (WakePlan.soon(activity)) {
            session = 0
            tell("wakeSoon", null)
            return
        }
        activity.startActivity(dialog)
    }

    private fun tell(status: String, message: String?) {
        Log.i("schritt", "Update: $status $message")
        channel?.invokeMethod("result", mapOf("status" to status, "message" to message))
    }

    private fun install(activity: Activity, path: String, sha256: String, reply: MethodChannel.Result) {
        val apk = inside(activity.cacheDir, path)
        when {
            apk == null -> reply.error("failed", "Datei liegt nicht im Zwischenspeicher", null)
            !activity.packageManager.canRequestPackageInstalls() -> reply.error("notAllowed", null, null)
            WakePlan.soon(activity) -> reply.error("wakeSoon", null, null)
            else -> {
                val app = activity.applicationContext
                thread(name = "update") {
                    try {
                        val intact = handOver(app, apk, sha256)
                        app.mainExecutor.execute { if (intact) reply.success(null) else reply.error("checksum", null, null) }
                    } catch (e: Exception) {
                        Log.w("schritt", "Update nicht übergeben", e)
                        app.mainExecutor.execute { reply.error(if (noSpace(e)) "noSpace" else "failed", e.message, null) }
                    }
                }
            }
        }
    }

    private fun handOver(context: Context, apk: File, sha256: String): Boolean {
        val installer = context.packageManager.packageInstaller
        session = 0
        installer.mySessions.forEach { installer.abandonSession(it.sessionId) }
        apk.inputStream().use { from ->
            val size = from.channel.size()
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setAppPackageName(context.packageName)
            params.setSize(size)
            if (Build.VERSION.SDK_INT >= 31) {
                params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
            val id = installer.createSession(params)
            installer.openSession(id).use { open ->
                try {
                    val sha = MessageDigest.getInstance("SHA-256")
                    val intact = open.openWrite("schritt.apk", 0, size).use { to ->
                        DigestInputStream(from, sha).copyTo(to, 1 shl 16)
                        sha.digest().toHexString().equals(sha256, ignoreCase = true).also { if (it) open.fsync(to) }
                    }
                    if (!intact) {
                        open.abandon()
                        return false
                    }
                    session = id
                    open.commit(answer(context, id).intentSender)
                } catch (e: Exception) {
                    session = 0
                    open.abandon()
                    throw e
                }
            }
        }
        return true
    }

    private fun answer(context: Context, id: Int) =
        PendingIntent.getBroadcast(
            context, id, Intent(context, UpdateReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0,
        )
}

class UpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = Update.arrived(intent)
}

private const val UPDATED = 7004

// eigener Receiver, damit ein Fehler hier nie das Stellen des Weckers verhindert
class UpdatedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel("update", "Updates", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(
            context, 0, Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE,
        )
        nm.notify(
            UPDATED,
            Notification.Builder(context, "update")
                .setSmallIcon(R.drawable.ic_stat_schritt)
                .setContentTitle("Kriegich ist aktualisiert.")
                .setContentIntent(open)
                .setAutoCancel(true)
                .build(),
        )
    }
}

internal fun inside(dir: File, path: String): File? {
    val root = dir.canonicalFile
    return File(path).canonicalFile.takeIf { it != root && it.startsWith(root) }
}

internal fun outcome(status: Int) = when (status) {
    PackageInstaller.STATUS_SUCCESS -> "success"
    PackageInstaller.STATUS_FAILURE_ABORTED -> "aborted"
    PackageInstaller.STATUS_FAILURE_STORAGE -> "noSpace"
    PackageInstaller.STATUS_FAILURE_BLOCKED -> "blocked"
    else -> "failed"
}

private val spaceErrors = Regex("ENOSPC|enough space|no room|can't allocate|Failed to allocate \\d")

internal fun noSpace(e: Throwable) = generateSequence(e) { it.cause }.any { spaceErrors.containsMatchIn(it.message.orEmpty()) }
