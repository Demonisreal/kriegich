use chrono_tz::Tz;
use domain::wake;

use crate::api::motivation::{at, minute, parse_day};

/// `time_min` ab lokaler Mitternacht, `weekdays` als Bitmaske Mo=1 … So=64, `count` über 1 ist eine Reihe alle `gap_min`.
/// Mit `only` (`2026-12-24`) klingelt er nur an diesem Kalendertag.
pub struct WakeAlarm {
    pub id: String,
    pub target_id: String,
    pub time_min: u16,
    pub weekdays: u8,
    pub escape_min: u16,
    pub count: u16,
    pub gap_min: u16,
    pub on: bool,
    pub only: Option<String>,
}

/// Eine Reihe ist ein Klingeltermin, `at_ms` ihre erste Weckzeit.
pub struct WakeSlot {
    pub alarm_id: String,
    pub target_id: String,
    pub at_ms: i64,
    pub escape_min: u16,
    pub count: u16,
    pub gap_min: u16,
}

/// Ein Termin, dessen Gegenstand feststeht: schon vorbei oder in der Sperrfrist.
pub struct WakePick {
    pub at_ms: i64,
    pub target_id: String,
}

/// `outliers` sind Indizes in `refs`.
pub struct WakeCalib {
    pub threshold: f32,
    pub outliers: Vec<u32>,
}

pub struct WakeCheck {
    pub pass: bool,
    pub score: f32,
    pub dark: bool,
}

/// Ein falscher Wecker darf die anderen nicht mitnehmen: Reihe kürzen, nur ohne gültige Uhrzeit fällt er weg.
/// Bei einem unlesbaren Datum gilt der Wochentag, lieber einmal zu viel geweckt als gar nicht.
pub(crate) fn to_alarm(a: WakeAlarm) -> Option<wake::Alarm> {
    let (count, gap_min) = wake::clamp_series(a.count, a.gap_min);
    Some(wake::Alarm {
        id: a.id,
        target_id: a.target_id,
        time_min: minute(a.time_min).ok()?,
        weekdays: a.weekdays,
        escape_min: a.escape_min,
        count,
        gap_min,
        on: a.on,
        only: a.only.and_then(|day| parse_day(&day).ok().filter(|d| d.to_string() == day)),
    })
}

/// `alarms` nach `id` sortiert übergeben, in derselben Minute gewinnt die höhere Anzahl, dann der vordere.
pub fn wake_next_slots(
    alarms: Vec<WakeAlarm>,
    now_ms: i64,
    time_zone: String,
    days: u32,
    max: u32,
) -> Result<Vec<WakeSlot>, String> {
    let tz: Tz = time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {time_zone}"))?;
    if !(1..=366).contains(&days) {
        return Err(format!("Tage außerhalb 1–366: {days}"));
    }
    if max == 0 {
        return Err("Klingelplan ohne Termine: max ist 0".into());
    }
    let alarms: Vec<_> = alarms.into_iter().filter_map(to_alarm).collect();
    Ok(wake::next_slots(&alarms, at(now_ms)?, tz, days, max)
        .into_iter()
        .map(to_slot)
        .collect())
}

fn to_slot(s: wake::Slot) -> WakeSlot {
    WakeSlot {
        alarm_id: s.alarm_id,
        target_id: s.target_id,
        at_ms: s.at.timestamp_millis(),
        escape_min: s.escape_min,
        count: s.count,
        gap_min: s.gap_min,
    }
}

pub(crate) fn from_slots(slots: Vec<WakeSlot>) -> Result<Vec<wake::Slot>, String> {
    slots
        .into_iter()
        .map(|s| {
            Ok(wake::Slot {
                alarm_id: s.alarm_id,
                target_id: s.target_id,
                at: at(s.at_ms)?,
                escape_min: s.escape_min,
                count: s.count,
                gap_min: s.gap_min,
            })
        })
        .collect()
}

/// `shuffled` sind die Wecker mit „Jedes Mal etwas anderes“, `silent` Termine, die trotzdem nicht klingeln.
pub fn wake_shuffle(
    slots: Vec<WakeSlot>,
    shuffled: Vec<String>,
    targets: Vec<String>,
    known: Vec<WakePick>,
    silent: Vec<WakeSlot>,
    time_zone: String,
) -> Result<Vec<WakeSlot>, String> {
    let tz: Tz = time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {time_zone}"))?;
    let slots = from_slots(slots)?;
    let silent = from_slots(silent)?;
    let known = known
        .into_iter()
        .map(|p| Ok(wake::Pick { at: at(p.at_ms)?, target_id: p.target_id }))
        .collect::<Result<Vec<_>, String>>()?;
    Ok(wake::shuffle(slots, &shuffled, &targets, &known, &silent, tz).into_iter().map(to_slot).collect())
}

