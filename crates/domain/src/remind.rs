use std::iter;

use chrono::{DateTime, NaiveDate, TimeDelta, Utc};
use chrono_tz::Tz;

use crate::away;
use crate::busy;
use crate::meds::{self, MedFacts, OnFrom, WAKE_SLOT};
use crate::motivation::{self, AutoFrom, DayStatus, GoalDay, GoalFrom, MotivationEvent, MotivationInput, TaskFacts};
use crate::repeat::Due;
use crate::wake::{self, Alarm};
use crate::{clock, local_day, to_utc};

/// Android erlaubt 500 geplante Alarme pro App
pub const MAX_PINGS: usize = 450;
const PER_TASK: usize = 6;
const PER_SLOT: usize = 6;
const INTAKE_N: usize = 900;
const STOCK_N: i32 = 999;
const PREP_N: usize = 880;
const FOCUS_N: i32 = 888;
const PREPS_PER_DAY: usize = 8;
const PREP_BEFORE: TimeDelta = TimeDelta::hours(2);
const FULL_DAYS: usize = 7;
const HORIZON_DAYS: usize = 31;
const GAP: TimeDelta = TimeDelta::minutes(30);
const FOLLOWUP_MIN: u16 = 19 * 60;
const EVENING_MIN: u16 = 20 * 60;
const AFTER_WAKING: TimeDelta = TimeDelta::minutes(10);
/// Ein Wecker weckt morgens, wenn er in den ersten Stunden des App-Tags klingelt.
const MORNING: TimeDelta = TimeDelta::hours(10);
/// Wecker, die so kurz nach dem ersten kommen, gehören zum selben Aufstehen.
const SAME_MORNING: TimeDelta = TimeDelta::hours(2);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Level {
    Off,
    Gentle,
    Normal,
    Persistent,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemindTask {
    pub id: String,
    pub facts: TaskFacts,
    pub level: Level,
    pub time_min: Option<u16>,
    /// „Rezept holen“, erinnert auch in der kleineren Ansicht
    pub order: bool,
}

/// Ein Termin aus schritt, nicht aus dem Gerätekalender. `id` landet in `Ping.task_ids`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PrepFact {
    pub id: String,
    pub at: DateTime<Utc>,
}

/// Eine Fokus-Sitzung. An `day` gilt die Aufgabe für den Planer als erledigt.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FocusFact {
    pub task_id: String,
    pub day: NaiveDate,
    pub ends_at: DateTime<Utc>,
}

/// Minuten zählen ab lokaler Mitternacht, `busy` sind die Termine aus dem Kalender.
#[derive(Debug, Clone, PartialEq)]
pub struct RemindInput {
    pub now_utc: DateTime<Utc>,
    pub tz: Tz,
    pub day_start_min: u16,
    pub quiet_from_min: u16,
    pub quiet_to_min: u16,
    pub first_day: NaiveDate,
    pub goals: Vec<GoalFrom>,
    pub goal_days: Vec<GoalDay>,
    pub auto: Vec<AutoFrom>,
    pub events: Vec<MotivationEvent>,
    pub reminders_on: bool,
    pub tasks: Vec<RemindTask>,
    pub busy: Vec<(DateTime<Utc>, DateTime<Utc>)>,
    pub meds: Vec<MedFacts>,
    pub meds_on: Vec<OnFrom>,
    pub preps: Vec<PrepFact>,
    /// die eingeschalteten Wecker, leer wenn der Wecker aus ist
    pub alarms: Vec<Alarm>,
    /// wann heute ein Wecker beendet wurde
    pub alarm_off: Option<DateTime<Utc>>,
    /// wann die App heute zum ersten Mal offen war
    pub opened: Option<DateTime<Utc>>,
    /// Tage der kleineren Ansicht
    pub small: Vec<NaiveDate>,
    pub focus: Option<FocusFact>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PingKind {
    Task,
    Followup,
    Evening,
    Sparse,
    Med,
    MedQuiet,
    Stock,
    Prep,
    Focus,
}

/// `id` ist (Tage seit 2026-01-01) × 1000 + n, Termine haben n ab 880, der Fokus 888, Einnahmen ab 900, der Bestandshinweis 999.
/// `count` zählt die verschiedenen Dinge im Bündel.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ping {
    pub at_utc: DateTime<Utc>,
    pub id: i32,
    pub kind: PingKind,
    pub evening: bool,
    pub task_ids: Vec<String>,
    pub count: u16,
}

struct Candidate<'a> {
    at: DateTime<Utc>,
    kind: PingKind,
    task: Option<&'a str>,
}

fn rank(kind: PingKind) -> u8 {
    match kind {
        PingKind::Med | PingKind::MedQuiet | PingKind::Prep | PingKind::Focus => 4,
        PingKind::Evening => 3,
        PingKind::Stock => 2,
        PingKind::Task => 1,
        PingKind::Followup | PingKind::Sparse => 0,
    }
}

fn open_on(facts: &TaskFacts, done: &[NaiveDate], day: NaiveDate) -> bool {
    facts.start_day <= day
        && facts.deleted_day.is_none_or(|del| del > day)
        && motivation::rule_on(&facts.rules, day)
            .is_some_and(|rule| away::due_on(rule, facts.start_day, day, done, &facts.aways) == Due::Open)
}

struct AppDay<'a> {
    input: &'a RemindInput,
    date: NaiveDate,
    end: DateTime<Utc>,
    quiet: Vec<(DateTime<Utc>, DateTime<Utc>)>,
    busy: &'a [(DateTime<Utc>, DateTime<Utc>)],
}

