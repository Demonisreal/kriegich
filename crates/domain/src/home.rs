use chrono::{DateTime, TimeDelta, Utc};
use chrono_tz::Tz;

use crate::{clock, next_day_start, to_utc};

pub const TRIAL: Prefs = Prefs { lead_min: 20, evening_min: Some(20 * 60) };

const LEAD_MAX: u16 = 180;
const APART: TimeDelta = TimeDelta::minutes(180);
const AHEAD: TimeDelta = TimeDelta::days(14);
const EVENING_LASTS: TimeDelta = TimeDelta::minutes(30);
const LEAVE_SECONDS: u16 = 5;
const BRIGHT: u8 = 100;
const DIMMED: u8 = 40;
const KELVIN: u16 = 2700;

/// `evening_min` zählt ab lokaler Mitternacht, `lead_min` 0 heißt morgens kein Licht.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Prefs {
    pub lead_min: u16,
    pub evening_min: Option<u16>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Moment {
    Morning,
    Evening,
}

/// `until` ist bei `Morning` die Weckzeit, bei `Evening` Beginn plus 30 Minuten.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Point {
    pub at: DateTime<Utc>,
    pub until: DateTime<Utc>,
    pub moment: Moment,
    pub brightness: u8,
    pub kelvin: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Plugged {
    Lamp,
    StringLights,
    Audio,
    Blocked,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Lamp,
    Plug(Plugged),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Device {
    pub id: String,
    pub kind: Kind,
    pub leave: bool,
}

/// `None` lässt das Gerät, wie es ist.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Step {
    pub device: String,
    pub on: Option<bool>,
    pub brightness: Option<u8>,
    pub kelvin: Option<u16>,
    pub seconds: Option<u16>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Frame {
    Start,
    Half,
    Wake,
    Leave,
    Dim,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Row {
    pub at: Option<DateTime<Utc>>,
    pub frame: Frame,
    pub brightness: u8,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Trial {
    pub example: bool,
    pub rows: Vec<Row>,
}

/// Lichtzeitpunkte der nächsten 14 Tage. Schon vergangene `wakes` halten den Abstand zum nächsten.
pub fn points(wakes: &[DateTime<Utc>], prefs: &Prefs, now: DateTime<Utc>, tz: Tz) -> Vec<Point> {
    let mut points = vec![];
    if prefs.lead_min > 0 {
        let lead = TimeDelta::minutes(prefs.lead_min.min(LEAD_MAX).into());
        let mut lit = wakes.to_vec();
        lit.sort_unstable();
        lit.dedup_by(|wake, last| *wake - *last < APART);
        points.extend(lit.into_iter().filter(|wake| *wake > now).map(|wake| Point {
            at: wake - lead,
            until: wake,
            moment: Moment::Morning,
            brightness: BRIGHT,
            kelvin: KELVIN,
        }));
    }
    if let Some(min) = prefs.evening_min.filter(|min| *min < 24 * 60) {
        let today = now.with_timezone(&tz).date_naive();
        let evenings = today.iter_days().map(|day| to_utc(tz, day.and_time(clock(min))));
        points.extend(evenings.take_while(|at| *at < now + AHEAD).filter(|at| *at > now).map(|at| Point {
            at,
            until: at + EVENING_LASTS,
            moment: Moment::Evening,
            brightness: DIMMED,
            kelvin: KELVIN,
        }));
    }
    points.retain(|p| p.at < now + AHEAD);
    // sort_by_key ist stabil, bei Gleichstand bleibt der Morgen vorn
    points.sort_by_key(|p| p.at);
    points
}

/// „Alles aus“ beim Losgehen.
pub fn leave(devices: &[Device]) -> Vec<Step> {
    devices
        .iter()
        .filter(|d| d.leave && may_switch(d.kind))
        .map(|d| Step {
            device: d.id.clone(),
            on: Some(false),
            brightness: None,
            kelvin: None,
            seconds: (d.kind == Kind::Lamp).then_some(LEAVE_SECONDS),
        })
        .collect()
}

pub fn may_switch(kind: Kind) -> bool {
    matches!(kind, Kind::Lamp | Kind::Plug(Plugged::Lamp | Plugged::StringLights | Plugged::Audio))
}

/// Die Vorschau ohne Gerät. Ohne Wecker gilt das nächste 07:00, dessen Licht noch nicht angefangen hat.
pub fn trial(wake: Option<DateTime<Utc>>, now: DateTime<Utc>, tz: Tz) -> Trial {
    let lead = TimeDelta::minutes(TRIAL.lead_min.into());
    let rings = wake.unwrap_or_else(|| next_day_start(now + lead, tz, clock(7 * 60)));
    let dim = TRIAL.evening_min.map(|min| next_day_start(rings, tz, clock(min)));
    let row = |at, frame, brightness| Row { at, frame, brightness };
    Trial {
        example: wake.is_none(),
        rows: vec![
            row(Some(rings - lead), Frame::Start, 1),
            row(Some(rings - lead / 2), Frame::Half, 50),
            row(Some(rings), Frame::Wake, BRIGHT),
            row(None, Frame::Leave, 0),
            row(dim, Frame::Dim, DIMMED),
        ],
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use chrono::{TimeZone, Timelike};
    use chrono_tz::{America, Antarctica, Asia, Australia, Europe};
    use serde::Deserialize;
    use serde::de::DeserializeOwned;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::local;

    const BERLIN: Tz = Europe::Berlin;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        call: String,
        args: Value,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PointsArgs {
        now: String,
        wakes: Vec<String>,
        lead_min: u16,
        evening_min: Option<u16>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct TrialArgs {
        now: String,
        wake: Option<String>,
    }

    fn take<T: DeserializeOwned>(args: Value) -> T {
        serde_json::from_value(args).unwrap()
    }

    fn at(s: &str) -> DateTime<Utc> {
        local(BERLIN, s)
    }

    fn shown(at: DateTime<Utc>) -> String {
        at.with_timezone(&BERLIN).format("%Y-%m-%dT%H:%M").to_string()
    }

    fn kind(name: &str) -> Kind {
        match name {
            "lamp" => Kind::Lamp,
            "plug:lamp" => Kind::Plug(Plugged::Lamp),
            "plug:audio" => Kind::Plug(Plugged::Audio),
            "plug:blocked" => Kind::Plug(Plugged::Blocked),
            other => panic!("kein Gerät: {other}"),
        }
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "points" => {
                let a: PointsArgs = take(args);
                let wakes: Vec<_> = a.wakes.iter().map(|w| at(w)).collect();
                let prefs = Prefs { lead_min: a.lead_min, evening_min: a.evening_min };
                points(&wakes, &prefs, at(&a.now), BERLIN)
                    .iter()
                    .map(|p| {
                        let moment = match p.moment {
                            Moment::Morning => "morning",
                            Moment::Evening => "evening",
                        };
                        json!([moment, shown(p.at), shown(p.until), p.brightness, p.kelvin])
                    })
                    .collect()
            }
            "leave" => {
                let rows: Vec<(String, String, bool)> = take(args["devices"].clone());
                let devices: Vec<_> =
                    rows.into_iter().map(|(id, name, leave)| Device { id, kind: kind(&name), leave }).collect();
                leave(&devices).iter().map(|s| json!([s.device, s.on, s.brightness, s.kelvin, s.seconds])).collect()
            }
            "may_switch" => json!(may_switch(kind(args["kind"].as_str().unwrap()))),
            "trial" => {
                let a: TrialArgs = take(args);
                let Trial { example, rows } = trial(a.wake.as_deref().map(at), at(&a.now), BERLIN);
                let rows: Vec<_> = rows
                    .iter()
                    .map(|r| {
                        let frame = match r.frame {
                            Frame::Start => "start",
                            Frame::Half => "half",
                            Frame::Wake => "wake",
                            Frame::Leave => "leave",
                            Frame::Dim => "dim",
                        };
                        json!([frame, r.at.map(shown), r.brightness])
                    })
                    .collect();
                json!({ "example": example, "rows": rows })
            }
            other => panic!("kein Aufruf: {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/home");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 25);

        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, args, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_eq!(run(&call, args), expect, "{name} ({fall})");
        }
    }

    fn random(seed: &mut u64, below: i64) -> i64 {
        *seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
        ((*seed >> 33) % below as u64) as i64
    }

    #[test]
    fn losgehen_schaltet_nie_ein_und_nie_gesperrtes() {
        let kinds = [
            Kind::Lamp,
            Kind::Plug(Plugged::Lamp),
            Kind::Plug(Plugged::StringLights),
            Kind::Plug(Plugged::Audio),
            Kind::Plug(Plugged::Blocked),
        ];
        let mut seed = 49;
        for _ in 0..5_000 {
            let devices: Vec<Device> = (0..random(&mut seed, 9))
                .map(|i| Device {
                    id: i.to_string(),
                    kind: kinds[random(&mut seed, 5) as usize],
                    leave: random(&mut seed, 4) > 0,
                })
                .collect();
            let steps = leave(&devices);
            let wanted = devices.iter().filter(|d| d.leave && d.kind != Kind::Plug(Plugged::Blocked));
            assert!(steps.iter().map(|s| &s.device).eq(wanted.map(|d| &d.id)), "{devices:?}");
            for step in steps {
                let device = devices.iter().find(|d| d.id == step.device).unwrap();
                assert_eq!((step.on, step.brightness, step.kelvin), (Some(false), None, None));
                match device.kind {
                    Kind::Lamp => assert!(step.seconds.unwrap() >= 3),
                    Kind::Plug(_) => assert_eq!(step.seconds, None),
                }
            }
        }
    }

    #[test]
    fn zeitpunkte_halten_die_regeln_in_jeder_zone() {
        let zones = [
            BERLIN,
            America::New_York,
            America::St_Johns,
            Asia::Kathmandu,
            Australia::Lord_Howe,
            Antarctica::Troll,
        ];
        let start = Utc.with_ymd_and_hms(2026, 1, 1, 0, 0, 0).unwrap();
        let mut seed = 50;
        for _ in 0..5_000 {
            let tz = zones[random(&mut seed, 6) as usize];
            let now = start + TimeDelta::minutes(random(&mut seed, 2 * 365 * 24 * 60));
            let mut wakes: Vec<_> = (0..random(&mut seed, 12))
                .map(|_| now + TimeDelta::minutes(random(&mut seed, 16 * 24 * 60) - 24 * 60))
                .collect();
            let prefs = Prefs {
                lead_min: random(&mut seed, 200) as u16,
                evening_min: (random(&mut seed, 4) > 0).then(|| random(&mut seed, 1_500) as u16),
            };
            let planned = points(&wakes, &prefs, now, tz);
            let case = format!("{now} {tz} {prefs:?} {wakes:?}");

            assert!(planned.windows(2).all(|w| w[0].at <= w[1].at), "{case}");
            for p in &planned {
                assert!(p.until - p.at >= TimeDelta::seconds(3), "{case}");
                assert!(p.until > now && p.at < now + TimeDelta::days(14), "{case}");
            }
            let (mornings, evenings): (Vec<_>, Vec<_>) = planned.iter().partition(|p| p.moment == Moment::Morning);
            assert!(mornings.iter().all(|p| wakes.contains(&p.until) && p.brightness == 100), "{case}");
            assert!(mornings.windows(2).all(|w| w[1].until - w[0].until >= TimeDelta::hours(3)), "{case}");
            assert!(prefs.lead_min > 0 || mornings.is_empty(), "{case}");
            for p in &evenings {
                assert_eq!((p.brightness, p.until - p.at), (40, TimeDelta::minutes(30)), "{case}");
                let there = p.at.with_timezone(&tz).naive_local();
                let wanted = there.date().and_time(clock(prefs.evening_min.unwrap()));
                assert!(p.at > now, "{case}");
                assert!(there == wanted || tz.from_local_datetime(&wanted).earliest().is_none(), "{case}: {there}");
            }

            wakes.reverse();
            assert_eq!(points(&wakes, &prefs, now, tz), planned, "{case}");
        }
    }

    #[test]
    fn nach_dem_ersten_klingeln_bleibt_der_zweite_dunkel() {
        let prefs = Prefs { lead_min: 20, evening_min: None };
        let wakes = [at("2026-12-27T07:00"), at("2026-12-27T08:30")];
        assert_eq!(points(&wakes, &prefs, at("2026-12-27T07:30"), BERLIN), []);
    }

    #[test]
    fn grenzen_genau() {
        let now = at("2026-12-26T12:00");
        let morning = |lead_min, wake| points(&[wake], &Prefs { lead_min, evening_min: None }, now, BERLIN);
        let wake = at("2026-12-27T07:00");
        for (lead_min, minutes) in [(179, 179), (180, 180), (181, 180), (u16::MAX, 180)] {
            assert_eq!(morning(lead_min, wake)[0].at, wake - TimeDelta::minutes(minutes));
        }
        assert_eq!(morning(20, now), []);
        let last = now + TimeDelta::days(14) + TimeDelta::minutes(20);
        assert_eq!(morning(20, last), []);
        assert_eq!(morning(20, last - TimeDelta::minutes(1)).len(), 1);
        let evening = Prefs { lead_min: 0, evening_min: Some(12 * 60) };
        assert_eq!(points(&[], &evening, now, BERLIN).len(), 13);

        let begun = trial(None, at("2026-12-26T06:40"), BERLIN);
        assert_eq!(begun.rows[2].at, Some(at("2026-12-27T07:00")));
        let at_eight = trial(Some(at("2026-12-27T20:00")), now, BERLIN);
        assert_eq!(at_eight.rows[4].at, Some(at("2026-12-28T20:00")));
    }

    #[test]
    fn gleichstand_morgen_zuerst() {
        let prefs = Prefs { lead_min: 20, evening_min: Some(20 * 60) };
        let planned = points(&[at("2026-12-26T20:20")], &prefs, at("2026-12-26T12:00"), BERLIN);
        assert_eq!((planned[0].at, planned[0].moment), (planned[1].at, Moment::Morning));
    }

    #[test]
    fn abend_in_der_doppelten_stunde_nur_einmal() {
        // 25.10.2026: 02:30 gibt es als MESZ (00:30 UTC) und als MEZ (01:30 UTC)
        let prefs = Prefs { lead_min: 0, evening_min: Some(2 * 60 + 30) };
        let evening = |now| points(&[], &prefs, now, BERLIN)[0].at;
        assert_eq!(evening(at("2026-10-24T12:00")), Utc.with_ymd_and_hms(2026, 10, 25, 0, 30, 0).unwrap());
        let between = Utc.with_ymd_and_hms(2026, 10, 25, 1, 0, 0).unwrap();
        assert_eq!(evening(between), Utc.with_ymd_and_hms(2026, 10, 26, 1, 30, 0).unwrap());
    }

    #[test]
    fn vorlauf_zaehlt_echte_minuten() {
        // in beiden Nächten liegt die Umstellung zwischen Beginn und Weckzeit
        let prefs = Prefs { lead_min: 30, evening_min: None };
        for (eve, wake) in [
            ("2026-10-24T22:00", Utc.with_ymd_and_hms(2026, 10, 25, 1, 10, 0).unwrap()),
            ("2027-03-27T22:00", Utc.with_ymd_and_hms(2027, 3, 28, 1, 10, 0).unwrap()),
        ] {
            assert_eq!(points(&[wake], &prefs, at(eve), BERLIN)[0].at, wake - TimeDelta::minutes(30));
        }
    }

    #[test]
    fn auf_reisen_wandert_der_abend_der_wecker_nicht() {
        let wake = at("2026-12-27T07:00");
        let planned = points(&[wake], &TRIAL, at("2026-12-26T12:00"), America::New_York);
        assert_eq!(planned[0].at, local(America::New_York, "2026-12-26T20:00"));
        assert_eq!(planned[1].until, wake);
    }

    #[test]
    fn probe_ohne_wecker_in_beiden_umstellungsnaechten() {
        for (now, start) in [
            ("2026-10-24T22:00", Utc.with_ymd_and_hms(2026, 10, 25, 5, 40, 0).unwrap()),
            ("2027-03-27T22:00", Utc.with_ymd_and_hms(2027, 3, 28, 4, 40, 0).unwrap()),
        ] {
            let rows = trial(None, at(now), BERLIN).rows;
            assert_eq!(rows[0].at, Some(start));
            assert_eq!(rows[4].at.unwrap().with_timezone(&BERLIN).hour(), 20);
        }
    }
}
