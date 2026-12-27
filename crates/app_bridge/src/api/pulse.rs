use std::collections::BTreeMap;

use chrono::{DateTime, NaiveDate, Utc};
use domain::pulse;

use crate::api::motivation::at;
use crate::api::tag::zone_and_start;
use crate::api::tasks::parse_day;

pub struct HourBeat {
    pub hour: i64,
    pub bpm: u32,
}

pub struct QuarterBeat {
    pub at_ms: i64,
    pub bpm: u32,
}

pub struct PulseNight {
    pub day: String,
    pub bed_at_ms: i64,
    pub up_at_ms: i64,
}

pub struct PulseSpan {
    pub from_ms: i64,
    pub to_ms: i64,
}

pub struct PulseGlance {
    pub awake: Option<u32>,
    pub asleep: Option<u32>,
    pub arrived: bool,
    pub until_ms: Option<i64>,
    pub yesterday: Option<u32>,
}

pub struct UsualBeat {
    pub bpm: u32,
    pub days: u32,
}

pub struct PulseDay {
    pub day: String,
    pub awake: Option<u32>,
    pub asleep: Option<u32>,
}

pub struct PulsePeriod {
    pub awake: Option<UsualBeat>,
    pub asleep: Option<UsualBeat>,
    pub line: Vec<PulseDay>,
}

pub struct PulseScale {
    pub low: u32,
    pub high: u32,
}

pub struct OxygenReading {
    pub at_ms: i64,
    pub percent: f64,
}