impl<'a> AppDay<'a> {
    fn new(input: &'a RemindInput, date: NaiveDate, busy: &'a [(DateTime<Utc>, DateTime<Utc>)]) -> Self {
        let (from, to) = (input.quiet_from_min, input.quiet_to_min);
        let quiet = if from == to {
            Vec::new()
        } else {
            // die Ruhezeit vom Vorabend kann noch in den Morgen dieses Tages reichen
            [date.pred_opt().unwrap(), date, date.succ_opt().unwrap()]
                .into_iter()
                .map(|d| {
                    let until = if to < from { d.succ_opt().unwrap() } else { d };
                    (to_utc(input.tz, d.and_time(clock(from))), to_utc(input.tz, until.and_time(clock(to))))
                })
                .collect()
        };
        let end = to_utc(input.tz, date.succ_opt().unwrap().and_time(clock(input.day_start_min)));
        AppDay { input, date, end, quiet, busy }
    }

    /// Uhrzeiten vor der Tagesgrenze liegen schon am nächsten Kalendertag.
    fn at(&self, min: u16) -> DateTime<Utc> {
        let date = if min < self.input.day_start_min { self.date.succ_opt().unwrap() } else { self.date };
        to_utc(self.input.tz, date.and_time(clock(min)))
    }

    fn wake(&self) -> DateTime<Utc> {
        self.at((self.input.quiet_to_min + 60) % (24 * 60))
    }

    /// Letzte Weckzeit am Morgen.
    fn last_ring(&self, rings: &[wake::Slot]) -> Option<DateTime<Utc>> {
        let start = self.at(self.input.day_start_min);
        let first = rings.iter().map(|r| r.at).find(|at| start <= *at && *at < start + MORNING)?;
        rings
            .iter()
            .filter(|r| first <= r.at && r.at < first + SAME_MORNING)
            .map(|r| r.at + TimeDelta::minutes(i64::from(r.count - 1) * i64::from(r.gap_min)))
            .max()
    }

    /// Wann „nach dem Aufwachen“ dran ist. Wer nachts die App öffnet und noch einen Wecker vor sich hat, schläft wieder.
    fn after_waking(&self, rings: &[wake::Slot]) -> DateTime<Utc> {
        let start = self.at(self.input.day_start_min);
        let today = |at: &DateTime<Utc>| start <= *at && *at < self.end;
        let ring = self.last_ring(rings);
        let asleep = |at: &DateTime<Utc>| self.quiet.iter().any(|(from, to)| from <= at && at < to);
        let opened = self.input.opened.filter(today).filter(|at| !asleep(at) || ring.is_none_or(|r| r <= *at));
        // das Frühere zählt, ein Wecker nach dem Mittagsschlaf fängt den Morgen nicht noch mal an
        let up = self.input.alarm_off.filter(today).into_iter().chain(opened).min().or(ring);
        up.map_or_else(|| self.wake(), |at| at + AFTER_WAKING)
    }

    /// Nach dem letzten Wecker am Morgen, auch wenn vorher schon die App offen war.
    fn after_ring(&self, rings: &[wake::Slot]) -> Option<DateTime<Utc>> {
        let start = self.at(self.input.day_start_min);
        let off = self.input.alarm_off.filter(|at| start <= *at && *at < start + MORNING);
        self.shift(self.last_ring(rings).max(off)? + AFTER_WAKING)
    }

    fn blocked(&self, at: DateTime<Utc>) -> bool {
        self.quiet.iter().chain(self.busy).any(|(from, to)| *from <= at && at < *to)
    }

    /// Rückt aus Ruhezeit und Terminen heraus, `None` wenn das erst im nächsten App-Tag geht.
    fn shift(&self, mut at: DateTime<Utc>) -> Option<DateTime<Utc>> {
        while let Some((_, until)) = self.quiet.iter().chain(self.busy).find(|(from, to)| *from <= at && at < *to) {
            at = *until;
        }
        (at < self.end).then_some(at)
    }

    fn task_times(&self, task: &RemindTask) -> Vec<(DateTime<Utc>, PingKind)> {
        let start = task.time_min.map_or_else(|| self.wake(), |min| self.at(min));
        let raw: Vec<(DateTime<Utc>, PingKind)> = match task.level {
            Level::Off => Vec::new(),
            Level::Gentle => vec![(start, PingKind::Task)],
            Level::Normal => {
                let followup = self.at(FOLLOWUP_MIN);
                iter::once((start, PingKind::Task))
                    .chain((followup > start).then_some((followup, PingKind::Followup)))
                    .collect()
            }
            Level::Persistent => {
                let next_quiet = self.quiet.iter().map(|q| q.0).filter(|from| *from > start).min();
                let until = next_quiet.map_or(self.end, |from| from.min(self.end));
                iter::successors(Some(start), |at| Some(*at + GAP))
                    .take_while(|at| *at < until)
                    .map(|at| (at, PingKind::Task))
                    .collect()
            }
        };
        let mut times: Vec<_> = raw.into_iter().filter_map(|(at, kind)| Some((self.shift(at)?, kind))).collect();
        times.sort_by_key(|&(at, kind)| (at, kind == PingKind::Followup));
        times.dedup_by_key(|(at, _)| *at);
        times.truncate(PER_TASK);
        times
    }

    /// In Ruhezeit oder Termin kommt die Einnahme einmal leise, Nachfassen fällt dort weg.
    fn intake_times(&self, slot_min: u16, full: bool) -> Vec<(usize, DateTime<Utc>, PingKind)> {
        let start = self.at(slot_min);
        if self.blocked(start) {
            return vec![(0, start, PingKind::MedQuiet)];
        }
        iter::successors(Some(start), |at| Some(*at + GAP))
            .take(if full { PER_SLOT } else { 1 })
            .take_while(|at| *at < self.end)
            .enumerate()
            .filter(|(_, at)| !self.blocked(*at))
            .map(|(k, at)| (k, at, PingKind::Med))
            .collect()
    }

