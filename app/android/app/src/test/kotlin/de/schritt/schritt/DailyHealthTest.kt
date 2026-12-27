package de.schritt.schritt

import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.metadata.Metadata
import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Test

class DailyHealthTest {
    @Test
    fun `je Art ein eigenes Recht, keins davon ist der Schlaf`() {
        assertEquals(listOf("pulse", "oxygen", "workouts", "steps"), dailyRights.keys.toList())
        assertEquals(
            setOf(
                "android.permission.health.READ_HEART_RATE",
                "android.permission.health.READ_OXYGEN_SATURATION",
                "android.permission.health.READ_EXERCISE",
                "android.permission.health.READ_STEPS",
            ),
            dailyRights.values.toSet(),
        )
    }

    @Test
    fun `nur Erlaubtes kommt zurück`() {
        assertEquals(emptyList<String>(), kindsIn(setOf("android.permission.health.READ_SLEEP")))
        assertEquals(
            listOf("pulse", "workouts"),
            kindsIn(
                setOf(
                    "android.permission.health.READ_EXERCISE",
                    "android.permission.health.READ_SLEEP",
                    "android.permission.health.READ_HEART_RATE",
                )
            ),
        )
    }

    @Test
    fun `ein Training gibt nur Zeiten und Art weiter`() {
        val (start, end) = listOf("2026-12-22T14:10:00Z", "2026-12-22T14:45:00Z").map(Instant::parse)
        val walk = ExerciseSessionRecord(
            start,
            null,
            end,
            null,
            Metadata.manualEntry(),
            ExerciseSessionRecord.EXERCISE_TYPE_WALKING,
            "Runde um den Block",
            "Notiz",
        )
        assertEquals(listOf(start.toEpochMilli(), end.toEpochMilli(), 79L), workout(walk))
    }
}
