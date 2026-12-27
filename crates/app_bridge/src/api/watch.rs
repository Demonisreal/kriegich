use chrono::{DateTime, NaiveDate};
use domain::{samsung, watch};
use flutter_rust_bridge::frb;

use crate::api::motivation::{at, parse_day};
use crate::api::tag::zone_and_start;

pub struct WatchSpan {
    pub from_ms: i64,
    pub to_ms: i64,
}

pub struct WatchSession {
    pub start_ms: i64,
    pub end_ms: i64,
    pub staged: bool,
    pub awake: Vec<WatchSpan>,
}

#[frb]
#[derive(Debug)]
pub struct WatchNight {
    pub day: String,
    pub bed_at_ms: i64,
    pub up_at_ms: i64,
    pub minutes: u32,
    pub awake_min: u32,
    /// Die einzelnen Sitzungen, falls es mehrere sind.
    #[frb(default = "const []")]
    pub parts: Vec<WatchNap>,
}

#[derive(Debug)]
pub struct WatchNap {
    pub day: String,
    pub start_ms: i64,
    pub end_ms: i64,
    pub minutes: u32,
    /// Liegt in einer Pause der Nacht, die dort als wach zählt.
    pub in_pause: bool,
}

pub struct WatchSleep {
    pub nights: Vec<WatchNight>,
    pub naps: Vec<WatchNap>,
}

pub struct WatchWindow {
    pub from_ms: i64,
    pub first_day: String,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum SamsungTable {
    Sleep,
    Stages,
}

/// `unfit` ist die Tabelle, die nicht passt, dann gibt es keinen Schlaf.
pub struct SamsungSleep {
    pub sleep: WatchSleep,
    pub unfit: Option<SamsungTable>,
}

/// `last_ms` ist die letzte Übernahme, `today_known`, ob die Nacht von heute schon da ist.
#[flutter_rust_bridge::frb(sync)]
pub fn watch_due(now_ms: i64, last_ms: Option<i64>, today_known: bool) -> Result<bool, String> {
    Ok(watch::watch_due(at(now_ms)?, last_ms.and_then(DateTime::from_timestamp_millis), today_known))
}

#[flutter_rust_bridge::frb(sync)]
pub fn watch_window(now_ms: i64, time_zone: String, day_start_min: u32) -> Result<WatchWindow, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    let (from, first) = watch::watch_window(at(now_ms)?, tz, start);
    Ok(WatchWindow { from_ms: from.timestamp_millis(), first_day: first.to_string() })
}

#[flutter_rust_bridge::frb(sync)]
pub fn watch_sleep(
    sessions: Vec<WatchSession>,
    time_zone: String,
    day_start_min: u32,
    first_day: String,
    now_ms: i64,
) -> Result<WatchSleep, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    let sessions: Vec<_> = sessions.iter().map(to_session).collect::<Result<_, _>>()?;
    Ok(from_sleep(watch::watch_sleep(&sessions, tz, start, parse_day(&first_day)?, at(now_ms)?)))
}

/// Kurzer Schlaf am Tag oder frühen Abend, alles andere gehört zu einer Nacht.
#[flutter_rust_bridge::frb(sync)]
pub fn day_nap(start_ms: i64, end_ms: i64, time_zone: String) -> Result<bool, String> {
    let (tz, _) = zone_and_start(&time_zone, 0)?;
    Ok(watch::day_nap(at(start_ms)?, at(end_ms)?, tz))
}

/// Ob eine Nacht nur Schlaf am frühen Abend war, der sie vertritt, bis eine echte kommt.
#[flutter_rust_bridge::frb(sync)]
pub fn evening_only(bed_at_ms: i64, up_at_ms: i64, time_zone: String) -> Result<bool, String> {
    let (tz, _) = zone_and_start(&time_zone, 0)?;
    Ok(watch::evening_only(at(bed_at_ms)?, at(up_at_ms)?, tz))
}

/// Aller Schlaf aus den beiden Tabellen von Samsung Health; `stages` fehlt, wenn die Datei keine Phasen hat.
pub fn samsung_sleep(
    sleep: Vec<u8>,
    stages: Option<Vec<u8>>,
    time_zone: String,
    day_start_min: u32,
    now_ms: i64,
) -> Result<SamsungSleep, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    let stages = stages.as_deref().map(String::from_utf8_lossy);
    let sessions = match samsung::sessions(&String::from_utf8_lossy(&sleep), stages.as_deref()) {
        Ok(sessions) => sessions,
        Err(table) => {
            let none = WatchSleep { nights: vec![], naps: vec![] };
            return Ok(SamsungSleep { sleep: none, unfit: Some(from_table(table)) });
        }
    };
    let sleep = from_sleep(watch::watch_sleep(&sessions, tz, start, NaiveDate::MIN, at(now_ms)?));
    Ok(SamsungSleep { sleep, unfit: None })
}

fn from_table(table: samsung::Table) -> SamsungTable {
    match table {
        samsung::Table::Sleep => SamsungTable::Sleep,
        samsung::Table::Stages => SamsungTable::Stages,
    }
}

fn from_sleep(slept: watch::WatchSleep) -> WatchSleep {
    WatchSleep {
        nights: slept.nights.into_iter().map(from_night).collect(),
        naps: slept.naps.into_iter().map(from_nap).collect(),
    }
}

fn from_night(n: watch::WatchNight) -> WatchNight {
    WatchNight {
        day: n.day.to_string(),
        bed_at_ms: n.bed_at.timestamp_millis(),
        up_at_ms: n.up_at.timestamp_millis(),
        minutes: n.minutes,
        awake_min: n.awake_min,
        parts: n.parts.into_iter().map(from_nap).collect(),
    }
}

