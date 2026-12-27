use std::cmp::Reverse;
use std::collections::BTreeMap;
use std::ops::{Range, RangeInclusive};

use chrono::{DateTime, Datelike, Days, NaiveDate, NaiveTime, TimeDelta, Timelike, Utc};
use chrono_tz::Tz;

use crate::{clock, local_day, to_utc};

const POSSIBLE_BPM: RangeInclusive<u32> = 30..=220;
const POSSIBLE_PERCENT: RangeInclusive<f64> = 50.0..=100.0;
pub const SCALE: RangeInclusive<u32> = 40..=160;

const HOUR_MS: i64 = 3_600_000;
const BACK: TimeDelta = TimeDelta::days(30);
const PIECE: TimeDelta = TimeDelta::days(7);

const HOURS_ASLEEP: usize = 3;
const HOURS_AWAKE: usize = 4;
const HOURS_TODAY: usize = 2;
const SURELY_AWAKE: Range<u16> = 10..20;
const DAYS_NEEDED: usize = 2;

const MIN_WORKOUT: TimeDelta = TimeDelta::minutes(5);

pub type Hours = BTreeMap<i64, u32>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Windows {
    pub whole: (DateTime<Utc>, DateTime<Utc>),
    pub pieces: Vec<(DateTime<Utc>, DateTime<Utc>)>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Night {
    pub day: NaiveDate,
    pub bed_at: DateTime<Utc>,
    pub up_at: DateTime<Utc>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Worn {
    pub hours: Hours,
    pub nights: Vec<Night>,
    pub naps: Vec<(DateTime<Utc>, DateTime<Utc>)>,
    pub now: DateTime<Utc>,
    pub tz: Tz,
    pub day_start: NaiveTime,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Glance {
    pub awake: Option<u32>,
    pub asleep: Option<u32>,
    pub arrived: bool,
    pub until: Option<DateTime<Utc>>,
    pub yesterday: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Period {
    pub awake: Option<(u32, u32)>,
    pub asleep: Option<(u32, u32)>,
    pub line: Vec<(NaiveDate, Option<u32>, Option<u32>)>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum WorkoutKind {
    Walk,
    Hike,
    Run,
    Bike,
    Ergometer,
    Swim,
    Strength,
    Stretch,
    Yoga,
    Dance,
    Row,
    Stairs,
    Breath,
    Interval,
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Session {
    pub start: DateTime<Utc>,
    pub end: DateTime<Utc>,
    pub exercise_type: i32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Workout {
    pub id: Option<String>,
    pub day: NaiveDate,
    pub start: DateTime<Utc>,
    pub end: DateTime<Utc>,
    pub kind: WorkoutKind,
    pub off: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Takeover {
    pub write: Vec<Workout>,
    pub gone: Vec<String>,
}

impl Workout {
    fn len(&self) -> TimeDelta {
        self.end - self.start
    }

    fn is_same(&self, other: &Workout) -> bool {
        let shared = self.end.min(other.end) - self.start.max(other.start);
        shared * 2 >= self.len().min(other.len())
    }

    fn rank(&self) -> (Reverse<TimeDelta>, DateTime<Utc>) {
        (Reverse(self.len()), self.start)
    }
}

pub fn possible(bpm: u32) -> bool {
    POSSIBLE_BPM.contains(&bpm)
}

fn hour_of(at: DateTime<Utc>) -> i64 {
    at.timestamp_millis().div_euclid(HOUR_MS)
}

fn hour_after(at: DateTime<Utc>) -> i64 {
    -(-at.timestamp_millis()).div_euclid(HOUR_MS)
}

fn clock_of(hour: i64) -> DateTime<Utc> {
    DateTime::UNIX_EPOCH + TimeDelta::hours(hour)
}

fn median(mut beats: Vec<u32>, needed: usize) -> Option<u32> {
    beats.sort_unstable();
    let n = beats.len();
    (n >= needed).then(|| (beats[(n - 1) / 2] + beats[n / 2]).div_ceil(2))
}

pub fn fresh_hours(saved: &Hours, quarters: &[(DateTime<Utc>, u32)], now: DateTime<Utc>) -> Hours {
    let mut sums: BTreeMap<i64, (u32, u32)> = BTreeMap::new();
    for (at, bpm) in quarters.iter().filter(|(_, bpm)| possible(*bpm)) {
        let (sum, n) = sums.entry(hour_of(*at)).or_default();
        *sum += bpm;
        *n += 1;
    }
    let mut hours: Hours = sums.into_iter().map(|(hour, (sum, n))| (hour, (2 * sum + n) / (2 * n))).collect();
    hours.retain(|hour, bpm| *hour < hour_of(now) && saved.get(hour) != Some(bpm));
    hours
}

pub fn windows(now: DateTime<Utc>, tz: Tz, day_start: NaiveTime, last: Option<DateTime<Utc>>) -> Windows {
    let today = local_day(now, tz, day_start);
    let again = last.is_some_and(|at| local_day(at, tz, day_start) == today);
    let from = if again { to_utc(tz, (today - Days::new(1)).and_time(day_start)) } else { now - BACK };
    let from = clock_of(hour_after(from));
    let mut till = clock_of(hour_of(now));
    let mut pieces = Vec::new();
    while from < till {
        let start = from.max(till - PIECE);
        pieces.push((start, till));
        till = start;
    }
    Windows { whole: (from, now), pieces }
}

impl Windows {
    pub fn oxygen(
        &self,
        saved: &BTreeMap<NaiveDate, u32>,
        readings: &[(DateTime<Utc>, f64)],
        nights: &[Night],
    ) -> BTreeMap<NaiveDate, u32> {
        let (from, till) = self.whole;
        let whole = nights.iter().filter(|n| from <= n.bed_at && n.up_at <= till);
        let middle = |night: &Night| {
            let inside = readings.iter().filter(|(at, _)| (night.bed_at..=night.up_at).contains(at));
            let mut percents: Vec<f64> = inside.map(|(_, p)| *p).filter(|p| POSSIBLE_PERCENT.contains(p)).collect();
            percents.sort_by(f64::total_cmp);
            let n = percents.len();
            (n > 0).then(|| percents[(n - 1) / 2].midpoint(percents[n / 2]).round() as u32)
        };
        let mut fresh: BTreeMap<_, _> = whole.filter_map(|night| Some((night.day, middle(night)?))).collect();
        fresh.retain(|day, percent| saved.get(day) != Some(percent));
        fresh
    }
}

impl Worn {
    fn today(&self) -> NaiveDate {
        local_day(self.now, self.tz, self.day_start)
    }

    fn hours_of(&self, day: NaiveDate) -> Range<i64> {
        let start = |day: NaiveDate| hour_after(to_utc(self.tz, day.and_time(self.day_start)));
        start(day)..start(day + Days::new(1))
    }

    fn has_night(&self, day: NaiveDate) -> bool {
        self.nights.iter().any(|n| n.day == day)
    }

    fn settled(&self, day: NaiveDate) -> Range<i64> {
        let whole = self.hours_of(day);
        let past_midnight = self.now.with_timezone(&self.tz).date_naive() > day;
        if day == self.today() && past_midnight && !self.has_night(day + Days::new(1)) {
            whole.start..hour_after(to_utc(self.tz, day.and_time(clock(SURELY_AWAKE.end * 60))))
        } else {
            whole
        }
    }

    pub fn asleep(&self, day: NaiveDate) -> Option<u32> {
        let night = self.nights.iter().find(|n| n.day == day)?;
        let whole = hour_after(night.bed_at)..hour_of(night.up_at);
        median(whole.filter_map(|hour| self.hours.get(&hour).copied()).collect(), HOURS_ASLEEP)
    }

    pub fn awake(&self, day: NaiveDate) -> Option<u32> {
        let known = self.has_night(day) && (day == self.today() || self.has_night(day + Days::new(1)));
        let sleeps = self.nights.iter().map(|n| (n.bed_at, n.up_at)).chain(self.naps.iter().copied());
        let touched: Vec<_> = sleeps.map(|(from, till)| hour_of(from)..hour_after(till)).collect();
        let counts = |hour: &i64| {
            let safe = known || SURELY_AWAKE.contains(&(clock_of(*hour).with_timezone(&self.tz).hour() as u16));
            safe && !touched.iter().any(|sleep| sleep.contains(hour))
        };
        let beats = self.settled(day).filter(counts).filter_map(|hour| self.hours.get(&hour).copied()).collect();
        median(beats, if day == self.today() { HOURS_TODAY } else { HOURS_AWAKE })
    }

    pub fn glance(&self) -> Glance {
        let newest = self.settled(self.today()).rfind(|hour| self.hours.contains_key(hour));
        Glance {
            awake: self.awake(self.today()),
            asleep: self.asleep(self.today()),
            arrived: self.hours_of(self.today()).any(|hour| self.hours.contains_key(&hour)),
            until: newest.map(|hour| clock_of(hour + 1)),
            yesterday: self.awake(self.today() - Days::new(1)),
        }
    }

    pub fn line(&self, day: NaiveDate) -> Vec<Option<u32>> {
        let shown = self.settled(day);
        let point = |hour: i64| self.hours.get(&hour).filter(|_| shown.contains(&hour)).copied().map(drawn);
        self.hours_of(day).map(point).collect()
    }

    pub fn period(&self, days: u32) -> Period {
        let first = self.today() - Days::new(days.into());
        let each: Vec<_> =
            first.iter_days().take(days as usize).map(|day| (day, self.awake(day), self.asleep(day))).collect();
        let mostly = |beats: Vec<u32>| {
            let n = beats.len() as u32;
            Some((median(beats, DAYS_NEEDED)?, n))
        };
        Period {
            awake: mostly(each.iter().filter_map(|(_, awake, _)| *awake).collect()),
            asleep: mostly(each.iter().filter_map(|(_, _, asleep)| *asleep).collect()),
            line: each.into_iter().map(|(day, awake, asleep)| (day, awake.map(drawn), asleep.map(drawn))).collect(),
        }
    }
}

fn drawn(bpm: u32) -> u32 {
    bpm.clamp(*SCALE.start(), *SCALE.end())
}

fn kind_of(exercise_type: i32) -> WorkoutKind {
    match exercise_type {
        79 => WorkoutKind::Walk,
        37 => WorkoutKind::Hike,
        56 | 57 => WorkoutKind::Run,
        8 => WorkoutKind::Bike,
        9 => WorkoutKind::Ergometer,
        73 | 74 => WorkoutKind::Swim,
        70 | 81 => WorkoutKind::Strength,
        71 => WorkoutKind::Stretch,
        83 => WorkoutKind::Yoga,
        16 => WorkoutKind::Dance,
        53 | 54 => WorkoutKind::Row,
        68 | 69 => WorkoutKind::Stairs,
        33 => WorkoutKind::Breath,
        36 => WorkoutKind::Interval,
        _ => WorkoutKind::Other,
    }
}

fn whole_minute(at: DateTime<Utc>) -> DateTime<Utc> {
    DateTime::UNIX_EPOCH + TimeDelta::minutes(at.timestamp().div_euclid(60))
}

pub fn take_over(saved: &[Workout], sessions: &[Session], tz: Tz, day_start: NaiveTime) -> Takeover {
    let read = |s: &Session| Workout {
        id: None,
        day: local_day(s.start, tz, day_start),
        start: whole_minute(s.start),
        end: whole_minute(s.end),
        kind: kind_of(s.exercise_type),
        off: false,
    };
    let mut reported: Vec<_> = sessions.iter().map(read).filter(|w| w.len() >= MIN_WORKOUT).collect();
    reported.sort_by_key(|w| (w.rank(), w.kind));

    let mut rows = saved.to_vec();
    let mut gone = Vec::new();
    let mut longest: Vec<Workout> = Vec::new();
    for workout in reported {
        if longest.iter().any(|l| l.is_same(&workout)) {
            continue;
        }
        longest.push(workout.clone());
        let keeps = |r: &Workout| r.rank() < workout.rank() || r.rank() == workout.rank() && r.kind == workout.kind;
        if rows.iter().any(|r| r.is_same(&workout) && keeps(r)) {
            continue;
        }
        let mut same: Vec<_> = rows.extract_if(.., |r| r.is_same(&workout)).collect();
        same.sort_by_key(|r| (r.off, r.rank()));
        let mut same = same.into_iter();
        rows.push(match same.next() {
            Some(row) => Workout { id: row.id, off: row.off, ..workout },
            None => Workout { off: saved.iter().any(|s| s.off && s.is_same(&workout)), ..workout },
        });
        gone.extend(same.filter_map(|r| r.id));
    }
    rows.retain(|r| !saved.contains(r));
    rows.sort_by_key(|r| r.start);
    Takeover { write: rows, gone }
}

pub fn merge_workouts(phone: &[Workout], saved: &[Workout]) -> Vec<Workout> {
    let twins = |a: &Workout, b: &Workout| a.id == b.id || a.is_same(b);
    let deselected = |side: &[Workout], workout: &Workout| {
        let mut known = side.iter().filter(|w| twins(w, workout)).peekable();
        known.peek().is_some() && known.all(|w| w.off)
    };
    let mut both: Vec<_> = phone.iter().chain(saved).collect();
    both.sort_by_key(|w| w.rank());
    let mut rows: Vec<Workout> = Vec::new();
    for workout in both {
        if !rows.iter().any(|r| twins(r, workout)) {
            let off = deselected(phone, workout) || deselected(saved, workout);
            rows.push(Workout { off, ..workout.clone() });
        }
    }
    rows.sort_by_key(|r| r.start);
    rows
}

pub fn this_week(workouts: &[Workout], today: NaiveDate) -> Option<(u32, u32)> {
    let counting = workouts.iter().filter(|w| !w.off && w.day.iso_week() == today.iso_week());
    let minutes: Vec<_> = counting.map(|w| w.len().num_minutes() as u32).collect();
    (!minutes.is_empty()).then(|| (minutes.len() as u32, minutes.iter().sum()))
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::{day, local};

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    /// Beginn und von da an jede Stunde oder Viertelstunde ein Wert, `null` ist eine Lücke.
    type Beats = Vec<(String, Vec<Option<u32>>)>;
    /// Morgen, ins Bett, aufgestanden
    type NightRow = (String, String, String);
    /// id, Beginn, Ende, Art, zählt nicht
    type WorkoutRow = (String, String, String, String, bool);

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
        FreshHours {
            now: String,
            saved: Beats,
            quarters: Beats,
        },
        Windows {
            now: String,
            last: Option<String>,
        },
        Asleep {
            day: String,
            worn: CaseWorn,
        },
        Awake {
            day: String,
            worn: CaseWorn,
        },
        Line {
            day: String,
            worn: CaseWorn,
        },
        Glance(CaseWorn),
        Period {
            days: u32,
            worn: CaseWorn,
        },
        Oxygen {
            now: String,
            last: Option<String>,
            saved: Vec<(String, u32)>,
            nights: Vec<NightRow>,
            readings: Vec<(String, f64)>,
        },
        TakeOver {
            saved: Vec<WorkoutRow>,
            sessions: Vec<(String, String, i32)>,
        },
        MergeWorkouts {
            phone: Vec<WorkoutRow>,
            saved: Vec<WorkoutRow>,
        },
        ThisWeek {
            today: String,
            workouts: Vec<WorkoutRow>,
        },
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseWorn {
        now: String,
        nights: Vec<NightRow>,
        naps: Vec<(String, String)>,
        hours: Beats,
        day_start: Option<String>,
    }

    impl CaseWorn {
        fn worn(&self) -> Worn {
            Worn {
                hours: hours(&self.hours),
                nights: nights(&self.nights),
                naps: self.naps.iter().map(|(from, till)| (at(from), at(till))).collect(),
                now: at(&self.now),
                tz: BERLIN,
                day_start: self.day_start.as_deref().map_or(four(), at_clock),
            }
        }
    }

    fn four() -> NaiveTime {
        NaiveTime::from_hms_opt(4, 0, 0).unwrap()
    }

    fn at_clock(text: &str) -> NaiveTime {
        NaiveTime::parse_from_str(text, "%H:%M").unwrap()
    }

    fn at(text: &str) -> DateTime<Utc> {
        local(BERLIN, text)
    }

    fn text(at: DateTime<Utc>) -> String {
        at.with_timezone(&BERLIN).format("%Y-%m-%dT%H:%M").to_string()
    }

    fn beats(rows: &Beats, step: TimeDelta) -> Vec<(DateTime<Utc>, u32)> {
        let timed = |(from, row): &(String, Vec<Option<u32>>)| {
            let from = at(from);
            row.iter().zip(0..).filter_map(|(bpm, i)| Some((from + step * i, (*bpm)?))).collect::<Vec<_>>()
        };
        rows.iter().flat_map(timed).collect()
    }

    fn hours(rows: &Beats) -> Hours {
        beats(rows, TimeDelta::hours(1)).into_iter().map(|(at, bpm)| (hour_of(at), bpm)).collect()
    }

    fn nights(rows: &[NightRow]) -> Vec<Night> {
        rows.iter().map(|(on, bed, up)| Night { day: day(on), bed_at: at(bed), up_at: at(up) }).collect()
    }

    fn kind_name(kind: WorkoutKind) -> String {
        format!("{kind:?}").to_lowercase()
    }

    fn workouts(rows: &[WorkoutRow]) -> Vec<Workout> {
        let kind = |name: &str| (0..100).map(kind_of).find(|k| kind_name(*k) == name).unwrap();
        rows.iter()
            .map(|(id, start, end, name, off)| Workout {
                id: Some(id.clone()),
                day: local_day(at(start), BERLIN, four()),
                start: at(start),
                end: at(end),
                kind: kind(name),
                off: *off,
            })
            .collect()
    }

    fn workouts_json(rows: &[Workout]) -> Value {
        let row = |w: &Workout| json!([w.id, w.day.to_string(), text(w.start), text(w.end), kind_name(w.kind), w.off]);
        rows.iter().map(row).collect()
    }

    fn dated(rows: &[(NaiveDate, Option<u32>, Option<u32>)]) -> Value {
        rows.iter().map(|(on, awake, asleep)| json!([on.to_string(), awake, asleep])).collect()
    }

    fn run(call: Call) -> Value {
        match call {
            Call::FreshHours { now, saved, quarters } => {
                let fresh = fresh_hours(&hours(&saved), &beats(&quarters, TimeDelta::minutes(15)), at(&now));
                fresh.iter().map(|(hour, bpm)| json!([text(clock_of(*hour)), bpm])).collect()
            }
            Call::Windows { now, last } => windows(at(&now), BERLIN, four(), last.as_deref().map(at))
                .pieces
                .into_iter()
                .map(|(from, till)| json!([text(from), text(till)]))
                .collect(),
            Call::Asleep { day: on, worn } => json!(worn.worn().asleep(day(&on))),
            Call::Awake { day: on, worn } => json!(worn.worn().awake(day(&on))),
            Call::Line { day: on, worn } => json!(worn.worn().line(day(&on))),
            Call::Glance(worn) => {
                let Glance { awake, asleep, arrived, until, yesterday } = worn.worn().glance();
                let until = until.map(text);
                json!({ "awake": awake, "asleep": asleep, "until": until, "yesterday": yesterday, "arrived": arrived })
            }
            Call::Period { days, worn } => {
                let Period { awake, asleep, line } = worn.worn().period(days);
                json!({ "awake": awake, "asleep": asleep, "line": dated(&line) })
            }
            Call::Oxygen { now, last, saved, nights: rows, readings } => {
                let saved = saved.iter().map(|(on, percent)| (day(on), *percent)).collect();
                let readings: Vec<_> = readings.iter().map(|(on, percent)| (at(on), *percent)).collect();
                let read = windows(at(&now), BERLIN, four(), last.as_deref().map(at));
                let fresh = read.oxygen(&saved, &readings, &nights(&rows));
                fresh.iter().map(|(on, percent)| json!([on.to_string(), percent])).collect()
            }
            Call::TakeOver { saved, sessions } => {
                let sessions: Vec<_> = sessions
                    .iter()
                    .map(|(start, end, code)| Session { start: at(start), end: at(end), exercise_type: *code })
                    .collect();
                let Takeover { write, gone } = take_over(&workouts(&saved), &sessions, BERLIN, four());
                json!({ "write": workouts_json(&write), "gone": gone })
            }
            Call::MergeWorkouts { phone, saved } => {
                let (phone, saved) = (workouts(&phone), workouts(&saved));
                let merged = merge_workouts(&phone, &saved);
                assert_eq!(merge_workouts(&merged, &saved), merged);
                workouts_json(&merged)
            }
            Call::ThisWeek { today, workouts: rows } => json!(this_week(&workouts(&rows), day(&today))),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/pulse");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 105);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn verspaetetes_ergibt_in_jeder_reihenfolge_dasselbe() {
        let from = at("2027-03-27T04:00");
        let now = from + TimeDelta::hours(47);
        let quarters: Vec<_> = (0..47 * 4)
            .filter(|i| i % 7 > 1)
            .map(|i| (from + TimeDelta::minutes(15 * i), 50 + i as u32 % 40))
            .collect();
        let at_once = fresh_hours(&Hours::new(), &quarters, now);
        let pieces: Vec<&[_]> = quarters.chunk_by(|a, b| hour_of(a.0) / 5 == hour_of(b.0) / 5).collect();
        for step in [1, 3, 7] {
            assert!(step == 1 || pieces.len() % step > 0);
            let mut hours = Hours::new();
            for i in (0..pieces.len()).chain([4, 0, 2]) {
                let piece = pieces[i * step % pieces.len()];
                // erst nur die Hälfte, dann alles
                hours.extend(fresh_hours(&hours, &piece[..piece.len() / 2], now));
                hours.extend(fresh_hours(&hours, piece, now));
            }
            assert_eq!(hours, at_once, "{step}");
        }
    }

    #[test]
    fn zweimal_uebernehmen_aendert_nichts_und_nichts_wird_kuerzer() {
        let mut seed = 44_u32;
        let mut roll = |sides: u32| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            i64::from((seed >> 12) % sides)
        };
        for round in 0..400 {
            let mut backup: Vec<Workout> = Vec::new();
            let mut rows: Vec<Workout> = Vec::new();
            for _ in 0..4 {
                let sessions: Vec<_> = (0..roll(6))
                    .map(|_| {
                        let start = at("2026-12-22T08:00") + TimeDelta::minutes(roll(300));
                        Session { start, end: start + TimeDelta::minutes(roll(120)), exercise_type: 79 }
                    })
                    .collect();
                let before: TimeDelta = rows.iter().map(Workout::len).max().unwrap_or_default();
                let Takeover { write, gone } = take_over(&rows, &sessions, BERLIN, four());
                let deselected = |w: &Workout| rows.iter().any(|r| r.off && r.is_same(w));
                assert!(write.iter().all(|w| w.id.is_some() || w.off || !deselected(w)), "{round}");
                rows.retain(|r| !gone.contains(r.id.as_ref().unwrap()) && write.iter().all(|w| w.id != r.id));
                for mut workout in write {
                    workout.id.get_or_insert_with(|| format!("{round} {}", roll(1 << 20)));
                    rows.push(workout);
                }
                let none = Takeover { write: vec![], gone: vec![] };
                assert_eq!(take_over(&rows, &sessions, BERLIN, four()), none, "{round}");
                assert!(rows.iter().map(Workout::len).max().unwrap_or_default() >= before, "{round}");
                rows.sort_by_key(|r| r.start);
                assert!(rows.windows(2).all(|w| !w[0].is_same(&w[1])), "{round}");
                if let Some(row) = rows.first_mut() {
                    row.off = roll(3) == 0;
                }
                let merged = merge_workouts(&rows, &backup);
                assert_eq!(merge_workouts(&merged, &backup), merged, "{round}");
                let apart = |(i, w): (usize, &Workout)| merged[..i].iter().all(|o| o.id != w.id && !o.is_same(w));
                assert!(merged.iter().enumerate().all(apart), "{round}");
                if roll(2) == 0 {
                    backup = rows.clone();
                }
            }
        }
    }

    #[test]
    fn sekunden_fallen_beim_training_weg() {
        let start = at("2026-12-22T15:10") + TimeDelta::milliseconds(40_500);
        let session = Session { start, end: at("2026-12-22T15:45") + TimeDelta::seconds(20), exercise_type: 79 };
        let write = take_over(&[], &[session], BERLIN, four()).write;
        assert_eq!((write[0].start, write[0].end), (at("2026-12-22T15:10"), at("2026-12-22T15:45")));
        assert_eq!(this_week(&write, day("2026-12-22")), Some((1, 35)));
    }

    #[test]
    fn jede_art_hat_ihre_nummer() {
        let names = |codes: &[i32]| codes.iter().map(|c| kind_name(kind_of(*c))).collect::<Vec<_>>().join(" ");
        assert_eq!(names(&[79, 37, 56, 57, 8, 9, 73, 74]), "walk hike run run bike ergometer swim swim");
        assert_eq!(names(&[70, 81, 71, 83, 16, 53, 54]), "strength strength stretch yoga dance row row");
        assert_eq!(names(&[68, 69, 33, 36]), "stairs stairs breath interval");
        assert_eq!((0..100).filter(|c| kind_of(*c) != WorkoutKind::Other).count(), 19);
    }

    /// Absicht: Die App deutet nichts, warnt nicht und kennt keinen höchsten oder niedrigsten Puls.
    #[test]
    fn keine_deutung() {
        let rules = include_str!("pulse.rs").split("#[cfg(test)]").next().unwrap().to_lowercase();
        for word in ["warn", "limit", "normal", "grenzwert", "highest", "lowest", "peak", "resting", "trend"] {
            assert!(!rules.contains(word), "{word}");
        }
        let known: Vec<_> = rules.split("pub fn ").skip(1).map(|f| f.split('(').next().unwrap()).collect();
        let public =
            ["oxygen", "asleep", "awake", "glance", "line", "period", "take_over", "merge_workouts", "this_week"];
        assert_eq!(known[..3], ["possible", "fresh_hours", "windows"]);
        assert_eq!(known[3..], public);
    }
}