    /// Vor dem Ende der Ruhezeit einmal leise. Anders als bei einer Uhrzeit geht das Nachfassen danach laut weiter.
    fn waking_times(&self, start: DateTime<Utc>, ring: Option<DateTime<Utc>>, full: bool) -> Vec<(usize, DateTime<Utc>, PingKind)> {
        let mut times: Vec<_> = iter::successors(Some(start), |at| Some(*at + GAP))
            .take_while(|at| *at < self.end)
            .map(|at| (at, if self.blocked(at) { PingKind::MedQuiet } else { PingKind::Med }))
            .filter(|&(at, kind)| at == start || kind == PingKind::Med)
            .take(PER_SLOT)
            .collect();
        if !full {
            // nur eine, dann lieber die laute
            times.sort_by_key(|&(at, kind)| (kind == PingKind::MedQuiet, at));
            times.truncate(1);
        } else if let Some(at) = ring.filter(|at| times.last().is_some_and(|(last, _)| last < at)) {
            times.truncate(PER_SLOT - 1);
            times.push((at, PingKind::Med));
        }
        times
            .into_iter()
            .enumerate()
            .map(|(k, (at, kind))| (k, at, kind))
            .collect()
    }
}

/// 2 h vorher; in der Ruhezeit eine Minute vor ihrem Beginn, ist das vorbei, an ihrem Ende.
fn prep_at(input: &RemindInput, appt: DateTime<Utc>) -> Option<DateTime<Utc>> {
    let at = appt - PREP_BEFORE;
    let day = AppDay::new(input, local_day(at, input.tz, clock(input.day_start_min)), &[]);
    let Some(&(from, until)) = day.quiet.iter().find(|(from, to)| *from <= at && at < *to) else {
        return Some(at);
    };
    let before = from - TimeDelta::minutes(1);
    if before > input.now_utc {
        Some(before)
    } else {
        (until < appt).then_some(until)
    }
}

fn bundle(cands: Vec<Candidate>) -> Vec<Ping> {
    let mut pings: Vec<Ping> = Vec::new();
    for c in cands {
        if !pings.last().is_some_and(|p| c.at < p.at_utc + GAP) {
            pings.push(Ping {
                at_utc: c.at,
                id: pings.len() as i32,
                kind: c.kind,
                evening: false,
                task_ids: Vec::new(),
                count: 0,
            });
        }
        let p = pings.last_mut().unwrap();
        if rank(c.kind) > rank(p.kind) {
            p.kind = c.kind;
        }
        match c.task {
            Some(id) if p.task_ids.iter().any(|t| t == id) => {}
            Some(id) => {
                p.task_ids.push(id.to_string());
                p.count += 1;
            }
            None => {
                p.evening |= c.kind == PingKind::Evening;
                p.count += 1;
            }
        }
        if c.kind == PingKind::Stock {
            p.id = STOCK_N;
        }
    }
    pings
}

/// Ein Fenster, in dessen 30 Minuten eine Einnahme fällt, kommt mit ihr zusammen.
fn join(windows: Vec<Ping>, mut intakes: Vec<Ping>) -> Vec<Ping> {
    let mut pings = Vec::new();
    for w in windows {
        match intakes.iter_mut().find(|p| p.kind == PingKind::Med && w.at_utc <= p.at_utc && p.at_utc < w.at_utc + GAP) {
            Some(p) => {
                p.evening |= w.evening;
                p.task_ids.extend(w.task_ids);
                p.count += w.count;
            }
            None => pings.push(w),
        }
    }
    pings.extend(intakes);
    pings.sort_by_key(|p| p.at_utc);
    pings
}

/// Alle Pings ab jetzt für 31 Tage. Künftige Tage rechnen mit dem heutigen Stand der Erledigungen.
pub fn plan(input: &RemindInput) -> Vec<Ping> {
    planned(input).into_iter().map(|(ping, _)| ping).collect()
}

/// Je Ping aus `plan`, in derselben Reihenfolge, die Mittel dahinter; leer, wenn es um keines geht.
pub fn ping_meds(input: &RemindInput) -> Vec<Vec<String>> {
    planned(input).into_iter().map(|(_, meds)| meds).collect()
}

