use std::collections::HashMap;

use chrono::{DateTime, Datelike, Days, NaiveDate, NaiveTime, TimeDelta, Timelike, Utc, Weekday};
use chrono_tz::Tz;

use crate::{clock, local_day};
use crate::away;
use crate::meds::{self, MedFacts, OnFrom, Plan};
use crate::motivation::{
    self, AutoFrom, DayStatus, EventKind, GoalDay, GoalFrom, MotivationEvent, MotivationInput, TaskFacts,
};
use crate::repeat::{Due, Repeat};
use crate::therapy::{self, Complaint, Substance};

pub const LINK_MIN_POINTS: u32 = 14;
pub const LINK_MIN_EACH: u32 = 4;
pub const LINK_MIN_DIFF: f32 = 0.5;
pub const WAIT_MIN_DUE: u32 = 4;
pub const WAIT_SHARE: f32 = 0.5;
pub const WAIT_EVERY_N_GRACE: u64 = 2;
pub const DAYPART_MIN: u32 = 20;
pub const DAYPART_SHARE: f32 = 0.35;
pub const TOP: usize = 3;
pub const GOOD_MIN_MOOD: u8 = 3;
pub const EFFECT_MIN: u32 = 3;
pub const ANXIETY_MIN: usize = 3;
const EVENING_MIN: u16 = 18 * 60;

/// `day` ist der App-Tag der Erledigung, `tz` die Zeitzone, in der sie abgehakt wurde.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DoneAt {
    pub day: NaiveDate,
    pub at: DateTime<Utc>,
    pub tz: Tz,
    /// erst an einem späteren App-Tag abgehakt, `at` sagt dann nichts über die Tageszeit
    pub entered_later: bool,
}

/// Gezählt wird aus `facts.done`, Uhrzeiten, Hausaufgaben und Bewertungen hängen an `done_at`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StatTask {
    pub id: String,
    pub facts: TaskFacts,
    pub done_at: Vec<DoneAt>,
    pub homework: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MoodDay {
    pub day: NaiveDate,
    pub mood: Option<u8>,
    pub drive: Option<u8>,
    pub word: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SleepDay {
    pub day: NaiveDate,
    pub minutes: u32,
    /// nur aus dem Schlaftagebuch, wie `rested` (1 bis 5)
    pub latency_min: Option<u32>,
    pub rested: Option<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AnxietyFact {
    pub day: NaiveDate,
    pub at: DateTime<Utc>,
    pub strength: u8,
    pub minutes: Option<u32>,
    pub trigger: Option<String>,
    pub helped: Option<String>,
    /// Stärke danach, 0 bis 10 wie `strength`
    pub after: Option<u8>,
}

/// Vollständig ist ein Eintrag mit `before` und `after`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActivityFact {
    pub activity_id: String,
    pub day: NaiveDate,
    pub before: Option<u8>,
    pub after: Option<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SideEffectFact {
    pub id: String,
    pub med_id: String,
    pub day: NaiveDate,
}

/// `day` ist der erste Tag mit der neuen Dosis, `from_…` die Dosis davor.
#[derive(Debug, Clone, PartialEq)]
pub struct DoseChangeFact {
    pub id: String,
    pub med_id: String,
    pub day: NaiveDate,
    pub from_dose: String,
    pub from_pieces: f32,
    /// leer heißt überall `from_pieces`
    pub from_plan: Plan,
}

/// Die heutige Dosis als Text, die Stückzahl steht in `MedFacts`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MedDose {
    pub med_id: String,
    pub dose: String,
}

/// Eine Menge von 0 ist ein Eintrag, ohne Eintrag fehlt der Datensatz.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ConsumptionFact {
    pub day: NaiveDate,
    pub kind: Substance,
    pub amount: u32,
}

/// `strength`: 0 keine, 1 leicht, 2 mittel, 3 stark
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SymptomFact {
    pub day: NaiveDate,
    pub kind: Complaint,
    pub strength: u8,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BodyFact {
    pub day: NaiveDate,
    pub appetite: Option<u8>,
    pub weight_g: Option<u32>,
}

/// Antwort auf „Ungewöhnlich aufgedreht?“
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ElevatedFact {
    pub day: NaiveDate,
    pub yes: bool,
}

/// `value` von 0 bis 100
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TensionFact {
    pub day: NaiveDate,
    pub value: u8,
}

/// Eine Tagebuchkarte: je Feld 0 bis 5, `acted` sind die Drang-Felder mit „gehandelt“.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiaryFact {
    pub day: NaiveDate,
    pub values: Vec<(String, u8)>,
    pub acted: Vec<String>,
}

/// ID der Aufgabe oder der Aktivität
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Subject {
    Task(String),
    Activity(String),
}

/// Bewältigung und Freude, je 0 bis 10
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RatingFact {
    pub day: NaiveDate,
    pub subject: Subject,
    pub mastery: Option<u8>,
    pub pleasure: Option<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TaskNoteFact {
    pub task_id: String,
    pub day: NaiveDate,
}

/// Zeitraum ist `from` bis gestern, liegt `from` vor `first_day`, gilt `first_day`.
#[derive(Debug, Clone, PartialEq)]
pub struct StatsInput {
    pub first_day: NaiveDate,
    pub today: NaiveDate,
    pub from: NaiveDate,
    pub tasks: Vec<StatTask>,
    pub goals: Vec<GoalFrom>,
    pub goal_days: Vec<GoalDay>,
    pub auto: Vec<AutoFrom>,
    pub events: Vec<MotivationEvent>,
    pub meds: Vec<MedFacts>,
    pub meds_on: Vec<OnFrom>,
    pub moods: Vec<MoodDay>,
    pub sleep: Vec<SleepDay>,
    pub anxiety: Vec<AnxietyFact>,
    pub activities: Vec<ActivityFact>,
    pub side_effects: Vec<SideEffectFact>,
    pub dose_changes: Vec<DoseChangeFact>,
    pub med_doses: Vec<MedDose>,
    pub consumption: Vec<ConsumptionFact>,
    pub symptoms: Vec<SymptomFact>,
    pub body: Vec<BodyFact>,
    pub elevated: Vec<ElevatedFact>,
    pub tension: Vec<TensionFact>,
    pub diary: Vec<DiaryFact>,
    pub ratings: Vec<RatingFact>,
    pub task_notes: Vec<TaskNoteFact>,
    /// Tage der kleineren Ansicht
    pub small: Vec<NaiveDate>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Bucket {
    Day,
    Week,
}

/// `start` ist der Tag oder der Montag der ISO-Woche.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DoneBucket {
    pub start: NaiveDate,
    pub done: u32,
}

/// `days` zählt die Tage mit Stimmung oder Antrieb.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MoodWeek {
    pub start: NaiveDate,
    pub mood: Option<f32>,
    pub drive: Option<f32>,
    pub days: u32,
}

/// `minutes` ist auf 10 Minuten gerundet.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SleepWeek {
    pub start: NaiveDate,
    pub minutes: Option<u32>,
    pub days: u32,
}

/// `due` sind die gezählten Einheiten, `left` die liegen gebliebenen davon.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Wait {
    pub task_id: String,
    pub due: u32,
    pub left: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DayPart {
    Morning,
    Midday,
    Afternoon,
    Evening,
    Night,
}

/// Je Kette: `med_id` ist die Wurzel, `latest_id` das neueste Glied.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Adherence {
    pub med_id: String,
    pub latest_id: String,
    pub due: u32,
    pub taken: u32,
}

/// Wie `Adherence` je Kette, `count` sind die Einnahmen bei Bedarf.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AsNeededUse {
    pub med_id: String,
    pub count: u32,
}

/// `diff` ist schon auf eine Nachkommastelle gerundet.
#[derive(Debug, Clone, PartialEq)]
pub struct Link {
    pub task_id: String,
    pub diff: f32,
    pub points: u32,
}

/// Tagesstatus im Zeitraum, `Open` kommt nicht vor, weil der Bericht höchstens bis gestern geht.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct StatusCounts {
    pub reached: u32,
    pub rescued: u32,
    pub rest: u32,
    pub pause: u32,
    pub free: u32,
    pub missed: u32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Report {
    pub days: StatusCounts,
    pub mood_weeks: Vec<MoodWeek>,
    pub adherence: Vec<Adherence>,
    pub as_needed: Vec<AsNeededUse>,
}

/// `day` ist der Tag, an dem GESAMT `total` erreichte, nach der endgültigen Liste der Tagesstatus.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MilestoneHit {
    pub total: u32,
    pub day: NaiveDate,
}

/// Ein guter Moment der Woche.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Good {
    Word { day: NaiveDate, word: String },
    Activity { activity_id: String, day: NaiveDate, before: u8, after: u8 },
}

/// Je Wochentag ab Montag, `None` vor `first_day` und nach heute.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WeekReview {
    pub statuses: [Option<DayStatus>; 7],
    pub done: u32,
    pub moods: [Option<u8>; 7],
    pub good: Option<Good>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct TriggerStat {
    pub word: String,
    pub count: u32,
    pub mean_strength: f32,
}

/// `count` und `mean_drop` nur aus Einträgen mit Stärke danach.
#[derive(Debug, Clone, PartialEq)]
pub struct HelpStat {
    pub word: String,
    pub count: u32,
    pub mean_drop: f32,
}

/// `triggers` und `helped` je höchstens `TOP`, jedes Stichwort erst ab `ANXIETY_MIN` Einträgen.
#[derive(Debug, Clone, PartialEq)]
pub struct AnxietySummary {
    pub count: u32,
    pub mean_strength: f32,
    pub triggers: Vec<TriggerStat>,
    pub helped: Vec<HelpStat>,
}

