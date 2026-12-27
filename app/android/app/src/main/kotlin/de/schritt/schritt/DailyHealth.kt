package de.schritt.schritt

import androidx.activity.ComponentActivity
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.OxygenSaturationRecord
import androidx.health.connect.client.records.Record
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.records.metadata.DataOrigin
import androidx.health.connect.client.request.AggregateGroupByDurationRequest
import androidx.health.connect.client.request.AggregateGroupByPeriodRequest
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import androidx.lifecycle.lifecycleScope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.Period
import kotlin.reflect.KClass
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

internal val dailyRights = mapOf(
    "pulse" to HealthPermission.getReadPermission(HeartRateRecord::class),
    "oxygen" to HealthPermission.getReadPermission(OxygenSaturationRecord::class),
    "workouts" to HealthPermission.getReadPermission(ExerciseSessionRecord::class),
    "steps" to HealthPermission.getReadPermission(StepsRecord::class),
)

internal fun kindsIn(granted: Set<String>): List<String> = dailyRights.filterValues { it in granted }.keys.toList()

// Puls, Sauerstoff, Training und Schritte; der Schlaf fragt in Health, sonst zählte ein Nein hier auch dort
class DailyHealth(private val activity: ComponentActivity) {
    private var waiting: MethodChannel.Result? = null
    private val asker =
        activity.registerForActivityResult(PermissionController.createRequestPermissionResultContract()) { granted ->
            waiting?.success(kindsIn(granted))
            waiting = null
        }

    // im Debug-Bau einstellbar, unter Samsungs Namen lässt sich im Emulator nichts anlegen
    private val samsung by lazy { setOf(DataOrigin(activity.getString(R.string.health_origin))) }
    private val client get() = HealthConnectClient.getOrCreate(activity)

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "schritt/daily").setMethodCallHandler { call, reply ->
            when (call.method) {
                "allowed" -> answer(reply) { allowed() }
                "askFor" -> askFor((call.arguments as List<*>).map { dailyRights.getValue(it as String) }.toSet(), reply)
                "pulse" -> answer(reply) { pulse(span(call.arguments)) }
                "oxygen" -> answer(reply) { oxygen(span(call.arguments)) }
                "workouts" -> answer(reply) { workouts(span(call.arguments)) }
                "pulseIn" -> answer(reply) { pulseIn(span(call.arguments)) }
                "steps" -> {
                    val (from, to) = (call.arguments as List<*>).map { LocalDate.parse(it as String) }
                    answer(reply) { mapOf("watch" to steps(from, to, samsung), "all" to steps(from, to, emptySet())) }
                }
                else -> reply.notImplemented()
            }
        }
    }

    private fun span(ends: Any?): TimeRangeFilter {
        val (from, to) = (ends as List<*>).map { Instant.ofEpochMilli(it as Long) }
        return TimeRangeFilter.between(from, to)
    }

    private fun askFor(rights: Set<String>, reply: MethodChannel.Result) {
        // null heißt überholt, das ist kein Nein
        waiting?.success(null)
        waiting = reply
        try {
            asker.launch(rights)
        } catch (e: RuntimeException) {
            waiting = null
            throw e
        }
    }

    private fun answer(reply: MethodChannel.Result, read: suspend () -> Any?) {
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

    private suspend fun allowed(): Map<String, Any> =
        when (HealthConnectClient.getSdkStatus(activity)) {
            HealthConnectClient.SDK_AVAILABLE ->
                mapOf("state" to "ready", "kinds" to kindsIn(client.permissionController.getGrantedPermissions()))
            HealthConnectClient.SDK_UNAVAILABLE_PROVIDER_UPDATE_REQUIRED ->
                mapOf("state" to "outdated", "kinds" to emptyList<String>())
            else -> mapOf("state" to "missing", "kinds" to emptyList<String>())
        }

    // abwechselnd Beginn der Viertelstunde und Schnitt, Lücken fehlen
    private suspend fun pulse(span: TimeRangeFilter): LongArray =
        client.aggregateGroupByDuration(
            AggregateGroupByDurationRequest(setOf(HeartRateRecord.BPM_AVG), span, Duration.ofMinutes(15), samsung)
        ).flatMap { quarter ->
            quarter.result[HeartRateRecord.BPM_AVG]?.let { listOf(quarter.startTime.toEpochMilli(), it) }.orEmpty()
        }.toLongArray()

    private suspend fun oxygen(span: TimeRangeFilter): Map<String, Any> {
        val readings = records(OxygenSaturationRecord::class, span)
        return mapOf(
            "at" to readings.map { it.time.toEpochMilli() }.toLongArray(),
            "percent" to readings.map { it.percentage.value }.toDoubleArray(),
        )
    }

    private suspend fun workouts(span: TimeRangeFilter): List<List<Long>> =
        records(ExerciseSessionRecord::class, span).map(::workout)

    private suspend fun pulseIn(span: TimeRangeFilter): Long? =
        client.aggregate(AggregateRequest(setOf(HeartRateRecord.BPM_AVG), span, samsung))[HeartRateRecord.BPM_AVG]

    private suspend fun steps(from: LocalDate, to: LocalDate, origins: Set<DataOrigin>): Map<String, Long> {
        // je Kalendertag geht nur mit Ortszeit, mit Instant wirft der Aufruf
        val days = TimeRangeFilter.between(from.atStartOfDay(), to.plusDays(1).atStartOfDay())
        return client.aggregateGroupByPeriod(
            AggregateGroupByPeriodRequest(setOf(StepsRecord.COUNT_TOTAL), days, Period.ofDays(1), origins)
        ).mapNotNull { day ->
            day.result[StepsRecord.COUNT_TOTAL]?.let { day.startTime.toLocalDate().toString() to it }
        }.toMap()
    }

    private suspend fun <T : Record> records(kind: KClass<T>, span: TimeRangeFilter): List<T> {
        val found = mutableListOf<T>()
        var page: String? = null
        do {
            val read = client.readRecords(ReadRecordsRequest(kind, span, samsung, pageSize = 1000, pageToken = page))
            found += read.records
            page = read.pageToken
        } while (page != null)
        return found
    }
}

// Titel, Notizen und Route bleiben, wo sie sind
internal fun workout(s: ExerciseSessionRecord): List<Long> =
    listOf(s.startTime.toEpochMilli(), s.endTime.toEpochMilli(), s.exerciseType.toLong())