fn planned(input: &RemindInput) -> Vec<(Ping, Vec<String>)> {
    let today = local_day(input.now_utc, input.tz, clock(input.day_start_min));
    let mot = MotivationInput {
        first_day: input.first_day,
        today,
        tasks: input.tasks.iter().map(|t| t.facts.clone()).collect(),
        goals: input.goals.clone(),
        goal_days: input.goal_days.clone(),
        auto: input.auto.clone(),
        events: input.events.clone(),
        meds: input.meds.clone(),
        meds_on: input.meds_on.clone(),
        small: input.small.clone(),
    };
    let st = motivation::standing(&mot);
    let mut done: Vec<Vec<NaiveDate>> = input.tasks.iter().map(|t| t.facts.done.iter().map(|dd| dd.day).collect()).collect();
    if let Some(f) = &input.focus
        && let Some(k) = input.tasks.iter().position(|t| t.id == f.task_id)
        && !done[k].contains(&f.day)
    {
        done[k].push(f.day);
    }
    let low: Vec<bool> =
        input.meds.iter().map(|m| meds::stock(m, input.now_utc, today).is_some_and(|s| s.low)).collect();
    let epoch = NaiveDate::from_ymd_opt(2026, 1, 1).unwrap();
    let busy = busy::busy_days(&input.busy, input.tz, input.day_start_min);
    let start = clock(input.day_start_min);
    let mut preps: Vec<(NaiveDate, DateTime<Utc>, &str)> = input
        .preps
        .iter()
        .filter_map(|p| prep_at(input, p.at).map(|at| (local_day(at, input.tz, start), at, p.id.as_str())))
        .collect();
    preps.sort();
    // eine Sekunde davor, damit ein Wecker genau zur Tagesgrenze mitzählt
    let from = to_utc(input.tz, today.and_time(start)) - TimeDelta::seconds(1);
    let rings = wake::next_slots(&input.alarms, from, input.tz, HORIZON_DAYS as u32 + 1, u32::MAX);

    let mut pings = Vec::new();
    for (k, date) in today.iter_days().take(HORIZON_DAYS).enumerate() {
        let full = k < FULL_DAYS;
        let small = input.small.contains(&date);
        let open: Vec<&RemindTask> = input
            .tasks
            .iter()
            .zip(&done)
            .filter(|(t, done)| (t.order || !small) && open_on(&t.facts, done, date))
            .map(|(t, _)| t)
            .collect();
        let due_meds: Vec<(&MedFacts, bool)> =
            input.meds.iter().zip(low.iter().copied()).filter(|(m, _)| meds::due_on(m, &input.meds_on, date)).collect();

        let spans = busy.iter().find(|b| b.day == date).map_or(&[][..], |b| &b.spans);
        let day = AppDay::new(input, date, spans);
        let mut cands = Vec::new();
        // Sparse nur für Aufgaben, der Abendhinweis auch für Medikamente
        let anything = !open.is_empty() || (full && !due_meds.is_empty());
        // Einnahmen und Bestandshinweis kommen auch ohne Erinnerungen und an stummen Tagen
        if input.reminders_on && anything && !motivation::silent(&mot, &st, date) {
            if full {
                for t in open {
                    cands.extend(day.task_times(t).into_iter().map(|(at, kind)| Candidate { at, kind, task: Some(&t.id) }));
                }
                // heute zählt, ob das Ziel schon erreicht ist, an künftigen Tagen ist noch nichts erledigt
                let focused = input.focus.as_ref().is_some_and(|f| f.day == date);
                if !small && !focused && (date > today || st.today == DayStatus::Open) {
                    let evening = day.shift(day.at(EVENING_MIN));
                    cands.extend(evening.map(|at| Candidate { at, kind: PingKind::Evening, task: None }));
                }
            } else if !small {
                cands.extend(day.shift(day.wake()).map(|at| Candidate { at, kind: PingKind::Sparse, task: None }));
            }
        }
        if full {
            for _ in due_meds.iter().filter(|(_, low)| *low) {
                cands.extend(day.shift(day.wake()).map(|at| Candidate { at, kind: PingKind::Stock, task: None }));
            }
        }
        cands.sort_by_key(|c| c.at);

        let waking = day.after_waking(&rings);
        let ring = day.after_ring(&rings);
        // die ID hängt an der Einnahmezeit, nicht daran, was sonst noch offen ist
        let mut slots: Vec<(DateTime<Utc>, &str, u16, bool)> = Vec::new();
        for (m, _) in &due_meds {
            let open = meds::open_slots(m, date, input.day_start_min);
            slots.extend(meds::slots_on(m, date).iter().map(|&s| {
                let at = if s == WAKE_SLOT { waking } else { day.at(s) };
                (at, m.id.as_str(), s, open.contains(&s))
            }));
        }
        slots.sort();
        let mut intakes: Vec<Ping> = Vec::new();
        let mut intake_at: Vec<(DateTime<Utc>, &str)> = Vec::new();
        for (i, &(_, med, slot, _)) in slots.iter().enumerate().filter(|(_, s)| s.3) {
            let times = if slot == WAKE_SLOT { day.waking_times(waking, ring, full) } else { day.intake_times(slot, full) };
            for (k, at, kind) in times {
                intake_at.push((at, med));
                match intakes.iter_mut().find(|p| p.at_utc == at) {
                    Some(p) => p.count += 1,
                    None => intakes.push(Ping {
                        at_utc: at,
                        id: (INTAKE_N + i * PER_SLOT + k) as i32,
                        kind,
                        evening: false,
                        task_ids: Vec::new(),
                        count: 1,
                    }),
                }
            }
        }
        intakes.sort_by_key(|p| p.at_utc);

        let first_id = (date - epoch).num_days() as i32 * 1000;
        let mut day_pings = join(bundle(cands), intakes);
        // Termine kommen auch an stummen Tagen und in Kalenderterminen, nie gebündelt
        let appts = preps.iter().filter(|p| p.0 == date).take(PREPS_PER_DAY);
        day_pings.extend(appts.enumerate().map(|(k, &(_, at, id))| Ping {
            at_utc: at,
            id: (PREP_N + k) as i32,
            kind: PingKind::Prep,
            evening: false,
            task_ids: vec![id.to_string()],
            count: 1,
        }));
        // selbst gestellt, darum auch in der Ruhezeit und ohne Erinnerungen
        let focus = input.focus.iter().filter(|f| local_day(f.ends_at, input.tz, start) == date);
        day_pings.extend(focus.map(|f| Ping {
            at_utc: f.ends_at,
            id: FOCUS_N,
            kind: PingKind::Focus,
            evening: false,
            task_ids: vec![f.task_id.clone()],
            count: 1,
        }));
        for p in &mut day_pings {
            p.id += first_id;
        }
        let behind = |p: &Ping| {
            let meds: Vec<&str> = match p.kind {
                PingKind::Med | PingKind::MedQuiet => {
                    intake_at.iter().filter(|(at, _)| *at == p.at_utc).map(|&(_, med)| med).collect()
                }
                PingKind::Stock => due_meds.iter().filter(|(_, low)| *low).map(|(m, _)| m.id.as_str()).collect(),
                _ => Vec::new(),
            };
            let mut ids: Vec<String> = Vec::new();
            for med in meds {
                // zwei Einnahmezeiten desselben Mittels können zusammenfallen
                if !ids.iter().any(|id| id == med) {
                    ids.push(med.to_string());
                }
            }
            ids
        };
        pings.extend(day_pings.into_iter().filter(|p| p.at_utc > input.now_utc).map(|p| {
            let meds = behind(&p);
            (p, meds)
        }));
    }
    pings.sort_by_key(|(p, _)| p.at_utc);
    // Tage liegen zeitlich hintereinander, also fallen die fernsten zuerst weg
    pings.truncate(MAX_PINGS);
    pings
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::{CaseAuto, CaseEvent, CaseGoal, CaseMed, CaseOn, CaseTask, day, local};
    use crate::meds::{Count, SlotsFrom};
    use crate::motivation::{DoneDay, RuleFrom};
    use crate::repeat::Repeat;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        name: String,
        input: CaseInput,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseInput {
        now: String,
        tz: String,
        day_start_min: u16,
        quiet_from_min: u16,
        quiet_to_min: u16,
        first_day: String,
        #[serde(default)]
        goals: Vec<CaseGoal>,
        #[serde(default)]
        auto: Vec<CaseAuto>,
        #[serde(default)]
        events: Vec<CaseEvent>,
        reminders_on: bool,
        tasks: Vec<CaseRemindTask>,
        #[serde(default)]
        busy: Vec<(String, String)>,
        #[serde(default)]
        meds: Vec<CaseMed>,
        #[serde(default)]
        meds_on: Vec<CaseOn>,
        /// (Termin-ID, Beginn lokal)
        #[serde(default)]
        preps: Vec<(String, String)>,
        /// (Uhrzeit, Anzahl, Abstand) an jedem Tag
        #[serde(default)]
        alarms: Vec<(u16, u16, u16)>,
        /// (Kalendertag, Uhrzeit) eines Extra-Weckers
        extra: Option<(String, u16)>,
        alarm_off: Option<String>,
        opened: Option<String>,
        #[serde(default)]
        small: Vec<String>,
        focus: Option<CaseFocus>,
    }

    /// Ende lokal
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseFocus {
        task_id: String,
        day: String,
        ends_at: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseRemindTask {
        id: String,
        level: String,
        time_min: Option<u16>,
        #[serde(default)]
        order: bool,
        facts: CaseTask,
    }

    impl CaseInput {
        fn to_input(&self) -> RemindInput {
            let tz: Tz = self.tz.parse().unwrap();
            RemindInput {
                now_utc: local(tz, &self.now),
                tz,
                day_start_min: self.day_start_min,
                quiet_from_min: self.quiet_from_min,
                quiet_to_min: self.quiet_to_min,
                first_day: day(&self.first_day),
                goals: self.goals.iter().map(CaseGoal::goal).collect(),
                goal_days: vec![],
                auto: self.auto.iter().map(CaseAuto::auto).collect(),
                events: self.events.iter().map(CaseEvent::event).collect(),
                reminders_on: self.reminders_on,
                tasks: self
                    .tasks
                    .iter()
                    .map(|t| RemindTask {
                        id: t.id.clone(),
                        facts: t.facts.facts(),
                        level: match t.level.as_str() {
                            "off" => Level::Off,
                            "gentle" => Level::Gentle,
                            "normal" => Level::Normal,
                            "persistent" => Level::Persistent,
                            other => panic!("unbekannte Stufe: {other}"),
                        },
                        time_min: t.time_min,
                        order: t.order,
                    })
                    .collect(),
                busy: self.busy.iter().map(|(from, to)| (local(tz, from), local(tz, to))).collect(),
                meds: self.meds.iter().map(|m| m.facts(tz)).collect(),
                meds_on: self.meds_on.iter().map(CaseOn::on).collect(),
                preps: self.preps.iter().map(|(id, at)| PrepFact { id: id.clone(), at: local(tz, at) }).collect(),
                alarms: self
                    .alarms
                    .iter()
                    .map(|&(min, count, gap)| alarm(min, count, gap))
                    .chain(self.extra.iter().map(|(only, min)| Alarm { only: Some(day(only)), ..alarm(*min, 1, 5) }))
                    .collect(),
                alarm_off: self.alarm_off.as_ref().map(|at| local(tz, at)),
                opened: self.opened.as_ref().map(|at| local(tz, at)),
                small: self.small.iter().map(|d| day(d)).collect(),
                focus: self.focus.as_ref().map(|f| FocusFact {
                    task_id: f.task_id.clone(),
                    day: day(&f.day),
                    ends_at: local(tz, &f.ends_at),
                }),
            }
        }
    }

    fn alarm(time_min: u16, count: u16, gap_min: u16) -> Alarm {
        Alarm {
            id: format!("w{time_min}"),
            target_id: "t".into(),
            time_min,
            weekdays: 127,
            escape_min: 5,
            count,
            gap_min,
            on: true,
            only: None,
        }
    }

    fn as_json(p: &Ping, tz: Tz) -> Value {
        json!({
            "at": p.at_utc.with_timezone(&tz).format("%Y-%m-%dT%H:%M").to_string(),
            "id": p.id,
            "kind": format!("{:?}", p.kind),
            "evening": p.evening,
            "count": p.count,
            "task_ids": p.task_ids,
        })
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/remind");
        let mut paths: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|ext| ext == "json"))
            .collect();
        paths.sort();
        assert_eq!(paths.len(), 45);

        let mut fails = Vec::new();
        for path in &paths {
            let file = path.file_name().unwrap().to_string_lossy();
            let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{file}: {e}"));
            let input = case.input.to_input();
            let got = Value::Array(plan(&input).iter().map(|p| as_json(p, input.tz)).collect());
            if got != case.expect {
                let lines = |pings: &Value| {
                    pings.as_array().unwrap().iter().map(|p| format!("    {p}")).collect::<Vec<_>>().join("\n")
                };
                let (have, want) = (lines(&got), lines(&case.expect));
                fails.push(format!("{file} ({})\n  bekommen:\n{have}\n  erwartet:\n{want}", case.name));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn einnahme_id_haengt_nicht_an_erledigten_aufgaben() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("fixtures/remind/25_einnahme_id_bleibt_nach_erledigen_einer_aufgabe.json");
        let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap();
        let after = case.input.to_input();
        let mut before = after.clone();
        before.tasks[0].facts.done.clear();
        let intakes = |input: &RemindInput| -> Vec<(DateTime<Utc>, i32)> {
            plan(input).iter().filter(|p| p.kind == PingKind::Med).map(|p| (p.at_utc, p.id)).collect()
        };
        assert_eq!(intakes(&before).len(), 6);
        assert_eq!(intakes(&before), intakes(&after));
        assert_ne!(plan(&before).len(), plan(&after).len());
    }

    #[test]
    fn ids_bleiben_mit_terminen_eindeutig() {
        let mut input = remind_case("21_kappung_mit_drei_einnahmezeiten");
        // neun Termine je Tag, der erste fällt mit 07:00 in die Nachtruhe und rückt auf den Vorabend
        input.preps = day("2026-12-07")
            .iter_days()
            .take(HORIZON_DAYS)
            .flat_map(|d| (9..18).map(move |h| (d, h)))
            .map(|(d, h)| PrepFact { id: format!("{d}-{h}"), at: local(input.tz, &format!("{d}T{h:02}:00")) })
            .collect();
        let pings = plan(&input);
        assert_eq!(pings.len(), MAX_PINGS);
        assert!(pings.iter().any(|p| p.kind == PingKind::Prep));
        let ids: std::collections::HashSet<i32> = pings.iter().map(|p| p.id).collect();
        assert_eq!(ids.len(), pings.len());
    }

    fn remind_case(file: &str) -> RemindInput {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join(format!("fixtures/remind/{file}.json"));
        let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap();
        case.input.to_input()
    }

    #[test]
    fn prep_am_ende_der_ruhezeit_nur_vor_dem_termin() {
        // jetzt 23:00, Termin morgen 08:00: das Ende der Nachtruhe ist schon der Beginn
        let mut input = remind_case("30_prep_vorabend_vorbei_ende_ruhezeit");
        input.preps[0].at = local(input.tz, "2026-12-08T08:00");
        assert!(plan(&input).is_empty());
    }

    #[test]
    fn hinter_jedem_ping_stehen_seine_mittel() {
        let mut input = remind_case("32_prep_stummer_tag");
        let first = day("2026-12-07");
        input.now_utc = local(input.tz, "2026-12-08T06:30");
        (input.tasks, input.preps, input.busy, input.events) = (vec![], vec![], vec![], vec![]);
        (input.quiet_from_min, input.quiet_to_min, input.day_start_min) = (22 * 60, 6 * 60, 240);
        input.meds_on = vec![OnFrom { from: first, on: true }];
        let med = |id: &str, slots_min: Vec<u16>, left: Option<f32>| MedFacts {
            id: id.into(),
            start: first,
            deleted_day: None,
            slots: vec![SlotsFrom { from: first, slots_min, pieces: vec![] }],
            intakes: vec![],
            counts: left.map(|left| Count { amount: left, counted_at: input.now_utc }).into_iter().collect(),
            per_intake: 1.0,
            warn_days: 7,
            restart_of: None,
            as_needed: false,
            max_in_24h: None,
        };
        input.meds = vec![med("a", vec![8 * 60], None), med("b", vec![8 * 60 + 30, 9 * 60], Some(2.0))];
        let got: Vec<_> = plan(&input)
            .iter()
            .zip(ping_meds(&input))
            .take(3)
            .map(|(p, meds)| (p.at_utc.with_timezone(&input.tz).format("%H:%M").to_string(), format!("{:?}", p.kind), meds.join(" ")))
            .collect();
        let want = [("07:00", "Stock", "b"), ("08:00", "Med", "a"), ("08:30", "Med", "a b")];
        let want = want.map(|(at, kind, meds)| (at.to_string(), kind.to_string(), meds.to_string()));
        assert_eq!(got, want);
        assert_eq!(plan(&input).len(), ping_meds(&input).len());
    }

    /// Ein Medikament „nach dem Aufwachen“, Ruhezeit 22:00 bis 08:00, Tagesgrenze 04:00.
    fn waking(now: &str, set: impl FnOnce(&mut RemindInput)) -> Vec<String> {
        let mut input = remind_case("32_prep_stummer_tag");
        let first = day("2026-12-07");
        input.now_utc = local(input.tz, now);
        (input.tasks, input.preps, input.busy) = (vec![], vec![], vec![]);
        (input.quiet_from_min, input.quiet_to_min, input.day_start_min) = (22 * 60, 8 * 60, 240);
        input.meds_on = vec![OnFrom { from: first, on: true }];
        input.meds = vec![MedFacts {
            id: "m".into(),
            start: first,
            deleted_day: None,
            slots: vec![SlotsFrom { from: first, slots_min: vec![WAKE_SLOT], pieces: vec![] }],
            intakes: vec![],
            counts: vec![],
            per_intake: 1.0,
            warn_days: 7,
            restart_of: None,
            as_needed: false,
            max_in_24h: None,
        }];
        set(&mut input);
        let tz = input.tz;
        plan(&input)
            .iter()
            .filter(|p| matches!(p.kind, PingKind::Med | PingKind::MedQuiet))
            .map(|p| {
                let quiet = if p.kind == PingKind::MedQuiet { " leise" } else { "" };
                format!("{}{quiet}", p.at_utc.with_timezone(&tz).format("%d %H:%M"))
            })
            .collect()
    }

    #[test]
    fn nach_dem_aufwachen_ohne_wecker_eine_stunde_nach_der_ruhezeit() {
        let pings = waking("2026-12-08T05:00", |_| {});
        assert_eq!(pings[..7], ["08 09:00", "08 09:30", "08 10:00", "08 10:30", "08 11:00", "08 11:30", "09 09:00"]);
        assert_eq!(pings.len(), 7 * 6 + 24);
    }

    #[test]
    fn nach_dem_aufwachen_mit_wecker_nach_der_letzten_weckzeit() {
        let pings = waking("2026-12-07T20:00", |i| i.alarms = vec![alarm(390, 4, 5), alarm(400, 1, 5), alarm(20 * 60, 1, 5)]);
        let next: Vec<_> = pings.iter().filter(|p| p.starts_with("08")).collect();
        // 06:30 bis 06:45, dann leise und nach der Ruhezeit laut weiter
        assert_eq!(next, ["08 06:55 leise", "08 08:25", "08 08:55", "08 09:25", "08 09:55", "08 10:25"]);
    }

    #[test]
    fn nach_dem_aufwachen_zaehlt_der_beendete_wecker() {
        let pings = waking("2026-12-08T08:20", |i| {
            i.alarms = vec![alarm(8 * 60 + 15, 4, 5)];
            i.alarm_off = Some(local(i.tz, "2026-12-08T08:16"));
            i.opened = Some(local(i.tz, "2026-12-08T04:30"));
        });
        assert_eq!(pings[..2], ["08 08:26", "08 08:56"]);
        assert!(pings.contains(&"09 08:40".to_string()));
    }

    #[test]
    fn nach_dem_aufwachen_zaehlt_die_geoeffnete_app() {
        let open = |at: &'static str| {
            move |i: &mut RemindInput| i.opened = Some(local(i.tz, at))
        };
        assert_eq!(waking("2026-12-08T08:31", open("2026-12-08T08:30"))[0], "08 08:40");
        assert_eq!(waking("2026-12-08T14:01", open("2026-12-08T14:00"))[0], "08 14:10");
        // von gestern
        assert_eq!(waking("2026-12-08T05:00", open("2026-12-08T03:50"))[0], "08 09:00");
        // nachts wach, der Wecker kommt noch
        let night = waking("2026-12-08T04:31", |i| {
            open("2026-12-08T04:30")(i);
            i.alarms = vec![alarm(10 * 60, 1, 5)];
        });
        assert_eq!(night[0], "08 10:10");
    }

    #[test]
    fn nach_dem_aufwachen_verschiebt_ein_wecker_am_tag_nichts() {
        let up = |i: &mut RemindInput| i.opened = Some(local(i.tz, "2026-12-08T08:30"));
        let nap = waking("2026-12-08T08:31", |i| {
            up(i);
            i.alarms = vec![alarm(13 * 60, 1, 5)];
        });
        assert_eq!(nap[0], "08 08:40");
        let after = waking("2026-12-08T15:01", |i| {
            up(i);
            i.alarm_off = Some(local(i.tz, "2026-12-08T15:00"));
        });
        assert!(after[0].starts_with("09"), "{after:?}");
    }

    #[test]
    fn nach_dem_aufwachen_erinnert_auch_nach_einem_spaeten_wecker() {
        let open = |i: &mut RemindInput| {
            i.quiet_to_min = 6 * 60;
            i.opened = Some(local(i.tz, "2026-12-08T06:05"));
        };
        let today = |pings: Vec<String>| pings.into_iter().filter(|p| p.starts_with("08")).collect::<Vec<_>>();
        let before = waking("2026-12-08T06:06", |i| {
            open(i);
            i.alarms = vec![alarm(10 * 60, 1, 5)];
        });
        assert_eq!(today(before), ["08 06:15", "08 06:45", "08 07:15", "08 07:45", "08 08:15", "08 10:10"]);
        let after = waking("2026-12-08T10:03", |i| {
            open(i);
            i.alarm_off = Some(local(i.tz, "2026-12-08T10:02"));
        });
        assert_eq!(today(after), ["08 10:12"]);
    }

    #[test]
    fn nach_dem_aufwachen_bleibt_nach_einer_woche_die_laute() {
        let pings = waking("2026-12-07T20:00", |i| i.alarms = vec![alarm(390, 4, 5)]);
        let late: Vec<_> = pings.iter().filter(|p| p.starts_with("18")).collect();
        assert_eq!(late, ["18 08:25"]);
    }

    #[test]
    fn nach_dem_aufwachen_genommen_ist_ruhe() {
        let pings = waking("2026-12-08T05:00", |i| {
            let taken_at = local(i.tz, "2026-12-08T04:50");
            i.meds[0].intakes = vec![crate::meds::Intake { day: day("2026-12-08"), slot_min: WAKE_SLOT, amount: 1.0, taken_at, span: None }];
        });
        assert_eq!(pings[0], "09 09:00");
    }

    #[test]
    fn prep_auch_ohne_erinnerungen() {
        let mut input = remind_case("32_prep_stummer_tag");
        input.reminders_on = false;
        let kinds: Vec<PingKind> = plan(&input).iter().map(|p| p.kind).collect();
        assert_eq!(kinds, [PingKind::Prep]);
    }

    #[test]
    fn fokus_nach_dem_abhaken_zaehlt_in_der_woche_nur_einmal() {
        let mut input = remind_case("47_fokus_aufgabe_ohne_pings_am_tag");
        input.tasks[0].facts.rules[0].rule = Repeat::PerWeek(2);
        input.tasks[0].facts.done = vec![DoneDay { day: day("2026-12-07"), with_proof: false }];
        let tomorrow = plan(&input).iter().filter(|p| p.kind == PingKind::Task).count();
        assert_eq!(tomorrow, 6);
    }

    #[test]
    fn ziel_nur_fuer_heute_spart_den_abendhinweis() {
        let berlin = chrono_tz::Europe::Berlin;
        let today = day("2026-12-07");
        let task = |id: &str, done: Vec<DoneDay>| RemindTask {
            id: id.into(),
            facts: TaskFacts {
                rules: vec![RuleFrom { from_day: today, rule: Repeat::Daily }],
                start_day: today,
                deleted_day: today.succ_opt(),
                done,
                aways: vec![],
            },
            level: Level::Off,
            time_min: None,
            order: false,
        };
        let input = RemindInput {
            now_utc: local(berlin, "2026-12-07T12:00"),
            tz: berlin,
            day_start_min: 4 * 60,
            quiet_from_min: 22 * 60,
            quiet_to_min: 8 * 60,
            first_day: today,
            goals: vec![GoalFrom { from_day: today, goal: 3 }],
            goal_days: vec![],
            auto: vec![],
            events: vec![],
            reminders_on: true,
            tasks: vec![task("a", vec![DoneDay { day: today, with_proof: false }]), task("b", vec![]), task("c", vec![])],
            busy: vec![],
            meds: vec![],
            meds_on: vec![],
            preps: vec![],
            alarms: vec![],
            alarm_off: None,
            opened: None,
            small: vec![],
            focus: None,
        };
        let evenings = |input: &RemindInput| plan(input).iter().filter(|p| p.evening).count();
        assert_eq!(evenings(&input), 1);
        assert_eq!(evenings(&RemindInput { goal_days: vec![GoalDay { day: today, goal: 1 }], ..input }), 0);
    }

    #[test]
    fn schlimmster_fall_bleibt_unter_der_kappung() {
        let berlin = chrono_tz::Europe::Berlin;
        let first = day("2026-12-07");
        // fünf hartnäckige Aufgaben füllen jedes Fenster von 08:00 bis 21:30
        let tasks = [8, 11, 14, 17, 20]
            .iter()
            .map(|h| RemindTask {
                id: format!("p{h}"),
                facts: TaskFacts {
                    rules: vec![RuleFrom { from_day: first, rule: Repeat::Daily }],
                    start_day: first,
                    deleted_day: None,
                    done: vec![],
                    aways: vec![],
                },
                level: Level::Persistent,
                time_min: Some(h * 60),
                order: false,
            })
            .collect();
        let input = RemindInput {
            now_utc: local(berlin, "2026-12-07T04:30"),
            tz: berlin,
            day_start_min: 4 * 60,
            quiet_from_min: 22 * 60,
            quiet_to_min: 8 * 60,
            first_day: first,
            goals: vec![],
            goal_days: vec![],
            auto: vec![],
            events: vec![],
            reminders_on: true,
            tasks,
            busy: vec![],
            meds: vec![],
            meds_on: vec![],
            preps: vec![],
            alarms: vec![],
            alarm_off: None,
            opened: None,
            small: vec![],
            focus: None,
        };
        let pings = plan(&input);
        assert!(pings.windows(2).all(|w| w[1].at_utc - w[0].at_utc >= GAP));

        let base = pings[0].id / 1000;
        let per_day = |k: i32| pings.iter().filter(|p| p.id / 1000 == base + k).count();
        let full = (0..7).map(per_day).max().unwrap();
        let sparse = (7..31).map(per_day).max().unwrap();
        assert_eq!(full, 28);
        assert_eq!(sparse, 1);
        assert_eq!(pings.len(), 7 * 28 + 24);

        // drei Einnahmezeiten so eng, dass höchstens eine pro Fenster aufgeht, dazu knapper Bestand
        let med = MedFacts {
            id: "m".into(),
            start: first,
            deleted_day: None,
            slots: vec![SlotsFrom {
                from: first,
                slots_min: vec![8 * 60, 8 * 60 + 10, 8 * 60 + 20],
                pieces: vec![],
            }],
            intakes: vec![],
            counts: vec![Count { amount: 3.0, counted_at: local(berlin, "2026-12-06T20:00") }],
            per_intake: 1.0,
            warn_days: 7,
            restart_of: None,
            as_needed: false,
            max_in_24h: None,
        };
        let worst = plan(&RemindInput { meds: vec![med], meds_on: vec![OnFrom { from: first, on: true }], ..input });
        assert!(worst.len() <= MAX_PINGS, "{}", worst.len());
        assert_eq!(worst.last().unwrap().id / 1000, base + 30);
    }
}
