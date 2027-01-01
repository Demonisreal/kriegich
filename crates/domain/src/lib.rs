use chrono::{DateTime, NaiveDate, NaiveDateTime, NaiveTime, TimeDelta, TimeZone, Timelike, Utc};
use chrono_tz::Tz;

pub mod ask;
pub mod away;
pub mod batch;
pub mod bath;
pub mod booklet;
pub mod busy;
pub mod cabinet;
pub mod car;
pub mod climb;
pub mod comeback;
pub mod cost;
pub mod day;
pub mod energy;
pub mod evening;
pub mod flyer;
pub mod food;
pub mod fridge;
pub mod fridge_ai;
pub mod gifts;
pub mod health;
pub mod holiday;
pub mod home;
pub mod household;
pub mod hut;
pub mod ideas;
pub mod journey;
pub mod kcal;
pub mod late;
pub mod learn;
pub mod leftovers;
pub mod load;
pub mod makeover;
pub mod meds;
pub mod money;
pub mod motivation;
pub mod never;
pub mod outing;
pub mod pair;
pub mod plants;
pub mod prices;
pub mod proof;
pub mod pulse;
pub mod purchases;
pub mod questionnaire;
pub mod receipt;
pub mod remind;
pub mod repeat;
pub mod rows;
pub mod samsung;
pub mod savings;
pub mod share_text;
pub mod shelf;
pub mod shop;
pub mod signs;
pub mod sky;
pub mod sleep_plan;
pub mod stash;
pub mod stats;
pub mod suggest;
pub mod therapy;
pub mod trip;
pub mod visit;
pub mod wake;
pub mod walk_map;
pub mod walks;
pub mod wall;
pub mod wardrobe;
pub mod watch;
pub mod weather;
pub mod week;

/// Zu welchem Tag ein Zeitpunkt zählt, wenn der Tag erst um `day_start` beginnt.
pub fn local_day(at: DateTime<Utc>, tz: Tz, day_start: NaiveTime) -> NaiveDate {
    let shift = TimeDelta::seconds(day_start.num_seconds_from_midnight().into());
    (at.with_timezone(&tz).naive_local() - shift).date()
}

pub(crate) fn clock(min: u16) -> NaiveTime {
    NaiveTime::from_num_seconds_from_midnight_opt(u32::from(min) * 60, 0).unwrap()
}

pub fn next_day_start(at: DateTime<Utc>, tz: Tz, day_start: NaiveTime) -> DateTime<Utc> {
    to_utc(tz, local_day(at, tz, day_start).succ_opt().unwrap().and_time(day_start))
}

/// In einer Sommerzeit-Lücke gilt die erste Minute, die es lokal gibt, bei doppelter Stunde die frühere.
pub(crate) fn to_utc(tz: Tz, local: NaiveDateTime) -> DateTime<Utc> {
    (0..=24 * 60)
        .find_map(|m| tz.from_local_datetime(&(local + TimeDelta::minutes(m))).earliest())
        .unwrap()
        .with_timezone(&Utc)
}

#[cfg(test)]
mod tests {
    use super::*;

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    fn four() -> NaiveTime {
        NaiveTime::from_hms_opt(4, 0, 0).unwrap()
    }

    fn day(y: i32, m: u32, d: u32) -> NaiveDate {
        NaiveDate::from_ymd_opt(y, m, d).unwrap()
    }

    #[test]
    fn nachts_vor_der_grenze_zaehlt_zum_vortag() {
        // 03:30 Berlin im Winter = 02:30 UTC
        let at = Utc.with_ymd_and_hms(2026, 12, 9, 2, 30, 0).unwrap();
        assert_eq!(local_day(at, BERLIN, four()), day(2026, 12, 8));
    }

    #[test]
    fn ab_der_grenze_zaehlt_der_neue_tag() {
        let at = Utc.with_ymd_and_hms(2026, 12, 9, 3, 0, 0).unwrap();
        assert_eq!(local_day(at, BERLIN, four()), day(2026, 12, 9));
    }

    #[test]
    fn mitternacht_als_grenze() {
        let at = Utc.with_ymd_and_hms(2026, 12, 8, 23, 30, 0).unwrap();
        assert_eq!(local_day(at, BERLIN, NaiveTime::MIN), day(2026, 12, 9));
    }