/// `diff` ist das mittlere Plus, auf eine Nachkommastelle gerundet, nur ab `EFFECT_MIN` und über 0.
#[derive(Debug, Clone, PartialEq)]
pub struct ActivityEffect {
    pub activity_id: String,
    pub complete: u32,
    pub diff: Option<f32>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Stats {
    pub statuses: Vec<DayStatus>,
    pub done_days: Vec<DoneBucket>,
    pub done_weeks: Vec<DoneBucket>,
    pub mood_weeks: Vec<MoodWeek>,
    pub sleep_weeks: Vec<SleepWeek>,
    pub waits: Vec<Wait>,
    pub time_of_day: Option<DayPart>,
    pub adherence: Vec<Adherence>,
    pub as_needed: Vec<AsNeededUse>,
    pub links: Vec<Link>,
    pub milestones: Vec<MilestoneHit>,
    pub anxiety: Option<AnxietySummary>,
    pub activities: Vec<ActivityEffect>,
}

impl StatsInput {
    pub(crate) fn motivation(&self) -> MotivationInput {
        MotivationInput {
            first_day: self.first_day,
            today: self.today,
            tasks: self.tasks.iter().map(|t| t.facts.clone()).collect(),
            goals: self.goals.clone(),
            goal_days: self.goal_days.clone(),
            auto: self.auto.clone(),
            events: self.events.clone(),
            meds: self.meds.clone(),
            meds_on: self.meds_on.clone(),
            small: self.small.clone(),
        }
    }

    pub(crate) fn span(&self, to: NaiveDate) -> Vec<NaiveDate> {
        self.from.max(self.first_day).iter_days().take_while(|d| *d <= to).collect()
    }

    fn closed(&self) -> Vec<NaiveDate> {
        self.span(self.today.pred_opt().unwrap())
    }

    fn status_on(&self, statuses: &[DayStatus], day: NaiveDate) -> Option<DayStatus> {
        let first = self.first_day.min(self.today);
        usize::try_from((day - first).num_days()).ok().and_then(|i| statuses.get(i)).copied()
    }

