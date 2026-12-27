use chrono::{DateTime, Days, NaiveDate, NaiveDateTime, TimeDelta, Utc};
use chrono_tz::Tz;

use crate::stats::mean;
use crate::{clock, to_utc};

pub const BASE_DAYS: u64 = 14;
pub const BASE_MIN: usize = 5;
pub const WEEK_MIN: u32 = 4;
pub const FLOOR_STEP: u16 = 15;
// auch nach lauter kurzen Nächten schlägt die App nie weniger vor
pub const FLOOR_MIN: u16 = 420;
pub const NEAR_MIN: i64 = 30;
pub const BELOW_NIGHTS: u32 = 3;
pub const LONG_WAKE_MIN: u32 = 30;
pub const SHORT_NIGHT_MIN: u32 = 300;
pub const UNRESTED_MIN: u32 = 14;
const PROGRAM_DAYS: u64 = 42;
const BAD_NIGHTS: usize = 3;
const BLOCKS: u64 = 13;
const BLOCKS_HARD: usize = 12;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Night {
    pub day: NaiveDate,
    pub bed_at: Option<DateTime<Utc>>,
    pub up_at: Option<DateTime<Utc>>,
    pub slept: u32,
    pub own: bool,
    pub diary: bool,
    pub watch: bool,
    pub latency: Option<u32>,
    pub awake: Option<u32>,
    pub rested: Option<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Base {
    pub med_up: u16,
    pub med_bed: u16,
    pub med_in_bed: u16,
    pub floor: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Plan {
    pub up: u16,
    pub floor: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Week {
    pub nights: u32,
    pub own: u32,
    pub on_time: u32,
    pub below: u32,
    pub in_bed: Option<u16>,
    pub slept: Option<u16>,
    pub bad: u32,
    pub rested: Option<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Note {
    Thin,
    BelowFloor,
    Plain,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reason {
    ShortNights,
    LongStretch,
    NoChange,
    Unrested,
}

impl Night {
    fn own_times(&self) -> Option<(DateTime<Utc>, DateTime<Utc>)> {
        let (bed, up) = (self.bed_at?, self.up_at?);
        (self.own && bed < up).then_some((bed, up))
    }

    fn unrested(&self) -> bool {
        self.rested.is_some_and(|r| r <= 2)
    }

    fn bad(&self) -> bool {
        let long = |min: Option<u32>| min.is_some_and(|m| m >= LONG_WAKE_MIN);
        self.diary && (long(self.latency) || (!self.watch && long(self.awake)) || self.unrested())
    }
}

pub fn base(nights: &[Night], today: NaiveDate, tz: Tz) -> Result<Base, u32> {
    let own: Vec<_> = last_days(nights, BASE_DAYS, today).filter_map(|n| Some((n.day, n.own_times()?))).collect();
    if own.len() < BASE_MIN {
        return Err((BASE_MIN - own.len()) as u32);
    }
    let lens: Vec<u16> = own.iter().map(|(_, (bed, up))| minutes(*bed, *up)).collect();
    let average = lens.iter().copied().map(u32::from).sum::<u32>().div_ceil(lens.len() as u32) as u16;
    let med_in_bed = median(lens);
    Ok(Base {
        med_up: median(own.iter().map(|(day, (_, up))| since_noon(*day, *up, tz)).collect()),
        med_bed: median(own.iter().map(|(day, (bed, _))| since_noon(*day, *bed, tz)).collect()),
        med_in_bed,
        floor: med_in_bed.max(average).max(FLOOR_MIN).next_multiple_of(FLOOR_STEP),
    })
}

pub fn floor_for(earlier: &[u16], base: &Base) -> u16 {
    earlier.iter().copied().fold(base.floor, u16::max)
}

pub fn usual_up(base: &Base, floor: u16) -> u16 {
    base.med_up.max(base.med_bed + floor).next_multiple_of(FLOOR_STEP)
}

pub fn up_for(plan: &Plan, day: NaiveDate, bed_at: DateTime<Utc>, tz: Tz) -> DateTime<Utc> {
    let up = to_utc(tz, noon_before(day) + TimeDelta::minutes(plan.up.into()));
    up.max(bed_at + TimeDelta::minutes(plan.floor.into()))
}

pub fn up_on(plan: &Plan, day: NaiveDate, tz: Tz) -> DateTime<Utc> {
    let latest_bed = noon_before(day) + TimeDelta::minutes(i64::from(plan.up) - i64::from(plan.floor));
    up_for(plan, day, to_utc(tz, latest_bed), tz)
}

pub fn covers(plan: &Plan, base: &Base) -> bool {
    plan.up >= base.med_bed + plan.floor
}

pub fn week(plan: &Plan, nights: &[Night], start: NaiveDate, tz: Tz) -> Week {
    let nights: Vec<&Night> = last_days(nights, 7, start + Days::new(6)).collect();
    let own: Vec<_> = nights.iter().filter_map(|n| Some((n.day, n.own_times()?))).collect();
    let lens: Vec<u16> = own.iter().map(|(_, (bed, up))| minutes(*bed, *up)).collect();
    let near = |day, bed, up: DateTime<Utc>| (up - up_for(plan, day, bed, tz)).abs() <= TimeDelta::minutes(NEAR_MIN);
    let on_time = own.iter().filter(|(day, (bed, up))| minutes(*bed, *up) >= plan.floor && near(*day, *bed, *up));
    let middle = |mins: Vec<u16>| (!mins.is_empty()).then(|| median(mins));
    Week {
        nights: nights.len() as u32,
        own: own.len() as u32,
        on_time: on_time.count() as u32,
        below: lens.iter().filter(|len| **len + FLOOR_STEP <= plan.floor).count() as u32,
        in_bed: middle(lens),
        slept: middle(nights.iter().map(|n| n.slept as u16).collect()),
        bad: nights.iter().filter(|n| n.bad()).count() as u32,
        rested: mean(nights.iter().filter_map(|n| n.rested).map(u32::from)).map(|r| r.round() as u8),
    }
}

pub fn note(week: &Week) -> Note {
    if week.own < WEEK_MIN {
        Note::Thin
    } else if week.below >= BELOW_NIGHTS {
        Note::BelowFloor
    } else {
        Note::Plain
    }
}

pub fn extended_until(until: NaiveDate, today: NaiveDate) -> NaiveDate {
    until.max(today - Days::new(1)) + Days::new(PROGRAM_DAYS)
}

pub fn praxis(nights: &[Night], started: Option<NaiveDate>, today: NaiveDate) -> Vec<Reason> {
    let short = last_days(nights, 7, today).filter(|n| n.slept < SHORT_NIGHT_MIN).count();
    let hard: Vec<bool> = (0..BLOCKS)
        .map(|back| today - Days::new(1 + 7 * back))
        .map(|end| last_days(nights, 7, end).filter(|n| n.bad()).count() >= BAD_NIGHTS)
        .collect();
    let rated: Vec<bool> = last_days(nights, 28, today).filter(|n| n.rested.is_some()).map(|n| n.unrested()).collect();
    let low = rated.iter().filter(|low| **low).count();

    let mut reasons = Vec::new();
    if short >= BAD_NIGHTS {
        reasons.push(Reason::ShortNights);
    }
    if hard.iter().filter(|h| **h).count() >= BLOCKS_HARD {
        reasons.push(Reason::LongStretch);
    }
    if started.is_some_and(|day| day + Days::new(PROGRAM_DAYS) <= today) && hard[0] && hard[1] {
        reasons.push(Reason::NoChange);
    }
    if rated.len() >= UNRESTED_MIN as usize && low * 3 >= rated.len() * 2 {
        reasons.push(Reason::Unrested);
    }
    reasons
}

fn last_days(nights: &[Night], days: u64, until: NaiveDate) -> impl Iterator<Item = &Night> {
    nights.iter().filter(move |n| n.day <= until && until < n.day + Days::new(days))
}

fn noon_before(day: NaiveDate) -> NaiveDateTime {
    (day - Days::new(1)).and_time(clock(12 * 60))
}

fn since_noon(day: NaiveDate, at: DateTime<Utc>, tz: Tz) -> u16 {
    (at.with_timezone(&tz).naive_local() - noon_before(day)).num_minutes().max(0) as u16
}

fn minutes(bed: DateTime<Utc>, up: DateTime<Utc>) -> u16 {
    (up - bed).num_minutes() as u16
}

fn median(mut mins: Vec<u16>) -> u16 {
    mins.sort_unstable();
    (mins[(mins.len() - 1) / 2] + mins[mins.len() / 2]).div_ceil(2)
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::{day, local};
    use crate::therapy::sleep_minutes;

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        Base { today: String, nights: Vec<CaseNights> },
        FloorFor { earlier: Vec<u16>, today: String, nights: Vec<CaseNights> },
        Night { plan: CasePlan, day: String, bed: String, up: String },
        UpOn { plan: CasePlan, day: String },
        Covers { plan: CasePlan, med_bed: String },
        Week { plan: CasePlan, start: String, nights: Vec<CaseNights> },
        ExtendedUntil { until: String, today: String },
        Praxis { today: String, started: Option<String>, nights: Vec<CaseNights> },
    }

    /// (Aufstehzeit, `floor`)
    #[derive(Deserialize)]
    struct CasePlan(String, u16);

    /// gleiche Nächte an mehreren Tagen, ohne `slept` rechnet das Schlaftagebuch
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseNights {
        days: Vec<String>,
        bed: Option<String>,
        up: Option<String>,
        slept: Option<u32>,
        #[serde(default = "yes")]
        own: bool,
        #[serde(default = "yes")]
        diary: bool,
        #[serde(default)]
        watch: bool,
        latency: Option<u32>,
        awake: Option<u32>,
        rested: Option<u8>,
    }

    fn yes() -> bool {
        true
    }

    fn of_day(hhmm: &str) -> u16 {
        let (h, m) = hhmm.split_once(':').unwrap();
        h.parse::<u16>().unwrap() * 60 + m.parse::<u16>().unwrap()
    }

    fn from_noon(hhmm: &str) -> u16 {
        (of_day(hhmm) + 720) % 1440
    }

    fn hhmm(from_noon: u16) -> String {
        let min = (from_noon + 720) % 1440;
        format!("{:02}:{:02}", min / 60, min % 60)
    }

    impl CasePlan {
        fn plan(&self) -> Plan {
            Plan { up: from_noon(&self.0), floor: self.1 }
        }
    }

    impl CaseNights {
        fn nights(&self) -> impl Iterator<Item = Night> {
            self.days.iter().map(|on| {
                let (bed, up) = (self.bed.as_deref().map(of_day), self.up.as_deref().map(of_day));
                let times = bed.zip(up).map(|(bed, up)| {
                    sleep_minutes(day(on), bed, up, BERLIN, self.latency.unwrap_or(0), self.awake.unwrap_or(0)).unwrap()
                });
                Night {
                    day: day(on),
                    bed_at: times.map(|t| t.bed_at).or(bed.map(|_| local(BERLIN, &format!("{on}T00:00")))),
                    up_at: times.map(|t| t.up_at),
                    slept: self.slept.or(times.map(|t| t.minutes)).unwrap(),
                    own: self.own,
                    diary: self.diary,
                    watch: self.watch,
                    latency: self.latency,
                    awake: self.awake,
                    rested: self.rested,
                }
            })
        }
    }

    fn nights(groups: &[CaseNights]) -> Vec<Night> {
        groups.iter().flat_map(CaseNights::nights).collect()
    }

    fn run(call: &Call) -> Value {
        match call {
            Call::Base { today, nights: groups } => match base(&nights(groups), day(today), BERLIN) {
                Ok(b) => json!({
                    "med_up": hhmm(b.med_up), "med_bed": hhmm(b.med_bed), "med_in_bed": b.med_in_bed,
                    "floor": b.floor, "usual_up": hhmm(usual_up(&b, floor_for(&[], &b))),
                }),
                Err(missing) => json!({ "missing": missing }),
            },
            Call::FloorFor { earlier, today, nights: groups } => {
                let b = base(&nights(groups), day(today), BERLIN).unwrap();
                let floor = floor_for(earlier, &b);
                json!({ "base": b.floor, "floor": floor, "usual_up": hhmm(usual_up(&b, floor)) })
            }
            Call::Night { plan, day: on, bed, up } => {
                let times = sleep_minutes(day(on), of_day(bed), of_day(up), BERLIN, 0, 0).unwrap();
                let night = Night { bed_at: Some(times.bed_at), up_at: Some(times.up_at), ..plain(on, times.minutes) };
                let wk = week(&plan.plan(), &[night], day(on), BERLIN);
                let until = up_for(&plan.plan(), day(on), times.bed_at, BERLIN).with_timezone(&BERLIN);
                json!({
                    "in_bed": wk.in_bed, "up_for": until.format("%H:%M").to_string(),
                    "on_time": wk.on_time == 1, "below": wk.below == 1,
                })
            }
            Call::UpOn { plan, day: on } => {
                up_on(&plan.plan(), day(on), BERLIN).with_timezone(&BERLIN).format("%H:%M").to_string().into()
            }
            Call::Covers { plan, med_bed } => {
                let usual = Base { med_up: 0, med_bed: from_noon(med_bed), med_in_bed: 0, floor: 0 };
                covers(&plan.plan(), &usual).into()
            }
            Call::Week { plan, start, nights: groups } => {
                let wk = week(&plan.plan(), &nights(groups), day(start), BERLIN);
                json!({
                    "nights": wk.nights, "own": wk.own, "on_time": wk.on_time, "below": wk.below, "in_bed": wk.in_bed,
                    "slept": wk.slept, "bad": wk.bad, "rested": wk.rested, "note": format!("{:?}", note(&wk)),
                })
            }
            Call::ExtendedUntil { until, today } => extended_until(day(until), day(today)).to_string().into(),
            Call::Praxis { today, started, nights: groups } => {
                let reasons = praxis(&nights(groups), started.as_deref().map(day), day(today));
                reasons.iter().map(|r| format!("{r:?}")).collect()
            }
        }
    }

    fn plain(on: &str, slept: u32) -> Night {
        Night {
            day: day(on),
            bed_at: None,
            up_at: None,
            slept,
            own: true,
            diary: true,
            watch: false,
            latency: None,
            awake: None,
            rested: None,
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/sleep_plan");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 76);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(&call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "{} von {}\n{}", fails.len(), paths.len(), fails.join("\n"));
    }

    #[test]
    fn uhrzeiten_zaehlen_ab_mittag_des_vortags() {
        let at = |bed: &str, up: &str| {
            let on = |i: i64| Night {
                day: day("2026-12-10") + TimeDelta::days(i),
                bed_at: Some(local(BERLIN, bed) + TimeDelta::days(i)),
                up_at: Some(local(BERLIN, up) + TimeDelta::days(i)),
                ..plain("2026-12-10", 0)
            };
            let b = base(&(0..5).map(on).collect::<Vec<_>>(), day("2026-12-14"), BERLIN).unwrap();
            (b.med_bed, b.med_up)
        };
        assert_eq!(at("2026-12-09T23:50", "2026-12-10T08:00"), (710, 1200));
        assert_eq!(at("2026-12-10T00:10", "2026-12-10T08:00"), (730, 1200));
        assert_eq!(at("2026-12-10T13:00", "2026-12-10T20:00"), (1500, 1920));
        // vor dem Anker ins Bett gilt als Mittag, das schiebt die Aufstehzeit nur nach hinten
        assert_eq!(at("2026-12-09T11:00", "2026-12-10T02:00"), (0, 840));
    }

    #[test]
    fn keine_ausgabe_unter_floor() {
        let mut seed = 7u32;
        let mut pick = |below: i64| {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            i64::from(seed >> 16) % below
        };
        let changes = ["2026-03-29", "2026-10-25", "2027-03-28", "2027-10-31"];
        let (mut programs, mut thin, mut praised, mut too_short, mut sank) = (0, 0, 0, 0, 0);
        let mut switched = [0; 2];

        for _ in 0..1200 {
            let mut today = day(changes[pick(4) as usize]) - Days::new(pick(120) as u64);
            let mut lived: Vec<Night> = Vec::new();
            let mut floors: Vec<u16> = Vec::new();

            for _ in 0..1 + pick(4) {
                let (shortest, spread) = [(1, 240), (300, 360), (600, 361), (1, 960)][pick(4) as usize];
                for back in (0..14).rev().filter(|_| pick(5) > 0).collect::<Vec<_>>() {
                    let on = today - Days::new(back);
                    let bed = if pick(8) == 0 { pick(1440) } else { 600 + pick(240) };
                    let bed_at = to_utc(BERLIN, noon_before(on) + TimeDelta::minutes(bed));
                    let up_at = (pick(12) > 0).then(|| bed_at + TimeDelta::minutes(shortest + pick(spread)));
                    let own = pick(6) > 0;
                    lived.push(Night { day: on, bed_at: Some(bed_at), up_at, own, ..plain("2026-01-01", 0) });
                }

                let from = today - Days::new(13);
                let own: Vec<(i64, i64)> = lived
                    .iter()
                    .filter(|n| n.day >= from && n.own)
                    .filter_map(|n| {
                        let bed = n.bed_at?;
                        let clock = bed.with_timezone(&BERLIN).naive_local() - noon_before(n.day);
                        Some((clock.num_minutes(), (n.up_at? - bed).num_minutes()))
                    })
                    .collect();
                let usual = match base(&lived, today, BERLIN) {
                    Ok(usual) => usual,
                    Err(missing) => {
                        assert_eq!(own.len() + missing as usize, 5);
                        thin += 1;
                        today = today + Days::new(14);
                        continue;
                    }
                };
                assert!(own.len() >= 5);
                programs += 1;
                let at_most = |limit: i64, mins: &mut dyn Iterator<Item = i64>| mins.filter(|m| *m <= limit).count();
                let sum: i64 = own.iter().map(|(_, len)| len).sum();
                assert!(i64::from(usual.floor) * own.len() as i64 >= sum, "{own:?}");
                assert!(at_most(usual.floor.into(), &mut own.iter().map(|o| o.1)) * 2 >= own.len(), "{own:?}");
                assert!(at_most(usual.med_bed.into(), &mut own.iter().map(|o| o.0)) * 2 >= own.len(), "{own:?}");

                let floor = floor_for(&floors, &usual);
                assert!(floor >= FLOOR_MIN);
                assert!(floor >= usual.floor && floors.iter().all(|f| *f <= floor), "{floors:?} {floor}");
                sank += u32::from(floor > usual.floor);
                floors.push(floor);
                let up = usual_up(&usual, floor);
                assert!(up >= usual.med_bed + floor && up >= usual.med_up, "{usual:?} {floor}");
                let plan = Plan { up: up + 15 * pick(5) as u16, floor };
                assert!(covers(&plan, &usual));
                let held = TimeDelta::minutes(floor.into());

                let start = today;
                let first = lived.len();
                for i in 0..42 {
                    let on = start + Days::new(i);
                    let evening = noon_before(on);
                    let usual_bed = to_utc(BERLIN, evening + TimeDelta::minutes(usual.med_bed.into()));
                    let shown = up_on(&plan, on, BERLIN);
                    assert!(shown - usual_bed >= held, "{on} {plan:?} {usual:?}");

                    let bed_at = to_utc(BERLIN, evening + TimeDelta::minutes(480 + pick(480)));
                    let until = up_for(&plan, on, bed_at, BERLIN);
                    assert!(until - bed_at >= held, "{on} {plan:?} {bed_at}");
                    if pick(7) == 0 {
                        continue;
                    }
                    let near_floor = bed_at + held + TimeDelta::minutes(pick(60) - 30);
                    let near_up = until + TimeDelta::minutes(pick(80) - 40);
                    let any = bed_at + TimeDelta::minutes(1 + pick(960));
                    let up_at = [near_floor, near_up, any][pick(3) as usize].max(bed_at + TimeDelta::minutes(1));
                    let night = Night { day: on, bed_at: Some(bed_at), up_at: Some(up_at), ..plain("2026-01-01", 0) };
                    let wk = week(&plan, &[night], on, BERLIN);
                    let enough = up_at - bed_at >= held;
                    assert!(enough || wk.on_time == 0, "{night:?} {plan:?}");
                    assert!(!enough || wk.below == 0, "{night:?} {plan:?}");
                    praised += wk.on_time;
                    too_short += u32::from(!enough);
                    if let Some(change) = changes.iter().position(|c| day(c) == on) {
                        switched[change % 2] += 1;
                    }
                    lived.push(night);
                }
                for begin in (0..42).step_by(7).map(|i| start + Days::new(i)) {
                    let long = lived[first..]
                        .iter()
                        .filter(|n| (begin..begin + Days::new(7)).contains(&n.day))
                        .filter(|n| n.up_at.unwrap() - n.bed_at.unwrap() >= held);
                    let wk = week(&plan, &lived[first..], begin, BERLIN);
                    assert!(wk.on_time as usize <= long.count(), "{begin} {plan:?}");
                }
                today = start + Days::new(42 + 14);
            }
        }
        assert!(programs > 2000 && thin > 30 && sank > 500, "{programs} {thin} {sank}");
        assert!(praised > 10_000 && too_short > 10_000, "{praised} {too_short}");
        assert!(switched.iter().all(|n| *n > 100), "{switched:?}");
    }
}
