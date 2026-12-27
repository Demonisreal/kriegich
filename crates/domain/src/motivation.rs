use std::mem;

use chrono::{Datelike, Days, IsoWeek, NaiveDate, Weekday};

use crate::away::{self, Away};
use crate::meds::{self, MedFacts, OnFrom};
use crate::repeat::{Due, Repeat};

pub const POINTS_PER_TOKEN: u8 = 10;
pub const STREAK_BONUS_EVERY: u32 = 7;
pub const STOCK_MAX: u8 = 5;
pub const RESCUE_WINDOW_DAYS: usize = 2;
pub const FREE_PAUSES_PER_WEEK: u8 = 1;
pub const MILESTONES: [u32; 3] = [30, 100, 365];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DoneDay {
    pub day: NaiveDate,
    pub with_proof: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RuleFrom {
    pub from_day: NaiveDate,
    pub rule: Repeat,
}

/// `rules` beginnt bei `start_day`, ab `deleted_day` (lokaler Tag des Löschens) ist die Aufgabe nicht mehr fällig.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TaskFacts {
    pub rules: Vec<RuleFrom>,
    pub start_day: NaiveDate,
    pub deleted_day: Option<NaiveDate>,
    pub done: Vec<DoneDay>,
    pub aways: Vec<Away>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct GoalFrom {
    pub from_day: NaiveDate,
    pub goal: u32,
}

/// Ziel nur für genau diesen Tag, etwa „Voller Tag“. Die Ziel-Historie bleibt davon unberührt.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct GoalDay {
    pub day: NaiveDate,
    pub goal: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AutoFrom {
    pub from_day: NaiveDate,
    pub enabled: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EventKind {
    Rescue,
    /// Token, sonst die freie Pause
    Rest,
    /// nur die freie Pause, nie ein Token
    Pause,
    /// „Heute geht nichts“ ohne Token und Pause, macht den Tag nur stumm
    Quiet,
}

/// `seq` ist die Reihenfolge nach (created_at, id), stornierte Ereignisse fehlen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MotivationEvent {
    pub kind: EventKind,
    pub for_day: NaiveDate,
    pub on_day: NaiveDate,
    pub seq: u32,
}

/// Medikamente zählen wie tägliche Aufgaben, aber nur an Tagen, an denen `meds_on` an war.
#[derive(Debug, Clone, PartialEq)]
pub struct MotivationInput {
    pub first_day: NaiveDate,
    pub today: NaiveDate,
    pub tasks: Vec<TaskFacts>,
    pub goals: Vec<GoalFrom>,
    pub goal_days: Vec<GoalDay>,
    pub auto: Vec<AutoFrom>,
    pub events: Vec<MotivationEvent>,
    pub meds: Vec<MedFacts>,
    pub meds_on: Vec<OnFrom>,
    /// Tage der kleineren Ansicht, auch der Tag des Beendens
    pub small: Vec<NaiveDate>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DayStatus {
    Free,
    Reached,
    Rest,
    Pause,
    Rescued,
    Missed,
    Open,
}

/// `until` ist der letzte lokale Tag, an dem `day` noch gerettet werden kann.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rescuable {
    pub day: NaiveDate,
    pub until: NaiveDate,
}

/// Woran es liegt, dass gerade kein Token aus Punkten kommt
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NextToken {
    Points,
    /// heute gab es schon eins, das nächste kommt morgen früh
    Tomorrow,
    StockFull,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Standing {
    pub streak: u32,
    pub total: u32,
    pub tokens: u8,
    pub points: u8,
    pub next_token: NextToken,
    /// wirksames Ziel min(goal, max(due, k)), an freien Tagen 0
    pub goal_today: u32,
    pub done_today: u32,
    pub today: DayStatus,
    pub yesterday: Option<DayStatus>,
    pub rescuable: Vec<Rescuable>,
    pub pause_free: bool,
    pub pause_free_tomorrow: bool,
    pub rest_today: bool,
    pub quiet_today: bool,
    /// höchste erreichte Grenze aus `MILESTONES` nach GESAMT
    pub milestone: Option<u32>,
}

fn goal_on(goals: &[GoalFrom], goal_days: &[GoalDay], day: NaiveDate) -> u32 {
    if let Some(g) = goal_days.iter().find(|g| g.day == day) {
        return g.goal;
    }
    goals.iter().filter(|g| g.from_day <= day).max_by_key(|g| g.from_day).map_or(1, |g| g.goal)
}

pub(crate) fn rule_on(rules: &[RuleFrom], day: NaiveDate) -> Option<Repeat> {
    rules.iter().filter(|r| r.from_day <= day).max_by_key(|r| r.from_day).map(|r| r.rule)
}

fn auto_on(auto: &[AutoFrom], day: NaiveDate) -> bool {
    auto.iter().filter(|a| a.from_day <= day).max_by_key(|a| a.from_day).is_none_or(|a| a.enabled)
}

/// Streak an Tag `at`, rückwärts gezählt bis zum ersten endgültig verpassten Tag.
fn streak(days: &[DayStatus], window: &[usize], at: usize) -> u32 {
    let mut n = 0;
    for (i, st) in days[..=at].iter().enumerate().rev() {
        match st {
            DayStatus::Reached | DayStatus::Rest | DayStatus::Rescued => n += 1,
            DayStatus::Missed if window[at] - window[i] > RESCUE_WINDOW_DAYS => break,
            _ => {}
        }
    }
    n
}

/// Bis hierhin lässt sich `day` retten, Tage der kleineren Ansicht zählen im Fenster nicht mit.
fn rescue_until(small: &[NaiveDate], day: NaiveDate) -> NaiveDate {
    let mut left = RESCUE_WINDOW_DAYS;
    let open = |d: &NaiveDate| {
        let more = left > 0;
        left -= usize::from(more && !small.contains(d));
        more || small.contains(d)
    };
    day.iter_days().skip(1).take_while(open).last().unwrap_or(day)
}

/// Ob die Aufgabe das Ziel des Tages mitbestimmt, `done` sind ihre erledigten Tage.
pub(crate) fn counts_on(task: &TaskFacts, done: &[NaiveDate], day: NaiveDate) -> bool {
    task.start_day <= day
        && task.deleted_day.is_none_or(|del| del > day)
        // bei Gelegenheit zählt nur als erledigt, sonst höbe sie das Ziel des Tages
        && rule_on(&task.rules, day).is_some_and(|rule| {
            !matches!(rule, Repeat::Loose(_))
                && away::due_on(rule, task.start_day, day, done, &task.aways) != Due::NotToday
        })
}

fn take_rest(kind: EventKind, tokens: &mut u8, pauses_used: u8) -> Option<DayStatus> {
    if kind == EventKind::Rest && *tokens > 0 {
        *tokens -= 1;
        Some(DayStatus::Rest)
    } else if pauses_used < FREE_PAUSES_PER_WEEK {
        Some(DayStatus::Pause)
    } else {
        None
    }
}

struct Replay {
    dates: Vec<NaiveDate>,
    days: Vec<DayStatus>,
    /// zählt die Tage durch und bleibt in der kleineren Ansicht stehen
    window: Vec<usize>,
    done_today: u32,
    tokens: u8,
    points: u8,
    bonus_pending: bool,
    pauses_used: u8,
    rest_today: bool,
    goal_today: u32,
}

/// Spielt alle Tage von `first_day` bis `today` aus den Fakten nach.
fn replay(input: &MotivationInput) -> Replay {
    // Nach einer Reise nach Westen kann first_day kurz nach today liegen
    let first = input.first_day.min(input.today);
    let dates: Vec<NaiveDate> = first.iter_days().take_while(|d| *d <= input.today).collect();
    let slot = |d: NaiveDate| usize::try_from((d - first).num_days()).ok().filter(|i| *i < dates.len());

    let mut done_on = vec![0usize; dates.len()];
    let mut points_on = vec![0u32; dates.len()];
    for dd in input.tasks.iter().flat_map(|t| &t.done) {
        if let Some(i) = slot(dd.day) {
            done_on[i] += 1;
            points_on[i] += if dd.with_proof { 2 } else { 1 };
        }
    }
    let mut meds_due = vec![0usize; dates.len()];
    for (i, &d) in dates.iter().enumerate() {
        meds_due[i] = input.meds.iter().filter(|m| meds::due_on(m, &input.meds_on, d)).count();
        let done = meds::done_count(&input.meds, &input.meds_on, d);
        done_on[i] += done;
        points_on[i] += done as u32;
    }
    let done_days: Vec<Vec<NaiveDate>> = input.tasks.iter().map(|t| t.done.iter().map(|dd| dd.day).collect()).collect();

    // rückdatierte Ruhetage gelten nicht
    let mut rests: Vec<Vec<&MotivationEvent>> = vec![Vec::new(); dates.len()];
    let mut rescues: Vec<Vec<NaiveDate>> = vec![Vec::new(); dates.len()];
    let mut events: Vec<&MotivationEvent> = input.events.iter().collect();
    events.sort_by_key(|e| e.seq);
    for ev in events {
        match ev.kind {
            EventKind::Rest | EventKind::Pause => {
                if ev.on_day <= ev.for_day
                    && let Some(i) = slot(ev.for_day)
                {
                    rests[i].push(ev);
                }
            }
            EventKind::Rescue => {
                if let Some(i) = slot(ev.on_day) {
                    rescues[i].push(ev.for_day);
                }
            }
            EventKind::Quiet => {}
        }
    }

    let window: Vec<usize> = dates
        .iter()
        .scan(0, |n, d| {
            *n += usize::from(!input.small.contains(d));
            Some(*n)
        })
        .collect();

    let mut days: Vec<DayStatus> = Vec::with_capacity(dates.len());
    let mut tokens = 0u8;
    let mut points = 0u8;
    let mut bonus_pending = false;
    let mut week: Option<IsoWeek> = None;
    let mut pauses_used = 0u8;
    let mut rest_today = false;
    let mut goal_today = 0;

    for (i, &d) in dates.iter().enumerate() {
        if week != Some(d.iso_week()) {
            week = Some(d.iso_week());
            pauses_used = 0;
        }

        let mut earned = false;
        if mem::take(&mut bonus_pending) && tokens < STOCK_MAX {
            tokens += 1;
            earned = true;
        } else if points >= POINTS_PER_TOKEN && tokens < STOCK_MAX {
            tokens += 1;
            points -= POINTS_PER_TOKEN;
            earned = true;
        }
        let mut mark = rests[i]
            .iter()
            .filter(|ev| ev.on_day < d)
            .find_map(|ev| take_rest(ev.kind, &mut tokens, pauses_used));

        points = (u32::from(points) + points_on[i]).min(POINTS_PER_TOKEN.into()) as u8;
        if points >= POINTS_PER_TOKEN && tokens < STOCK_MAX && !earned {
            tokens += 1;
            points -= POINTS_PER_TOKEN;
            earned = true;
        }

        // „Heute geht nichts“ darf das Token aus den heutigen Punkten nutzen
        if mark.is_none() {
            mark = rests[i]
                .iter()
                .filter(|ev| ev.on_day == d)
                .find_map(|ev| take_rest(ev.kind, &mut tokens, pauses_used));
        }

        let due = input
            .tasks
            .iter()
            .zip(&done_days)
            .filter(|(t, done)| counts_on(t, done, d))
            .count()
            + meds_due[i];
        let k = done_on[i];
        let goal = goal_on(&input.goals, &input.goal_days, d) as usize;
        let st = if due == 0 && k == 0 {
            DayStatus::Free
        } else if k >= due.min(goal) {
            DayStatus::Reached
        } else if input.small.contains(&d) {
            DayStatus::Free
        } else if let Some(m) = mark {
            m
        } else if d == input.today {
            DayStatus::Open
        } else {
            DayStatus::Missed
        };
        match (st, mark) {
            (DayStatus::Free | DayStatus::Reached, Some(DayStatus::Rest)) if tokens < STOCK_MAX => tokens += 1,
            // bei vollem Vorrat kommt das Token als volle Punkte zurück
            (DayStatus::Free | DayStatus::Reached, Some(DayStatus::Rest)) => points = POINTS_PER_TOKEN,
            (DayStatus::Pause, _) => pauses_used += 1,
            _ => {}
        }
        if d == input.today {
            rest_today = mark.is_some();
            goal_today = due.max(k).min(goal) as u32;
        }
        days.push(st);

        // bei vollem Vorrat verfällt der Bonus, sonst wartet er höchstens bis morgen früh
        if tokens < STOCK_MAX
            && matches!(st, DayStatus::Reached | DayStatus::Rest)
            && streak(&days, &window, i).is_multiple_of(STREAK_BONUS_EVERY)
        {
            if earned {
                bonus_pending = true;
            } else {
                tokens += 1;
            }
        }

        for &m in &rescues[i] {
            if let Some(j) = slot(m)
                && j < i
                && window[i] - window[j] <= RESCUE_WINDOW_DAYS
                && days[j] == DayStatus::Missed
                && tokens > 0
            {
                tokens -= 1;
                days[j] = DayStatus::Rescued;
            }
        }

        if d < input.today && auto_on(&input.auto, d) {
            let gap: Vec<usize> = (0..=i)
                .rev()
                .take_while(|j| window[i] - window[*j] <= RESCUE_WINDOW_DAYS)
                .filter(|j| days[*j] == DayStatus::Missed)
                .collect();
            // Nur wenn alle offenen Tage gerettet werden, sonst wäre das Token verbrannt
            if !gap.is_empty() && gap.len() <= usize::from(tokens) {
                for j in &gap {
                    days[*j] = DayStatus::Rescued;
                }
                tokens -= gap.len() as u8;
            }
        }
    }

    let done_today = done_on[dates.len() - 1] as u32;
    Replay { dates, days, window, done_today, tokens, points, bonus_pending, pauses_used, rest_today, goal_today }
}

pub fn standing(input: &MotivationInput) -> Standing {
    let Replay { dates, days, window, done_today, tokens, points, bonus_pending, pauses_used, rest_today, goal_today } =
        replay(input);
    let last = days.len() - 1;
    let total = days.iter().filter(|st| matches!(st, DayStatus::Reached | DayStatus::Rescued)).count() as u32;
    Standing {
        streak: streak(&days, &window, last),
        total,
        tokens,
        points,
        next_token: if tokens >= STOCK_MAX {
            NextToken::StockFull
        } else if bonus_pending || points >= POINTS_PER_TOKEN {
            NextToken::Tomorrow
        } else {
            NextToken::Points
        },
        goal_today,
        done_today,
        today: days[last],
        yesterday: last.checked_sub(1).map(|i| days[i]),
        rescuable: (0..last)
            .filter(|i| days[*i] == DayStatus::Missed && window[last] - window[*i] <= RESCUE_WINDOW_DAYS)
            .map(|i| Rescuable { day: dates[i], until: rescue_until(&input.small, dates[i]) })
            .collect(),
        pause_free: pauses_used < FREE_PAUSES_PER_WEEK,
        pause_free_tomorrow: input.today.weekday() == Weekday::Sun || pauses_used < FREE_PAUSES_PER_WEEK,
        rest_today,
        quiet_today: rest_today || quiet_on(input, input.today) || input.small.contains(&input.today),
        milestone: MILESTONES.into_iter().rev().find(|m| total >= *m),
    }
}

/// Ein Eintrag je Tag ab `first_day.min(today)` bis `today`, wie `standing` sie am Ende sieht.
pub fn day_statuses(input: &MotivationInput) -> Vec<DayStatus> {
    replay(input).days
}

fn quiet_on(input: &MotivationInput, day: NaiveDate) -> bool {
    input.events.iter().any(|ev| ev.kind == EventKind::Quiet && ev.for_day == day)
}

/// Ob an `day` keine Aufgaben-Pings kommen, ohne die kleinere Ansicht. Ab übermorgen zählt nur `quiet`.
pub(crate) fn silent(input: &MotivationInput, standing: &Standing, day: NaiveDate) -> bool {
    if day == input.today {
        return standing.rest_today || quiet_on(input, day);
    }
    // wie standing() morgen: die Auto-Rettung kann das Token über Nacht noch verbrauchen
    if day == input.today + Days::new(1) {
        return self::standing(&MotivationInput { today: day, ..input.clone() }).rest_today || quiet_on(input, day);
    }
    quiet_on(input, day)
}

#[cfg(test)]
pub(crate) mod tests {
    use std::fs;
    use std::path::Path;

    use chrono::{DateTime, NaiveDateTime, TimeZone, Utc};
    use chrono_tz::Tz;
    use serde::Deserialize;
    use serde_json::{Map, Value, json};

    use super::*;
    use crate::meds::{Count, Intake, SlotsFrom};

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        input: CaseInput,
        expect: Map<String, Value>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseInput {
        first_day: String,
        today: String,
        tasks: Vec<CaseTask>,
        #[serde(default)]
        goals: Vec<CaseGoal>,
        #[serde(default)]
        goal_days: Vec<CaseGoalDay>,
        #[serde(default)]
        auto: Vec<CaseAuto>,
        #[serde(default)]
        events: Vec<CaseEvent>,
        #[serde(default)]
        meds: Vec<CaseMed>,
        #[serde(default)]
        meds_on: Vec<CaseOn>,
        #[serde(default)]
        small: Vec<String>,
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "snake_case")]
    enum Rule {
        Once,
        Daily,
        Weekdays(u8),
        PerWeek(u8),
        EveryNDays(u16),
        Loose(u16),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseRule {
        from_day: String,
        rule: Rule,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct CaseTask {
        rules: Vec<CaseRule>,
        start_day: String,
        deleted_day: Option<String>,
        done: Vec<CaseDone>,
        #[serde(default)]
        aways: Vec<(String, Option<String>)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseDone {
        day: String,
        #[serde(default)]
        with_proof: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct CaseGoal {
        from_day: String,
        goal: u32,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseGoalDay {
        day: String,
        goal: u32,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct CaseAuto {
        from_day: String,
        enabled: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct CaseEvent {
        kind: String,
        for_day: String,
        on_day: String,
        seq: u32,
    }

    /// Zeiten in Fixtures sind lokal, `YYYY-MM-DDTHH:MM`, die Motivation rechnet sie in UTC.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct CaseMed {
        id: String,
        start: String,
        deleted_day: Option<String>,
        slots: Vec<CaseSlots>,
        #[serde(default)]
        intakes: Vec<CaseIntake>,
        #[serde(default)]
        counts: Vec<CaseCount>,
        per_intake: f32,
        warn_days: u16,
        #[serde(default)]
        restart_of: Option<String>,
        #[serde(default)]
        as_needed: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseSlots {
        from: String,
        slots_min: Vec<u16>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseIntake {
        day: String,
        slot_min: u16,
        amount: f32,
        taken_at: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseCount {
        amount: f32,
        counted_at: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct CaseOn {
        from: String,
        on: bool,
    }

    pub(crate) fn day(s: &str) -> NaiveDate {
        s.parse().unwrap_or_else(|_| panic!("kein Datum: {s}"))
    }

    pub(crate) fn local(tz: Tz, s: &str) -> DateTime<Utc> {
        let naive = NaiveDateTime::parse_from_str(s, "%Y-%m-%dT%H:%M").unwrap_or_else(|_| panic!("keine Zeit: {s}"));
        tz.from_local_datetime(&naive).earliest().unwrap().with_timezone(&Utc)
    }

    impl CaseTask {
        pub(crate) fn facts(&self) -> TaskFacts {
            TaskFacts {
                rules: self
                    .rules
                    .iter()
                    .map(|r| RuleFrom {
                        from_day: day(&r.from_day),
                        rule: match r.rule {
                            Rule::Once => Repeat::Once,
                            Rule::Daily => Repeat::Daily,
                            Rule::Weekdays(mask) => Repeat::Weekdays(mask),
                            Rule::PerWeek(n) => Repeat::PerWeek(n),
                            Rule::EveryNDays(n) => Repeat::EveryNDays(n),
                            Rule::Loose(n) => Repeat::Loose(n),
                        },
                    })
                    .collect(),
                start_day: day(&self.start_day),
                deleted_day: self.deleted_day.as_deref().map(day),
                done: self.done.iter().map(|dd| DoneDay { day: day(&dd.day), with_proof: dd.with_proof }).collect(),
                aways: self
                    .aways
                    .iter()
                    .map(|(from, to)| Away { from: day(from), to: to.as_deref().map(day) })
                    .collect(),
            }
        }
    }

    impl CaseGoal {
        pub(crate) fn goal(&self) -> GoalFrom {
            GoalFrom { from_day: day(&self.from_day), goal: self.goal }
        }
    }

    impl CaseAuto {
        pub(crate) fn auto(&self) -> AutoFrom {
            AutoFrom { from_day: day(&self.from_day), enabled: self.enabled }
        }
    }

    impl CaseEvent {
        pub(crate) fn event(&self) -> MotivationEvent {
            MotivationEvent {
                kind: match self.kind.as_str() {
                    "rescue" => EventKind::Rescue,
                    "rest" => EventKind::Rest,
                    "pause" => EventKind::Pause,
                    "quiet" => EventKind::Quiet,
                    other => panic!("unbekannte Art: {other}"),
                },
                for_day: day(&self.for_day),
                on_day: day(&self.on_day),
                seq: self.seq,
            }
        }
    }

    impl CaseMed {
        pub(crate) fn facts(&self, tz: Tz) -> MedFacts {
            MedFacts {
                id: self.id.clone(),
                start: day(&self.start),
                deleted_day: self.deleted_day.as_deref().map(day),
                slots: self
                    .slots
                    .iter()
                    .map(|s| SlotsFrom { from: day(&s.from), slots_min: s.slots_min.clone(), pieces: vec![] })
                    .collect(),
                intakes: self
                    .intakes
                    .iter()
                    .map(|t| Intake {
                        day: day(&t.day),
                        slot_min: t.slot_min,
                        amount: t.amount,
                        taken_at: local(tz, &t.taken_at),
                        span: None,
                    })
                    .collect(),
                counts: self
                    .counts
                    .iter()
                    .map(|c| Count { amount: c.amount, counted_at: local(tz, &c.counted_at) })
                    .collect(),
                per_intake: self.per_intake,
                warn_days: self.warn_days,
                restart_of: self.restart_of.clone(),
                as_needed: self.as_needed,
                max_in_24h: None,
            }
        }
    }

    impl CaseOn {
        pub(crate) fn on(&self) -> OnFrom {
            OnFrom { from: day(&self.from), on: self.on }
        }
    }

    impl CaseInput {
        fn to_input(&self) -> MotivationInput {
            MotivationInput {
                first_day: day(&self.first_day),
                today: day(&self.today),
                tasks: self.tasks.iter().map(CaseTask::facts).collect(),
                goals: self.goals.iter().map(CaseGoal::goal).collect(),
                goal_days: self.goal_days.iter().map(|g| GoalDay { day: day(&g.day), goal: g.goal }).collect(),
                auto: self.auto.iter().map(CaseAuto::auto).collect(),
                events: self.events.iter().map(CaseEvent::event).collect(),
                meds: self.meds.iter().map(|m| m.facts(chrono_tz::UTC)).collect(),
                meds_on: self.meds_on.iter().map(CaseOn::on).collect(),
                small: self.small.iter().map(|d| day(d)).collect(),
            }
        }
    }

    fn as_json(s: &Standing) -> Value {
        json!({
            "streak": s.streak,
            "total": s.total,
            "tokens": s.tokens,
            "points": s.points,
            "next_token": format!("{:?}", s.next_token),
            "goal_today": s.goal_today,
            "done_today": s.done_today,
            "today": format!("{:?}", s.today),
            "yesterday": s.yesterday.map(|y| format!("{y:?}")),
            "rescuable": s
                .rescuable
                .iter()
                .map(|r| json!({ "day": r.day.to_string(), "until": r.until.to_string() }))
                .collect::<Vec<_>>(),
            "pause_free": s.pause_free,
            "pause_free_tomorrow": s.pause_free_tomorrow,
            "rest_today": s.rest_today,
            "quiet_today": s.quiet_today,
        })
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures");
        let mut paths: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.is_file() && p.extension().is_some_and(|ext| ext == "json"))
            .collect();
        paths.sort();
        assert_eq!(paths.len(), 79);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = as_json(&standing(&case.input.to_input()));
            for (key, want) in &case.expect {
                let have = got.get(key).unwrap_or_else(|| panic!("{name}: unbekanntes Feld {key}"));
                if have != want {
                    fails.push(format!("{name} ({}): {key} ist {have}, erwartet {want}", case.fall));
                }
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn first_day_nach_today_rechnet_nur_heute() {
        let today = day("2026-12-08");
        let input = MotivationInput {
            first_day: today.succ_opt().unwrap(),
            today,
            tasks: vec![],
            goals: vec![],
            goal_days: vec![],
            auto: vec![],
            events: vec![],
            meds: vec![],
            meds_on: vec![],
            small: vec![],
        };
        let st = standing(&input);
        assert_eq!(st.today, DayStatus::Free);
        assert_eq!(st.yesterday, None);
    }

    fn daily(first: NaiveDate, done: &[&str]) -> TaskFacts {
        TaskFacts {
            rules: vec![RuleFrom { from_day: first, rule: Repeat::Daily }],
            start_day: first,
            deleted_day: None,
            done: done.iter().map(|d| DoneDay { day: day(d), with_proof: false }).collect(),
            aways: vec![],
        }
    }

    fn input(first: NaiveDate, today: &str, tasks: Vec<TaskFacts>, events: Vec<MotivationEvent>) -> MotivationInput {
        MotivationInput {
            first_day: first,
            today: day(today),
            tasks,
            goals: vec![],
            goal_days: vec![],
            auto: vec![AutoFrom { from_day: first, enabled: false }],
            events,
            meds: vec![],
            meds_on: vec![],
            small: vec![],
        }
    }

    #[test]
    fn tagesstatus_mit_rettung_und_pause() {
        // Montag 2026-12-07: fünf Nachweise bringen das Token für die Rettung am Mittwoch
        let mo = day("2026-12-07");
        let mut tasks = vec![daily(mo, &["2026-12-07", "2026-12-09", "2026-12-11"])];
        tasks.extend((0..5).map(|_| TaskFacts {
            rules: vec![RuleFrom { from_day: mo, rule: Repeat::Once }],
            start_day: mo,
            deleted_day: None,
            done: vec![DoneDay { day: mo, with_proof: true }],
            aways: vec![],
        }));
        let events = vec![
            MotivationEvent { kind: EventKind::Rescue, for_day: day("2026-12-08"), on_day: day("2026-12-09"), seq: 1 },
            MotivationEvent { kind: EventKind::Pause, for_day: day("2026-12-10"), on_day: day("2026-12-10"), seq: 2 },
        ];
        use DayStatus::*;
        assert_eq!(
            day_statuses(&input(mo, "2026-12-12", tasks, events)),
            vec![Reached, Rescued, Reached, Pause, Reached, Open]
        );
    }

    fn with(input: &MotivationInput, done: &str) -> MotivationInput {
        let mut later = input.clone();
        later.tasks[0].done.push(DoneDay { day: day(done), with_proof: false });
        later
    }

    fn every_day(from: &str, to: &str) -> Vec<String> {
        day(from).iter_days().take_while(|d| *d <= day(to)).map(|d| d.to_string()).collect()
    }

    /// Eine tägliche Aufgabe ab dem 07.12.2026, erledigt vom ersten Tag bis `until`, Automatik an.
    fn kept_until(until: &str, today: &str, events: Vec<MotivationEvent>) -> MotivationInput {
        let done = every_day("2026-12-07", until);
        let done: Vec<&str> = done.iter().map(String::as_str).collect();
        let first = day("2026-12-07");
        MotivationInput { auto: vec![], ..input(first, today, vec![daily(first, &done)], events) }
    }

    /// Token, Punkte, Streak, Gesamt
    fn score(input: &MotivationInput) -> (u8, u8, u32, u32) {
        let st = standing(input);
        (st.tokens, st.points, st.streak, st.total)
    }

    #[test]
    fn gestern_nachgetragen_gibt_das_token_zurueck() {
        let rest = |for_day: &str| {
            vec![MotivationEvent { kind: EventKind::Rest, for_day: day(for_day), on_day: day(for_day), seq: 1 }]
        };
        for (fall, before, yesterday, was, now) in [
            ("gerettet", kept_until("2026-12-16", "2026-12-18", vec![]), "2026-12-17", (1, 0, 11, 11), (2, 1, 11, 11)),
            ("verpasst", kept_until("2026-12-09", "2026-12-11", vec![]), "2026-12-10", (0, 3, 3, 3), (0, 4, 4, 4)),
            ("Bonus", kept_until("2026-12-12", "2026-12-14", vec![]), "2026-12-13", (0, 6, 6, 6), (1, 7, 7, 7)),
            (
                "Ruhetag",
                kept_until("2026-12-16", "2026-12-18", rest("2026-12-17")),
                "2026-12-17",
                (1, 0, 11, 10),
                (2, 1, 11, 11),
            ),
        ] {
            assert_eq!(score(&before), was, "{fall}");
            let mut late = with(&before, yesterday);
            assert_eq!(score(&late), now, "{fall}");
            late.tasks[0].done.pop();
            assert_eq!(standing(&late), standing(&before), "{fall}");
        }
    }

    #[test]
    fn nachtrag_mit_handrettung_pause_und_kleinerer_ansicht() {
        let on = |kind, for_day: &str, on_day: &str| {
            vec![MotivationEvent { kind, for_day: day(for_day), on_day: day(on_day), seq: 1 }]
        };
        let off = |mut input: MotivationInput| {
            input.auto = vec![AutoFrom { from_day: input.first_day, enabled: false }];
            input
        };
        // von Hand gerettet: das Token kommt zurück
        let hand = off(kept_until("2026-12-16", "2026-12-18", on(EventKind::Rescue, "2026-12-17", "2026-12-18")));
        assert_eq!(standing(&hand).yesterday, Some(DayStatus::Rescued));
        let late = with(&hand, "2026-12-17");
        assert_eq!(standing(&late).yesterday, Some(DayStatus::Reached));
        assert_eq!(score(&late).0, score(&hand).0 + 1);

        // die freie Pause von gestern ist wieder frei
        let pause = kept_until("2026-12-08", "2026-12-10", on(EventKind::Pause, "2026-12-09", "2026-12-09"));
        assert_eq!((standing(&pause).yesterday, standing(&pause).pause_free), (Some(DayStatus::Pause), false));
        let late = standing(&with(&pause, "2026-12-09"));
        assert_eq!((late.yesterday, late.pause_free), (Some(DayStatus::Reached), true));

        let mut small = kept_until("2026-12-08", "2026-12-10", vec![]);
        small.small = vec![day("2026-12-09")];
        assert_eq!(standing(&small).yesterday, Some(DayStatus::Free));
        assert_eq!(standing(&with(&small, "2026-12-09")).yesterday, Some(DayStatus::Reached));
    }

    #[test]
    fn nach_dem_nachtrag_reicht_ein_token_fuer_vorgestern() {
        // am 11. fehlt alles, das Token kommt erst am 12., da fehlen schon zwei Tage
        let first = day("2026-12-07");
        let kept = ["2026-12-07", "2026-12-08", "2026-12-09", "2026-12-10"];
        let mut other = daily(first, &kept);
        other.done.push(DoneDay { day: day("2026-12-12"), with_proof: true });
        let goals = vec![GoalFrom { from_day: first, goal: 2 }];
        let tasks = vec![daily(first, &kept), other];
        let before = MotivationInput { goals, auto: vec![], ..input(first, "2026-12-13", tasks, vec![]) };
        let late = with(&before, "2026-12-12");
        assert_eq!(day_statuses(&before)[4..6], [DayStatus::Missed, DayStatus::Missed]);
        assert_eq!(day_statuses(&late)[4..6], [DayStatus::Rescued, DayStatus::Reached]);
        assert_eq!((score(&before), score(&late)), ((1, 0, 4, 4), (0, 0, 6, 6)));
    }

    #[test]
    fn zwei_als_ziel_und_nur_eins_nachgeholt() {
        let first = day("2026-12-07");
        let tasks = vec![daily(first, &["2026-12-07", "2026-12-08"]), daily(first, &["2026-12-07", "2026-12-08"])];
        let goals = vec![GoalFrom { from_day: first, goal: 2 }];
        let before = MotivationInput { goals, ..input(first, "2026-12-10", tasks, vec![]) };
        let late = with(&before, "2026-12-09");
        assert_eq!(standing(&late).yesterday, Some(DayStatus::Missed));
        assert_eq!((score(&before), score(&late)), ((0, 4, 2, 2), (0, 5, 2, 2)));
    }

    #[test]
    fn nachtrag_senkt_bei_taeglichen_aufgaben_nie_streak_oder_gesamt() {
        let first = day("2026-11-02");
        let mut seed = 3u32;
        let mut pick = |below: u32| {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (seed >> 16) % below
        };
        for _ in 0..5000 {
            let today = first + Days::new(u64::from(2 + pick(24)));
            let yesterday = today.pred_opt().unwrap();
            let share = 50 + pick(50);
            let tasks: Vec<TaskFacts> = (0..1 + pick(3))
                .map(|n| {
                    let kept = first.iter_days().take_while(|d| *d <= today);
                    let kept: Vec<String> =
                        kept.filter(|d| pick(100) < share && (n > 0 || *d != yesterday)).map(|d| d.to_string()).collect();
                    daily(first, &kept.iter().map(String::as_str).collect::<Vec<_>>())
                })
                .collect();
            let goals = vec![GoalFrom { from_day: first, goal: 1 + pick(3) }];
            let before = MotivationInput { goals, auto: vec![], ..input(first, &today.to_string(), tasks, vec![]) };
            let mut late = with(&before, &yesterday.to_string());
            let (was, now) = (score(&before), score(&late));
            assert!(now.2 >= was.2 && now.3 >= was.3, "{was:?} {now:?} {before:?}");
            late.tasks[0].done.pop();
            assert_eq!(standing(&late), standing(&before));
        }
    }

    #[test]
    fn faellt_heute_der_ruhetag_weg_ist_sein_token_woanders_oder_zurueck() {
        let first = day("2026-11-02");
        let mut seed = 5u32;
        let mut pick = |below: u32| {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (seed >> 16) % below
        };
        let mut lost = [0; 2];
        for _ in 0..20_000 {
            let today = first + Days::new(u64::from(2 + pick(24)));
            let yesterday = today.pred_opt().unwrap();
            let kept: Vec<NaiveDate> = first.iter_days().take_while(|d| *d < yesterday).filter(|_| pick(100) < 80).collect();
            let kept: Vec<String> = kept.iter().map(|d| d.to_string()).collect();
            let task = daily(first, &kept.iter().map(String::as_str).collect::<Vec<_>>());
            let mut tasks = vec![task];
            if pick(2) == 0 {
                // heute ist nur noch die einmalige von gestern offen
                tasks[0].deleted_day = Some(if pick(2) == 0 { today } else { yesterday });
                let mut once = daily(yesterday, &[]);
                once.rules[0].rule = Repeat::Once;
                tasks.insert(0, once);
            }
            let mut before = input(first, &today.to_string(), tasks, vec![]);
            // eben erst wieder an, sonst rettet die Automatik jeden Tag schon an seinem Ende
            before.auto.push(AutoFrom { from_day: today - Days::new(pick(4).into()), enabled: true });
            for d in [yesterday, today] {
                if d == today || pick(4) == 0 {
                    let seq = before.events.len() as u32;
                    before.events.push(MotivationEvent { kind: EventKind::Rest, for_day: d, on_day: d, seq });
                }
            }
            let late = with(&before, &yesterday.to_string());
            let (was, now) = (standing(&before), standing(&late));
            if was.today != DayStatus::Rest || now.today == DayStatus::Rest {
                continue;
            }
            let (was_days, days) = (day_statuses(&before), day_statuses(&late));
            let mut both = was_days.iter().zip(&days);
            let rescued = both.any(|(was, now)| *was != DayStatus::Rescued && *now == DayStatus::Rescued);
            lost[usize::from(rescued)] += 1;
            let back = now.tokens > was.tokens || was.tokens == STOCK_MAX;
            assert!(rescued || back && matches!(now.today, DayStatus::Free | DayStatus::Reached), "{before:?}");
        }
        assert!(lost.iter().all(|n| *n > 50), "{lost:?}");
    }

    #[test]
    fn tagesstatus_heute_offen() {
        let mo = day("2026-12-07");
        let inp = input(mo, "2026-12-09", vec![daily(mo, &["2026-12-07"])], vec![]);
        assert_eq!(day_statuses(&inp), vec![DayStatus::Reached, DayStatus::Missed, DayStatus::Open]);
        assert_eq!(standing(&inp).today, DayStatus::Open);
    }

    #[test]
    fn meilenstein_ab_30_tagen() {
        let mo = day("2026-11-02");
        let done: Vec<String> = mo.iter_days().take(30).map(|d| d.to_string()).collect();
        let done: Vec<&str> = done.iter().map(String::as_str).collect();
        let at = |today: &str| standing(&input(mo, today, vec![daily(mo, &done)], vec![])).milestone;
        assert_eq!(at("2026-11-30"), None);
        assert_eq!(at("2026-12-01"), Some(30));
    }

    #[test]
    fn hunderte_tage_bleiben_schnell() {
        let first = day("2025-01-01");
        let today = day("2026-12-08");
        let days: Vec<NaiveDate> = first.iter_days().take_while(|d| *d <= today).collect();
        let tasks = (0..40)
            .map(|n| TaskFacts {
                rules: vec![RuleFrom { from_day: first, rule: if n % 3 == 0 { Repeat::PerWeek(3) } else { Repeat::Daily } }],
                start_day: first,
                deleted_day: None,
                done: days.iter().step_by(n % 4 + 1).map(|d| DoneDay { day: *d, with_proof: n % 2 == 0 }).collect(),
                aways: vec![],
            })
            .collect();
        let slots = vec![SlotsFrom { from: first, slots_min: vec![8 * 60, 20 * 60], pieces: vec![] }];
        let meds = (0..3)
            .map(|n| MedFacts {
                id: format!("m{n}"),
                start: first,
                deleted_day: None,
                slots: slots.clone(),
                intakes: days
                    .iter()
                    .flat_map(|d| {
                        [8 * 60, 20 * 60].map(|s| Intake { day: *d, slot_min: s, amount: 1.0, taken_at: Utc::now(), span: None })
                    })
                    .collect(),
                counts: vec![],
                per_intake: 1.0,
                warn_days: 7,
                restart_of: None,
                as_needed: false,
                max_in_24h: None,
            })
            .collect();
        let meds_on = vec![OnFrom { from: first, on: true }];
        let input = MotivationInput {
            first_day: first,
            today,
            tasks,
            goals: vec![],
            goal_days: vec![],
            auto: vec![],
            events: vec![],
            meds,
            meds_on,
            small: vec![],
        };
        let t0 = std::time::Instant::now();
        standing(&input);
        // grob, im Debug-Build
        assert!(t0.elapsed().as_millis() < 500, "{:?}", t0.elapsed());
    }
}
