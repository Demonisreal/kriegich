use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::ops::RangeInclusive;

use chrono::{DateTime, Days, NaiveDate, TimeDelta, Timelike, Utc};
use chrono_tz::Tz;

use crate::meds::{self, MedFacts, Plan};
use crate::stats::{
    DoseChangeFact, RatingFact, SideEffectFact, SleepWeek, StatsInput, Subject, mean, monday, sleep_weeks_over,
};
use crate::{clock, local_day, to_utc};

pub const DOSE_WINDOW_DAYS: u64 = 14;
pub const DOSE_MIN_DAYS: u32 = 4;
const DOSE_BACK_DAYS: u64 = 90;
pub const PDF_MEDS: usize = 6;
pub const PDF_DOSE: usize = 4;
pub const PDF_SLEEP_WEEKS: usize = 4;
pub const PDF_EFFECTS: usize = 8;
pub const PDF_FILLS: usize = 4;
pub const SLEEP_MAX_MIN: i64 = 16 * 60;
const NIGHT_UNTIL_MIN: u16 = 12 * 60;
const NIGHT_SPAN_MIN: u16 = 8 * 60;
pub const RATING_MIN: usize = 3;
pub const URGE_OFFER: u8 = 4;
const SESSION_AFTER_MIN: i64 = 60;

/// `mood` und `sleep_min` erst ab `DOSE_MIN_DAYS` Tagen mit Wert, `sleep_min` auf 10 Minuten gerundet.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Window {
    pub mood: Option<f32>,
    pub mood_days: u32,
    pub sleep_min: Option<u32>,
    pub sleep_days: u32,
    pub side_effects: u32,
}

/// `overlaps` sind andere Dosis-Änderungen in einem der beiden Fenster, auch von anderen Medikamenten.
#[derive(Debug, Clone, PartialEq)]
pub struct DoseWindow {
    pub change_id: String,
    pub med_id: String,
    pub day: NaiveDate,
    pub before: Window,
    pub after: Window,
    pub overlaps: Vec<String>,
}

/// Erster und letzter Tag ohne Einnahme.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MedPause {
    pub root_id: String,
    pub from: NaiveDate,
    pub to: NaiveDate,
}

/// `latest_id` ist das neueste Glied, das im Zeitraum schon begonnen hat.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PsychMed {
    pub root_id: String,
    pub latest_id: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct OldDose {
    pub dose: String,
    pub pieces: f32,
    /// nur bei verschiedenen Stückzahlen, wie in `ChainDose`
    pub plan: Plan,
    pub last_day: NaiveDate,
}

/// Dosis zum Ende des Zeitraums und jede, die in ihm abgelöst wurde, älteste zuerst. IDs wie in `PsychMed`.
#[derive(Debug, Clone, PartialEq)]
pub struct ChainDose {
    pub root_id: String,
    pub latest_id: String,
    pub dose: String,
    pub pieces: f32,
    pub plan: Plan,
    pub older: Vec<OldDose>,
}

/// Was auf die eine Seite für den Psychiater passt; `…_more` zählt den Rest.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PsychPage {
    pub meds: Vec<PsychMed>,
    pub meds_more: u32,
    /// Dosis-Änderungen und Nebenwirkungen, je die neuesten, nach Tag aufsteigend
    pub dose: Vec<String>,
    pub dose_more: u32,
    pub sleep_weeks: Vec<SleepWeek>,
    pub effects: Vec<String>,
    pub effects_more: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Substance {
    Caffeine,
    Alcohol,
    Nicotine,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Complaint {
    Head,
    Stomach,
    Heart,
    Tremor,
}

/// Summen der Woche, `None` ohne Eintrag dieser Art. `days` zählt die Tage mit Eintrag, auch mit einer 0.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ConsumptionWeek {
    pub start: NaiveDate,
    pub caffeine: Option<u32>,
    pub alcohol: Option<u32>,
    pub nicotine: Option<u32>,
    pub days: u32,
}

/// Tage je Stärke. Nur Beschwerden mit Eintrag in der Woche, auch wenn er „keine“ heißt.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SymptomWeek {
    pub start: NaiveDate,
    pub kind: Complaint,
    pub none: u32,
    pub light: u32,
    pub middle: u32,
    pub strong: u32,
}

/// `appetite` im Mittel, `weight_g` der letzte Wert der Woche.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BodyWeek {
    pub start: NaiveDate,
    pub appetite: Option<f32>,
    pub weight_g: Option<u32>,
}

/// Mittel der Nächte aus dem Schlaftagebuch, `latency_min` auf ganze Minuten.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DiaryWeek {
    pub start: NaiveDate,
    pub latency_min: Option<u32>,
    pub rested: Option<f32>,
}

/// Höchster Wert und Zahl der Einträge, nur Tage mit Eintrag.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TensionDay {
    pub day: NaiveDate,
    pub max: u8,
    pub count: u32,
}

/// Nur Felder mit Eintrag in der Woche. `mean` ist `None`, wenn es nur „gehandelt“ gibt.
#[derive(Debug, Clone, PartialEq)]
pub struct DiaryFieldWeek {
    pub start: NaiveDate,
    pub field_id: String,
    pub mean: Option<f32>,
    pub acted_days: u32,
}

/// `count` zählt Bewertungen mit mindestens einem Wert, die Mittel gibt es erst ab `RATING_MIN` Werten.
#[derive(Debug, Clone, PartialEq)]
pub struct RatingSummary {
    pub subject: Subject,
    pub count: u32,
    pub mastery: Option<f32>,
    pub pleasure: Option<f32>,
}

/// `note_days` sind Tage mit Notiz und lebender Erledigung.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HomeworkCount {
    pub task_id: String,
    pub done: u32,
    pub last_day: Option<NaiveDate>,
    pub note_days: Vec<NaiveDate>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Rated {
    Task { id: String, day: NaiveDate },
    Activity { log_id: String },
}

