use chrono::NaiveDate;
use domain::{climb, walk_map};

use crate::api::motivation::at;
use crate::api::tag::zone_and_start;
use crate::api::tasks::parse_day;

pub struct TallyDay {
    pub day: String,
    pub count: u32,
}

pub struct GoalPick {
    pub goal: String,
    pub at: u32,
    pub on: String,
}

pub struct GoalBook {
    pub days: Vec<TallyDay>,
    pub picks: Vec<GoalPick>,
}

pub struct GoalDone {
    pub goal: String,
    pub on: String,
}

pub struct TallySpan {
    pub from: String,
    pub to: String,
}

pub struct Peak {
    pub id: String,
    pub heights: Vec<u32>,
}

pub struct ClimbWalk {
    pub started_ms: i64,
    pub time_zone: String,
    pub line: String,
}

pub struct PeakHeight {
    pub peak: String,
    pub height: u32,
}

pub struct ClimbNow {
    pub peak: String,
    pub height: u32,
    pub top: bool,
    pub waits: bool,
}

pub struct Climb {
    pub now: Option<ClimbNow>,
    pub begun: Vec<PeakHeight>,
    pub summits: Vec<GoalDone>,
}

pub struct PeakStop {
    pub height: u32,
    pub halfway: bool,
    pub reached: bool,
}

pub(crate) fn to_tally(days: &[TallyDay]) -> Result<climb::Tally, String> {
    days.iter().map(|d| Ok((parse_day(&d.day)?, d.count))).collect()
}

fn from_tally(days: climb::Tally) -> Vec<TallyDay> {
    days.into_iter().map(|(day, count)| TallyDay { day: day.to_string(), count }).collect()
}

pub(crate) fn from_pick(pick: climb::Pick) -> GoalPick {
    GoalPick { goal: pick.goal, at: pick.at, on: pick.on.to_string() }
}

pub(crate) fn to_book(book: GoalBook) -> Result<climb::Book, String> {
    let picks = book.picks.into_iter().map(|p| Ok(climb::Pick { goal: p.goal, at: p.at, on: parse_day(&p.on)? }));
    Ok(climb::Book { days: to_tally(&book.days)?, picks: picks.collect::<Result<_, String>>()? })
}

pub(crate) fn from_book(book: climb::Book) -> GoalBook {
    GoalBook { days: from_tally(book.days), picks: book.picks.into_iter().map(from_pick).collect() }
}

pub(crate) fn from_done(done: Vec<(String, NaiveDate)>) -> Vec<GoalDone> {
    done.into_iter().map(|(goal, on)| GoalDone { goal, on: on.to_string() }).collect()
}

fn to_heights(name: &str, heights: Vec<u32>) -> Result<Vec<u32>, String> {
    let rising = heights.len() > 1 && heights.is_sorted_by(|low, high| low < high);
    rising.then_some(heights).ok_or_else(|| format!("Höhen steigen nicht: {name}"))
}

fn to_peaks(peaks: Vec<Peak>) -> Result<Vec<climb::Peak>, String> {
    peaks.into_iter().map(|p| Ok(climb::Peak { heights: to_heights(&p.id, p.heights)?, id: p.id })).collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn climb_meters(steps: u32) -> u32 {
    climb::meters(steps)
}

#[flutter_rust_bridge::frb(sync)]
pub fn climb_span(today: String, last_read: Option<String>, first_pick: String) -> Result<Option<TallySpan>, String> {
    let last_read = last_read.as_deref().map(parse_day).transpose()?;
    Ok(climb::span(parse_day(&today)?, last_read, parse_day(&first_pick)?)
        .map(|(from, to)| TallySpan { from: from.to_string(), to: to.to_string() }))
}

#[flutter_rust_bridge::frb(sync)]
pub fn climb_larger(a: Vec<TallyDay>, b: Vec<TallyDay>) -> Result<Vec<TallyDay>, String> {
    Ok(from_tally(climb::larger(&to_tally(&a)?, &to_tally(&b)?)))
}

pub fn climb_day_steps(
    counted: Vec<TallyDay>,
    walks: Vec<ClimbWalk>,
    span: TallySpan,
) -> Result<Vec<TallyDay>, String> {
    let hikes = walks
        .iter()
        .map(|w| {
            let (tz, _) = zone_and_start(&w.time_zone, 0)?;
            Ok(climb::Hike { started: at(w.started_ms)?, tz, runs: walk_map::from_text(&w.line) })
        })
        .collect::<Result<Vec<_>, String>>()?;
    let span = (parse_day(&span.from)?, parse_day(&span.to)?);
    Ok(from_tally(climb::day_steps(&to_tally(&counted)?, &hikes, span)))
}

#[flutter_rust_bridge::frb(sync)]
pub fn climb_now(peaks: Vec<Peak>, book: GoalBook) -> Result<Climb, String> {
    let climb::Climb { now, begun, summits } = climb::climb(&to_peaks(peaks)?, &to_book(book)?);
    Ok(Climb {
        now: now.map(|n| ClimbNow { peak: n.peak, height: n.height, top: n.top, waits: n.waits }),
        begun: begun.into_iter().map(|(peak, height)| PeakHeight { peak, height }).collect(),
        summits: from_done(summits),
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn climb_choose(
    peaks: Vec<Peak>,
    book: GoalBook,
    peak: String,
    today: String,
) -> Result<Option<GoalPick>, String> {
    Ok(climb::choose(&to_peaks(peaks)?, &to_book(book)?, &peak, parse_day(&today)?).map(from_pick))
}

#[flutter_rust_bridge::frb(sync)]
pub fn climb_merge(peaks: Vec<Peak>, phone: GoalBook, saved: GoalBook) -> Result<GoalBook, String> {
    Ok(from_book(climb::merge(&to_peaks(peaks)?, to_book(phone)?, to_book(saved)?)))
}

#[flutter_rust_bridge::frb(sync)]
pub fn climb_stops(peak: Peak, height: u32) -> Result<Vec<PeakStop>, String> {
    Ok(climb::stops(&to_heights(&peak.id, peak.heights)?, height)
        .into_iter()
        .map(|s| PeakStop { height: s.height, halfway: s.halfway, reached: s.reached })
        .collect())
}
