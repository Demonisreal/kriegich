use chrono::{NaiveTime, Utc};
use chrono_tz::Tz;

use crate::api::motivation::at;
use crate::api::stats::{StatsInput, to_input};

/// Heutiger Tag als `JJJJ-MM-TT`, gemessen an Zeitzone und Tagesgrenze.
#[flutter_rust_bridge::frb(sync)]
pub fn today_local(time_zone: String, day_start_min: u32) -> Result<String, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    Ok(domain::local_day(Utc::now(), tz, start).to_string())
}

/// App-Tag eines Zeitpunkts, `JJJJ-MM-TT`.
#[flutter_rust_bridge::frb(sync)]
pub fn day_at(at_ms: i64, time_zone: String, day_start_min: u32) -> Result<String, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    Ok(domain::local_day(at(at_ms)?, tz, start).to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn millis_until_next_day(time_zone: String, day_start_min: u32) -> Result<i64, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    let now = Utc::now();
    Ok((domain::next_day_start(now, tz, start) - now).num_milliseconds())
}

/// Ab 18:00 bis zur Tagesgrenze. `now_ms` kommt aus Dart, damit Tests die Uhrzeit festlegen.
#[flutter_rust_bridge::frb(sync)]
pub fn evening_check_due(now_ms: i64, time_zone: String, day_start_min: u32) -> Result<bool, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    Ok(domain::stats::evening_check_due(at(now_ms)?, tz, start))
}

#[flutter_rust_bridge::frb(sync)]
pub fn sunday_evening(now_ms: i64, time_zone: String, day_start_min: u32) -> Result<bool, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    Ok(domain::stats::sunday_evening(at(now_ms)?, tz, start))
}

/// Am Sonntag (App-Tag) ab 18:00 bis zur Tagesgrenze, wenn der Wochenrückblick etwas zeigt.
#[flutter_rust_bridge::frb(sync)]
pub fn week_row_due(now_ms: i64, time_zone: String, day_start_min: u32, input: StatsInput) -> Result<bool, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    Ok(domain::stats::week_row_due(at(now_ms)?, tz, start, &to_input(input)?))
}

/// „Wie war die Nacht?“ von der Tagesgrenze bis 12:00, liegt sie ab 12:00, acht Stunden lang.
#[flutter_rust_bridge::frb(sync)]
pub fn night_row_due(now_ms: i64, time_zone: String, day_start_min: u32) -> Result<bool, String> {
    let (tz, _) = zone_and_start(&time_zone, day_start_min)?;
    Ok(domain::therapy::night_row_due(at(now_ms)?, tz, day_start_min as u16))
}

/// „Wie war die Stunde?“ ab 60 Minuten nach `at_ms`, dem Beginn der Stunde, bis zur Tagesgrenze.
#[flutter_rust_bridge::frb(sync)]
pub fn session_row_due(now_ms: i64, at_ms: i64, time_zone: String, day_start_min: u32) -> Result<bool, String> {
    let (tz, _) = zone_and_start(&time_zone, day_start_min)?;
    Ok(domain::therapy::session_row_due(at(now_ms)?, at(at_ms)?, tz, day_start_min as u16))
}

pub(crate) fn zone_and_start(time_zone: &str, day_start_min: u32) -> Result<(Tz, NaiveTime), String> {
    let tz: Tz = time_zone
        .parse()
        .map_err(|_| format!("unbekannte Zeitzone: {time_zone}"))?;
    let start = NaiveTime::from_num_seconds_from_midnight_opt(day_start_min * 60, 0)
        .ok_or_else(|| format!("Tagesgrenze außerhalb 0–1439 min: {day_start_min}"))?;
    Ok((tz, start))
}

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR: i64 = 60 * 60 * 1000;
    // 2026-12-07 15:00 in Berlin
    const AT: i64 = 1_796_652_000_000;

    #[test]
    fn nacht_zeile_mit_zone_und_tagesgrenze() {
        let due = |now_ms, zone: &str, start| night_row_due(now_ms, zone.into(), start);
        assert_eq!(due(AT - 4 * HOUR, "Europe/Berlin", 240), Ok(true));
        assert_eq!(due(AT - 3 * HOUR, "Europe/Berlin", 240), Ok(false));
        // in UTC ist es erst 11:00
        assert_eq!(due(AT - 3 * HOUR, "UTC", 240), Ok(true));
        assert_eq!(due(AT, "Europe/Berlin", 14 * 60), Ok(true));
        assert_eq!(due(AT, "Mond", 240).unwrap_err(), "unbekannte Zeitzone: Mond");
        assert!(due(AT, "UTC", 24 * 60).is_err());
    }

    #[test]
    fn stunden_zeile_mit_zone_und_tagesgrenze() {
        let due = |now_ms, start| session_row_due(now_ms, AT, "Europe/Berlin".into(), start);
        assert_eq!(due(AT + HOUR - 1, 240), Ok(false));
        assert_eq!(due(AT + HOUR, 240), Ok(true));
        assert_eq!(due(AT + 10 * HOUR, 240), Ok(true));
        // 01:00 liegt bei Tagesgrenze 0:00 schon am nächsten Tag
        assert_eq!(due(AT + 10 * HOUR, 0), Ok(false));
    }
}