    #[test]
    fn umstellung_auf_sommerzeit() {
        // 29.03.2026: 02:00 springt auf 03:00, 04:00 MESZ = 02:00 UTC
        let kurz_davor = Utc.with_ymd_and_hms(2026, 3, 29, 1, 59, 0).unwrap();
        let grenze = Utc.with_ymd_and_hms(2026, 3, 29, 2, 0, 0).unwrap();
        assert_eq!(local_day(kurz_davor, BERLIN, four()), day(2026, 3, 28));
        assert_eq!(local_day(grenze, BERLIN, four()), day(2026, 3, 29));
    }

    #[test]
    fn umstellung_auf_winterzeit() {
        // 25.10.2026: 03:00 MESZ springt zurück auf 02:00 MEZ, beide 02:xx liegen vor der Grenze
        let erste = Utc.with_ymd_and_hms(2026, 10, 25, 0, 30, 0).unwrap();
        let zweite = Utc.with_ymd_and_hms(2026, 10, 25, 1, 30, 0).unwrap();
        let grenze = Utc.with_ymd_and_hms(2026, 10, 25, 3, 0, 0).unwrap();
        assert_eq!(local_day(erste, BERLIN, four()), day(2026, 10, 24));
        assert_eq!(local_day(zweite, BERLIN, four()), day(2026, 10, 24));
        assert_eq!(local_day(grenze, BERLIN, four()), day(2026, 10, 25));
    }

    #[test]
    fn reise_nach_westen_springt_zurueck() {
        let at = Utc.with_ymd_and_hms(2026, 12, 9, 5, 0, 0).unwrap();
        assert_eq!(local_day(at, BERLIN, four()), day(2026, 12, 9));
        assert_eq!(local_day(at, chrono_tz::America::New_York, four()), day(2026, 12, 8));
    }

    #[test]
    fn naechste_grenze() {
        let at = Utc.with_ymd_and_hms(2026, 12, 8, 20, 0, 0).unwrap();
        assert_eq!(next_day_start(at, BERLIN, four()), Utc.with_ymd_and_hms(2026, 12, 9, 3, 0, 0).unwrap());
        // nachts vor der Grenze ist die nächste Grenze noch am selben Kalendertag
        let nachts = Utc.with_ymd_and_hms(2026, 12, 9, 1, 0, 0).unwrap();
        assert_eq!(next_day_start(nachts, BERLIN, four()), Utc.with_ymd_and_hms(2026, 12, 9, 3, 0, 0).unwrap());
    }

    #[test]
    fn grenze_in_der_sommerzeit_luecke() {
        let at = Utc.with_ymd_and_hms(2026, 3, 28, 12, 0, 0).unwrap();
        let halb3 = NaiveTime::from_hms_opt(2, 30, 0).unwrap();
        // 29.03. 02:30 gibt es in Berlin nicht, der Tag wechselt um 03:00 MESZ = 01:00 UTC
        let grenze = next_day_start(at, BERLIN, halb3);
        assert_eq!(grenze, Utc.with_ymd_and_hms(2026, 3, 29, 1, 0, 0).unwrap());
        assert_eq!(local_day(grenze, BERLIN, halb3), day(2026, 3, 29));
        assert_eq!(local_day(grenze - TimeDelta::minutes(1), BERLIN, halb3), day(2026, 3, 28));
    }

    #[test]
    fn halbe_stunde_sommerzeit() {
        // Lord Howe springt am 04.10.2026 von 02:00 auf 02:30
        let lh = chrono_tz::Australia::Lord_Howe;
        let at = Utc.with_ymd_and_hms(2026, 10, 3, 6, 0, 0).unwrap();
        let grenze = next_day_start(at, lh, NaiveTime::from_hms_opt(2, 15, 0).unwrap());
        assert_eq!(grenze.with_timezone(&lh).naive_local(), day(2026, 10, 4).and_hms_opt(2, 30, 0).unwrap());
    }

    #[test]
    fn zwei_stunden_luecke_ohne_absturz() {
        // Troll springt am 29.03.2026 von 01:00 UTC direkt auf 03:00 lokal
        let troll = chrono_tz::Antarctica::Troll;
        let at = Utc.with_ymd_and_hms(2026, 3, 28, 12, 0, 0).unwrap();
        let grenze = next_day_start(at, troll, NaiveTime::from_hms_opt(1, 30, 0).unwrap());
        assert_eq!(grenze, Utc.with_ymd_and_hms(2026, 3, 29, 1, 0, 0).unwrap());
    }
}
