use chrono::{DateTime, Days, TimeDelta, Timelike, Utc};
use chrono_tz::Tz;
use domain::{sleep_plan, wake};

use crate::api::motivation::{at, parse_day};
use crate::api::wake::{WakeAlarm, WakeSlot, to_alarm};

/// `day` ist der Morgen; `own`: beide Zeiten selbst gewählt; `diary`, `watch`: aus dem Tagebuch, die Uhr kennt sie auch.
pub struct PlanNight {
    pub day: String,
    pub bed_at_ms: Option<i64>,
    pub up_at_ms: Option<i64>,
    pub slept: u32,
    pub own: bool,
    pub diary: bool,
    pub watch: bool,
    pub latency: Option<u32>,
    pub awake: Option<u32>,
    pub rested: Option<u8>,
}

/// Uhrzeiten als Minuten ab 12:00 des Vortags. `floor` kennt schon die früheren Programme.
pub struct SleepBase {
    pub med_up: u16,
    pub med_bed: u16,
    pub med_in_bed: u16,
    pub floor: u16,
    pub usual_up: u16,
}

/// `missing` sind die eigenen Nächte bis zum Start, bei 0 steht `base` da.
pub struct SleepStart {
    pub missing: u32,
    pub base: Option<SleepBase>,
}

/// Beides Minuten ab 0:00. `alarm` nur, wenn er vor der Aufstehzeit klingelt.
pub struct SleepMorning {
    pub up: u16,
    pub alarm: Option<u16>,
}

pub enum WeekNote {
    Thin,
    BelowFloor,
    Plain,
}

pub struct PlanWeek {
    pub nights: u32,
    pub on_time: u32,
    pub in_bed: Option<u16>,
    pub slept: Option<u16>,
    pub bad: u32,
    pub rested: Option<u8>,
    pub note: WeekNote,
}

pub enum PraxisReason {
    ShortNights,
    LongStretch,
    NoChange,
    Unrested,
}

/// `earlier` sind die Untergrenzen aller früheren Programme, auch der gelöschten.
#[flutter_rust_bridge::frb(sync)]
pub fn sleep_start(
    nights: Vec<PlanNight>,
    earlier: Vec<u16>,
    today: String,
    time_zone: String,
) -> Result<SleepStart, String> {
    Ok(match sleep_plan::base(&to_nights(&nights)?, parse_day(&today)?, zone(&time_zone)?) {
        Ok(base) => {
            let floor = sleep_plan::floor_for(&earlier, &base);
            let usual_up = sleep_plan::usual_up(&base, floor);
            let sleep_plan::Base { med_up, med_bed, med_in_bed, .. } = base;
            SleepStart { missing: 0, base: Some(SleepBase { med_up, med_bed, med_in_bed, floor, usual_up }) }
        }
        Err(missing) => SleepStart { missing, base: None },
    })
}

/// Ob `up` bei der üblichen Bettzeit die Untergrenze einhält.
#[flutter_rust_bridge::frb(sync)]
pub fn sleep_covers(up: u16, base: SleepBase) -> bool {
    let SleepBase { med_up, med_bed, med_in_bed, floor, .. } = base;
    sleep_plan::covers(&sleep_plan::Plan { up, floor }, &sleep_plan::Base { med_up, med_bed, med_in_bed, floor })
}

/// Der nächste Morgen, dessen Aufstehzeit noch nicht vorbei ist. `alarms` leer, wenn die Wecker aus sind.
/// `silent` sind Termine, die der Wecker auslässt.
#[flutter_rust_bridge::frb(sync)]
pub fn sleep_morning(
    up: u16,
    floor: u16,
    alarms: Vec<WakeAlarm>,
    silent: Vec<WakeSlot>,
    now_ms: i64,
    today: String,
    time_zone: String,
) -> Result<SleepMorning, String> {
    let (tz, now, today) = (zone(&time_zone)?, at(now_ms)?, parse_day(&today)?);
    let plan = sleep_plan::Plan { up, floor };
    let mut up_at = sleep_plan::up_on(&plan, today, tz);
    if up_at <= now {
        up_at = sleep_plan::up_on(&plan, today + Days::new(1), tz);
    }
    // je Wecker einzeln, sonst verdeckt ein ausgelassener den anderen zur selben Zeit
    let ring = alarms
        .into_iter()
        .filter_map(to_alarm)
        .flat_map(|a| wake::next_slots(&[a], now, tz, 3, u32::MAX))
        .filter(|s| !silent.iter().any(|x| x.alarm_id == s.alarm_id && x.at_ms == s.at.timestamp_millis()))
        .map(|s| s.at)
        .filter(|at| (up_at - TimeDelta::hours(6)..up_at).contains(at))
        .min();
    Ok(SleepMorning { up: wall(up_at, tz), alarm: ring.map(|at| wall(at, tz)) })
}