    /// Ruhetag, Pause oder „Heute geht nichts“, auch wenn das Ziel trotzdem erreicht wurde
    fn off(&self, statuses: &[DayStatus], day: NaiveDate) -> bool {
        let rested = matches!(self.status_on(statuses, day), Some(DayStatus::Rest | DayStatus::Pause));
        rested
            || self.events.iter().any(|ev| {
                ev.for_day == day
                    && match ev.kind {
                        EventKind::Quiet => true,
                        EventKind::Rest | EventKind::Pause => ev.on_day <= day,
                        EventKind::Rescue => false,
                    }
            })
    }
}

/// Ab 18:00 Ortszeit bis zur nächsten Tagesgrenze, auch über Mitternacht.
pub fn evening_check_due(now: DateTime<Utc>, tz: Tz, day_start: NaiveTime) -> bool {
    let shift = TimeDelta::seconds(day_start.num_seconds_from_midnight().into());
    now.with_timezone(&tz).time() - shift >= clock(EVENING_MIN) - shift
}

pub fn sunday_evening(now: DateTime<Utc>, tz: Tz, day_start: NaiveTime) -> bool {
    local_day(now, tz, day_start).weekday() == Weekday::Sun && evening_check_due(now, tz, day_start)
}

/// Sonntagabend ab 18:00 bis zur Tagesgrenze, nur wenn der Rückblick der Woche bis `input.today` etwas zeigt.
pub fn week_row_due(now: DateTime<Utc>, tz: Tz, day_start: NaiveTime, input: &StatsInput) -> bool {
    if !sunday_evening(now, tz, day_start) {
        return false;
    }
    let week = |d: NaiveDate| monday(input.today).max(input.first_day) <= d && d <= input.today;
    // Schlaf, Antrieb, Angst und Einnahmen zeigt der Rückblick nicht, sie zählen hier also nicht
    input.tasks.iter().any(|t| t.facts.done.iter().any(|dd| week(dd.day) && kept(&t.facts, dd.day)))
        || input.moods.iter().any(|m| week(m.day) && m.mood.is_some())
        || input.activities.iter().any(|a| week(a.day) && a.before.zip(a.after).is_some_and(|(b, a)| a > b))
}

pub(crate) fn monday(day: NaiveDate) -> NaiveDate {
    day - Days::new(day.weekday().num_days_from_monday().into())
}

fn live(facts: &TaskFacts, day: NaiveDate) -> bool {
    facts.start_day <= day && facts.deleted_day.is_none_or(|del| del > day)
}

pub(crate) fn mean(vals: impl Iterator<Item = u32>) -> Option<f64> {
    let (sum, n) = vals.fold((0, 0), |(sum, n), v| (sum + v, n + 1));
    (n > 0).then(|| f64::from(sum) / f64::from(n))
}

pub(crate) fn tenth(x: f64) -> f32 {
    ((x * 10.0).round() / 10.0) as f32
}

fn kept(facts: &TaskFacts, day: NaiveDate) -> bool {
    facts.deleted_day.is_none_or(|del| del >= day)
}

/// Erledigungen nach dem Löschtag zählen nicht mehr.
pub fn done_buckets(input: &StatsInput, bucket: Bucket) -> Vec<DoneBucket> {
    let mut per_day: HashMap<NaiveDate, u32> = HashMap::new();
    for t in &input.tasks {
        for dd in t.facts.done.iter().filter(|dd| kept(&t.facts, dd.day)) {
            *per_day.entry(dd.day).or_default() += 1;
        }
    }
    let mut buckets: Vec<DoneBucket> = Vec::new();
    for d in input.closed() {
        let start = match bucket {
            Bucket::Day => d,
            Bucket::Week => monday(d),
        };
        let done = per_day.get(&d).copied().unwrap_or(0);
        match buckets.last_mut() {
            Some(b) if b.start == start => b.done += done,
            _ => buckets.push(DoneBucket { start, done }),
        }
    }
    buckets
}

/// Bis einschließlich heute, Tage ohne Wert zählen nicht.
pub fn mood_weeks(input: &StatsInput) -> Vec<MoodWeek> {
    mood_weeks_over(input, &input.span(input.today))
}

fn mood_weeks_over(input: &StatsInput, days: &[NaiveDate]) -> Vec<MoodWeek> {
    days.chunk_by(|a, b| monday(*a) == monday(*b))
        .map(|week| {
            let rows: Vec<&MoodDay> =
                input.moods.iter().filter(|m| (week[0]..=week[week.len() - 1]).contains(&m.day)).collect();
            MoodWeek {
                start: monday(week[0]),
                mood: mean(rows.iter().filter_map(|m| m.mood).map(u32::from)).map(|x| x as f32),
                drive: mean(rows.iter().filter_map(|m| m.drive).map(u32::from)).map(|x| x as f32),
                days: rows.iter().filter(|m| m.mood.is_some() || m.drive.is_some()).count() as u32,
            }
        })
        .collect()
}

pub fn sleep_weeks(input: &StatsInput) -> Vec<SleepWeek> {
    sleep_weeks_over(input, &input.closed())
}

pub(crate) fn sleep_weeks_over(input: &StatsInput, days: &[NaiveDate]) -> Vec<SleepWeek> {
    days.chunk_by(|a, b| monday(*a) == monday(*b))
        .map(|week| {
            let nights: Vec<u32> = input
                .sleep
                .iter()
                .filter(|s| (week[0]..=week[week.len() - 1]).contains(&s.day))
                .map(|s| s.minutes)
                .collect();
            SleepWeek {
                start: monday(week[0]),
                minutes: mean(nights.iter().copied()).map(|m| (m / 10.0).round() as u32 * 10),
                days: nights.len() as u32,
            }
        })
        .collect()
}

/// Gezählte Einheiten und liegen gebliebene je Wiederholungsart.
fn left_behind(input: &StatsInput, statuses: &[DayStatus], facts: &TaskFacts, closed: &[NaiveDate]) -> (u32, u32) {
    let done: Vec<NaiveDate> = facts.done.iter().map(|dd| dd.day).collect();
    let Some(&last) = closed.last() else { return (0, 0) };
    let counts =
        |d: &NaiveDate| live(facts, *d) && !input.off(statuses, *d) && !facts.aways.iter().any(|a| a.covers(*d));
    let (mut due, mut left) = (0, 0);
    for &d in closed.iter().filter(|d| live(facts, **d)) {
        // gilt am Montag n× pro Woche, zählt die ganze Woche nur als Woche
        let by_week = matches!(motivation::rule_on(&facts.rules, monday(d)), Some(Repeat::PerWeek(_)));
        match motivation::rule_on(&facts.rules, d) {
            Some(rule @ (Repeat::Daily | Repeat::Weekdays(_))) if !by_week => {
                let st = away::due_on(rule, facts.start_day, d, &done, &facts.aways);
                if st != Due::NotToday && !input.off(statuses, d) {
                    due += 1;
                    left += u32::from(st == Due::Open);
                }
            }
            Some(Repeat::PerWeek(n)) if d.weekday() == Weekday::Mon => {
                let week: Vec<NaiveDate> = d.iter_days().take(7).collect();
                if week[6] <= last && week.iter().all(counts) {
                    due += 1;
                    let k = done.iter().filter(|x| week.contains(x)).count();
                    left += u32::from(k < usize::from(n));
                }
            }
            Some(rule @ Repeat::EveryNDays(_)) if !by_week => {
                let grace = d + Days::new(WAIT_EVERY_N_GRACE);
                // d ist ein Fälligkeitstag, wenn ihn der Vortag als nächste Fälligkeit nennt
                let before = away::due_info(rule, facts.start_day, d.pred_opt().unwrap(), &done, &facts.aways);
                let window: Vec<NaiveDate> = d.iter_days().take_while(|g| *g <= grace).collect();
                if before.next_day == Some(d) && grace <= last && window.iter().all(counts) {
                    due += 1;
                    left += u32::from(!done.iter().any(|x| window.contains(x)));
                }
            }
            _ => {}
        }
    }
    (due, left)
}

pub fn waits(input: &StatsInput, statuses: &[DayStatus]) -> Vec<Wait> {
    let closed = input.closed();
    let mut waits: Vec<Wait> = input
        .tasks
        .iter()
        .filter(|t| t.facts.deleted_day.is_none())
        .filter_map(|t| {
            let (due, left) = left_behind(input, statuses, &t.facts, &closed);
            (due >= WAIT_MIN_DUE && left as f32 >= due as f32 * WAIT_SHARE).then(|| Wait {
                task_id: t.id.clone(),
                due,
                left,
            })
        })
        .collect();
    waits.sort_by(|a, b| {
        (u64::from(b.left) * u64::from(a.due))
            .cmp(&(u64::from(a.left) * u64::from(b.due)))
            .then(b.left.cmp(&a.left))
            .then_with(|| a.task_id.cmp(&b.task_id))
    });
    waits.truncate(TOP);
    waits
}

fn day_part(hour: u32) -> DayPart {
    match hour {
        4..10 => DayPart::Morning,
        10..14 => DayPart::Midday,
        14..18 => DayPart::Afternoon,
        18..22 => DayPart::Evening,
        _ => DayPart::Night,
    }
}

pub fn time_of_day(input: &StatsInput) -> Option<DayPart> {
    let closed = input.closed();
    let (first, last) = (*closed.first()?, *closed.last()?);
    let parts: Vec<DayPart> = input
        .tasks
        .iter()
        .flat_map(|t| {
            t.done_at
                .iter()
                .filter(|da| !da.entered_later && (first..=last).contains(&da.day) && kept(&t.facts, da.day))
        })
        .map(|da| day_part(da.at.with_timezone(&da.tz).hour()))
        .collect();
    let (best, n) = [DayPart::Morning, DayPart::Midday, DayPart::Afternoon, DayPart::Evening, DayPart::Night]
        .into_iter()
        .map(|p| (p, parts.iter().filter(|x| **x == p).count()))
        .reduce(|a, b| if b.1 > a.1 { b } else { a })?;
    let total = parts.len();
    (total >= DAYPART_MIN as usize && n as f32 >= total as f32 * DAYPART_SHARE).then_some(best)
}

pub fn adherence(input: &StatsInput) -> Vec<Adherence> {
    adherence_over(input, &input.closed())
}

/// Tagesgrenze 0 wie in `meds::done_on`, verschobene Zeiten zählen wie in der Motivation.
fn adherence_over(input: &StatsInput, closed: &[NaiveDate]) -> Vec<Adherence> {
    meds::chains(&input.meds)
        .iter()
        .filter_map(|chain| {
            let (mut due, mut open) = (0, 0);
            for m in chain {
                for &d in closed.iter().filter(|d| meds::due_on(m, &input.meds_on, **d)) {
                    due += meds::slots_on(m, d).len();
                    open += meds::open_slots(m, d, 0).len();
                }
            }
            (due > 0).then(|| Adherence {
                med_id: chain[0].id.clone(),
                latest_id: chain[chain.len() - 1].id.clone(),
                due: due as u32,
                taken: (due - open) as u32,
            })
        })
        .collect()
}

/// Einnahmen, die von Bedarf auf feste Zeiten umgezogen sind, zählen in der Einnahmetreue.
fn as_needed_over(input: &StatsInput, days: &[NaiveDate]) -> Vec<AsNeededUse> {
    meds::chains(&input.meds)
        .iter()
        .filter_map(|chain| {
            let intakes = chain.iter().filter(|m| m.as_needed).flat_map(|m| &m.intakes);
            let count = intakes.filter(|t| days.contains(&t.day)).count() as u32;
            (count > 0).then(|| AsNeededUse { med_id: chain[0].id.clone(), count })
        })
        .collect()
}

/// Zusammenhang Stimmung und Aufgabe. Negative Unterschiede kommen nie heraus.
pub fn links(input: &StatsInput, statuses: &[DayStatus]) -> Vec<Link> {
    let moods: HashMap<NaiveDate, u8> = input.moods.iter().filter_map(|m| Some((m.day, m.mood?))).collect();
    let closed = input.closed();
    let mut links: Vec<Link> = input
        .tasks
        .iter()
        .filter(|t| t.facts.deleted_day.is_none())
        .filter_map(|t| {
            let f = &t.facts;
            let done: Vec<NaiveDate> = f.done.iter().map(|dd| dd.day).collect();
            let (mut with, mut without) = (Vec::new(), Vec::new());
            for &d in &closed {
                let Some(&mood) = moods.get(&d) else { continue };
                if !live(f, d) || input.off(statuses, d) {
                    continue;
                }
                match motivation::rule_on(&f.rules, d).map(|rule| away::due_on(rule, f.start_day, d, &done, &f.aways)) {
                    Some(Due::Done) => with.push(u32::from(mood)),
                    Some(Due::Open) => without.push(u32::from(mood)),
                    _ => {}
                }
            }
            let points = (with.len() + without.len()) as u32;
            if points < LINK_MIN_POINTS || (with.len().min(without.len()) as u32) < LINK_MIN_EACH {
                return None;
            }
            let raw = mean(with.into_iter())? - mean(without.into_iter())?;
            let diff = tenth(raw);
            (diff >= LINK_MIN_DIFF).then(|| Link { task_id: t.id.clone(), diff, points })
        })
        .collect();
    links.sort_by(|a, b| {
        b.diff.total_cmp(&a.diff).then(b.points.cmp(&a.points)).then_with(|| a.task_id.cmp(&b.task_id))
    });
    links.truncate(TOP);
    links
}

/// Wann GESAMT die Grenzen aus `MILESTONES` erreicht hat; eine spätere Rettung zählt am geretteten Tag.
pub fn milestones(input: &StatsInput, statuses: &[DayStatus]) -> Vec<MilestoneHit> {
    let first = input.first_day.min(input.today);
    let mut total = 0;
    let mut hits = Vec::new();
    for (d, st) in first.iter_days().zip(statuses) {
        if matches!(st, DayStatus::Reached | DayStatus::Rescued) {
            total += 1;
            if motivation::MILESTONES.contains(&total) {
                hits.push(MilestoneHit { total, day: d });
            }
        }
    }
    hits
}

/// Woche ab `monday` bis höchstens heute, ohne Vergleich mit anderen Wochen.
pub fn week_review(input: &StatsInput, monday: NaiveDate) -> WeekReview {
    let monday = self::monday(monday);
    let statuses = motivation::day_statuses(&input.motivation());
    let week: [NaiveDate; 7] = std::array::from_fn(|i| monday + Days::new(i as u64));
    let shown = |d: NaiveDate| week.contains(&d) && input.first_day <= d && d <= input.today;
    let mood_on = |d: NaiveDate| input.moods.iter().find(|m| m.day == d && shown(d));
    let done = input
        .tasks
        .iter()
        .flat_map(|t| t.facts.done.iter().filter(|dd| shown(dd.day) && kept(&t.facts, dd.day)))
        .count() as u32;
    // bei Gleichstand der spätere Tag, bei Aktivitäten am selben Tag der spätere Eintrag
    let word = input
        .moods
        .iter()
        .filter(|m| shown(m.day))
        .filter_map(|m| Some((m.mood?, m.day, m.word.as_ref()?)))
        .filter(|(mood, ..)| *mood >= GOOD_MIN_MOOD)
        .max_by_key(|(mood, day, _)| (*mood, *day))
        .map(|(_, day, word)| Good::Word { day, word: word.clone() });
    let good = word.or_else(|| {
        input
            .activities
            .iter()
            .enumerate()
            .filter(|(_, a)| shown(a.day))
            .filter_map(|(i, a)| Some((i, a, a.before?, a.after?)))
            .filter(|(_, _, before, after)| after > before)
            .max_by_key(|(i, a, before, after)| (after - before, a.day, *i))
            .map(|(_, a, before, after)| {
                Good::Activity { activity_id: a.activity_id.clone(), day: a.day, before, after }
            })
    });
    WeekReview {
        statuses: week.map(|d| input.status_on(&statuses, d)),
        done,
        moods: week.map(|d| mood_on(d).and_then(|m| m.mood)),
        good,
    }
}

/// Mehrere Stichwörter stehen durch Zeilenumbruch getrennt in einem Feld, jedes zählt je Eintrag einmal.
fn words(saved: &str) -> Vec<(String, &str)> {
    let mut found: Vec<(String, &str)> = Vec::new();
    for word in saved.split('\n').map(str::trim).filter(|w| !w.is_empty()) {
        let key = word.to_lowercase();
        if found.iter().all(|(k, _)| *k != key) {
            found.push((key, word));
        }
    }
    found
}

/// Einträge je Stichwort, verglichen ohne Groß- und Kleinschreibung und Rand, gezeigt in der ersten Schreibweise.
fn keywords<'a>(
    entries: &[&'a AnxietyFact],
    saved: fn(&AnxietyFact) -> Option<&str>,
) -> Vec<(&'a str, Vec<&'a AnxietyFact>)> {
    let mut seen: Vec<(String, &str, Vec<&AnxietyFact>)> = Vec::new();
    for &entry in entries {
        for (key, first) in words(saved(entry).unwrap_or_default()) {
            match seen.iter_mut().find(|(k, ..)| *k == key) {
                Some((_, _, hits)) => hits.push(entry),
                None => seen.push((key, first, vec![entry])),
            }
        }
    }
    seen.into_iter().map(|(_, first, hits)| (first, hits)).collect()
}

/// Bis einschließlich heute, `None` ohne Einträge im Zeitraum.
pub fn anxiety_summary(input: &StatsInput) -> Option<AnxietySummary> {
    let span = input.span(input.today);
    let (first, last) = (*span.first()?, *span.last()?);
    let mut entries: Vec<&AnxietyFact> = input.anxiety.iter().filter(|a| (first..=last).contains(&a.day)).collect();
    entries.sort_by_key(|a| a.at);
    let strength = |hits: &[&AnxietyFact]| mean(hits.iter().map(|a| u32::from(a.strength))).map(|m| m as f32);

    let mut triggers: Vec<TriggerStat> = keywords(&entries, |a| a.trigger.as_deref())
        .into_iter()
        .filter(|(_, hits)| hits.len() >= ANXIETY_MIN)
        .filter_map(|(word, hits)| {
            Some(TriggerStat { word: word.into(), count: hits.len() as u32, mean_strength: strength(&hits)? })
        })
        .collect();
    // stabil, also bleibt bei Gleichstand das erste Auftreten vorn
    triggers.sort_by_key(|t| std::cmp::Reverse(t.count));
    triggers.truncate(TOP);

    let mut helped: Vec<HelpStat> = keywords(&entries, |a| a.helped.as_deref())
        .into_iter()
        .filter_map(|(word, hits)| {
            let drops: Vec<i32> =
                hits.iter().filter_map(|a| Some(i32::from(a.strength) - i32::from(a.after?))).collect();
            let sum: i32 = drops.iter().sum();
            (drops.len() >= ANXIETY_MIN && sum > 0).then(|| HelpStat {
                word: word.into(),
                count: drops.len() as u32,
                mean_drop: sum as f32 / drops.len() as f32,
            })
        })
        .collect();
    helped.sort_by(|a, b| b.mean_drop.total_cmp(&a.mean_drop));
    helped.truncate(TOP);

    Some(AnxietySummary { count: entries.len() as u32, mean_strength: strength(&entries)?, triggers, helped })
}

/// Bis einschließlich heute, je Aktivität in der Reihenfolge des ersten Eintrags.
pub fn activity_effects(input: &StatsInput) -> Vec<ActivityEffect> {
    let span = input.span(input.today);
    let (Some(&first), Some(&last)) = (span.first(), span.last()) else { return Vec::new() };
    let mut entries: Vec<&ActivityFact> = input.activities.iter().filter(|a| (first..=last).contains(&a.day)).collect();
    entries.sort_by_key(|a| a.day);
    let mut effects: Vec<(ActivityEffect, i32)> = Vec::new();
    for a in entries {
        let i = match effects.iter().position(|(e, _)| e.activity_id == a.activity_id) {
            Some(i) => i,
            None => {
                effects.push((ActivityEffect { activity_id: a.activity_id.clone(), complete: 0, diff: None }, 0));
                effects.len() - 1
            }
        };
        if let (Some(before), Some(after)) = (a.before, a.after) {
            effects[i].0.complete += 1;
            effects[i].1 += i32::from(after) - i32::from(before);
        }
    }
    effects
        .into_iter()
        .map(|(mut e, plus)| {
            e.diff = (e.complete >= EFFECT_MIN)
                .then(|| tenth(f64::from(plus) / f64::from(e.complete)))
                .filter(|diff| *diff > 0.0);
            e
        })
        .collect()
}

/// Nur fürs PDF: `from` bis einschließlich `to`, höchstens bis gestern. Nur Einnahmen bei Bedarf zählen heute mit.
pub fn report(input: &StatsInput, to: NaiveDate) -> Report {
    let statuses = motivation::day_statuses(&input.motivation());
    // heute offene Einnahmen würden die Treue drücken
    let span = input.span(to.min(input.today.pred_opt().unwrap()));
    let mut days = StatusCounts::default();
    for d in &span {
        match input.status_on(&statuses, *d) {
            Some(DayStatus::Reached) => days.reached += 1,
            Some(DayStatus::Rescued) => days.rescued += 1,
            Some(DayStatus::Rest) => days.rest += 1,
            Some(DayStatus::Pause) => days.pause += 1,
            Some(DayStatus::Free) => days.free += 1,
            Some(DayStatus::Missed) => days.missed += 1,
            Some(DayStatus::Open) | None => {}
        }
    }
    Report {
        days,
        mood_weeks: mood_weeks_over(input, &span),
        adherence: adherence_over(input, &span),
        // da ist nichts offen, darum wie die Nebenwirkungen auch heute
        as_needed: as_needed_over(input, &input.span(therapy::with_today(input, to))),
    }
}

/// Alles für den Verlauf in einem Durchgang, damit die Motivation nur einmal nachgespielt wird.
pub fn stats(input: &StatsInput) -> Stats {
    let statuses = motivation::day_statuses(&input.motivation());
    Stats {
        done_days: done_buckets(input, Bucket::Day),
        done_weeks: done_buckets(input, Bucket::Week),
        mood_weeks: mood_weeks(input),
        sleep_weeks: sleep_weeks(input),
        waits: waits(input, &statuses),
        time_of_day: time_of_day(input),
        adherence: adherence(input),
        // anders als feste Zeiten auch heute, da ist nichts offen
        as_needed: as_needed_over(input, &input.span(input.today)),
        links: links(input, &statuses),
        milestones: milestones(input, &statuses),
        anxiety: anxiety_summary(input),
        activities: activity_effects(input),
        statuses,
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use std::collections::BTreeMap;
    use std::fs;
    use std::path::Path;

    use chrono::TimeZone;
    use serde::Deserialize;
    use serde_json::{Map, Value, json};

    use super::*;
    use crate::meds::{Intake, SlotsFrom};
    use crate::motivation::tests::{CaseAuto, CaseEvent, CaseGoal, CaseMed, CaseOn, CaseTask, day, local};
    use crate::motivation::{DoneDay, RuleFrom};
    use crate::therapy;

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    fn hm(h: u32, m: u32) -> NaiveTime {
        NaiveTime::from_hms_opt(h, m, 0).unwrap()
    }

    // Dezember: Berlin = UTC + 1
    fn berlin(d: &str, h: u32, m: u32) -> DateTime<Utc> {
        BERLIN.from_local_datetime(&day(d).and_time(hm(h, m))).unwrap().with_timezone(&Utc)
    }

    fn due(h: u32, m: u32, start: NaiveTime) -> bool {
        evening_check_due(berlin("2026-12-09", h, m), BERLIN, start)
    }

    #[test]
    fn abend_check_ab_18_bis_zur_grenze() {
        assert!(!due(17, 59, hm(4, 0)));
        assert!(due(18, 0, hm(4, 0)));
        assert!(due(1, 30, hm(4, 0)));
        assert!(!due(4, 0, hm(4, 0)));
    }

    #[test]
    fn abend_check_mit_grenze_mitternacht() {
        assert!(due(23, 59, NaiveTime::MIN));
        assert!(!due(0, 0, NaiveTime::MIN));
    }

    #[test]
    fn abend_check_mit_grenze_nach_18() {
        assert!(due(18, 30, hm(19, 0)));
        assert!(!due(19, 0, hm(19, 0)));
    }

    #[test]
    fn wochenzeile_nur_am_sonntagabend() {
        // 2026-12-13 ist ein Sonntag
        let mut inp = input(1, vec![]);
        inp.first_day = day("2026-12-07");
        inp.today = day("2026-12-13");
        inp.moods = vec![MoodDay { day: day("2026-12-09"), mood: Some(3), drive: None, word: None }];
        let row = |d: &str, h: u32, m: u32| week_row_due(berlin(d, h, m), BERLIN, hm(4, 0), &inp);
        assert!(!row("2026-12-13", 17, 59));
        assert!(row("2026-12-13", 18, 0));
        assert!(row("2026-12-14", 1, 0));
        assert!(!row("2026-12-14", 18, 0));
        let evening = |d: &str, h: u32, m: u32| sunday_evening(berlin(d, h, m), BERLIN, hm(4, 0));
        assert!(!evening("2026-12-12", 19, 0));
        assert!(!evening("2026-12-13", 17, 59));
        assert!(evening("2026-12-13", 18, 0));
        assert!(evening("2026-12-14", 1, 0));
    }

    #[test]
    fn wochenzeile_zaehlt_nur_was_der_rueckblick_zeigt() {
        // 2026-11-08 ist ein Sonntag
        let row = |inp: &StatsInput| week_row_due(local(BERLIN, "2026-11-08T19:00"), BERLIN, hm(4, 0), inp);
        let daily = [(2, Repeat::Daily)];
        assert!(row(&input(8, vec![task("a", &daily, [5], 10)])));
        // eine Woche später liegt die Erledigung in der Vorwoche
        let later = input(15, vec![task("a", &daily, [5], 10)]);
        assert!(!week_row_due(local(BERLIN, "2026-11-15T19:00"), BERLIN, hm(4, 0), &later));
        let mut inp = input(8, vec![]);
        inp.sleep = vec![SleepDay { day: nov(8), minutes: 400, latency_min: None, rested: None }];
        assert!(!row(&inp));
        let mood = |mood, drive| vec![MoodDay { day: nov(3), mood, drive, word: None }];
        inp.moods = mood(None, Some(4));
        assert!(!row(&inp));
        inp.moods = mood(Some(1), None);
        assert!(row(&inp));
        inp.moods.clear();
        let act = |before, after| vec![ActivityFact { activity_id: "x".into(), day: nov(3), before, after }];
        for (before, after) in [(Some(2), None), (None, Some(4)), (Some(3), Some(3)), (Some(3), Some(2))] {
            inp.activities = act(before, after);
            assert!(!row(&inp), "{before:?} {after:?}");
        }
        inp.activities = act(Some(2), Some(3));
        assert!(row(&inp));
    }

    #[test]
    fn wochenzeile_zaehlt_nicht_vor_dem_ersten_tag() {
        let row = |inp: &StatsInput| week_row_due(local(BERLIN, "2026-11-08T19:00"), BERLIN, hm(4, 0), inp);
        let mut inp = input(8, vec![task("a", &[(2, Repeat::Daily)], [3], 10)]);
        inp.moods = vec![MoodDay { day: nov(3), mood: Some(4), drive: None, word: None }];
        inp.activities = vec![ActivityFact { activity_id: "x".into(), day: nov(3), before: Some(2), after: Some(4) }];
        inp.first_day = nov(4);
        assert!(!row(&inp));
        inp.first_day = nov(3);
        assert!(row(&inp));
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        input: CaseInput,
        #[serde(default)]
        to: Option<String>,
        #[serde(default)]
        monday: Option<String>,
        /// lokale Zeit `YYYY-MM-DDTHH:MM` für `week_row_due`, Tagesgrenze 04:00
        #[serde(default)]
        row_at: Option<String>,
        expect: Map<String, Value>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct CaseInput {
        first_day: String,
        today: String,
        from: String,
        tz: String,
        tasks: Vec<CaseStatTask>,
        #[serde(default)]
        goals: Vec<CaseGoal>,
        #[serde(default)]
        auto: Vec<CaseAuto>,
        #[serde(default)]
        events: Vec<CaseEvent>,
        #[serde(default)]
        meds: Vec<CaseMed>,
        #[serde(default)]
        meds_on: Vec<CaseOn>,
        #[serde(default)]
        moods: Vec<CaseMood>,
        #[serde(default)]
        sleep: Vec<CaseSleep>,
        #[serde(default)]
        anxiety: Vec<CaseAnxiety>,
        #[serde(default)]
        activities: Vec<CaseActivity>,
        #[serde(default)]
        side_effects: Vec<CaseMedDay>,
        #[serde(default)]
        dose_changes: Vec<CaseDoseChange>,
        #[serde(default)]
        med_doses: Vec<CaseMedDose>,
        #[serde(default)]
        consumption: Vec<CaseConsumption>,
        #[serde(default)]
        symptoms: Vec<CaseSymptom>,
        #[serde(default)]
        body: Vec<CaseBody>,
        #[serde(default)]
        elevated: Vec<CaseElevated>,
        #[serde(default)]
        tension: Vec<CaseTension>,
        #[serde(default)]
        diary: Vec<CaseDiary>,
        #[serde(default)]
        ratings: Vec<CaseRating>,
        #[serde(default)]
        task_notes: Vec<CaseNote>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseElevated {
        day: String,
        yes: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseTension {
        day: String,
        value: u8,
    }

    /// `values` als `{Feld: Wert}` wie in der DB
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseDiary {
        day: String,
        values: BTreeMap<String, u8>,
        #[serde(default)]
        acted: Vec<String>,
    }

    /// genau eine der beiden IDs
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseRating {
        day: String,
        task_id: Option<String>,
        activity_id: Option<String>,
        mastery: Option<u8>,
        pleasure: Option<u8>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseNote {
        task_id: String,
        day: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseConsumption {
        day: String,
        kind: String,
        amount: u32,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseSymptom {
        day: String,
        kind: String,
        strength: u8,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseBody {
        day: String,
        appetite: Option<u8>,
        weight_g: Option<u32>,
    }

    /// Nebenwirkung oder Dosis-Änderung
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseMedDay {
        id: String,
        med_id: String,
        day: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseDoseChange {
        id: String,
        med_id: String,
        day: String,
        #[serde(default)]
        from_dose: String,
        #[serde(default)]
        from_pieces: f32,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseMedDose {
        med_id: String,
        dose: String,
    }

    /// `at` lokal wie `done_at`, der App-Tag ist das Datum davon.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseAnxiety {
        at: String,
        strength: u8,
        minutes: Option<u32>,
        trigger: Option<String>,
        helped: Option<String>,
        after: Option<u8>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseActivity {
        activity_id: String,
        day: String,
        before: Option<u8>,
        after: Option<u8>,
    }

    /// `done_at` als lokale Zeit `YYYY-MM-DDTHH:MM`, der App-Tag ist das Datum davon.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseStatTask {
        id: String,
        facts: CaseTask,
        #[serde(default)]
        done_at: Vec<String>,
        #[serde(default)]
        homework: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseMood {
        day: String,
        mood: Option<u8>,
        drive: Option<u8>,
        word: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseSleep {
        day: String,
        minutes: u32,
        latency_min: Option<u32>,
        rested: Option<u8>,
    }

    impl CaseInput {
        pub(crate) fn to_input(&self) -> StatsInput {
            let tz: Tz = self.tz.parse().unwrap();
            StatsInput {
                first_day: day(&self.first_day),
                today: day(&self.today),
                from: day(&self.from),
                tasks: self
                    .tasks
                    .iter()
                    .map(|t| StatTask {
                        id: t.id.clone(),
                        facts: t.facts.facts(),
                        done_at: t
                            .done_at
                            .iter()
                            .map(|s| {
                                let at = local(tz, s);
                                DoneAt { day: at.with_timezone(&tz).date_naive(), at, tz, entered_later: false }
                            })
                            .collect(),
                        homework: t.homework,
                    })
                    .collect(),
                goals: self.goals.iter().map(CaseGoal::goal).collect(),
                goal_days: vec![],
                auto: self.auto.iter().map(CaseAuto::auto).collect(),
                events: self.events.iter().map(CaseEvent::event).collect(),
                meds: self.meds.iter().map(|m| m.facts(tz)).collect(),
                meds_on: self.meds_on.iter().map(CaseOn::on).collect(),
                moods: self
                    .moods
                    .iter()
                    .map(|m| MoodDay { day: day(&m.day), mood: m.mood, drive: m.drive, word: m.word.clone() })
                    .collect(),
                sleep: self
                    .sleep
                    .iter()
                    .map(|s| SleepDay {
                        day: day(&s.day),
                        minutes: s.minutes,
                        latency_min: s.latency_min,
                        rested: s.rested,
                    })
                    .collect(),
                anxiety: self
                    .anxiety
                    .iter()
                    .map(|a| {
                        let at = local(tz, &a.at);
                        AnxietyFact {
                            day: at.with_timezone(&tz).date_naive(),
                            at,
                            strength: a.strength,
                            minutes: a.minutes,
                            trigger: a.trigger.clone(),
                            helped: a.helped.clone(),
                            after: a.after,
                        }
                    })
                    .collect(),
                activities: self
                    .activities
                    .iter()
                    .map(|a| ActivityFact {
                        activity_id: a.activity_id.clone(),
                        day: day(&a.day),
                        before: a.before,
                        after: a.after,
                    })
                    .collect(),
                side_effects: self
                    .side_effects
                    .iter()
                    .map(|e| SideEffectFact { id: e.id.clone(), med_id: e.med_id.clone(), day: day(&e.day) })
                    .collect(),
                dose_changes: self
                    .dose_changes
                    .iter()
                    .map(|c| DoseChangeFact {
                        id: c.id.clone(),
                        med_id: c.med_id.clone(),
                        day: day(&c.day),
                        from_dose: c.from_dose.clone(),
                        from_pieces: c.from_pieces,
                        from_plan: vec![],
                    })
                    .collect(),
                med_doses: self
                    .med_doses
                    .iter()
                    .map(|m| MedDose { med_id: m.med_id.clone(), dose: m.dose.clone() })
                    .collect(),
                consumption: self
                    .consumption
                    .iter()
                    .map(|c| ConsumptionFact {
                        day: day(&c.day),
                        kind: match c.kind.as_str() {
                            "caffeine" => Substance::Caffeine,
                            "alcohol" => Substance::Alcohol,
                            "nicotine" => Substance::Nicotine,
                            other => panic!("unbekannter Konsum: {other}"),
                        },
                        amount: c.amount,
                    })
                    .collect(),
                symptoms: self
                    .symptoms
                    .iter()
                    .map(|s| SymptomFact {
                        day: day(&s.day),
                        kind: match s.kind.as_str() {
                            "head" => Complaint::Head,
                            "stomach" => Complaint::Stomach,
                            "heart" => Complaint::Heart,
                            "tremor" => Complaint::Tremor,
                            other => panic!("unbekannte Beschwerde: {other}"),
                        },
                        strength: s.strength,
                    })
                    .collect(),
                body: self
                    .body
                    .iter()
                    .map(|b| BodyFact { day: day(&b.day), appetite: b.appetite, weight_g: b.weight_g })
                    .collect(),
                elevated: self.elevated.iter().map(|e| ElevatedFact { day: day(&e.day), yes: e.yes }).collect(),
                tension: self.tension.iter().map(|t| TensionFact { day: day(&t.day), value: t.value }).collect(),
                diary: self
                    .diary
                    .iter()
                    .map(|c| DiaryFact {
                        day: day(&c.day),
                        values: c.values.clone().into_iter().collect(),
                        acted: c.acted.clone(),
                    })
                    .collect(),
                ratings: self
                    .ratings
                    .iter()
                    .map(|r| RatingFact {
                        day: day(&r.day),
                        subject: match (&r.task_id, &r.activity_id) {
                            (Some(id), None) => Subject::Task(id.clone()),
                            (None, Some(id)) => Subject::Activity(id.clone()),
                            _ => panic!("Bewertung braucht genau eine ID"),
                        },
                        mastery: r.mastery,
                        pleasure: r.pleasure,
                    })
                    .collect(),
                task_notes: self
                    .task_notes
                    .iter()
                    .map(|n| TaskNoteFact { task_id: n.task_id.clone(), day: day(&n.day) })
                    .collect(),
                small: vec![],
            }
        }
    }

    fn mood_json(weeks: &[MoodWeek]) -> Vec<Value> {
        weeks
            .iter()
            .map(|w| json!({ "start": w.start.to_string(), "mood": w.mood, "drive": w.drive, "days": w.days }))
            .collect()
    }

    fn adherence_json(meds: &[Adherence]) -> Vec<Value> {
        meds.iter().map(|a| json!({ "med_id": a.med_id, "due": a.due, "taken": a.taken })).collect()
    }

    fn as_needed_json(uses: &[AsNeededUse]) -> Vec<Value> {
        uses.iter().map(|u| json!({ "med_id": u.med_id, "count": u.count })).collect()
    }

    fn report_json(r: &Report) -> Value {
        let d = r.days;
        json!({
            "days": {
                "reached": d.reached, "rescued": d.rescued, "rest": d.rest,
                "pause": d.pause, "free": d.free, "missed": d.missed,
            },
            "mood_weeks": mood_json(&r.mood_weeks),
            "adherence": adherence_json(&r.adherence),
        })
    }

    fn week_json(w: &WeekReview) -> Value {
        let good = w.good.as_ref().map(|g| match g {
            Good::Word { day, word } => json!({ "word": { "day": day.to_string(), "word": word } }),
            Good::Activity { activity_id, day, before, after } => json!({
                "activity": { "activity_id": activity_id, "day": day.to_string(), "before": before, "after": after }
            }),
        });
        json!({
            "statuses": w.statuses.map(|st| st.map(|st| format!("{st:?}"))),
            "done": w.done,
            "moods": w.moods,
            "good": good,
        })
    }

    fn as_json(s: &Stats) -> Value {
        let buckets = |bs: &[DoneBucket]| {
            bs.iter().map(|b| json!({ "start": b.start.to_string(), "done": b.done })).collect::<Vec<_>>()
        };
        json!({
            "statuses": s.statuses.iter().map(|st| format!("{st:?}")).collect::<Vec<_>>(),
            "done_days": buckets(&s.done_days),
            "done_weeks": buckets(&s.done_weeks),
            "mood_weeks": mood_json(&s.mood_weeks),
            "sleep_weeks": s
                .sleep_weeks
                .iter()
                .map(|w| json!({ "start": w.start.to_string(), "minutes": w.minutes, "days": w.days }))
                .collect::<Vec<_>>(),
            "waits": s
                .waits
                .iter()
                .map(|w| json!({ "task_id": w.task_id, "due": w.due, "left": w.left }))
                .collect::<Vec<_>>(),
            "time_of_day": s.time_of_day.map(|p| format!("{p:?}")),
            "adherence": adherence_json(&s.adherence),
            "as_needed": as_needed_json(&s.as_needed),
            "links": s
                .links
                .iter()
                .map(|l| json!({ "task_id": l.task_id, "diff": l.diff, "points": l.points }))
                .collect::<Vec<_>>(),
            "milestones": s
                .milestones
                .iter()
                .map(|m| json!({ "total": m.total, "day": m.day.to_string() }))
                .collect::<Vec<_>>(),
            "anxiety": s.anxiety.as_ref().map(|a| json!({
                "count": a.count,
                "mean_strength": a.mean_strength,
                "triggers": a
                    .triggers
                    .iter()
                    .map(|t| json!({ "word": t.word, "count": t.count, "mean_strength": t.mean_strength }))
                    .collect::<Vec<_>>(),
                "helped": a
                    .helped
                    .iter()
                    .map(|h| json!({ "word": h.word, "count": h.count, "mean_drop": h.mean_drop }))
                    .collect::<Vec<_>>(),
            })),
            "activities": s
                .activities
                .iter()
                .map(|a| json!({ "activity_id": a.activity_id, "complete": a.complete, "diff": a.diff }))
                .collect::<Vec<_>>(),
        })
    }

    /// Gleitkommazahlen mit Toleranz 0,01, sonst genau
    pub(crate) fn close(have: &Value, want: &Value) -> bool {
        match (have, want) {
            (Value::Number(h), Value::Number(w)) => (h.as_f64().unwrap() - w.as_f64().unwrap()).abs() <= 0.01,
            (Value::Array(h), Value::Array(w)) => h.len() == w.len() && h.iter().zip(w).all(|(h, w)| close(h, w)),
            (Value::Object(h), Value::Object(w)) => {
                h.len() == w.len() && w.iter().all(|(k, w)| h.get(k).is_some_and(|h| close(h, w)))
            }
            _ => have == want,
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/stats");
        let mut paths: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|ext| ext == "json"))
            .collect();
        paths.sort();
        assert_eq!(paths.len(), 45);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let input = case.input.to_input();
            let mut got = as_json(&stats(&input));
            if let Some(to) = &case.to {
                let r = report(&input, day(to));
                got["report"] = report_json(&r);
                got["report_as_needed"] = json!(as_needed_json(&r.as_needed));
            }
            if let Some(monday) = &case.monday {
                got["week_review"] = week_json(&week_review(&input, day(monday)));
            }
            if let Some(at) = &case.row_at {
                let tz: Tz = case.input.tz.parse().unwrap();
                got["week_row_due"] = json!(week_row_due(local(tz, at), tz, hm(4, 0), &input));
            }
            for (key, want) in &case.expect {
                let have = got.get(key).unwrap_or_else(|| panic!("{name}: unbekanntes Feld {key}"));
                if !close(have, want) {
                    fails.push(format!("{name} ({}): {key} ist {have}, erwartet {want}", case.fall));
                }
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    fn fixture(name: &str) -> StatsInput {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join(format!("fixtures/stats/{name}.json"));
        let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap();
        case.input.to_input()
    }

    fn left(input: &StatsInput, task: usize) -> (u32, u32) {
        let statuses = motivation::day_statuses(&input.motivation());
        left_behind(input, &statuses, &input.tasks[task].facts, &input.closed())
    }

    #[test]
    fn angeschnittene_woche_zaehlt_nicht() {
        // mit der ersten Woche wären es 5 und 1, das bliebe in `waits` ebenso unsichtbar
        assert_eq!(left(&fixture("18_wartet_nur_ganze_wochen"), 0), (4, 0));
    }

    #[test]
    fn ruhetag_pause_quiet_fallen_aus_der_zaehlung() {
        assert_eq!(left(&fixture("10_wartet_ruhetag_pause_quiet_zaehlen_nicht"), 0), (5, 1));
    }

    #[test]
    fn geloeschte_aufgabe_zaehlt_bis_zum_loeschtag() {
        assert_eq!(left(&fixture("15_geloeschte_aufgabe_nach_loeschtag"), 0), (5, 5));
    }

    fn nov(d: u32) -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, 11, d).unwrap()
    }

    /// `rules` als (Tag im November, Regel), der erste Eintrag ist der Start; erledigt jeweils um `hour`.
    fn task(id: &str, rules: &[(u32, Repeat)], done: impl IntoIterator<Item = u32>, hour: u32) -> StatTask {
        let done: Vec<NaiveDate> = done.into_iter().map(nov).collect();
        StatTask {
            id: id.into(),
            facts: TaskFacts {
                rules: rules.iter().map(|(from, rule)| RuleFrom { from_day: nov(*from), rule: *rule }).collect(),
                start_day: nov(rules[0].0),
                deleted_day: None,
                done: done.iter().map(|d| DoneDay { day: *d, with_proof: false }).collect(),
                aways: vec![],
            },
            done_at: done
                .iter()
                .map(|d| DoneAt { day: *d, at: local(BERLIN, &format!("{d}T{hour:02}:00")), tz: BERLIN, entered_later: false })
                .collect(),
            homework: false,
        }
    }

    // 2026-11-02 ist ein Montag
    fn input(today: u32, tasks: Vec<StatTask>) -> StatsInput {
        StatsInput {
            first_day: nov(2),
            today: nov(today),
            from: nov(2),
            tasks,
            goals: vec![],
            goal_days: vec![],
            auto: vec![],
            events: vec![],
            meds: vec![],
            meds_on: vec![],
            moods: vec![],
            sleep: vec![],
            anxiety: vec![],
            activities: vec![],
            side_effects: vec![],
            dose_changes: vec![],
            med_doses: vec![],
            consumption: vec![],
            symptoms: vec![],
            body: vec![],
            elevated: vec![],
            tension: vec![],
            diary: vec![],
            ratings: vec![],
            task_notes: vec![],
            small: vec![],
        }
    }

    fn rest(for_day: u32) -> MotivationEvent {
        MotivationEvent { kind: EventKind::Rest, for_day: nov(for_day), on_day: nov(for_day - 1), seq: 1 }
    }

    #[test]
    fn ruhetag_mit_erreichtem_ziel_zaehlt_nicht() {
        // b erreicht das Ziel auch am Ruhetag, a bleibt dort trotzdem nicht liegen
        let daily = [(2, Repeat::Daily)];
        let mut inp = input(6, vec![task("a", &daily, [2, 3, 5], 10), task("b", &daily, 2..=5, 10)]);
        inp.events = vec![rest(4)];
        assert_eq!(motivation::day_statuses(&inp.motivation())[2], DayStatus::Reached);
        assert_eq!(left(&inp, 0), (3, 0));
        // rückdatiert gilt der Ruhetag nicht
        inp.events[0].on_day = nov(5);
        assert_eq!(left(&inp, 0), (4, 1));
    }

    #[test]
    fn pro_woche_nur_volle_wochen_ohne_ruhetag() {
        // a: Woche 2 hat einen Ruhetag; b wird donnerstags gelöscht; c wird in der Frist gelöscht
        let mut b = task("b", &[(2, Repeat::PerWeek(2))], [], 10);
        b.facts.deleted_day = Some(nov(5));
        let mut c = task("c", &[(2, Repeat::EveryNDays(3))], [2], 10);
        c.facts.deleted_day = Some(nov(6));
        let mut inp = input(16, vec![task("a", &[(2, Repeat::PerWeek(2))], [], 10), b, c]);
        inp.events = vec![rest(10)];
        assert_eq!([left(&inp, 0), left(&inp, 1), left(&inp, 2)], [(1, 1), (0, 0), (1, 0)]);
    }

    #[test]
    fn alle_n_tage_ruhetag_am_faelligkeitstag() {
        let mut inp = input(12, vec![task("a", &[(2, Repeat::EveryNDays(3))], [2, 9], 10)]);
        assert_eq!(left(&inp, 0), (2, 1));
        inp.events = vec![rest(5)];
        assert_eq!(left(&inp, 0), (1, 0));
    }

    #[test]
    fn regelwechsel_mitten_in_der_woche_zaehlt_nicht_doppelt() {
        // Woche 1 gilt als 2× pro Woche mit einer Erledigung, Woche 2 täglich und immer erledigt
        let rules = [(2, Repeat::PerWeek(2)), (4, Repeat::Daily)];
        assert_eq!(left(&input(16, vec![task("a", &rules, [2].into_iter().chain(9..=15), 10)]), 0), (8, 1));
    }

    #[test]
    fn zusammenhang_rundet_vor_dem_vergleich() {
        // 3,25 − 2,8 = 0,45 wird 0,5 und reicht
        let mut inp = input(16, vec![task("a", &[(2, Repeat::Daily)], 2..=5, 10)]);
        let moods = [3, 3, 3, 4, 3, 3, 3, 3, 3, 3, 3, 3, 2, 2];
        inp.moods = (2..=15)
            .zip(moods)
            .map(|(d, m)| MoodDay { day: nov(d), mood: Some(m), drive: None, word: None })
            .collect();
        let links = stats(&inp).links;
        assert_eq!(links, [Link { task_id: "a".into(), diff: 0.5, points: 14 }]);
    }

    #[test]
    fn zusammenhang_sortiert_ohne_stille_tage_und_geloeschte() {
        let mut c = task("c", &[(2, Repeat::Daily)], 2..=9, 10);
        c.facts.deleted_day = Some(nov(17));
        let mut inp = input(
            17,
            vec![task("b", &[(2, Repeat::Daily)], 6..=9, 10), task("a", &[(2, Repeat::Daily)], 2..=5, 10), c],
        );
        let moods = [5, 5, 5, 5, 4, 4, 4, 4, 2, 2, 2, 2, 2, 2, 2];
        inp.moods = (2..=16)
            .zip(moods)
            .map(|(d, m)| MoodDay { day: nov(d), mood: Some(m), drive: None, word: None })
            .collect();
        inp.events = vec![MotivationEvent { kind: EventKind::Quiet, for_day: nov(15), on_day: nov(15), seq: 1 }];
        let order: Vec<(String, f32)> = stats(&inp).links.into_iter().map(|l| (l.task_id, l.diff)).collect();
        assert_eq!(order, [("a".into(), 2.2), ("b".into(), 0.8)]);
    }

    #[test]
    fn nachgetragenes_sagt_nichts_ueber_die_tageszeit() {
        let mut inp = input(30, vec![task("a", &[(2, Repeat::Daily)], 2..=26, 8)]);
        assert_eq!(time_of_day(&inp), Some(DayPart::Morning));
        for done in inp.tasks[0].done_at.iter_mut().take(6) {
            done.entered_later = true;
        }
        assert_eq!(time_of_day(&inp), None);
    }

    #[test]
    fn tageszeit_braucht_35_prozent_und_zaehlt_heute_nicht() {
        let spread: Vec<StatTask> =
            [8, 12, 15, 19, 23].into_iter().map(|h| task(&format!("t{h}"), &[(2, Repeat::Daily)], 2..=5, h)).collect();
        assert_eq!(time_of_day(&input(13, spread)), None);
        let afternoon = input(21, vec![task("a", &[(2, Repeat::Daily)], 2..=21, 15)]);
        assert_eq!(time_of_day(&afternoon), None);
    }

    #[test]
    fn zeitraum_beginnt_fruehestens_am_ersten_tag() {
        let mut inp = input(8, vec![]);
        inp.first_day = nov(4);
        assert_eq!(done_buckets(&inp, Bucket::Day)[0].start, nov(4));
    }

    #[test]
    fn wochenrueckblick_grenzen_und_gleichstand() {
        // erster Tag Dienstag, heute Freitag: Montag und Samstag zählen nicht
        let mut inp = input(6, vec![task("a", &[(2, Repeat::Daily)], [2, 3, 6], 10)]);
        inp.first_day = nov(3);
        let mood = |d, m, w: &str| MoodDay { day: nov(d), mood: Some(m), drive: None, word: Some(w.into()) };
        inp.moods = vec![mood(2, 5, "vorher"), mood(3, 4, "eins"), mood(4, 4, "zwei"), mood(7, 5, "später")];
        let w = week_review(&inp, nov(2));
        assert_eq!(w.done, 2);
        assert_eq!(w.moods, [None, Some(4), Some(4), None, None, None, None]);
        assert_eq!(w.good, Some(Good::Word { day: nov(4), word: "zwei".into() }));

        let act = |id: &str, d, before, after| ActivityFact { activity_id: id.into(), day: nov(d), before, after };
        inp.moods.clear();
        inp.activities =
            vec![act("x", 3, Some(1), Some(4)), act("y", 5, Some(3), Some(4)), act("z", 6, Some(4), Some(2))];
        let good = week_review(&inp, nov(2)).good;
        assert_eq!(good, Some(Good::Activity { activity_id: "x".into(), day: nov(3), before: 1, after: 4 }));
        inp.activities = vec![act("x", 3, Some(3), Some(3))];
        assert_eq!(week_review(&inp, nov(2)).good, None);
    }

    #[test]
    fn wochenrueckblick_ab_stimmung_3_und_spaetere_aktivitaet() {
        let mut inp = input(9, vec![]);
        inp.moods = vec![MoodDay { day: nov(3), mood: Some(3), drive: None, word: Some("ruhig".into()) }];
        // jeder Tag der Woche führt auf denselben Montag
        let w = week_review(&inp, nov(4));
        assert_eq!(w.good, Some(Good::Word { day: nov(3), word: "ruhig".into() }));
        assert_eq!(w, week_review(&inp, nov(2)));

        inp.moods.clear();
        let act = |id: &str, d| ActivityFact { activity_id: id.into(), day: nov(d), before: Some(2), after: Some(4) };
        inp.activities = vec![act("x", 3), act("y", 5), act("z", 5)];
        let good = week_review(&inp, nov(2)).good;
        assert_eq!(good, Some(Good::Activity { activity_id: "z".into(), day: nov(5), before: 2, after: 4 }));
    }

    #[test]
    fn angst_stichwoerter_hoechstens_drei_erste_schreibweise_bis_heute() {
        let fear = |d: u32, h: u32, trigger: &str| AnxietyFact {
            day: nov(d),
            at: local(BERLIN, &format!("{}T{h:02}:00", nov(d))),
            strength: 5,
            minutes: None,
            trigger: Some(trigger.into()),
            helped: None,
            after: None,
        };
        let mut inp = input(6, vec![]);
        inp.anxiety = vec![
            fear(6, 10, "arbeit"),
            fear(3, 9, "Arbeit"),
            fear(4, 9, "Bahn"),
            fear(4, 10, "Lärm"),
            fear(5, 9, "Hitze"),
        ];
        assert_eq!((anxiety_summary(&inp).unwrap().count, trigger_words(&inp)), (5, vec![]));
        // je drei Einträge, „Hitze“ kam zuletzt dazu und fällt weg
        inp.anxiety = (0..3).flat_map(|_| inp.anxiety.clone()).collect();
        assert_eq!(trigger_words(&inp), ["Arbeit", "Bahn", "Lärm"]);
    }

    fn trigger_words(inp: &StatsInput) -> Vec<String> {
        anxiety_summary(inp).unwrap().triggers.into_iter().map(|t| t.word).collect()
    }

    #[test]
    fn hilfe_nach_abnahme_und_nur_mit_staerke_danach() {
        let calm = |h: u32, word: &str, strength, after| AnxietyFact {
            day: nov(3),
            at: local(BERLIN, &format!("2026-11-03T{h:02}:00")),
            strength,
            minutes: None,
            trigger: None,
            helped: Some(word.into()),
            after,
        };
        let mut inp = input(6, vec![]);
        // die erste Schreibweise stammt aus dem Eintrag ohne Stärke danach
        inp.anxiety = vec![
            calm(8, "atmen", 9, None),
            calm(9, "Atmen", 5, Some(4)),
            calm(10, "Atmen", 5, Some(6)),
            calm(11, "Atmen", 5, Some(2)),
            calm(12, "Gehen", 7, Some(5)),
            calm(13, "Gehen", 7, Some(5)),
            calm(14, "Gehen", 7, Some(5)),
            calm(15, "Musik", 9, Some(0)),
            calm(16, "Musik", 9, Some(0)),
            calm(17, "Musik", 9, None),
        ];
        let sum = anxiety_summary(&inp).unwrap();
        assert!(sum.triggers.is_empty());
        let help = |word: &str, mean_drop| HelpStat { word: word.into(), count: 3, mean_drop };
        assert_eq!(sum.helped, [help("Gehen", 2.0), help("atmen", 1.0)]);

        // höchstens drei, bei gleicher Abnahme bleibt das frühere Wort vorn
        for word in ["Tee", "Lesen"] {
            inp.anxiety.extend((18..21).map(|h| calm(h, word, 6, Some(4))));
        }
        let words: Vec<_> = anxiety_summary(&inp).unwrap().helped.into_iter().map(|h| h.word).collect();
        assert_eq!(words, ["Gehen", "Tee", "Lesen"]);
    }

    #[test]
    fn mehrere_stichwoerter_je_eintrag_zaehlen_einzeln() {
        let fear = |h: u32, trigger: &str, helped: &str, after| AnxietyFact {
            day: nov(3),
            at: local(BERLIN, &format!("2026-11-03T{h:02}:00")),
            strength: 6,
            minutes: None,
            trigger: Some(trigger.into()),
            helped: Some(helped.into()),
            after: Some(after),
        };
        let mut inp = input(6, vec![]);
        inp.anxiety = vec![
            fear(8, "Bahn\nLärm", "Atmen\nMusik", 4),
            fear(9, "bahn\nBahn", "Musik", 5),
            fear(10, "Bahn", "atmen\nMusik", 3),
            // ein alter Eintrag mit Komma bleibt ein Stichwort
            fear(11, "Bahn, Lärm", "Atmen", 5),
        ];
        let sum = anxiety_summary(&inp).unwrap();
        assert_eq!((sum.count, sum.mean_strength), (4, 6.0));
        assert_eq!(sum.triggers, [TriggerStat { word: "Bahn".into(), count: 3, mean_strength: 6.0 }]);
        let help = |word: &str| HelpStat { word: word.into(), count: 3, mean_drop: 2.0 };
        assert_eq!(sum.helped, [help("Atmen"), help("Musik")]);
    }

    #[test]
    fn aktivitaeten_bis_heute_sortiert_und_nie_negativ() {
        let act = |id: &str, d, before, after| ActivityFact {
            activity_id: id.into(),
            day: nov(d),
            before: Some(before),
            after: Some(after),
        };
        let mut inp = input(6, vec![]);
        inp.activities = vec![act("y", 5, 2, 3), act("x", 3, 2, 3), act("x", 4, 2, 4), act("x", 6, 3, 4)];
        let effects = activity_effects(&inp);
        let ids: Vec<&str> = effects.iter().map(|e| e.activity_id.as_str()).collect();
        assert_eq!(ids, ["x", "y"]);
        assert_eq!((effects[0].complete, effects[0].diff), (3, Some(1.3)));

        // −0,67 und −0,04, das auf −0,0 rundet
        inp.activities = vec![act("n", 3, 3, 2), act("n", 4, 3, 2), act("n", 5, 2, 2)];
        assert_eq!(activity_effects(&inp)[0].diff, None);
        inp.activities = (0..25).map(|i| act("n", 3, 3, if i == 0 { 2 } else { 3 })).collect();
        assert_eq!(activity_effects(&inp)[0].diff, None);
    }

    #[test]
    fn bericht_hoechstens_bis_gestern() {
        let mut inp = input(6, vec![]);
        let intakes = (2..=6)
            .flat_map(|d| [480, 1200].map(|slot| (d, slot)))
            .filter(|&(d, slot)| d < 6 || slot == 480)
            .map(|(d, slot)| {
                let taken_at = local(BERLIN, &format!("{}T08:00", nov(d)));
                Intake { day: nov(d), slot_min: slot, amount: 1.0, taken_at, span: None }
            })
            .collect();
        inp.meds = vec![MedFacts {
            id: "m".into(),
            start: nov(2),
            deleted_day: None,
            slots: vec![SlotsFrom { from: nov(2), slots_min: vec![480, 1200], pieces: vec![] }],
            intakes,
            counts: vec![],
            per_intake: 1.0,
            warn_days: 7,
            restart_of: None,
            as_needed: false,
            max_in_24h: None,
        }];
        inp.meds_on = vec![OnFrom { from: nov(2), on: true }];
        let r = report(&inp, nov(6));
        let id = || "m".to_string();
        assert_eq!(r.adherence, [Adherence { med_id: id(), latest_id: id(), due: 8, taken: 8 }]);
        assert_eq!(r.days.reached, 4);
        assert_eq!(report(&inp, nov(3)).adherence[0].due, 4);
    }

    #[test]
    fn tageszeit_gleichstand_nimmt_den_frueheren_abschnitt() {
        let daily = [(2, Repeat::Daily)];
        let inp = input(13, vec![task("a", &daily, 2..=11, 8), task("b", &daily, 2..=11, 15)]);
        assert_eq!(time_of_day(&inp), Some(DayPart::Morning));
    }

    #[test]
    fn wartet_nach_anteil_dann_zahl_hoechstens_drei() {
        let daily = |start| [(start, Repeat::Daily)];
        let inp = input(
            12,
            vec![
                task("a", &daily(2), 2..=6, 10),
                task("b", &daily(2), 2..=5, 10),
                task("c", &daily(8), [], 10),
                task("d", &daily(2), [], 10),
            ],
        );
        let statuses = motivation::day_statuses(&inp.motivation());
        let order: Vec<(String, u32, u32)> =
            waits(&inp, &statuses).into_iter().map(|w| (w.task_id, w.due, w.left)).collect();
        assert_eq!(order, [("d".into(), 10, 10), ("c".into(), 4, 4), ("b".into(), 10, 6)]);
    }

    #[test]
    fn ein_jahr_bleibt_schnell() {
        let first = day("2025-12-01");
        let today = day("2026-12-08");
        let days: Vec<NaiveDate> = first.iter_days().take_while(|d| *d <= today).collect();
        let rules = [Repeat::Daily, Repeat::PerWeek(2), Repeat::EveryNDays(3), Repeat::Weekdays(0b0010101)];
        let tasks = (0..10)
            .map(|n| {
                let done: Vec<NaiveDate> = days.iter().step_by(n % 3 + 1).copied().collect();
                StatTask {
                    id: format!("t{n}"),
                    facts: TaskFacts {
                        rules: vec![RuleFrom { from_day: first, rule: rules[n % rules.len()] }],
                        start_day: first,
                        deleted_day: None,
                        done: done.iter().map(|d| DoneDay { day: *d, with_proof: false }).collect(),
                        aways: vec![],
                    },
                    done_at: done
                        .iter()
                        .map(|d| DoneAt { day: *d, at: local(BERLIN, &format!("{d}T15:00")), tz: BERLIN, entered_later: false })
                        .collect(),
                    homework: true,
                }
            })
            .collect();
        let med = MedFacts {
            id: "m".into(),
            start: first,
            deleted_day: None,
            slots: vec![SlotsFrom { from: first, slots_min: vec![8 * 60, 20 * 60], pieces: vec![] }],
            intakes: days
                .iter()
                .map(|d| Intake { day: *d, slot_min: 480, amount: 1.0, taken_at: local(BERLIN, &format!("{d}T08:00")), span: None })
                .collect(),
            counts: vec![],
            per_intake: 1.0,
            warn_days: 7,
            restart_of: None,
            as_needed: false,
            max_in_24h: None,
        };
        let input = StatsInput {
            first_day: first,
            today,
            from: first,
            tasks,
            goals: vec![],
            goal_days: vec![],
            auto: vec![],
            events: vec![],
            meds: vec![med],
            meds_on: vec![OnFrom { from: first, on: true }],
            moods: days
                .iter()
                .enumerate()
                .map(|(i, d)| MoodDay { day: *d, mood: Some((i % 5 + 1) as u8), drive: None, word: None })
                .collect(),
            sleep: days
                .iter()
                .map(|d| SleepDay { day: *d, minutes: 420, latency_min: None, rested: None })
                .collect(),
            anxiety: days
                .iter()
                .enumerate()
                .map(|(i, d)| AnxietyFact {
                    day: *d,
                    at: local(BERLIN, &format!("{d}T12:00")),
                    strength: 6,
                    minutes: None,
                    trigger: Some(format!("Ort {}", i % 20)),
                    helped: Some("Atmen".into()),
                    after: Some(4),
                })
                .collect(),
            activities: vec![],
            side_effects: days
                .iter()
                .map(|d| SideEffectFact { id: d.to_string(), med_id: "m".into(), day: *d })
                .collect(),
            dose_changes: days
                .iter()
                .step_by(30)
                .map(|d| DoseChangeFact {
                    id: d.to_string(),
                    med_id: "m".into(),
                    day: *d,
                    from_dose: "50 mg".into(),
                    from_pieces: 1.0,
                    from_plan: vec![],
                })
                .collect(),
            med_doses: vec![],
            consumption: days
                .iter()
                .flat_map(|d| {
                    [Substance::Caffeine, Substance::Alcohol, Substance::Nicotine]
                        .map(|kind| ConsumptionFact { day: *d, kind, amount: 2 })
                })
                .collect(),
            symptoms: days
                .iter()
                .flat_map(|d| {
                    [Complaint::Head, Complaint::Stomach, Complaint::Heart, Complaint::Tremor]
                        .map(|kind| SymptomFact { day: *d, kind, strength: 1 })
                })
                .collect(),
            body: days.iter().map(|d| BodyFact { day: *d, appetite: Some(3), weight_g: Some(80_000) }).collect(),
            elevated: days.iter().map(|d| ElevatedFact { day: *d, yes: false }).collect(),
            tension: days.iter().flat_map(|d| [60, 80].map(|value| TensionFact { day: *d, value })).collect(),
            diary: days
                .iter()
                .map(|d| DiaryFact {
                    day: *d,
                    values: (0..8).map(|f| (format!("f{f}"), 2)).collect(),
                    acted: vec!["f7".into()],
                })
                .collect(),
            ratings: days
                .iter()
                .flat_map(|d| {
                    [Subject::Task("t0".into()), Subject::Activity("a".into())]
                        .map(|subject| RatingFact { day: *d, subject, mastery: Some(5), pleasure: Some(5) })
                })
                .collect(),
            task_notes: days.iter().map(|d| TaskNoteFact { task_id: "t0".into(), day: *d }).collect(),
            small: vec![],
        };
        let t0 = std::time::Instant::now();
        let st = stats(&input);
        let th = therapy::therapy(&input, today);
        // grob, im Debug-Build
        assert!(t0.elapsed().as_millis() < 500, "{:?}", t0.elapsed());
        assert_eq!(th.homework[0].note_days.len(), days.len());
        assert_eq!(st.statuses.len(), days.len());
    }
}
