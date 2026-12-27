use chrono::{DateTime, NaiveDate, TimeDelta, Utc};
use chrono_tz::Tz;

use crate::{clock, local_day, to_utc};

pub const FULL_DAY_MIN: u32 = 4 * 60;

/// `spans` liegen innerhalb des App-Tags `day`, ohne Überlappung und aufsteigend.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BusyDay {
    pub day: NaiveDate,
    pub spans: Vec<(DateTime<Utc>, DateTime<Utc>)>,
    pub minutes: u32,
}

/// Belegte Zeit je App-Tag, Tage ohne Termin fehlen.
pub fn busy_days(events: &[(DateTime<Utc>, DateTime<Utc>)], tz: Tz, day_start_min: u16) -> Vec<BusyDay> {
    let start = clock(day_start_min);
    let mut sorted: Vec<_> = events.iter().copied().filter(|(from, to)| from < to).collect();
    sorted.sort();
    let mut merged: Vec<(DateTime<Utc>, DateTime<Utc>)> = Vec::new();
    for (from, to) in sorted {
        match merged.last_mut() {
            Some(last) if from <= last.1 => last.1 = last.1.max(to),
            _ => merged.push((from, to)),
        }
    }

    let mut days: Vec<BusyDay> = Vec::new();
    for (mut from, to) in merged {
        // Tag weiterzählen: liegt die Grenze in der doppelten Stunde, kann local_day hinter der Grenze zurückbleiben
        let mut day = local_day(from, tz, start);
        while from < to {
            let cut = to_utc(tz, day.succ_opt().unwrap().and_time(start)).min(to);
            if cut > from {
                match days.last_mut() {
                    Some(d) if d.day == day => d.spans.push((from, cut)),
                    _ => days.push(BusyDay { day, spans: vec![(from, cut)], minutes: 0 }),
                }
                from = cut;
            }
            day = day.succ_opt().unwrap();
        }
    }
    for d in &mut days {
        d.minutes = d.spans.iter().map(|(from, to)| *to - *from).sum::<TimeDelta>().num_minutes() as u32;
    }
    days
}

/// „Voller Tag“ lohnt nur, wenn das Ziel noch kleiner werden kann.
pub fn full_day_hint(minutes: u32, goal_today: u32) -> bool {
    minutes >= FULL_DAY_MIN && goal_today > 1
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::motivation::tests::{day, local};

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    fn span(from: &str, to: &str) -> (DateTime<Utc>, DateTime<Utc>) {
        (local(BERLIN, from), local(BERLIN, to))
    }

    #[test]
    fn grenze_in_der_doppelten_stunde() {
        let at = |s: &str| s.parse::<DateTime<Utc>>().unwrap();
        let days = busy_days(&[(at("2026-10-25T01:15:00Z"), at("2026-10-25T03:00:00Z"))], BERLIN, 150);
        assert!(days.iter().flat_map(|d| &d.spans).all(|(from, to)| from < to));
        assert_eq!(days.iter().map(|d| d.minutes).sum::<u32>(), 105);
    }

    #[test]
    fn ueberlappende_termine_zaehlen_einmal() {
        let days = busy_days(
            &[
                span("2026-12-08T14:00", "2026-12-08T15:30"),
                span("2026-12-08T09:00", "2026-12-08T10:00"),
                span("2026-12-08T15:00", "2026-12-08T17:00"),
                span("2026-12-08T09:30", "2026-12-08T09:45"),
            ],
            BERLIN,
            4 * 60,
        );
        assert_eq!(
            days,
            vec![BusyDay {
                day: day("2026-12-08"),
                spans: vec![span("2026-12-08T09:00", "2026-12-08T10:00"), span("2026-12-08T14:00", "2026-12-08T17:00")],
                minutes: 4 * 60,
            }]
        );
    }

    #[test]
    fn aneinander_grenzende_termine_werden_einer() {
        let days = busy_days(
            &[span("2026-12-08T10:00", "2026-12-08T11:00"), span("2026-12-08T11:00", "2026-12-08T12:00")],
            BERLIN,
            4 * 60,
        );
        assert_eq!(days[0].spans, vec![span("2026-12-08T10:00", "2026-12-08T12:00")]);
    }

    #[test]
    fn schnitt_an_der_tagesgrenze() {
        // 22:00 bis 06:00 am nächsten Morgen, der App-Tag wechselt um 04:00
        let days = busy_days(&[span("2026-12-08T22:00", "2026-12-09T06:00")], BERLIN, 4 * 60);
        assert_eq!(days.len(), 2);
        assert_eq!((days[0].day, days[0].minutes), (day("2026-12-08"), 6 * 60));
        assert_eq!(days[0].spans, vec![span("2026-12-08T22:00", "2026-12-09T04:00")]);
        assert_eq!((days[1].day, days[1].minutes), (day("2026-12-09"), 2 * 60));
        assert_eq!(days[1].spans, vec![span("2026-12-09T04:00", "2026-12-09T06:00")]);
    }

    #[test]
    fn mehrtaegiger_termin_fuellt_die_tage_dazwischen() {
        let days = busy_days(&[span("2026-12-08T12:00", "2026-12-10T12:00")], BERLIN, 4 * 60);
        let minutes: Vec<_> = days.iter().map(|d| (d.day, d.minutes)).collect();
        assert_eq!(
            minutes,
            vec![(day("2026-12-08"), 16 * 60), (day("2026-12-09"), 24 * 60), (day("2026-12-10"), 8 * 60)]
        );
    }

    #[test]
    fn tag_der_sommerzeit_hat_23_stunden() {
        // in der Nacht auf den 29.03. fehlt eine Stunde, der App-Tag 28.03. hat nur 23
        let days = busy_days(&[span("2026-03-28T04:00", "2026-03-29T04:00")], BERLIN, 4 * 60);
        assert_eq!(days.len(), 1);
        assert_eq!((days[0].day, days[0].minutes), (day("2026-03-28"), 23 * 60));
    }

    #[test]
    fn termin_ohne_dauer_belegt_nichts() {
        assert!(busy_days(&[span("2026-12-08T10:00", "2026-12-08T10:00")], BERLIN, 4 * 60).is_empty());
    }

    #[test]
    fn voller_tag_ab_vier_stunden_und_ziel_ueber_eins() {
        assert!(full_day_hint(5 * 60, 3));
        assert!(full_day_hint(240, 2));
        assert!(!full_day_hint(239, 3));
        assert!(!full_day_hint(5 * 60, 1));
        assert!(!full_day_hint(5 * 60, 0));
    }
}