/// IDs eingeschalteter Wecker, die sich mit `id` überschneiden. In `alarms` steckt der ungespeicherte Stand aus dem Editor.
#[flutter_rust_bridge::frb(sync)]
pub fn wake_overlaps(alarms: Vec<WakeAlarm>, id: String) -> Vec<String> {
    let alarms: Vec<_> = alarms.into_iter().filter_map(to_alarm).collect();
    wake::overlaps(&alarms, &id)
}

/// IDs der Extra-Wecker, deren letzte Weckzeit mehr als 30 Minuten her ist.
#[flutter_rust_bridge::frb(sync)]
pub fn wake_spent(alarms: Vec<WakeAlarm>, now_ms: i64, time_zone: String) -> Result<Vec<String>, String> {
    let tz: Tz = time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {time_zone}"))?;
    let alarms: Vec<_> = alarms.into_iter().filter_map(to_alarm).collect();
    Ok(wake::spent(&alarms, at(now_ms)?, tz))
}

/// `false`, wenn ein Extra-Wecker nicht mehr klingeln kann oder in der nächsten Minute dran wäre.
#[flutter_rust_bridge::frb(sync)]
pub fn wake_in_time(alarm: WakeAlarm, now_ms: i64, time_zone: String) -> Result<bool, String> {
    let tz: Tz = time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {time_zone}"))?;
    let now = at(now_ms)?;
    Ok(to_alarm(alarm).is_some_and(|a| wake::in_time(&a, now, tz)))
}

/// Für den Editor: Abstand 3 bis 60 Minuten, höchstens zwei Stunden bis zur letzten Weckzeit.
#[flutter_rust_bridge::frb(sync)]
pub fn wake_series_fits(count: u16, gap_min: u16) -> bool {
    wake::series_fits(count, gap_min)
}

pub fn wake_load(model: Vec<u8>) -> Result<(), String> {
    vision::load(&model)
}

pub fn wake_thumb(jpeg: Vec<u8>, like: Option<Vec<u8>>) -> Result<Vec<u8>, String> {
    vision::thumb(&jpeg, like.as_deref())
}

/// `thumb` ist das Vorschaubild aus `wake_thumb`, nicht das Originalfoto.
pub fn wake_embed(thumb: Vec<u8>) -> Result<Vec<f32>, String> {
    vision::embed(&thumb)
}

pub fn wake_calibrate(refs: Vec<Vec<f32>>) -> WakeCalib {
    let calib = vision::calibrate(&refs);
    WakeCalib { threshold: calib.threshold, outliers: calib.outliers }
}

pub fn wake_check(jpeg: Vec<u8>, refs: Vec<Vec<f32>>, threshold: f32) -> Result<WakeCheck, String> {
    let check = vision::check(&jpeg, &refs, threshold)?;
    Ok(WakeCheck { pass: check.pass, score: check.score, dark: check.dark })
}