fn from_nap(n: watch::WatchNap) -> WatchNap {
    WatchNap {
        day: n.day.to_string(),
        start_ms: n.start.timestamp_millis(),
        end_ms: n.end.timestamp_millis(),
        minutes: n.minutes,
        in_pause: n.in_pause,
    }
}

fn to_session(s: &WatchSession) -> Result<watch::WatchSession, String> {
    Ok(watch::WatchSession {
        start: at(s.start_ms)?,
        end: at(s.end_ms)?,
        staged: s.staged,
        awake: s.awake.iter().map(|a| Ok((at(a.from_ms)?, at(a.to_ms)?))).collect::<Result<_, String>>()?,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const MIN: i64 = 60 * 1000;
    // 2026-12-07 15:00 in Berlin
    const AT: i64 = 1_796_652_000_000;

    fn night() -> WatchSession {
        // 23:15 bis 07:00 mit 20 Minuten wach
        let start = AT - (15 * 60 + 45) * MIN;
        let awake = vec![WatchSpan { from_ms: start + 60 * MIN, to_ms: start + 80 * MIN }];
        WatchSession { start_ms: start, end_ms: AT - 8 * 60 * MIN, staged: true, awake }
    }

    #[test]
    fn nacht_mit_zeitpunkten() {
        let got = watch_sleep(vec![night()], "Europe/Berlin".into(), 240, "2026-12-01".into(), AT).unwrap();
        let n = &got.nights[0];
        assert_eq!((n.day.as_str(), n.minutes, n.awake_min), ("2026-12-07", 445, 20));
        assert_eq!((n.bed_at_ms, n.up_at_ms), (night().start_ms, night().end_ms));
        let later = watch_sleep(vec![night()], "Europe/Berlin".into(), 240, "2026-12-08".into(), AT).unwrap();
        assert!(later.nights.is_empty());
        let err = watch_sleep(vec![], "Mond".into(), 240, "2026-12-01".into(), AT).err().unwrap();
        assert_eq!(err, "unbekannte Zeitzone: Mond");
    }

    #[test]
    fn nickerchen_mit_zeitpunkten() {
        // 13:00 bis 14:00, davon 10 Minuten wach
        let start = AT - 120 * MIN;
        let awake = vec![WatchSpan { from_ms: start, to_ms: start + 10 * MIN }];
        let noon = WatchSession { start_ms: start, end_ms: start + 60 * MIN, staged: true, awake };
        let got = watch_sleep(vec![night(), noon], "Europe/Berlin".into(), 240, "2026-12-01".into(), AT).unwrap();
        let n = &got.naps[0];
        assert_eq!((got.nights.len(), got.naps.len()), (1, 1));
        assert_eq!((n.day.as_str(), n.start_ms, n.end_ms, n.minutes), ("2026-12-07", start, start + 60 * MIN, 50));
    }

    #[test]
    fn frueher_abend_mit_zeitpunkten() {
        // 19:00 bis 20:00 am selben Tag
        let from = AT + 4 * 60 * MIN;
        assert_eq!(evening_only(from, from + 60 * MIN, "Europe/Berlin".into()), Ok(true));
        assert_eq!(evening_only(from, from + 60 * MIN, "America/New_York".into()), Ok(false));
        assert!(evening_only(from, from, "Mond".into()).is_err());
        assert_eq!(day_nap(from, from + 60 * MIN, "Europe/Berlin".into()), Ok(true));
        assert_eq!(day_nap(from, from + 180 * MIN, "Europe/Berlin".into()), Ok(false));
        assert_eq!(day_nap(from + 60 * MIN, from + 120 * MIN, "Europe/Berlin".into()), Ok(false));
    }

    #[test]
    fn fenster_und_drossel() {
        let w = watch_window(AT, "Europe/Berlin".into(), 240).unwrap();
        // 08.11. 04:00
        assert_eq!((w.from_ms, w.first_day.as_str()), (AT - (29 * 24 + 11) * 60 * MIN, "2026-11-09"));
        assert_eq!(watch_due(AT, None, true), Ok(true));
        assert_eq!(watch_due(AT, Some(AT - 20 * MIN), true), Ok(false));
        // ein kaputter Stand zählt als keiner
        assert_eq!(watch_due(AT, Some(i64::MAX), true), Ok(true));
    }
    #[test]
    fn alte_naechte_aus_der_datei() {
        let sleep = "com.samsung.shealth.sleep,1,1\n\
            com.samsung.health.sleep.start_time,com.samsung.health.sleep.end_time,\
            com.samsung.health.sleep.datauuid\n2018-06-03 21:15:00.000,2018-06-04 05:00:00.000,a,\n";
        let stages = "com.samsung.health.sleep_stage,1,1\nstart_time,end_time,sleep_id,stage\n\
            2018-06-04 01:00:00.000,2018-06-04 01:20:00.000,a,40001,\n";
        let read = |sleep: &str, stages: Option<&str>| {
            let stages = stages.map(|s| s.as_bytes().to_vec());
            samsung_sleep(sleep.as_bytes().to_vec(), stages, "Europe/Berlin".into(), 240, AT).unwrap()
        };
        let n = &read(sleep, Some(stages)).sleep.nights[0];
        assert_eq!((n.day.as_str(), n.minutes, n.awake_min), ("2018-06-04", 445, 20));
        assert_eq!(read(sleep, None).sleep.nights[0].minutes, 465);
        assert_eq!(read(sleep, Some(sleep)).unfit, Some(SamsungTable::Stages));
        assert_eq!(read(stages, None).unfit, Some(SamsungTable::Sleep));
    }
}
