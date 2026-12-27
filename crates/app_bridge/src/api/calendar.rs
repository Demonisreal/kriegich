use chrono_tz::Tz;
use domain::busy;

use crate::api::motivation::{at, minute};
use crate::api::remind::Busy;

/// `spans` ohne Überlappung und an den Tagesgrenzen geschnitten, `minutes` ist ihre Summe.
pub struct BusyDay {
    pub day: String,
    pub spans: Vec<Busy>,
    pub minutes: u32,
}

/// Je App-Tag die belegte Zeit aus den Terminen, Tage ohne Termin fehlen.
pub fn busy_days(events: Vec<Busy>, time_zone: String, day_start_min: u16) -> Result<Vec<BusyDay>, String> {
    let tz: Tz = time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {time_zone}"))?;
    let events = events.iter().map(|b| Ok((at(b.from_ms)?, at(b.to_ms)?))).collect::<Result<Vec<_>, String>>()?;
    Ok(busy::busy_days(&events, tz, minute(day_start_min)?)
        .into_iter()
        .map(|d| BusyDay {
            day: d.day.to_string(),
            spans: d
                .spans
                .iter()
                .map(|(from, to)| Busy { from_ms: from.timestamp_millis(), to_ms: to.timestamp_millis() })
                .collect(),
            minutes: d.minutes,
        })
        .collect())
}

/// `goal_today` wie in `Standing`, nach einem Ziel nur für heute verschwindet der Vorschlag.
#[flutter_rust_bridge::frb(sync)]
pub fn full_day_hint(minutes: u32, goal_today: u32) -> bool {
    busy::full_day_hint(minutes, goal_today)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ueberlappung_zaehlt_einmal() {
        // 2026-12-08 10:00–11:00 und 10:30–12:00 in Berlin
        let events = vec![
            Busy { from_ms: 1_796_720_400_000, to_ms: 1_796_724_000_000 },
            Busy { from_ms: 1_796_722_200_000, to_ms: 1_796_727_600_000 },
        ];
        let days = busy_days(events, "Europe/Berlin".into(), 240).unwrap();
        assert_eq!(days.len(), 1);
        assert_eq!((days[0].day.as_str(), days[0].minutes), ("2026-12-08", 120));
        assert_eq!((days[0].spans[0].from_ms, days[0].spans[0].to_ms), (1_796_720_400_000, 1_796_727_600_000));
    }

    #[test]
    fn fehler_kommen_als_text_an() {
        assert_eq!(busy_days(vec![], "Mond/Krater".into(), 240).err().unwrap(), "unbekannte Zeitzone: Mond/Krater");
        assert_eq!(busy_days(vec![], "Europe/Berlin".into(), 1440).err().unwrap(), "Minute außerhalb 0–1439: 1440");
    }
}
