package de.schritt.schritt

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import androidx.lifecycle.lifecycleScope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

// liest nur Schlaf und schreibt nie; Werte und Meldungen gehören nicht ins Log
class Health(private val activity: ComponentActivity) {
    private val readSleep = HealthPermission.getReadPermission(SleepSessionRecord::class)
    private var waiting: MethodChannel.Result? = null
    private val asker =
        activity.registerForActivityResult(PermissionController.createRequestPermissionResultContract()) { granted ->
            waiting?.success(readSleep in granted)
            waiting = null
        }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "schritt/health").setMethodCallHandler { call, reply ->
            when (call.method) {
                "state" -> answer(reply) { state() }
                "ask" -> ask(reply)
                "sessions" -> {
                    val (from, to) = (call.arguments as List<*>).map { Instant.ofEpochMilli(it as Long) }
                    answer(reply) { sessions(from, to) }
                }
                "openSettings" -> {
                    // die Rechte von Kriegich selbst zeigt Android nur Apps mit Sonderrecht
                    open(Intent(HealthConnectClient.ACTION_HEALTH_CONNECT_SETTINGS))
                    reply.success(null)
                }
                "openStore" -> {
                    open(Intent(Intent.ACTION_VIEW, Uri.parse(STORE)).setPackage("com.android.vending"))
                    reply.success(null)
                }
                else -> reply.notImplemented()
            }
        }
    }

    private fun ask(reply: MethodChannel.Result) {
        waiting?.success(false)
        waiting = reply
        try {
            asker.launch(setOf(readSleep))
        } catch (e: RuntimeException) {
            waiting = null
            throw e
        }
    }

    private fun open(target: Intent) =
        try {
            activity.startActivity(target)
        } catch (e: ActivityNotFoundException) {
            openAppSettings()
        } catch (e: SecurityException) {
            openAppSettings()
        }

    private fun openAppSettings() = activity.startActivity(
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${activity.packageName}"))
    )

    private fun answer(reply: MethodChannel.Result, read: suspend () -> Any) {
        activity.lifecycleScope.launch {
            try {
                reply.success(read())
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                reply.error("unreadable", null, null)
            }
        }
    }

    private suspend fun state(): String =
        when (HealthConnectClient.getSdkStatus(activity)) {
            HealthConnectClient.SDK_AVAILABLE -> {
                val granted = HealthConnectClient.getOrCreate(activity).permissionController.getGrantedPermissions()
                if (readSleep in granted) "ready" else "denied"
            }
            HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED -> "outdated"
            else -> "missing"
        }

    private suspend fun sessions(from: Instant, to: Instant): List<Map<String, Any>> {
        val client = HealthConnectClient.getOrCreate(activity)
        val nights = mutableListOf<Map<String, Any>>()
        var page: String? = null
        do {
            val read = client.readRecords(
                ReadRecordsRequest(SleepSessionRecord::class, TimeRangeFilter.between(from, to), pageToken = page)
            )
            read.records.mapTo(nights, ::night)
            page = read.pageToken
        } while (page != null)
        return nights
    }
}

private const val STORE =
    "market://details?id=com.google.android.apps.healthdata&url=healthconnect%3A%2F%2Fonboarding"

private val awake = setOf(
    SleepSessionRecord.STAGE_TYPE_AWAKE,
    SleepSessionRecord.STAGE_TYPE_AWAKE_IN_BED,
    SleepSessionRecord.STAGE_TYPE_OUT_OF_BED,
)

internal fun night(s: SleepSessionRecord): Map<String, Any> = mapOf(
    "start" to s.startTime.toEpochMilli(),
    "end" to s.endTime.toEpochMilli(),
    "staged" to s.stages.isNotEmpty(),
    "awake" to s.stages.filter { it.stage in awake }
        .map { listOf(it.startTime.toEpochMilli(), it.endTime.toEpochMilli()) },
)
