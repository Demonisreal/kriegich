use domain::late;

use crate::api::motivation::{at, minute, parse_day, slot, to_facts, to_intake, to_med, to_on, Intake, MedFacts, OnFrom, TaskFacts};
use crate::api::tag::zone_and_start;

/// Ob die Aufgabe an `day` offen blieb und am Tag danach noch nachgetragen werden kann.
#[flutter_rust_bridge::frb(sync)]
pub fn open_yesterday(task: TaskFacts, day: String) -> Result<bool, String> {
    Ok(late::task_open(&to_facts(&task)?, parse_day(&day)?))
}

/// Einnahmezeiten, die an `day` fällig waren und keinen Haken haben, auch bei heute abgesetzten.
#[flutter_rust_bridge::frb(sync)]
pub fn late_slots(med: MedFacts, meds_on: Vec<OnFrom>, day: String, day_start_min: u16) -> Result<Vec<u16>, String> {
    let switches = meds_on.iter().map(to_on).collect::<Result<Vec<_>, _>>()?;
    Ok(late::slots_open(&to_med(&med)?, &switches, parse_day(&day)?, minute(day_start_min)?))
}

/// Wann eine Einnahme an `day` geplant war, als Rechenwert für den Bestand.
#[flutter_rust_bridge::frb(sync)]
pub fn planned_at(
    day: String,
    slot_min: u16,
    quiet_to_min: u16,
    time_zone: String,
    day_start_min: u32,
) -> Result<i64, String> {
    let (tz, _) = zone_and_start(&time_zone, day_start_min)?;
    let planned = late::planned_at(parse_day(&day)?, slot(slot_min)?, minute(quiet_to_min)?, tz, day_start_min as u16);
    Ok(planned.timestamp_millis())
}

/// Anfang und Ende des App-Tags `day`.
#[flutter_rust_bridge::frb(sync)]
pub fn day_span(day: String, time_zone: String, day_start_min: u32) -> Result<(i64, i64), String> {
    let (tz, _) = zone_and_start(&time_zone, day_start_min)?;
    let (from, to) = late::day_span(parse_day(&day)?, tz, day_start_min as u16);
    Ok((from.timestamp_millis(), to.timestamp_millis()))
}

/// Ob die Einnahme bei den 24 Stunden bis `now_ms` mitzählt, wie in `as_needed`.
#[flutter_rust_bridge::frb(sync)]
pub fn in_last_24h(intake: Intake, now_ms: i64) -> Result<bool, String> {
    Ok(to_intake(&intake)?.in_day_until(at(now_ms)?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spanne_und_geplante_zeit_in_berlin() {
        let (from, to) = day_span("2026-12-22".into(), "Europe/Berlin".into(), 240).unwrap();
        assert_eq!((from, to), (1_797_908_400_000, 1_797_994_800_000));
        let evening = planned_at("2026-12-22".into(), 1200, 480, "Europe/Berlin".into(), 240).unwrap();
        assert_eq!(evening - from, 16 * 3_600_000);

        let late = |now| {
            let span_ms = Some((from, to));
            in_last_24h(Intake { day: "2026-12-22".into(), slot_min: 1200, amount: 1.0, taken_at_ms: evening, span_ms }, now)
        };
        assert_eq!(late(to + 24 * 3_600_000 - 1), Ok(true));
        assert_eq!(late(to + 24 * 3_600_000), Ok(false));
    }
}