pub struct NightPercent {
    pub day: String,
    pub percent: u32,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum MoveKind {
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

pub struct WatchMove {
    pub start_ms: i64,
    pub end_ms: i64,
    pub exercise_type: i32,
}

pub struct MoveFact {
    pub id: Option<String>,
    pub day: String,
    pub start_ms: i64,
    pub end_ms: i64,
    pub kind: MoveKind,
    pub off: bool,
}

pub struct MoveChanges {
    pub write: Vec<MoveFact>,
    pub gone: Vec<String>,
}

pub struct WeekMoves {
    pub count: u32,
    pub minutes: u32,
}

#[flutter_rust_bridge::frb(opaque)]
pub struct WornPulse {
    worn: pulse::Worn,
}

impl WornPulse {
    #[flutter_rust_bridge::frb(sync)]
    pub fn new(
        hours: Vec<HourBeat>,
        nights: Vec<PulseNight>,
        naps: Vec<PulseSpan>,
        now_ms: i64,
        time_zone: String,
        day_start_min: u32,
    ) -> Result<WornPulse, String> {
        let (tz, day_start) = zone_and_start(&time_zone, day_start_min)?;
        Ok(WornPulse {
            worn: pulse::Worn {
                hours: to_hours(&hours),
                nights: to_nights(&nights)?,
                naps: naps.iter().map(|n| Ok((at(n.from_ms)?, at(n.to_ms)?))).collect::<Result<_, String>>()?,
                now: at(now_ms)?,
                tz,
                day_start,
            },
        })
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn glance(&self) -> PulseGlance {
        let pulse::Glance { awake, asleep, arrived, until, yesterday } = self.worn.glance();
        PulseGlance { awake, asleep, arrived, until_ms: until.map(|t| t.timestamp_millis()), yesterday }
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn asleep(&self, day: String) -> Result<Option<u32>, String> {
        Ok(self.worn.asleep(parse_day(&day)?))
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn line(&self, day: String) -> Result<Vec<Option<u32>>, String> {
        Ok(self.worn.line(parse_day(&day)?))
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn period(&self, days: u32) -> PulsePeriod {
        let usual = |(bpm, days)| UsualBeat { bpm, days };
        let pulse::Period { awake, asleep, line } = self.worn.period(days);
        PulsePeriod {
            awake: awake.map(usual),
            asleep: asleep.map(usual),
            line: line
                .into_iter()
                .map(|(day, awake, asleep)| PulseDay { day: day.to_string(), awake, asleep })
                .collect(),
        }
    }
}

#[flutter_rust_bridge::frb(opaque)]
pub struct PulseWindows {
    windows: pulse::Windows,
}

impl PulseWindows {
    #[flutter_rust_bridge::frb(sync)]
    pub fn new(
        now_ms: i64,
        time_zone: String,
        day_start_min: u32,
        last_ms: Option<i64>,
    ) -> Result<PulseWindows, String> {
        let (tz, day_start) = zone_and_start(&time_zone, day_start_min)?;
        let last = last_ms.and_then(DateTime::from_timestamp_millis);
        Ok(PulseWindows { windows: pulse::windows(at(now_ms)?, tz, day_start, last) })
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn whole(&self) -> PulseSpan {
        from_span(self.windows.whole)
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn pieces(&self) -> Vec<PulseSpan> {
        self.windows.pieces.iter().copied().map(from_span).collect()
    }

    pub fn oxygen(
        &self,
        saved: Vec<NightPercent>,
        readings: Vec<OxygenReading>,
        nights: Vec<PulseNight>,
    ) -> Result<Vec<NightPercent>, String> {
        let saved = saved.iter().map(|n| Ok((parse_day(&n.day)?, n.percent)));
        let saved = saved.collect::<Result<BTreeMap<NaiveDate, u32>, String>>()?;
        let readings = readings.iter().map(|r| Ok((at(r.at_ms)?, r.percent))).collect::<Result<Vec<_>, String>>()?;
        let fresh = self.windows.oxygen(&saved, &readings, &to_nights(&nights)?);
        Ok(fresh.into_iter().map(|(day, percent)| NightPercent { day: day.to_string(), percent }).collect())
    }
}

fn from_span((from, to): (DateTime<Utc>, DateTime<Utc>)) -> PulseSpan {
    PulseSpan { from_ms: from.timestamp_millis(), to_ms: to.timestamp_millis() }
}

fn to_hours(hours: &[HourBeat]) -> pulse::Hours {
    hours.iter().map(|h| (h.hour, h.bpm)).collect()
}

fn to_nights(nights: &[PulseNight]) -> Result<Vec<pulse::Night>, String> {
    nights
        .iter()
        .map(|n| Ok(pulse::Night { day: parse_day(&n.day)?, bed_at: at(n.bed_at_ms)?, up_at: at(n.up_at_ms)? }))
        .collect()
}

fn to_move_kind(kind: MoveKind) -> pulse::WorkoutKind {
    match kind {
        MoveKind::Walk => pulse::WorkoutKind::Walk,
        MoveKind::Hike => pulse::WorkoutKind::Hike,
        MoveKind::Run => pulse::WorkoutKind::Run,
        MoveKind::Bike => pulse::WorkoutKind::Bike,
        MoveKind::Ergometer => pulse::WorkoutKind::Ergometer,
        MoveKind::Swim => pulse::WorkoutKind::Swim,
        MoveKind::Strength => pulse::WorkoutKind::Strength,
        MoveKind::Stretch => pulse::WorkoutKind::Stretch,
        MoveKind::Yoga => pulse::WorkoutKind::Yoga,
        MoveKind::Dance => pulse::WorkoutKind::Dance,
        MoveKind::Row => pulse::WorkoutKind::Row,
        MoveKind::Stairs => pulse::WorkoutKind::Stairs,
        MoveKind::Breath => pulse::WorkoutKind::Breath,
        MoveKind::Interval => pulse::WorkoutKind::Interval,
        MoveKind::Other => pulse::WorkoutKind::Other,
    }
}

fn from_move_kind(kind: pulse::WorkoutKind) -> MoveKind {
    match kind {
        pulse::WorkoutKind::Walk => MoveKind::Walk,
        pulse::WorkoutKind::Hike => MoveKind::Hike,
        pulse::WorkoutKind::Run => MoveKind::Run,
        pulse::WorkoutKind::Bike => MoveKind::Bike,
        pulse::WorkoutKind::Ergometer => MoveKind::Ergometer,
        pulse::WorkoutKind::Swim => MoveKind::Swim,
        pulse::WorkoutKind::Strength => MoveKind::Strength,
        pulse::WorkoutKind::Stretch => MoveKind::Stretch,
        pulse::WorkoutKind::Yoga => MoveKind::Yoga,
        pulse::WorkoutKind::Dance => MoveKind::Dance,
        pulse::WorkoutKind::Row => MoveKind::Row,
        pulse::WorkoutKind::Stairs => MoveKind::Stairs,
        pulse::WorkoutKind::Breath => MoveKind::Breath,
        pulse::WorkoutKind::Interval => MoveKind::Interval,
        pulse::WorkoutKind::Other => MoveKind::Other,
    }
}

fn to_moves(moves: Vec<MoveFact>) -> Result<Vec<pulse::Workout>, String> {
    moves
        .into_iter()
        .map(|m| {
            Ok(pulse::Workout {
                day: parse_day(&m.day)?,
                start: at(m.start_ms)?,
                end: at(m.end_ms)?,
                kind: to_move_kind(m.kind),
                off: m.off,
                id: m.id,
            })
        })
        .collect()
}

fn from_moves(workouts: Vec<pulse::Workout>) -> Vec<MoveFact> {
    workouts
        .into_iter()
        .map(|w| MoveFact {
            id: w.id,
            day: w.day.to_string(),
            start_ms: w.start.timestamp_millis(),
            end_ms: w.end.timestamp_millis(),
            kind: from_move_kind(w.kind),
            off: w.off,
        })
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn pulse_possible(bpm: u32) -> bool {
    pulse::possible(bpm)
}

#[flutter_rust_bridge::frb(sync)]
pub fn pulse_scale() -> PulseScale {
    PulseScale { low: *pulse::SCALE.start(), high: *pulse::SCALE.end() }
}

pub fn pulse_fresh_hours(
    saved: Vec<HourBeat>,
    quarters: Vec<QuarterBeat>,
    now_ms: i64,
) -> Result<Vec<HourBeat>, String> {
    let quarters = quarters.iter().map(|q| Ok((at(q.at_ms)?, q.bpm))).collect::<Result<Vec<_>, String>>()?;
    let fresh = pulse::fresh_hours(&to_hours(&saved), &quarters, at(now_ms)?);
    Ok(fresh.into_iter().map(|(hour, bpm)| HourBeat { hour, bpm }).collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn take_moves(
    saved: Vec<MoveFact>,
    sessions: Vec<WatchMove>,
    time_zone: String,
    day_start_min: u32,
) -> Result<MoveChanges, String> {
    let (tz, day_start) = zone_and_start(&time_zone, day_start_min)?;
    let sessions = sessions
        .iter()
        .map(|s| Ok(pulse::Session { start: at(s.start_ms)?, end: at(s.end_ms)?, exercise_type: s.exercise_type }))
        .collect::<Result<Vec<_>, String>>()?;
    let pulse::Takeover { write, gone } = pulse::take_over(&to_moves(saved)?, &sessions, tz, day_start);
    Ok(MoveChanges { write: from_moves(write), gone })
}

#[flutter_rust_bridge::frb(sync)]
pub fn merge_moves(phone: Vec<MoveFact>, saved: Vec<MoveFact>) -> Result<Vec<MoveFact>, String> {
    Ok(from_moves(pulse::merge_workouts(&to_moves(phone)?, &to_moves(saved)?)))
}

#[flutter_rust_bridge::frb(sync)]
pub fn moves_this_week(moves: Vec<MoveFact>, today: String) -> Result<Option<WeekMoves>, String> {
    Ok(pulse::this_week(&to_moves(moves)?, parse_day(&today)?).map(|(count, minutes)| WeekMoves { count, minutes }))
}