/// Sieben Tage ab `start`.
#[flutter_rust_bridge::frb(sync)]
pub fn sleep_week(
    up: u16,
    floor: u16,
    nights: Vec<PlanNight>,
    start: String,
    time_zone: String,
) -> Result<PlanWeek, String> {
    let plan = sleep_plan::Plan { up, floor };
    let week = sleep_plan::week(&plan, &to_nights(&nights)?, parse_day(&start)?, zone(&time_zone)?);
    let note = match sleep_plan::note(&week) {
        sleep_plan::Note::Thin => WeekNote::Thin,
        sleep_plan::Note::BelowFloor => WeekNote::BelowFloor,
        sleep_plan::Note::Plain => WeekNote::Plain,
    };
    let sleep_plan::Week { nights, on_time, in_bed, slept, bad, rested, .. } = week;
    Ok(PlanWeek { nights, on_time, in_bed, slept, bad, rested, note })
}

/// Letzter Tag nach sechs Wochen, ohne `until` ab heute.
#[flutter_rust_bridge::frb(sync)]
pub fn sleep_until(until: Option<String>, today: String) -> Result<String, String> {
    let today = parse_day(&today)?;
    let until = until.map_or(Ok(today - Days::new(1)), |day| parse_day(&day))?;
    Ok(sleep_plan::extended_until(until, today).to_string())
}

/// Nach Rang; `started` fehlt ohne laufendes Programm.
#[flutter_rust_bridge::frb(sync)]
pub fn sleep_praxis(
    nights: Vec<PlanNight>,
    started: Option<String>,
    today: String,
) -> Result<Vec<PraxisReason>, String> {
    let started = started.map(|day| parse_day(&day)).transpose()?;
    Ok(sleep_plan::praxis(&to_nights(&nights)?, started, parse_day(&today)?)
        .into_iter()
        .map(|r| match r {
            sleep_plan::Reason::ShortNights => PraxisReason::ShortNights,
            sleep_plan::Reason::LongStretch => PraxisReason::LongStretch,
            sleep_plan::Reason::NoChange => PraxisReason::NoChange,
            sleep_plan::Reason::Unrested => PraxisReason::Unrested,
        })
        .collect())
}

fn zone(name: &str) -> Result<Tz, String> {
    name.parse().map_err(|_| format!("unbekannte Zeitzone: {name}"))
}

fn wall(time: DateTime<Utc>, tz: Tz) -> u16 {
    let local = time.with_timezone(&tz);
    (local.hour() * 60 + local.minute()) as u16
}