#[flutter_rust_bridge::frb(sync)]
pub fn wake_model() -> String {
    vision::MODEL.into()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn alarm(time_min: u16) -> WakeAlarm {
        WakeAlarm {
            id: "a".into(),
            target_id: "t".into(),
            time_min,
            weekdays: 0b111_1111,
            escape_min: 5,
            count: 1,
            gap_min: 5,
            on: true,
            only: None,
        }
    }

    // 2026-12-08 07:00 in Berlin
    const NOW: i64 = 1_796_709_600_000;

    #[test]
    fn naechster_termin_in_millisekunden() {
        let slots = wake_next_slots(vec![alarm(6 * 60 + 30)], NOW, "Europe/Berlin".into(), 2, 4000).unwrap();
        assert_eq!(slots.len(), 1);
        assert_eq!(slots[0].at_ms, 1_796_794_200_000);
        assert_eq!((slots[0].alarm_id.as_str(), slots[0].target_id.as_str(), slots[0].escape_min), ("a", "t", 5));
    }

    #[test]
    fn fehler_kommen_als_text_an() {
        let err = wake_next_slots(vec![alarm(6 * 60)], NOW, "Mond/Krater".into(), 2, 4000).err().unwrap();
        assert_eq!(err, "unbekannte Zeitzone: Mond/Krater");
        let err = wake_next_slots(vec![], NOW, "Europe/Berlin".into(), 0, 4000).err().unwrap();
        assert_eq!(err, "Tage außerhalb 1–366: 0");
        let err = wake_next_slots(vec![], NOW, "Europe/Berlin".into(), 2, 0).err().unwrap();
        assert_eq!(err, "Klingelplan ohne Termine: max ist 0");
    }

    #[test]
    fn ein_falscher_wecker_nimmt_die_anderen_nicht_mit() {
        let named = |id: &str, a: WakeAlarm| WakeAlarm { id: id.into(), ..a };
        let alarms = || {
            vec![
                named("ohne_zeit", alarm(1440)),
                named("gut", alarm(6 * 60)),
                named("lang", WakeAlarm { count: 26, ..alarm(6 * 60 + 30) }),
                named("eng", WakeAlarm { count: 0, gap_min: 0, ..alarm(20 * 60) }),
            ]
        };
        let slots = wake_next_slots(alarms(), NOW, "Europe/Berlin".into(), 2, 4000).unwrap();
        let rang: Vec<_> = slots.iter().map(|s| (s.alarm_id.as_str(), s.at_ms, s.count, s.gap_min)).collect();
        // heute 20:00, morgen 06:00, 06:30 und 20:00
        assert_eq!(
            rang,
            [
                ("eng", 1_796_756_400_000, 1, 3),
                ("gut", 1_796_792_400_000, 1, 5),
                ("lang", 1_796_794_200_000, 25, 5),
                ("eng", 1_796_842_800_000, 1, 3),
            ]
        );
        assert_eq!(wake_overlaps(alarms(), "lang".into()), Vec::<String>::new());
        assert!(!wake_series_fits(26, 5) && wake_series_fits(25, 5));
    }

    #[test]
    fn reihe_mit_ueberschneidung() {
        let series = || WakeAlarm { count: 4, gap_min: 10, ..alarm(6 * 60 + 30) };
        let slots = wake_next_slots(vec![series()], NOW, "Europe/Berlin".into(), 2, 4000).unwrap();
        assert_eq!((slots.len(), slots[0].count, slots[0].gap_min), (1, 4, 10));
        // läuft bis 07:30
        let late = |time_min| WakeAlarm { id: "b".into(), ..alarm(time_min) };
        assert_eq!(wake_overlaps(vec![series(), late(7 * 60 + 29)], "b".into()), ["a"]);
        assert!(wake_overlaps(vec![series(), late(7 * 60 + 30)], "b".into()).is_empty());
        let broken = WakeAlarm { id: "c".into(), ..alarm(1440) };
        assert_eq!(wake_overlaps(vec![broken, series(), late(7 * 60)], "a".into()), ["b"]);
    }

    #[test]
    fn gewuerfelt_wird_nur_der_gegenstand() {
        let zone = || String::from("Europe/Berlin");
        let slots = || wake_next_slots(vec![alarm(6 * 60 + 30)], NOW, zone(), 3, 4000).unwrap();
        let known = || vec![WakePick { at_ms: NOW, target_id: "tasse".into() }];
        let things = || vec!["tasse".into(), "topf".into()];
        let got = wake_shuffle(slots(), vec!["a".into()], things(), known(), vec![], zone()).unwrap();
        let ids: Vec<_> = got.iter().map(|s| s.target_id.as_str()).collect();
        assert_eq!(ids, ["topf", "tasse"]);
        let same = |s: &WakeSlot| (s.alarm_id.clone(), s.at_ms, s.escape_min, s.count, s.gap_min);
        assert_eq!(got.iter().map(same).collect::<Vec<_>>(), slots().iter().map(same).collect::<Vec<_>>());
        let err = wake_shuffle(slots(), vec![], things(), known(), vec![], "Mond/Krater".into()).err().unwrap();
        assert_eq!(err, "unbekannte Zeitzone: Mond/Krater");
    }

    #[test]
    fn extra_wecker_nur_an_seinem_tag() {
        let zone = || String::from("Europe/Berlin");
        // 2026-12-08 ist ein Dienstag, der 10. ein Donnerstag
        let extra = |only: &str| WakeAlarm { weekdays: 0b1000, only: Some(only.into()), ..alarm(8 * 60 + 20) };
        let days = |a| {
            let slots = wake_next_slots(vec![a], NOW, zone(), 20, 4000).unwrap();
            slots.iter().map(|s| (s.at_ms - NOW) / 86_400_000).collect::<Vec<_>>()
        };
        assert_eq!(days(extra("2026-12-10")), [2]);
        for broken in ["10.12.2026", "2026-12-1", "2026-02-30", ""] {
            assert_eq!(days(extra(broken)), [2, 9, 16], "{broken}");
        }

        let rings = NOW + (2 * 24 * 60 + 80) * 60_000;
        assert!(wake_in_time(extra("2026-12-10"), rings - 60_001, zone()).unwrap());
        assert!(!wake_in_time(extra("2026-12-10"), rings - 60_000, zone()).unwrap());
        assert!(!wake_in_time(WakeAlarm { time_min: 1440, ..extra("2026-12-10") }, NOW, zone()).unwrap());

        let spent = |now| wake_spent(vec![alarm(0), extra("2026-12-10")], now, zone()).unwrap().len();
        assert_eq!((spent(rings + 30 * 60_000), spent(rings + 30 * 60_000 + 1)), (0, 1));
        assert_eq!(wake_spent(vec![], NOW, "Mond/Krater".into()).unwrap_err(), "unbekannte Zeitzone: Mond/Krater");
    }
}