/// Ein noch unbewerteter Eintrag des Tags, `at` ist seine Uhrzeit.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RatingCandidate {
    pub subject: Subject,
    pub rated: Rated,
    pub at: DateTime<Utc>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Therapy {
    pub dose: Vec<DoseWindow>,
    pub pauses: Vec<MedPause>,
    pub chain_doses: Vec<ChainDose>,
    pub consumption: Vec<ConsumptionWeek>,
    pub symptoms: Vec<SymptomWeek>,
    pub body: Vec<BodyWeek>,
    pub sleep_diary: Vec<DiaryWeek>,
    pub tension: Vec<TensionDay>,
    pub ratings: Vec<RatingSummary>,
    pub homework: Vec<HomeworkCount>,
    pub diary: Vec<DiaryFieldWeek>,
    /// `None`, wenn im Zeitraum nie gefragt
    pub elevated_days: Option<u32>,
    pub psych: PsychPage,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SleepTimes {
    pub bed_at: DateTime<Utc>,
    pub up_at: DateTime<Utc>,
    pub minutes: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApptKind {
    Psychiatry,
    Therapy,
    Other,
}

/// Ab `input.from` bis einschließlich `to`.
pub fn therapy(input: &StatsInput, to: NaiveDate) -> Therapy {
    let dose = dose_windows(input, to);
    let weeks = weeks(input, to);
    let answers: Vec<bool> =
        input.elevated.iter().filter(|e| input.from <= e.day && e.day <= to).map(|e| e.yes).collect();
    Therapy {
        dose,
        pauses: pauses(input, to),
        chain_doses: chain_doses(input, to),
        consumption: consumption_weeks(input, &weeks),
        symptoms: symptom_weeks(input, &weeks),
        body: body_weeks(input, &weeks),
        sleep_diary: diary_weeks(input, &weeks),
        tension: tension_days(input, to),
        ratings: ratings(input, to),
        homework: homework(input, to),
        diary: diary_field_weeks(input, &weeks),
        elevated_days: (!answers.is_empty()).then(|| answers.iter().filter(|yes| **yes).count() as u32),
        psych: psych_page(input, to),
    }
}

/// Montag und Tage im Zeitraum, je Woche.
type Week = (NaiveDate, RangeInclusive<NaiveDate>);

fn weeks(input: &StatsInput, to: NaiveDate) -> Vec<Week> {
    input
        .span(to)
        .chunk_by(|a, b| monday(*a) == monday(*b))
        .map(|week| (monday(week[0]), week[0]..=week[week.len() - 1]))
        .collect()
}

fn consumption_weeks(input: &StatsInput, weeks: &[Week]) -> Vec<ConsumptionWeek> {
    weeks
        .iter()
        .map(|(start, week)| {
            let facts: Vec<_> = input.consumption.iter().filter(|c| week.contains(&c.day)).collect();
            let sum = |kind| facts.iter().filter(|c| c.kind == kind).map(|c| c.amount).reduce(|a, b| a + b);
            ConsumptionWeek {
                start: *start,
                caffeine: sum(Substance::Caffeine),
                alcohol: sum(Substance::Alcohol),
                nicotine: sum(Substance::Nicotine),
                days: facts.iter().map(|c| c.day).collect::<HashSet<_>>().len() as u32,
            }
        })
        .collect()
}

fn symptom_weeks(input: &StatsInput, weeks: &[Week]) -> Vec<SymptomWeek> {
    let mut rows = Vec::new();
    for (start, week) in weeks {
        for kind in [Complaint::Head, Complaint::Stomach, Complaint::Heart, Complaint::Tremor] {
            let days = |strength| {
                let of_kind = input.symptoms.iter().filter(|s| s.kind == kind && week.contains(&s.day));
                of_kind.filter(|s| s.strength == strength).count() as u32
            };
            let (none, light, middle, strong) = (days(0), days(1), days(2), days(3));
            if none + light + middle + strong > 0 {
                rows.push(SymptomWeek { start: *start, kind, none, light, middle, strong });
            }
        }
    }
    rows
}

fn body_weeks(input: &StatsInput, weeks: &[Week]) -> Vec<BodyWeek> {
    weeks
        .iter()
        .map(|(start, week)| {
            let facts = || input.body.iter().filter(|b| week.contains(&b.day));
            BodyWeek {
                start: *start,
                appetite: mean(facts().filter_map(|b| b.appetite).map(u32::from)).map(|a| a as f32),
                weight_g: facts().filter(|b| b.weight_g.is_some()).max_by_key(|b| b.day).and_then(|b| b.weight_g),
            }
        })
        .collect()
}

fn diary_weeks(input: &StatsInput, weeks: &[Week]) -> Vec<DiaryWeek> {
    weeks
        .iter()
        .map(|(start, week)| {
            let nights = || input.sleep.iter().filter(|s| week.contains(&s.day));
            DiaryWeek {
                start: *start,
                latency_min: mean(nights().filter_map(|s| s.latency_min)).map(|m| m.round() as u32),
                rested: mean(nights().filter_map(|s| s.rested).map(u32::from)).map(|r| r as f32),
            }
        })
        .collect()
}

fn tension_days(input: &StatsInput, to: NaiveDate) -> Vec<TensionDay> {
    let mut days: BTreeMap<NaiveDate, (u8, u32)> = BTreeMap::new();
    for t in input.tension.iter().filter(|t| input.from <= t.day && t.day <= to) {
        let (max, count) = days.entry(t.day).or_default();
        *max = t.value.max(*max);
        *count += 1;
    }
    days.into_iter().map(|(day, (max, count))| TensionDay { day, max, count }).collect()
}

/// Tagebuchkarte je Woche, die Felder nach ID.
fn diary_field_weeks(input: &StatsInput, weeks: &[Week]) -> Vec<DiaryFieldWeek> {
    let mut rows = Vec::new();
    for (start, week) in weeks {
        let mut fields: BTreeMap<&str, (Vec<u8>, u32)> = BTreeMap::new();
        for card in input.diary.iter().filter(|c| week.contains(&c.day)) {
            for (id, strength) in &card.values {
                fields.entry(id).or_default().0.push(*strength);
            }
            for id in &card.acted {
                fields.entry(id).or_default().1 += 1;
            }
        }
        rows.extend(fields.into_iter().map(|(id, (strengths, acted_days))| DiaryFieldWeek {
            start: *start,
            field_id: id.to_string(),
            mean: mean(strengths.into_iter().map(u32::from)).map(|m| m as f32),
            acted_days,
        }));
    }
    rows
}

fn rated(r: &RatingFact) -> bool {
    r.mastery.or(r.pleasure).is_some()
}

/// Je Hausaufgabe und Aktivität in der Reihenfolge der ersten Bewertung, bei Hausaufgaben nur an Tagen mit lebender Erledigung.
fn ratings(input: &StatsInput, to: NaiveDate) -> Vec<RatingSummary> {
    let homework = input.tasks.iter().filter(|t| t.homework);
    let done: HashSet<(&str, NaiveDate)> =
        homework.flat_map(|t| t.done_at.iter().map(|d| (t.id.as_str(), d.day))).collect();
    let mut rows: Vec<&RatingFact> = input
        .ratings
        .iter()
        .filter(|r| rated(r) && input.from <= r.day && r.day <= to)
        .filter(|r| match &r.subject {
            Subject::Task(id) => done.contains(&(id.as_str(), r.day)),
            Subject::Activity(_) => true,
        })
        .collect();
    rows.sort_by_key(|r| r.day);

    let mut groups: Vec<(&Subject, Vec<&RatingFact>)> = Vec::new();
    for r in rows {
        match groups.iter_mut().find(|(subject, _)| **subject == r.subject) {
            Some((_, own)) => own.push(r),
            None => groups.push((&r.subject, vec![r])),
        }
    }
    let avg = |points: Vec<u8>| {
        let enough = points.len() >= RATING_MIN;
        mean(points.into_iter().map(u32::from)).filter(|_| enough).map(|m| m as f32)
    };
    groups
        .into_iter()
        .map(|(subject, own)| RatingSummary {
            subject: subject.clone(),
            count: own.len() as u32,
            mastery: avg(own.iter().filter_map(|r| r.mastery).collect()),
            pleasure: avg(own.iter().filter_map(|r| r.pleasure).collect()),
        })
        .collect()
}

/// Jede Hausaufgabe, auch ohne Erledigung im Zeitraum.
fn homework(input: &StatsInput, to: NaiveDate) -> Vec<HomeworkCount> {
    input
        .tasks
        .iter()
        .filter(|t| t.homework)
        .map(|t| {
            let days: BTreeSet<NaiveDate> =
                t.done_at.iter().map(|d| d.day).filter(|d| input.from <= *d && *d <= to).collect();
            let notes: BTreeSet<NaiveDate> =
                input.task_notes.iter().filter(|n| n.task_id == t.id).map(|n| n.day).collect();
            HomeworkCount {
                task_id: t.id.clone(),
                done: days.len() as u32,
                last_day: days.last().copied(),
                note_days: notes.intersection(&days).copied().collect(),
            }
        })
        .collect()
}

/// Von der vorigen Stunde (ausgeschlossen) bis zur vorbereiteten, höchstens heute, ohne vorige 14 Tage.
pub fn homework_span(
    prev_session: Option<NaiveDate>,
    session: NaiveDate,
    today: NaiveDate,
) -> (NaiveDate, NaiveDate) {
    let last = session.min(today);
    (prev_session.map_or(last - Days::new(13), |prev| prev + Days::new(1)), last)
}

/// Am seltensten bewertet, dann Aktivität vor Aufgabe, dann der früheste.
pub fn rating_pick(ratings: &[RatingFact], candidates: &[RatingCandidate]) -> Option<RatingCandidate> {
    candidates
        .iter()
        .min_by_key(|c| {
            let count = ratings.iter().filter(|r| rated(r) && r.subject == c.subject).count();
            (count, matches!(c.subject, Subject::Task(_)), c.at)
        })
        .cloned()
}

/// Ab der Schwelle.
pub fn skill_band(value: u8, threshold: u8) -> bool {
    value >= threshold
}

/// Drang-Felder, unter denen „Magst du deine Skills ansehen oder jemanden anrufen?“ steht.
pub fn diary_offer(values: &[(String, u8)], urges: &[String], acted: &[String]) -> Vec<String> {
    let strong = |id: &String| values.iter().any(|(field, strength)| field == id && *strength >= URGE_OFFER);
    urges.iter().filter(|id| strong(id) || acted.contains(id)).cloned().collect()
}

/// „Wie war die Stunde?“: ab 60 Minuten nach Beginn bis zur Tagesgrenze.
pub fn session_row_due(now: DateTime<Utc>, at: DateTime<Utc>, tz: Tz, day_start_min: u16) -> bool {
    let start = clock(day_start_min);
    now - at >= TimeDelta::minutes(SESSION_AFTER_MIN) && local_day(now, tz, start) == local_day(at, tz, start)
}

/// Uhrzeiten in Minuten ab 0:00, aufgestanden an `day`. Liegt „ins Bett“ später als „aufgestanden“, war es am Vortag.
pub fn sleep_minutes(
    day: NaiveDate,
    bed_min: u16,
    up_min: u16,
    tz: Tz,
    latency_min: u32,
    awake_min: u32,
) -> Option<SleepTimes> {
    if bed_min == up_min {
        return None;
    }
    let bed_day = if bed_min > up_min { day.pred_opt().unwrap() } else { day };
    let bed_at = to_utc(tz, bed_day.and_time(clock(bed_min)));
    let up_at = to_utc(tz, day.and_time(clock(up_min)));
    let in_bed = (up_at - bed_at).num_minutes();
    if in_bed > SLEEP_MAX_MIN {
        return None;
    }
    let minutes = u32::try_from(in_bed - i64::from(latency_min) - i64::from(awake_min)).ok()?;
    Some(SleepTimes { bed_at, up_at, minutes })
}

/// „Wie war die Nacht?“: von der Tagesgrenze bis 12:00, liegt sie ab 12:00, acht Stunden lang.
pub fn night_row_due(now: DateTime<Utc>, tz: Tz, day_start_min: u16) -> bool {
    let local = now.with_timezone(&tz);
    let since = (local.hour() as u16 * 60 + local.minute() as u16 + 24 * 60 - day_start_min) % (24 * 60);
    since < if day_start_min < NIGHT_UNTIL_MIN { NIGHT_UNTIL_MIN - day_start_min } else { NIGHT_SPAN_MIN }
}

/// Vorauswahl der Termin-Art nach dem Titel.
pub fn appt_kind(title: &str) -> ApptKind {
    let title = title.to_lowercase();
    // ganze Wörter, sonst wäre auch „Physiotherapie“ eine Stunde
    let mut words = title.split(|c: char| !c.is_alphanumeric());
    if title.contains("psychiat") {
        ApptKind::Psychiatry
    } else if title.contains("psychotherap") || words.any(|w| matches!(w, "therapie" | "therapeut" | "therapeutin")) {
        ApptKind::Therapy
    } else {
        ApptKind::Other
    }
}

fn window(input: &StatsInput, chain: &[&str], from: NaiveDate, to: NaiveDate) -> Window {
    let within = |d: NaiveDate| from <= d && d <= to;
    let moods: Vec<u32> = input.moods.iter().filter(|m| within(m.day)).filter_map(|m| m.mood).map(u32::from).collect();
    let nights: Vec<u32> = input.sleep.iter().filter(|s| within(s.day)).map(|s| s.minutes).collect();
    let (mood_days, sleep_days) = (moods.len() as u32, nights.len() as u32);
    Window {
        mood: mean(moods.into_iter()).filter(|_| mood_days >= DOSE_MIN_DAYS).map(|m| m as f32),
        mood_days,
        sleep_min: mean(nights.into_iter())
            .filter(|_| sleep_days >= DOSE_MIN_DAYS)
            .map(|m| (m / 10.0).round() as u32 * 10),
        sleep_days,
        side_effects: input
            .side_effects
            .iter()
            .filter(|e| within(e.day) && chain.contains(&e.med_id.as_str()))
            .count() as u32,
    }
}

/// Vorher und nachher je `DOSE_WINDOW_DAYS`. Das Vorher-Fenster darf vor `input.from` beginnen.
fn dose_windows(input: &StatsInput, to: NaiveDate) -> Vec<DoseWindow> {
    let end = to.min(input.today.pred_opt().unwrap());
    // auch eine Nebenwirkung an einem Glied, das nie lief, gehört zur Kette
    let chains = meds::all_chains(&input.meds);
    let mut changes: Vec<_> = input.dose_changes.iter().collect();
    changes.sort_by_key(|c| (c.day, &c.id));
    changes
        .iter()
        .filter(|c| input.from <= c.day && c.day <= to)
        .map(|c| {
            let chain: Vec<&str> = chains
                .iter()
                .find(|chain| chain.iter().any(|m| m.id == c.med_id))
                .map_or(vec![&c.med_id], |chain| chain.iter().map(|m| m.id.as_str()).collect());
            let first = c.day - Days::new(DOSE_WINDOW_DAYS);
            let eve = c.day.pred_opt().unwrap();
            let last = end.min(eve + Days::new(DOSE_WINDOW_DAYS));
            DoseWindow {
                change_id: c.id.clone(),
                med_id: c.med_id.clone(),
                day: c.day,
                before: window(input, &chain, first, eve),
                after: window(input, &chain, c.day, last),
                overlaps: changes
                    .iter()
                    .filter(|o| o.id != c.id && first <= o.day && o.day <= last)
                    .map(|o| o.id.clone())
                    .collect(),
            }
        })
        .collect()
}

/// Pausen, die den Zeitraum berühren, ungekürzt.
fn pauses(input: &StatsInput, to: NaiveDate) -> Vec<MedPause> {
    let mut pauses: Vec<MedPause> = Vec::new();
    for chain in meds::chains(&input.meds) {
        for pair in chain.windows(2) {
            let Some(from) = meds::last_day(pair[0]).and_then(|d| d.succ_opt()) else { continue };
            let last = pair[1].start.pred_opt().unwrap();
            if from <= last {
                pauses.push(MedPause { root_id: chain[0].id.clone(), from, to: last });
            }
        }
    }
    pauses.retain(|p| p.from <= to && input.from <= p.to);
    pauses
}

/// Endet der Zeitraum gestern, zählt heute mit.
pub(crate) fn with_today(input: &StatsInput, to: NaiveDate) -> NaiveDate {
    if to >= input.today.pred_opt().unwrap() { input.today } else { to }
}

struct Step {
    start: NaiveDate,
    last: Option<NaiveDate>,
    dose: String,
    pieces: f32,
    plan: Plan,
}

fn same_dose(a: &Step, b: &Step) -> bool {
    a.dose == b.dose
        && match (&a.plan[..], &b.plan[..]) {
            ([], []) => a.pieces == b.pieces,
            // Tagesgrenze 0 wie in `meds::done_on`
            (a, b) => !a.is_empty() && !b.is_empty() && meds::same_pieces(a, b, 0),
        }
}

fn chain_doses(input: &StatsInput, to: NaiveDate) -> Vec<ChainDose> {
    let end = with_today(input, to);
    meds::chains(&input.meds)
        .iter()
        .filter_map(|chain| {
            let latest = chain.iter().rfind(|m| m.start <= end)?;
            let mut steps: Vec<Step> = Vec::new();
            for m in chain.iter().filter(|m| m.start <= end) {
                for step in dose_steps(input, m, end) {
                    match steps.last_mut() {
                        // mit derselben Dosis wieder aufgenommen ist kein Wechsel
                        Some(s) if same_dose(s, &step) => {
                            s.last = step.last;
                            s.plan = step.plan;
                        }
                        _ => steps.push(step),
                    }
                }
            }
            let older = steps
                .windows(2)
                .filter(|pair| input.from <= pair[1].start)
                .map(|pair| OldDose {
                    dose: pair[0].dose.clone(),
                    pieces: pair[0].pieces,
                    plan: pair[0].plan.clone(),
                    last_day: pair[0].last.unwrap_or(pair[1].start.pred_opt().unwrap()),
                })
                .collect();
            let now = steps.pop()?;
            Some(ChainDose {
                root_id: chain[0].id.clone(),
                latest_id: latest.id.clone(),
                dose: now.dose,
                pieces: now.pieces,
                plan: now.plan,
                older,
            })
        })
        .collect()
}

/// Jede Dosis eines Glieds bis `end`. Was erst nach seinem letzten Tag gelten sollte, galt nie.
fn dose_steps(input: &StatsInput, med: &MedFacts, end: NaiveDate) -> Vec<Step> {
    let last = meds::last_day(med);
    let mut changes: Vec<&DoseChangeFact> =
        input.dose_changes.iter().filter(|c| c.med_id == med.id && c.day > med.start).collect();
    changes.sort_by_key(|c| (c.day, &c.id));
    let applied = changes.iter().take_while(|c| c.day <= end && last.is_none_or(|l| c.day <= l)).count();
    let today = input.med_doses.iter().find(|d| d.med_id == med.id).map_or("", |d| &d.dose);
    (0..=applied)
        .map(|i| {
            let (dose, pieces, plan) = match changes.get(i) {
                Some(c) => (&c.from_dose[..], c.from_pieces, c.from_plan.clone()),
                None => (today, med.per_intake, meds::own_plan(med, last.map_or(end, |l| l.min(end)))),
            };
            let each = meds::single(&plan);
            Step {
                start: if i == 0 { med.start } else { changes[i - 1].day },
                last: if i < applied { changes[i].day.pred_opt() } else { last },
                dose: dose.to_string(),
                pieces: each.unwrap_or(pieces),
                plan: if each.is_some() { vec![] } else { plan },
            }
        })
        .collect()
}

/// Die letzten `keep` und die Zahl der übrigen.
fn newest<T>(mut rows: Vec<T>, keep: usize) -> (Vec<T>, u32) {
    let more = rows.len().saturating_sub(keep);
    (rows.split_off(more), more as u32)
}

fn psych_page(input: &StatsInput, to: NaiveDate) -> PsychPage {
    let yesterday = input.today.pred_opt().unwrap();
    let end = with_today(input, to);
    let within = |d: NaiveDate| input.from <= d && d <= end;

    // vor dem Zeitraum abgesetzt oder erst danach begonnen gehört nicht zur Medikation
    let mut chains = meds::chains(&input.meds);
    chains.retain(|chain| {
        chain[0].start <= end && chain[chain.len() - 1].deleted_day.is_none_or(|del| input.from <= del)
    });
    let latest = |chain: &[&MedFacts]| chain.iter().rposition(|m| m.start <= end).unwrap_or(0);
    chains.sort_by_key(|chain| {
        let stopped = chain[latest(chain)].deleted_day.is_some_and(|del| del <= end);
        let taken = chain.iter().any(|m| m.intakes.iter().any(|t| within(t.day)));
        (stopped, !taken, &chain[0].id)
    });
    let meds_more = chains.len().saturating_sub(PDF_MEDS) as u32;

    // am Absetztag geändert und nicht mehr genommen: die neue Dosis galt nie
    let took_effect = |c: &DoseChangeFact| {
        let med = input.meds.iter().find(|m| m.id == c.med_id);
        med.and_then(meds::last_day).is_none_or(|last| c.day <= last)
    };
    let mut changes: Vec<&DoseChangeFact> =
        input.dose_changes.iter().filter(|c| within(c.day) && took_effect(c)).collect();
    changes.sort_by_key(|c| (c.day, &c.id));
    let (changes, dose_more) = newest(changes, PDF_DOSE);
    let mut effects: Vec<&SideEffectFact> = input.side_effects.iter().filter(|e| within(e.day)).collect();
    effects.sort_by_key(|e| (e.day, &e.id));
    let (effects, effects_more) = newest(effects, PDF_EFFECTS);
    PsychPage {
        meds: chains
            .iter()
            .take(PDF_MEDS)
            .map(|chain| PsychMed { root_id: chain[0].id.clone(), latest_id: chain[latest(chain)].id.clone() })
            .collect(),
        meds_more,
        dose: changes.into_iter().map(|c| c.id.clone()).collect(),
        dose_more,
        sleep_weeks: newest(sleep_weeks_over(input, &input.span(to.min(yesterday))), PDF_SLEEP_WEEKS).0,
        effects: effects.into_iter().map(|e| e.id.clone()).collect(),
        effects_more,
    }
}

/// Erster und letzter wählbarer Tag. `moving` heißt „Tag ändern“: `prev` ist belegt, 90 Tage zurück gilt nicht.
pub fn dose_day_bounds(
    start: NaiveDate,
    today: NaiveDate,
    prev: Option<NaiveDate>,
    next: Option<NaiveDate>,
    moving: bool,
) -> (NaiveDate, NaiveDate) {
    let day_two = start.succ_opt().unwrap();
    let first = if moving {
        prev.map_or(day_two, |p| day_two.max(p.succ_opt().unwrap()))
    } else {
        day_two.max(today - Days::new(DOSE_BACK_DAYS)).max(prev.unwrap_or(day_two))
    };
    (first, next.map_or(today, |n| today.min(n.pred_opt().unwrap())))
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Map, Value, json};

    use super::*;
    use crate::meds::SlotsFrom;
    use crate::motivation::tests::{day, local};
    use crate::stats::tests::{CaseInput, close};
    use crate::stats::{Adherence, MedDose, stats};

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        input: CaseInput,
        to: String,
        expect: Map<String, Value>,
    }

    fn window_json(w: &Window) -> Value {
        json!({
            "mood": w.mood,
            "mood_days": w.mood_days,
            "sleep_min": w.sleep_min,
            "sleep_days": w.sleep_days,
            "side_effects": w.side_effects,
        })
    }

    fn as_json(t: &Therapy) -> Value {
        json!({
            "dose": t
                .dose
                .iter()
                .map(|c| json!({
                    "change_id": c.change_id, "med_id": c.med_id, "day": c.day.to_string(),
                    "before": window_json(&c.before), "after": window_json(&c.after), "overlaps": c.overlaps,
                }))
                .collect::<Vec<_>>(),
            "pauses": t
                .pauses
                .iter()
                .map(|p| json!({ "root_id": p.root_id, "from": p.from.to_string(), "to": p.to.to_string() }))
                .collect::<Vec<_>>(),
            "consumption": t
                .consumption
                .iter()
                .map(|w| json!({
                    "start": w.start.to_string(), "caffeine": w.caffeine, "alcohol": w.alcohol, "nicotine": w.nicotine,
                    "days": w.days,
                }))
                .collect::<Vec<_>>(),
            "symptoms": t
                .symptoms
                .iter()
                .map(|w| json!({
                    "start": w.start.to_string(), "kind": format!("{:?}", w.kind), "none": w.none, "light": w.light,
                    "middle": w.middle, "strong": w.strong,
                }))
                .collect::<Vec<_>>(),
            "body": t
                .body
                .iter()
                .map(|w| json!({ "start": w.start.to_string(), "appetite": w.appetite, "weight_g": w.weight_g }))
                .collect::<Vec<_>>(),
            "sleep_diary": t
                .sleep_diary
                .iter()
                .map(|w| json!({ "start": w.start.to_string(), "latency_min": w.latency_min, "rested": w.rested }))
                .collect::<Vec<_>>(),
            "tension": t
                .tension
                .iter()
                .map(|d| json!({ "day": d.day.to_string(), "max": d.max, "count": d.count }))
                .collect::<Vec<_>>(),
            "ratings": t
                .ratings
                .iter()
                .map(|r| {
                    let (key, id) = match &r.subject {
                        Subject::Task(id) => ("task_id", id),
                        Subject::Activity(id) => ("activity_id", id),
                    };
                    json!({ key: id, "count": r.count, "mastery": r.mastery, "pleasure": r.pleasure })
                })
                .collect::<Vec<_>>(),
            "homework": t
                .homework
                .iter()
                .map(|h| json!({
                    "task_id": h.task_id, "done": h.done, "last_day": h.last_day.map(|d| d.to_string()),
                    "note_days": h.note_days.iter().map(|d| d.to_string()).collect::<Vec<_>>(),
                }))
                .collect::<Vec<_>>(),
            "diary": t
                .diary
                .iter()
                .map(|w| json!({
                    "start": w.start.to_string(), "field_id": w.field_id, "mean": w.mean, "acted_days": w.acted_days,
                }))
                .collect::<Vec<_>>(),
            "elevated_days": t.elevated_days,
            "psych": {
                "meds": t
                    .psych
                    .meds
                    .iter()
                    .map(|m| json!({ "root_id": m.root_id, "latest_id": m.latest_id }))
                    .collect::<Vec<_>>(),
                "meds_more": t.psych.meds_more,
                "dose": t.psych.dose,
                "dose_more": t.psych.dose_more,
                "sleep_weeks": t
                    .psych
                    .sleep_weeks
                    .iter()
                    .map(|w| json!({ "start": w.start.to_string(), "minutes": w.minutes, "days": w.days }))
                    .collect::<Vec<_>>(),
                "effects": t.psych.effects,
                "effects_more": t.psych.effects_more,
            },
        })
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/therapy");
        let mut paths: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|ext| ext == "json"))
            .collect();
        paths.sort();
        assert_eq!(paths.len(), 22);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let input = case.input.to_input();
            let mut got = as_json(&therapy(&input, day(&case.to)));
            got["adherence"] = stats(&input)
                .adherence
                .iter()
                .map(|a| json!({ "med_id": a.med_id, "latest_id": a.latest_id, "due": a.due, "taken": a.taken }))
                .collect();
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
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join(format!("fixtures/therapy/{name}.json"));
        let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap();
        case.input.to_input()
    }

    #[test]
    fn wieder_aufgenommen_am_selben_tag_ist_keine_pause() {
        let mut inp = fixture("05_kette_mit_pause");
        let restart = inp.meds[1].start;
        inp.meds[0].deleted_day = Some(restart);
        assert_eq!(therapy(&inp, inp.today).pauses, []);
        inp.meds[0].deleted_day = restart.pred_opt();
        let eve = restart.pred_opt().unwrap();
        assert_eq!(therapy(&inp, inp.today).pauses, [MedPause { root_id: "q1".into(), from: eve, to: eve }]);
    }

    /// q2 bis vor `stopped` genommen und dann abgesetzt, ab `restarted` als q3 wieder aufgenommen
    fn three_links(stopped: &str, restarted: &str) -> StatsInput {
        let mut inp = fixture("05_kette_mit_pause");
        let mut q3 = inp.meds[1].clone();
        q3.id = "q3".into();
        q3.restart_of = Some("q2".into());
        q3.start = day(restarted);
        inp.meds[1].deleted_day = Some(day(stopped));
        inp.meds[1].intakes.retain(|t| t.day < day(stopped));
        inp.meds.push(q3);
        inp
    }

    fn pause(from: &str, to: &str) -> MedPause {
        MedPause { root_id: "q1".into(), from: day(from), to: day(to) }
    }

    #[test]
    fn kette_mit_drei_gliedern() {
        // q1 8 von 9, q2 3 von 3, q3 1 von 1
        let inp = three_links("2026-11-24", "2026-11-25");
        let chain = Adherence { med_id: "q1".into(), latest_id: "q3".into(), due: 13, taken: 12 };
        assert_eq!(stats(&inp).adherence, [chain]);
        assert_eq!(
            therapy(&inp, inp.today).pauses,
            [pause("2026-11-11", "2026-11-20"), pause("2026-11-24", "2026-11-24")]
        );
    }

    #[test]
    fn tag_mit_einnahme_gehoert_zu_keiner_pause() {
        // q2 am 21. genommen und wieder abgesetzt
        let mut inp = three_links("2026-11-21", "2026-11-24");
        inp.meds[1].intakes = vec![inp.meds[2].intakes[0]];
        let (first, second) = (pause("2026-11-11", "2026-11-20"), pause("2026-11-22", "2026-11-23"));
        assert_eq!(therapy(&inp, inp.today).pauses, [first.clone(), second.clone()]);
        assert_eq!(therapy(&inp, day("2026-11-12")).pauses, [first]);
        inp.from = day("2026-11-21");
        assert_eq!(therapy(&inp, inp.today).pauses, [second]);

        // q1 noch am Absetztag genommen
        let mut inp = fixture("05_kette_mit_pause");
        let mut morning = inp.meds[0].intakes[0];
        morning.day = day("2026-11-11");
        inp.meds[0].intakes.push(morning);
        assert_eq!(therapy(&inp, inp.today).pauses, [pause("2026-11-12", "2026-11-20")]);
        inp.meds[1].start = day("2026-11-12");
        assert!(therapy(&inp, inp.today).pauses.is_empty());
    }

    /// Dosis und Stückzahl je Glied der Kette q1, q2, …
    fn dosed(mut inp: StatsInput, doses: &[(&str, f32)]) -> StatsInput {
        inp.dose_changes.clear();
        inp.med_doses.clear();
        for (m, (dose, pieces)) in inp.meds.iter_mut().zip(doses) {
            m.per_intake = *pieces;
            inp.med_doses.push(MedDose { med_id: m.id.clone(), dose: dose.to_string() });
        }
        inp
    }

    fn raised(med_id: &str, d: &str, from: &str) -> DoseChangeFact {
        DoseChangeFact {
            id: d.into(),
            med_id: med_id.into(),
            day: day(d),
            from_dose: from.into(),
            from_pieces: 1.0,
            from_plan: vec![],
        }
    }

    /// Dosis am Ende, davor je Dosis, Stück und letzter Tag
    fn doses_to(inp: &StatsInput, to: &str) -> (String, Vec<(String, f32, String)>) {
        let [chain] = &therapy(inp, day(to)).chain_doses[..] else { panic!("genau eine Kette") };
        let older = chain.older.iter().map(|o| (o.dose.clone(), o.pieces, o.last_day.to_string())).collect();
        (chain.dose.clone(), older)
    }

    fn told(now: &str, older: &[(&str, f32, &str)]) -> (String, Vec<(String, f32, String)>) {
        (now.into(), older.iter().map(|(dose, n, last)| (dose.to_string(), *n, last.to_string())).collect())
    }

    #[test]
    fn frueher_geltende_dosen_ueber_drei_glieder() {
        let three = || three_links("2026-11-24", "2026-11-25");
        let inp = dosed(three(), &[("25 mg", 1.0), ("50 mg", 1.0), ("25 mg", 1.0)]);
        let both = [("25 mg", 1.0, "2026-11-10"), ("50 mg", 1.0, "2026-11-23")];
        assert_eq!(doses_to(&inp, "2026-11-26"), told("25 mg", &both));
        // dieselbe Dosis noch einmal ist kein Wechsel, eine andere Stückzahl schon
        let inp = dosed(three(), &[("25 mg", 1.0), ("50 mg", 1.0), ("50 mg", 1.0)]);
        assert_eq!(doses_to(&inp, "2026-11-26"), told("50 mg", &both[..1]));
        let inp = dosed(three(), &[("25 mg", 1.0), ("25 mg", 1.0), ("25 mg", 2.0)]);
        assert_eq!(doses_to(&inp, "2026-11-26"), told("25 mg", &[("25 mg", 1.0, "2026-11-23")]));
    }

    #[test]
    fn nur_im_zeitraum_abgeloeste_dosen() {
        let mut inp = dosed(three_links("2026-11-24", "2026-11-25"), &[("25 mg", 1.0), ("50 mg", 1.0), ("75 mg", 1.0)]);
        // zu diesem Ende gab es das dritte Glied noch nicht
        assert_eq!(doses_to(&inp, "2026-11-24"), told("50 mg", &[("25 mg", 1.0, "2026-11-10")]));
        assert_eq!(therapy(&inp, day("2026-11-24")).chain_doses[0].latest_id, "q2");
        assert_eq!(doses_to(&inp, "2026-11-20"), told("25 mg", &[]));
        inp.from = day("2026-11-21");
        assert_eq!(doses_to(&inp, "2026-11-26").1.len(), 2);
        inp.from = day("2026-11-22");
        assert_eq!(doses_to(&inp, "2026-11-26"), told("75 mg", &[("50 mg", 1.0, "2026-11-23")]));
        inp.from = day("2026-11-01");
        assert!(therapy(&inp, day("2026-11-01")).chain_doses.is_empty());
    }

    #[test]
    fn dosis_aenderung_ohne_wiederaufnahme() {
        let mut inp = fixture("05_kette_mit_pause");
        inp.meds.remove(0);
        inp.meds[0].restart_of = None;
        let mut inp = dosed(inp, &[("100 mg", 1.0)]);
        inp.dose_changes = vec![raised("q2", "2026-11-26", "75 mg"), raised("q2", "2026-11-24", "50 mg")];
        let first = ("50 mg", 1.0, "2026-11-23");
        // endet der Zeitraum gestern, zählt die Änderung von heute mit
        assert_eq!(doses_to(&inp, "2026-11-25"), told("100 mg", &[first, ("75 mg", 1.0, "2026-11-25")]));
        assert_eq!(doses_to(&inp, "2026-11-24"), told("75 mg", &[first]));
        assert_eq!(doses_to(&inp, "2026-11-23"), told("50 mg", &[]));
    }

    #[test]
    fn dosis_mit_verschiedenen_stueckzahlen() {
        let split = vec![1.0, 2.0];
        let row = |from: &str, slots_min: &[u16], pieces: &[f32]| SlotsFrom {
            from: day(from),
            slots_min: slots_min.to_vec(),
            pieces: pieces.to_vec(),
        };
        let now = |inp: &StatsInput, to: &str| {
            let [chain] = &therapy(inp, day(to)).chain_doses[..] else { panic!("genau eine Kette") };
            let older: Vec<_> = chain.older.iter().map(|o| (o.pieces, o.plan.clone())).collect();
            (chain.pieces, chain.plan.clone(), older)
        };
        let mut inp = dosed(fixture("05_kette_mit_pause"), &[("50 mg", 1.0), ("50 mg", 1.0)]);
        inp.meds[0].slots = vec![row("2026-11-01", &[480, 1200], &split)];
        // mit denselben Zahlen wieder aufgenommen und abends verschoben ist kein Wechsel
        inp.meds[1].slots = vec![row("2026-11-21", &[480, 1260], &split)];
        assert_eq!(now(&inp, "2026-11-26"), (1.0, vec![(480, 1.0), (1260, 2.0)], vec![]));
        inp.meds[1].slots = vec![row("2026-11-21", &[480, 1200], &[2.0, 1.0])];
        let plan = vec![(480, 1.0), (1200, 2.0)];
        assert_eq!(now(&inp, "2026-11-26").2, [(1.0, plan.clone())]);
        // aufgeteilt am 24., davor überall 1
        inp.meds[1].slots = vec![row("2026-11-21", &[480, 1200], &[]), row("2026-11-24", &[480, 1200], &split)];
        inp.meds[0].slots[0].pieces.clear();
        let from_plan = vec![(480, 1.0), (1200, 1.0)];
        inp.dose_changes = vec![DoseChangeFact { from_plan, ..raised("q2", "2026-11-24", "50 mg") }];
        assert_eq!(now(&inp, "2026-11-26"), (1.0, plan, vec![(1.0, vec![])]));
        assert_eq!(now(&inp, "2026-11-23"), (1.0, vec![], vec![]));
        // eine Restzahl aus einer gestrichenen Zeit steht wie eine einheitliche da
        inp.dose_changes.clear();
        inp.meds[0].slots[0].pieces = vec![2.0, 2.0];
        inp.meds[1].slots = vec![row("2026-11-21", &[1200], &[2.0])];
        assert_eq!(now(&inp, "2026-11-26"), (2.0, vec![], vec![]));
    }

    #[test]
    fn dosis_aenderung_am_absetztag() {
        let mut inp = dosed(fixture("05_kette_mit_pause"), &[("50 mg", 1.0), ("50 mg", 1.0)]);
        inp.dose_changes = vec![raised("q1", "2026-11-11", "25 mg")];
        assert_eq!(doses_to(&inp, "2026-11-26"), told("50 mg", &[("25 mg", 1.0, "2026-11-10")]));
        assert!(therapy(&inp, inp.today).psych.dose.is_empty());
        // an dem Tag noch genommen, also galt die neue Dosis
        let mut morning = inp.meds[0].intakes[0];
        morning.day = day("2026-11-11");
        inp.meds[0].intakes.push(morning);
        assert_eq!(therapy(&inp, inp.today).psych.dose.len(), 1);
        assert_eq!(doses_to(&inp, "2026-11-26"), told("50 mg", &[("25 mg", 1.0, "2026-11-10")]));
        inp.med_doses[1].dose = "75 mg".into();
        let both = [("25 mg", 1.0, "2026-11-10"), ("50 mg", 1.0, "2026-11-11")];
        assert_eq!(doses_to(&inp, "2026-11-26"), told("75 mg", &both));
    }

    #[test]
    fn pause_ausserhalb_des_zeitraums_fehlt() {
        // Pause vom 2026-11-11 bis 2026-11-20
        let mut inp = fixture("05_kette_mit_pause");
        assert!(therapy(&inp, day("2026-11-10")).pauses.is_empty());
        assert_eq!(therapy(&inp, day("2026-11-11")).pauses.len(), 1);
        inp.from = day("2026-11-20");
        assert_eq!(therapy(&inp, inp.today).pauses.len(), 1);
        inp.from = day("2026-11-21");
        assert!(therapy(&inp, inp.today).pauses.is_empty());
    }

    #[test]
    fn ueberlappung_nur_innerhalb_der_fenster() {
        let mut inp = fixture("01_dosis_vollstaendige_fenster");
        inp.today = day("2027-01-31");
        let change = |id: &str, d: &str| DoseChangeFact { id: id.into(), ..raised("n", d, "50 mg") };
        inp.dose_changes = vec![
            change("a", "2026-12-01"),
            change("b", "2026-12-02"),
            change("c", "2026-12-16"),
            change("d", "2026-12-29"),
            change("e", "2026-12-30"),
        ];
        let dose = therapy(&inp, inp.today).dose;
        assert_eq!(dose[2].overlaps, ["b", "d"]);
        // endet der Zeitraum vorher, fehlt die spätere
        assert_eq!(therapy(&inp, day("2026-12-28")).dose[2].overlaps, ["b"]);
    }

    #[test]
    fn fenster_nach_tag_sortiert_und_nur_bis_to() {
        let mut inp = fixture("01_dosis_vollstaendige_fenster");
        let change = |id: &str, d: &str| DoseChangeFact { id: id.into(), ..raised("m", d, "50 mg") };
        inp.dose_changes = vec![
            change("d", "2026-12-02"),
            change("c", "2026-12-01"),
            change("b", "2026-11-20"),
            change("a", "2026-12-01"),
        ];
        let ids = |to: &str| therapy(&inp, day(to)).dose.into_iter().map(|c| c.change_id).collect::<Vec<_>>();
        assert_eq!(ids("2026-12-02"), ["b", "a", "c", "d"]);
        assert_eq!(ids("2026-12-01"), ["b", "a", "c"]);
        assert_eq!(therapy(&inp, day("2026-12-02")).dose[0].overlaps, ["a", "c", "d"]);
    }

    #[test]
    fn schlafmittel_haengt_nicht_an_den_stimmungen() {
        let mut inp = fixture("01_dosis_vollstaendige_fenster");
        inp.sleep.retain(|s| s.day != day("2026-11-20"));
        let before = therapy(&inp, inp.today).dose[0].before;
        assert_eq!((before.mood, before.mood_days), (Some(3.0), 4));
        assert_eq!((before.sleep_min, before.sleep_days), (None, 3));
    }

    #[test]
    fn aenderung_von_heute_hat_noch_kein_nachher() {
        let mut inp = fixture("02_dosis_zu_wenige_tage_nachher");
        inp.dose_changes[0].day = inp.today;
        let dose = therapy(&inp, inp.today).dose;
        assert_eq!((dose[0].before.mood_days, dose[0].after.mood_days, dose[0].after.side_effects), (7, 0, 0));
    }

    /// Wurzel und Glied je Kette
    fn psych_meds(inp: &StatsInput, to: NaiveDate) -> Vec<(String, String)> {
        therapy(inp, to).psych.meds.into_iter().map(|m| (m.root_id, m.latest_id)).collect()
    }

    fn links(want: &[(&str, &str)]) -> Vec<(String, String)> {
        want.iter().map(|(root, latest)| (root.to_string(), latest.to_string())).collect()
    }

    #[test]
    fn psychiater_seite_je_kette_und_nur_im_zeitraum() {
        // q1 bis 2026-11-10 genommen und am 11. abgesetzt, q2 ab dem 21.
        let mut inp = fixture("05_kette_mit_pause");
        let mut other = inp.meds[0].clone();
        other.id = "a".into();
        other.deleted_day = None;
        other.intakes.clear();
        inp.meds.push(other);
        // ohne Einnahme hinten, obwohl die ID vorn liegt
        assert_eq!(psych_meds(&inp, inp.today), links(&[("q1", "q2"), ("a", "a")]));
        // in der Pause ist q1 abgesetzt und steht hinter der laufenden Kette
        inp.from = day("2026-11-12");
        assert_eq!(psych_meds(&inp, day("2026-11-19")), links(&[("a", "a"), ("q1", "q1")]));
        inp.meds.truncate(1);
        inp.from = day("2026-11-11");
        assert_eq!(psych_meds(&inp, inp.today), links(&[("q1", "q1")]));
        inp.from = day("2026-11-12");
        assert!(psych_meds(&inp, inp.today).is_empty());
        inp.meds[0].deleted_day = None;
        inp.meds[0].start = day("2026-11-20");
        assert!(psych_meds(&inp, day("2026-11-19")).is_empty());
        assert_eq!(psych_meds(&inp, day("2026-11-20")), links(&[("q1", "q1")]));
    }

    #[test]
    fn am_starttag_abgesetzt_und_nie_genommen_fehlt() {
        let mut inp = fixture("05_kette_mit_pause");
        let mut wrong = inp.meds[0].clone();
        wrong.id = "w".into();
        wrong.start = day("2026-11-15");
        wrong.deleted_day = Some(wrong.start);
        let taken = std::mem::take(&mut wrong.intakes);
        inp.meds.push(wrong);
        assert_eq!(psych_meds(&inp, inp.today), links(&[("q1", "q2")]));
        inp.meds[2].intakes = taken;
        assert_eq!(psych_meds(&inp, inp.today).len(), 2);

        // ein falsches Glied nimmt die Kette nicht mit
        inp.meds.truncate(2);
        let q = inp.meds.clone();
        for (i, left) in [("q2", "q2"), ("q1", "q1")].into_iter().enumerate() {
            inp.meds = q.clone();
            inp.meds[i].deleted_day = Some(inp.meds[i].start);
            inp.meds[i].intakes.clear();
            assert_eq!(psych_meds(&inp, inp.today), links(&[left]));
        }
    }

    #[test]
    fn aus_versehen_wieder_aufgenommen_aendert_nichts() {
        // q1 bis 2026-11-10 genommen und am 11. abgesetzt, am 21. ein Fehltipp
        let mut inp = fixture("05_kette_mit_pause");
        inp.meds[1].deleted_day = Some(inp.meds[1].start);
        inp.meds[1].intakes.clear();
        let mut without = inp.clone();
        without.meds.truncate(1);
        assert_eq!(stats(&inp).adherence, stats(&without).adherence);
        assert_eq!(stats(&inp).adherence[0].latest_id, "q1");
        assert!(therapy(&inp, inp.today).pauses.is_empty());
        inp.from = day("2026-11-12");
        assert!(psych_meds(&inp, inp.today).is_empty());

        // danach richtig wieder aufgenommen: eine Pause, das falsche Glied fehlt in der Kette
        let mut inp = three_links("2026-11-21", "2026-11-24");
        assert_eq!(therapy(&inp, inp.today).pauses, [pause("2026-11-11", "2026-11-23")]);
        // eine Nebenwirkung, die am falschen Glied hängt, zählt trotzdem im Fenster
        inp.dose_changes = vec![raised("q3", "2026-11-25", "25 mg")];
        inp.side_effects = vec![SideEffectFact { id: "e".into(), med_id: "q2".into(), day: day("2026-11-21") }];
        assert_eq!(therapy(&inp, inp.today).dose[0].before.side_effects, 1);
    }

    #[test]
    fn psychiater_seite_bis_gestern_nimmt_heute_mit() {
        // Nebenwirkungen gestern und heute
        let mut inp = fixture("02_dosis_zu_wenige_tage_nachher");
        inp.dose_changes[0].day = inp.today;
        let mut new = inp.meds[0].clone();
        new.id = "n".into();
        new.start = inp.today;
        inp.meds.push(new);
        let yesterday = inp.today.pred_opt().unwrap();
        for to in [inp.today, yesterday] {
            let psych = therapy(&inp, to).psych;
            assert_eq!(psych_meds(&inp, to), links(&[("m", "m"), ("n", "n")]));
            assert_eq!((psych.dose, psych.effects), (vec!["c".to_string()], vec!["e1".to_string(), "e2".to_string()]));
            assert_eq!(psych.sleep_weeks.iter().map(|w| w.days).sum::<u32>(), 7);
        }
        assert!(therapy(&inp, yesterday).dose.is_empty());

        let before = yesterday.pred_opt().unwrap();
        let psych = therapy(&inp, before).psych;
        assert_eq!(psych_meds(&inp, before), links(&[("m", "m")]));
        assert_eq!((psych.dose.len(), psych.effects.len()), (0, 0));
        assert_eq!(psych.sleep_weeks.iter().map(|w| w.days).sum::<u32>(), 6);
    }

    #[test]
    fn ganzer_zeitraum_pausiert_und_heute_wieder_aufgenommen() {
        let mut inp = fixture("05_kette_mit_pause");
        inp.from = day("2026-11-13");
        inp.meds[1].start = inp.today;
        inp.meds[1].intakes.clear();
        let yesterday = inp.today.pred_opt().unwrap();
        assert_eq!(psych_meds(&inp, yesterday), links(&[("q1", "q2")]));
        assert_eq!(psych_meds(&inp, yesterday.pred_opt().unwrap()), links(&[("q1", "q1")]));
    }

    #[test]
    fn laufende_ketten_vor_abgesetzten() {
        // die vier ältesten bis 2026-11-20 genommen, die laufenden ohne Einnahme
        let mut inp = fixture("05_kette_mit_pause");
        let q1 = inp.meds[0].clone();
        inp.meds = (1..=8)
            .map(|i| {
                let mut m = q1.clone();
                m.id = format!("m{i}");
                m.deleted_day = (i <= 4).then(|| day("2026-11-21"));
                if i > 4 {
                    m.intakes.clear();
                }
                m
            })
            .collect();
        let psych = therapy(&inp, inp.today).psych;
        let roots: Vec<&str> = psych.meds.iter().map(|m| m.root_id.as_str()).collect();
        assert_eq!((roots, psych.meds_more), (vec!["m5", "m6", "m7", "m8", "m1", "m2"], 2));

        // am Tag vor dem Absetzen laufen alle, dann zählen die Einnahmen
        let psych = therapy(&inp, day("2026-11-20")).psych;
        let roots: Vec<&str> = psych.meds.iter().map(|m| m.root_id.as_str()).collect();
        assert_eq!(roots, ["m1", "m2", "m3", "m4", "m5", "m6"]);
        assert_eq!(therapy(&inp, day("2026-11-21")).psych.meds[0].root_id, "m5");
    }

    #[test]
    fn einnahmen_nur_im_zweiten_glied_zaehlen_fuer_die_kette() {
        let mut inp = fixture("05_kette_mit_pause");
        inp.meds[0].intakes.clear();
        let mut other = inp.meds[0].clone();
        other.id = "a".into();
        other.deleted_day = None;
        inp.meds.push(other);
        assert_eq!(psych_meds(&inp, inp.today), links(&[("q1", "q2"), ("a", "a")]));
        inp.meds[1].intakes.clear();
        assert_eq!(psych_meds(&inp, inp.today), links(&[("a", "a"), ("q1", "q2")]));
    }

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    /// Uhrzeiten als (Stunde, Minute), in Berlin
    fn night(d: &str, bed: (u16, u16), up: (u16, u16), latency: u32, awake: u32) -> Option<SleepTimes> {
        sleep_minutes(day(d), bed.0 * 60 + bed.1, up.0 * 60 + up.1, BERLIN, latency, awake)
    }

    #[test]
    fn schlafdauer_ins_bett_am_vortag() {
        let want = SleepTimes {
            bed_at: local(BERLIN, "2026-12-08T23:15"),
            up_at: local(BERLIN, "2026-12-09T07:00"),
            minutes: 415,
        };
        assert_eq!(night("2026-12-09", (23, 15), (7, 0), 30, 20), Some(want));
    }

    #[test]
    fn schlafdauer_nach_mitternacht_ins_bett() {
        let times = night("2026-12-09", (1, 0), (8, 0), 0, 0).unwrap();
        assert_eq!((times.bed_at, times.minutes), (local(BERLIN, "2026-12-09T01:00"), 420));
    }

    #[test]
    fn schlafdauer_passt_nicht_zusammen() {
        assert_eq!(night("2026-12-09", (16, 0), (8, 0), 0, 0).unwrap().minutes, 960);
        assert_eq!(night("2026-12-09", (15, 59), (8, 0), 0, 0), None);
        // 07:00 bis 08:00 mit 40 und 20 Minuten wach
        assert_eq!(night("2026-12-09", (7, 0), (8, 0), 40, 20).unwrap().minutes, 0);
        assert_eq!(night("2026-12-09", (7, 0), (8, 0), 40, 21), None);
    }

    #[test]
    fn schlafdauer_bei_gleichen_uhrzeiten() {
        assert_eq!(night("2026-12-09", (7, 0), (7, 0), 0, 0), None);
        assert_eq!(night("2026-12-09", (7, 0), (7, 1), 0, 0).unwrap().minutes, 1);
    }

    #[test]
    fn schlafdauer_bei_der_zeitumstellung() {
        assert_eq!(night("2026-10-25", (23, 15), (7, 0), 30, 20).unwrap().minutes, 475);
        // im März fehlt die Stunde
        assert_eq!(night("2026-03-29", (23, 15), (7, 0), 30, 20).unwrap().minutes, 355);
    }

    #[test]
    fn nacht_zeile_von_der_tagesgrenze_bis_mittag() {
        let due = |hhmm: &str, start: u16| night_row_due(local(BERLIN, &format!("2026-12-09T{hhmm}")), BERLIN, start);
        for (hhmm, want) in [("03:59", false), ("04:00", true), ("11:59", true), ("12:00", false), ("23:00", false)] {
            assert_eq!(due(hhmm, 4 * 60), want, "{hhmm}");
        }
        for (hhmm, want) in [("04:29", false), ("04:30", true), ("11:59", true), ("12:00", false)] {
            assert_eq!(due(hhmm, 4 * 60 + 30), want, "{hhmm}");
        }
        for (hhmm, want) in [("11:29", false), ("11:30", true), ("11:59", true), ("12:00", false)] {
            assert_eq!(due(hhmm, 11 * 60 + 30), want, "{hhmm}");
        }
        for (hhmm, want) in [("12:59", false), ("13:00", true), ("20:59", true), ("21:00", false)] {
            assert_eq!(due(hhmm, 13 * 60), want, "{hhmm}");
        }
        // ab 20:00 acht Stunden, also über Mitternacht
        for (hhmm, want) in [("19:59", false), ("20:00", true), ("03:59", true), ("04:00", false)] {
            assert_eq!(due(hhmm, 20 * 60), want, "{hhmm}");
        }
        assert!(due("00:00", 0));
        assert!(due("12:00", 12 * 60));
    }

    #[test]
    fn aufgedreht_nie_gefragt_ist_nicht_null() {
        let mut inp = fixture("12_aufgedreht_nur_im_zeitraum");
        inp.elevated.retain(|e| !e.yes);
        assert_eq!(therapy(&inp, day("2026-11-21")).elevated_days, Some(0));
        // die einzige Antwort liegt vor dem Zeitraum
        inp.elevated[0].day = inp.from.pred_opt().unwrap();
        assert_eq!(therapy(&inp, day("2026-11-21")).elevated_days, None);
    }

    #[test]
    fn stunden_zeile_ab_60_minuten_bis_zur_tagesgrenze() {
        let due = |now: &str, at: &str| session_row_due(local(BERLIN, now), local(BERLIN, at), BERLIN, 4 * 60);
        for (now, want) in [
            ("2026-12-09T13:00", false),
            ("2026-12-09T14:59", false),
            ("2026-12-09T15:00", true),
            ("2026-12-10T03:59", true),
            ("2026-12-10T04:00", false),
            ("2026-12-10T15:00", false),
        ] {
            assert_eq!(due(now, "2026-12-09T14:00"), want, "{now}");
        }
    }

    #[test]
    fn hausaufgaben_seit_der_vorigen_stunde() {
        let (prev, today) = (day("2026-12-02"), day("2026-12-09"));
        assert_eq!(homework_span(Some(prev), day("2026-12-16"), today), (day("2026-12-03"), today));
        assert_eq!(homework_span(Some(prev), day("2026-12-08"), today), (day("2026-12-03"), day("2026-12-08")));
        assert_eq!(homework_span(None, today, today), (day("2026-11-26"), today));
        assert_eq!(homework_span(None, day("2026-12-30"), today), (day("2026-11-26"), today));
        assert_eq!(homework_span(None, day("2026-12-08"), today), (day("2026-11-25"), day("2026-12-08")));
        // vorige Stunde heute: leer, der Anfang liegt nach dem Ende
        assert_eq!(homework_span(Some(today), day("2026-12-16"), today), (day("2026-12-10"), today));
    }

    #[test]
    fn bewertung_fuer_den_am_seltensten_bewerteten() {
        let (task, activity) = (|id: &str| Subject::Task(id.into()), |id: &str| Subject::Activity(id.into()));
        let of = |subject: Subject, at: &str| RatingCandidate {
            rated: match &subject {
                Subject::Task(id) => Rated::Task { id: id.clone(), day: day("2026-12-09") },
                Subject::Activity(id) => Rated::Activity { log_id: format!("log-{id}") },
            },
            subject,
            at: local(BERLIN, &format!("2026-12-09T{at}")),
        };
        let rating = |subject, mastery| RatingFact { day: day("2026-12-01"), subject, mastery, pleasure: None };
        let all = [of(task("x"), "08:00"), of(activity("x"), "12:00"), of(activity("y"), "10:00")];
        let pick = |ratings: &[RatingFact]| rating_pick(ratings, &all).unwrap();

        assert_eq!(pick(&[]), all[2]);
        assert_eq!(pick(&[rating(activity("y"), Some(0))]), all[1]);
        assert_eq!(pick(&[rating(activity("y"), Some(5)), rating(activity("x"), Some(5))]), all[0]);
        let often = [task("x"), task("x"), activity("x"), activity("x"), activity("y")].map(|s| rating(s, Some(5)));
        assert_eq!(pick(&often), all[2]);
        // eine Zeile ohne Werte ist keine Bewertung
        assert_eq!(pick(&[rating(activity("y"), None)]), all[2]);
        assert_eq!(rating_pick(&[], &[]), None);
    }

    #[test]
    fn mittel_je_skala_erst_ab_drei_werten() {
        let mut inp = fixture("14_bewertungen_mit_mittel");
        inp.ratings.retain(|r| matches!(r.subject, Subject::Activity(_)));
        inp.ratings[0].pleasure = None;
        let t = therapy(&inp, inp.today);
        assert_eq!((t.ratings[0].count, t.ratings[0].pleasure), (3, None));
        assert!(t.ratings[0].mastery.is_some());
        inp.ratings[0].mastery = None;
        assert_eq!(therapy(&inp, inp.today).ratings[0].count, 2);
    }

    #[test]
    fn skills_ab_der_schwelle() {
        assert!(!skill_band(69, 70));
        assert!(skill_band(70, 70));
        assert!(skill_band(80, 70));
        assert!(skill_band(100, 100));
    }

    #[test]
    fn hilfe_anbieten_bei_hohem_drang_oder_gehandelt() {
        let ids = |list: &[&str]| list.iter().map(|id| id.to_string()).collect::<Vec<_>>();
        let urges = ids(&["harm", "suicidal", "substances"]);
        let offer = |values: &[(&str, u8)], acted: &[&str]| {
            let values: Vec<_> = values.iter().map(|(id, n)| (id.to_string(), *n)).collect();
            diary_offer(&values, &urges, &ids(acted))
        };
        assert!(offer(&[("harm", 3)], &[]).is_empty());
        assert_eq!(offer(&[("harm", 4)], &[]), ["harm"]);
        assert_eq!(offer(&[("harm", 5)], &[]), ["harm"]);
        assert_eq!(offer(&[("harm", 0)], &["harm"]), ["harm"]);
        // auch ohne eingetragenen Wert
        assert_eq!(offer(&[], &["harm"]), ["harm"]);
        assert!(offer(&[("sadness", 5)], &["sadness"]).is_empty());
        assert_eq!(offer(&[("suicidal", 4), ("harm", 4), ("substances", 2)], &[]), ["harm", "suicidal"]);
    }

    #[test]
    fn termin_art_nach_titel() {
        use ApptKind::*;
        for (title, kind) in [
            ("Dr. Meier Psychiatrie", Psychiatry),
            ("PSYCHIATER", Psychiatry),
            ("Psychiatrie und Psychotherapie", Psychiatry),
            ("Therapie bei Frau Kranz", Therapy),
            ("therapie", Therapy),
            ("Frau Kranz (Therapeut)", Therapy),
            ("Termin Therapeutin", Therapy),
            ("Psychotherapeutin", Therapy),
            ("Physiotherapie", Other),
            ("Ergotherapie", Other),
            ("Zahnarzt", Other),
            ("", Other),
        ] {
            assert_eq!(appt_kind(title), kind, "{title}");
        }
    }

    #[test]
    fn grenzen_der_datumswahl() {
        let today = day("2026-12-21");
        let old = day("2026-01-01");
        // 90 Tage zurück
        assert_eq!(dose_day_bounds(old, today, None, None, false), (day("2026-09-22"), today));
        assert_eq!(dose_day_bounds(day("2026-12-01"), today, None, None, false), (day("2026-12-02"), today));
        let prev = Some(day("2026-12-10"));
        assert_eq!(dose_day_bounds(old, today, prev, None, false), (day("2026-12-10"), today));
        assert_eq!(dose_day_bounds(old, today, prev, None, true), (day("2026-12-11"), today));
        let next = Some(day("2026-12-15"));
        assert_eq!(dose_day_bounds(old, today, prev, next, true), (day("2026-12-11"), day("2026-12-14")));
    }

    #[test]
    fn verschieben_auch_nach_mehr_als_90_tagen() {
        let (start, today) = (day("2026-01-01"), day("2026-12-21"));
        // Änderung vom 2026-06-10, erst als einzige, dann zwischen zwei ebenso alten
        assert_eq!(dose_day_bounds(start, today, None, None, true), (day("2026-01-02"), today));
        let (prev, next) = (Some(day("2026-06-01")), Some(day("2026-06-20")));
        assert_eq!(dose_day_bounds(start, today, prev, next, true), (day("2026-06-02"), day("2026-06-19")));
        assert_eq!(dose_day_bounds(start, today, None, next, true), (day("2026-01-02"), day("2026-06-19")));
    }
}