fn to_nights(nights: &[PlanNight]) -> Result<Vec<sleep_plan::Night>, String> {
    nights
        .iter()
        .map(|n| {
            Ok(sleep_plan::Night {
                day: parse_day(&n.day)?,
                bed_at: n.bed_at_ms.map(at).transpose()?,
                up_at: n.up_at_ms.map(at).transpose()?,
                slept: n.slept,
                own: n.own,
                diary: n.diary,
                watch: n.watch,
                latency: n.latency,
                awake: n.awake,
                rested: n.rested,
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR: i64 = 3_600_000;
    // 2026-12-08 07:00 in Berlin
    const NOW: i64 = 1_796_709_600_000;

    fn berlin() -> String {
        "Europe/Berlin".into()
    }

    // 23:00 bis 08:00
    fn night(back: i64) -> PlanNight {
        let up = NOW + HOUR - back * 24 * HOUR;
        PlanNight {
            day: (parse_day("2026-12-08").unwrap() - TimeDelta::days(back)).to_string(),
            bed_at_ms: Some(up - 9 * HOUR),
            up_at_ms: Some(up),
            slept: 480,
            own: true,
            diary: true,
            watch: false,
            latency: None,
            awake: None,
            rested: Some(3),
        }
    }

    fn alarm(time_min: u16) -> WakeAlarm {
        WakeAlarm {
            id: time_min.to_string(),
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

    // 08:30 und 9 Stunden
    fn morning(now_ms: i64, today: &str, alarms: &[u16]) -> (u16, Option<u16>) {
        let alarms = alarms.iter().map(|min| alarm(*min)).collect();
        let m = sleep_morning(1230, 540, alarms, vec![], now_ms, today.into(), berlin()).unwrap();
        (m.up, m.alarm)
    }

    #[test]
    fn start_erst_mit_fuenf_eigenen_naechten() {
        let few = sleep_start((0..4).map(night).collect(), vec![], "2026-12-08".into(), berlin()).unwrap();
        assert!(few.missing == 1 && few.base.is_none());
        let start = |earlier| sleep_start((0..5).map(night).collect(), earlier, "2026-12-08".into(), berlin()).unwrap();
        let base = start(vec![]).base.unwrap();
        assert_eq!((base.med_up, base.med_bed, base.med_in_bed, base.floor, base.usual_up), (1200, 660, 540, 540, 1200));
        assert!(sleep_covers(1200, start(vec![]).base.unwrap()));
        assert!(!sleep_covers(1185, start(vec![]).base.unwrap()));
        let longer = start(vec![600, 480]).base.unwrap();
        assert_eq!((longer.floor, longer.usual_up), (600, 1260));
        assert!(!sleep_covers(1200, longer));
    }

    #[test]
    fn morgen_bis_zur_aufstehzeit_heute_danach_morgen() {
        assert_eq!(morning(NOW, "2026-12-08", &[]), (510, None));
        // 28.03.2027: um 05:00 gilt noch die verschobene Zeit von heute, um 10:00 die von morgen
        let spring = 1_806_202_800_000;
        assert_eq!(morning(spring, "2027-03-28", &[]), (570, None));
        assert_eq!(morning(spring + 5 * HOUR, "2027-03-28", &[]), (510, None));
        // 27.03. um 23:00
        assert_eq!(morning(spring - 5 * HOUR, "2027-03-27", &[]), (570, None));
    }

    #[test]
    fn wecker_nur_vor_der_aufstehzeit_und_hoechstens_sechs_stunden() {
        assert_eq!(morning(NOW, "2026-12-08", &[450]).1, Some(450));
        assert_eq!(morning(NOW, "2026-12-08", &[480, 450]).1, Some(450));
        for quiet in [510, 540, 150, 420] {
            assert_eq!(morning(NOW, "2026-12-08", &[quiet]).1, None, "{quiet}");
        }
        // am Abend davor
        assert_eq!(morning(NOW + 14 * HOUR, "2026-12-08", &[150, 1350]).1, Some(150));
        assert_eq!(morning(NOW + 14 * HOUR, "2026-12-08", &[149]).1, None);
    }

    #[test]
    fn ausgelassener_wecker_zaehlt_nicht() {
        let silent = |alarm_id: &str, at_ms| WakeSlot {
            alarm_id: alarm_id.into(),
            target_id: "t".into(),
            at_ms,
            escape_min: 5,
            count: 1,
            gap_min: 5,
        };
        let ring = |alarms: Vec<WakeAlarm>, left_out| {
            sleep_morning(1230, 540, alarms, vec![left_out], NOW, "2026-12-08".into(), berlin()).unwrap().alarm
        };
        // 07:30 fällt aus, 08:00 klingelt
        let half_past = NOW + HOUR / 2;
        assert_eq!(ring(vec![alarm(450), alarm(480)], silent("450", half_past)), Some(480));
        assert_eq!(ring(vec![alarm(450)], silent("450", half_past)), None);
        // nur dieser Tag, nur dieser Wecker
        assert_eq!(ring(vec![alarm(450)], silent("450", half_past - 24 * HOUR)), Some(450));
        let twin = WakeAlarm { id: "b".into(), ..alarm(450) };
        assert_eq!(ring(vec![alarm(450), twin], silent("450", half_past)), Some(450));
    }

    #[test]
    fn woche_ende_und_praxis() {
        let nights = || (0..7).map(night).collect::<Vec<_>>();
        let week = sleep_week(1200, 540, nights(), "2026-12-02".into(), berlin()).unwrap();
        assert_eq!((week.nights, week.on_time, week.in_bed, week.slept), (7, 7, Some(540), Some(480)));
        assert!(matches!(week.note, WeekNote::Plain) && week.rested == Some(3) && week.bad == 0);

        assert_eq!(sleep_until(None, "2026-12-01".into()).unwrap(), "2027-01-11");
        assert_eq!(sleep_until(Some("2027-01-11".into()), "2027-01-12".into()).unwrap(), "2027-02-22");

        assert!(sleep_praxis(nights(), None, "2026-12-08".into()).unwrap().is_empty());
        let short = (0..3).map(|i| PlanNight { slept: 240, ..night(i) }).collect();
        let reasons = sleep_praxis(short, None, "2026-12-08".into()).unwrap();
        assert!(matches!(reasons[..], [PraxisReason::ShortNights]));
    }

    #[test]
    fn unbekannte_zone_kommt_als_text_an() {
        let err = sleep_start(vec![], vec![], "2026-12-08".into(), "Mond".into()).err().unwrap();
        assert_eq!(err, "unbekannte Zeitzone: Mond");
    }
}
