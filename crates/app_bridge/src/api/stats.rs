use chrono_tz::Tz;
use domain::stats;
use flutter_rust_bridge::frb;

use crate::api::motivation::{
    at, day_status, parse_day, to_auto, to_days, to_event, to_facts, to_goal, to_goal_day, to_med, to_on, AutoFrom,
    DayStatus, GoalDay, GoalFrom, MedFacts, MotivationEvent, OnFrom, TaskFacts,
};
use crate::api::therapy::{to_complaint, to_substance, Complaint, Substance};

/// `day` ist der App-Tag, `time_zone` die Zone, in der abgehakt wurde. `entered_later`: erst an einem späteren App-Tag.
pub struct DoneAt {
    pub day: String,
    pub at_ms: i64,
    pub time_zone: String,
    pub entered_later: bool,
}

/// `facts.done` und `done_at` aus derselben Abfrage, Hausaufgaben und Bewertungen hängen an `done_at`.
pub struct StatTask {
    pub id: String,
    pub facts: TaskFacts,
    pub done_at: Vec<DoneAt>,
    pub homework: bool,
}

pub struct MoodDay {
    pub day: String,
    pub mood: Option<u8>,
    pub drive: Option<u8>,
    pub word: Option<String>,
}

/// `latency_min` und `rested` (1 bis 5) nur aus dem Schlaftagebuch.
pub struct SleepDay {
    pub day: String,
    pub minutes: u32,
    pub latency_min: Option<u32>,
    pub rested: Option<u8>,
}

/// `day` ist der App-Tag von `at_ms`, `after` die Stärke danach.
pub struct AnxietyFact {
    pub day: String,
    pub at_ms: i64,
    pub strength: u8,
    pub minutes: Option<u32>,
    pub trigger: Option<String>,
    pub helped: Option<String>,
    pub after: Option<u8>,
}

pub struct ActivityFact {
    pub activity_id: String,
    pub day: String,
    pub before: Option<u8>,
    pub after: Option<u8>,
}

pub struct SideEffectFact {
    pub id: String,
    pub med_id: String,
    pub day: String,
}

/// `day` ist der erste Tag mit der neuen Dosis, `from_…` die Dosis davor. `from_plan` leer heißt überall `from_pieces`.
#[frb]
pub struct DoseChangeFact {
    pub id: String,
    pub med_id: String,
    pub day: String,
    pub from_dose: String,
    pub from_pieces: f32,
    #[frb(default = "const []")]
    pub from_plan: Vec<(u16, f32)>,
}

/// Die heutige Dosis als Text, die Stückzahl steht in `MedFacts`.
pub struct MedDose {
    pub med_id: String,
    pub dose: String,
}

/// Eine Menge von 0 ist ein Eintrag, ohne Eintrag fehlt der Datensatz.
pub struct ConsumptionFact {
    pub day: String,
    pub kind: Substance,
    pub amount: u32,
}

/// `strength`: 0 keine, 1 leicht, 2 mittel, 3 stark
pub struct SymptomFact {
    pub day: String,
    pub kind: Complaint,
    pub strength: u8,
}

pub struct BodyFact {
    pub day: String,
    pub appetite: Option<u8>,
    pub weight_g: Option<u32>,
}

/// Antwort auf „Ungewöhnlich aufgedreht?“, auch „nein“.
pub struct ElevatedFact {
    pub day: String,
    pub yes: bool,
}

/// Je Eintrag eine Zeile, `value` von 0 bis 100.
pub struct TensionFact {
    pub day: String,
    pub value: u8,
}

/// `values` je Feld-ID 0 bis 5, `acted` sind die IDs der Drang-Felder mit „gehandelt“.
pub struct DiaryFact {
    pub day: String,
    pub values: Vec<(String, u8)>,
    pub acted: Vec<String>,
}

/// Genau eins von beiden ist gesetzt.
pub struct Subject {
    pub task_id: Option<String>,
    pub activity_id: Option<String>,
}

/// `mastery` und `pleasure` je 0 bis 10.
pub struct RatingFact {
    pub day: String,
    pub subject: Subject,
    pub mastery: Option<u8>,
    pub pleasure: Option<u8>,
}

/// Nur der Tag, der Text bleibt in Dart.
pub struct TaskNoteFact {
    pub task_id: String,
    pub day: String,
}

/// Zeitraum `from` bis gestern, Stimmung je Woche bis heute. Der Rest wie bei `standing`.
#[frb]
pub struct StatsInput {
    pub first_day: String,
    pub today: String,
    pub from: String,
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
    #[frb(default = "const []")]
    pub small: Vec<String>,
}

/// `start` ist der Tag bzw. der Montag der Woche.
pub struct DoneBucket {
    pub start: String,
    pub done: u32,
}

/// `days` zählt die Tage mit Stimmung oder Antrieb.
pub struct MoodWeek {
    pub start: String,
    pub mood: Option<f32>,
    pub drive: Option<f32>,
    pub days: u32,
}

/// `minutes` ist schon auf 10 Minuten gerundet.
pub struct SleepWeek {
    pub start: String,
    pub minutes: Option<u32>,
    pub days: u32,
}

pub struct Wait {
    pub task_id: String,
    pub due: u32,
    pub left: u32,
}

/// morgens 04–10, mittags 10–14, nachmittags 14–18, abends 18–22, nachts 22–04
pub enum DayPart {
    Morning,
    Midday,
    Afternoon,
    Evening,
    Night,
}

/// Je Kette: `med_id` ist der erste Eintrag, `latest_id` der neueste; ohne Einträge, die nie liefen.
pub struct Adherence {
    pub med_id: String,
    pub latest_id: String,
    pub due: u32,
    pub taken: u32,
}

/// `med_id` wie bei `Adherence`, `count` sind die Einnahmen bei Bedarf im Zeitraum.
pub struct AsNeededUse {
    pub med_id: String,
    pub count: u32,
}

/// `diff` ist schon auf eine Nachkommastelle gerundet.
pub struct Link {
    pub task_id: String,
    pub diff: f32,
    pub points: u32,
}

pub struct MilestoneHit {
    pub total: u32,
    pub day: String,
}

pub struct TriggerStat {
    pub word: String,
    pub count: u32,
    pub mean_strength: f32,
}

/// `mean_drop` ist die mittlere Abnahme, immer über 0, `count` zählt nur Einträge mit Stärke danach.
pub struct HelpStat {
    pub word: String,
    pub count: u32,
    pub mean_drop: f32,
}

/// `triggers` und `helped` je höchstens drei, jedes Stichwort erst ab drei Einträgen.
pub struct AnxietySummary {
    pub count: u32,
    pub mean_strength: f32,
    pub triggers: Vec<TriggerStat>,
    pub helped: Vec<HelpStat>,
}

/// `diff` nur ab drei vollständigen Einträgen und mittlerem Plus über 0, schon gerundet.
pub struct ActivityEffect {
    pub activity_id: String,
    pub complete: u32,
    pub diff: Option<f32>,
}

pub struct GoodWord {
    pub day: String,
    pub word: String,
}

pub struct GoodActivity {
    pub activity_id: String,
    pub day: String,
    pub before: u8,
    pub after: u8,
}

/// Genau eins von beiden ist gesetzt.
pub struct Good {
    pub word: Option<GoodWord>,
    pub activity: Option<GoodActivity>,
}

/// Je 7 Einträge ab Montag, `None` vor `first_day` und nach heute.
pub struct WeekReview {
    pub statuses: Vec<Option<DayStatus>>,
    pub done: u32,
    pub moods: Vec<Option<u8>>,
    pub good: Option<Good>,
}

/// `statuses` ein Eintrag je Tag von `first_day` bis heute. `anxiety` ist `None` ohne Einträge im Zeitraum.
pub struct Stats {
    pub statuses: Vec<DayStatus>,
    pub done_days: Vec<DoneBucket>,
    pub done_weeks: Vec<DoneBucket>,
    pub mood_weeks: Vec<MoodWeek>,
    pub sleep_weeks: Vec<SleepWeek>,
    pub waits: Vec<Wait>,
    pub time_of_day: Option<DayPart>,
    pub adherence: Vec<Adherence>,
    /// anders als `adherence` samt heute
    pub as_needed: Vec<AsNeededUse>,
    pub links: Vec<Link>,
    pub milestones: Vec<MilestoneHit>,
    pub anxiety: Option<AnxietySummary>,
    pub activities: Vec<ActivityEffect>,
}

/// Tagesstatus im Bericht, `Open` kommt nicht vor.
pub struct StatusCounts {
    pub reached: u32,
    pub rescued: u32,
    pub rest: u32,
    pub pause: u32,
    pub free: u32,
    pub missed: u32,
}

pub struct Report {
    pub days: StatusCounts,
    pub mood_weeks: Vec<MoodWeek>,
    pub adherence: Vec<Adherence>,
    pub as_needed: Vec<AsNeededUse>,
}

fn bucket(b: &stats::DoneBucket) -> DoneBucket {
    DoneBucket { start: b.start.to_string(), done: b.done }
}

fn mood_week(w: &stats::MoodWeek) -> MoodWeek {
    MoodWeek { start: w.start.to_string(), mood: w.mood, drive: w.drive, days: w.days }
}

pub(crate) fn sleep_week(w: &stats::SleepWeek) -> SleepWeek {
    SleepWeek { start: w.start.to_string(), minutes: w.minutes, days: w.days }
}

fn adherence(a: stats::Adherence) -> Adherence {
    Adherence { med_id: a.med_id, latest_id: a.latest_id, due: a.due, taken: a.taken }
}

fn as_needed_use(u: stats::AsNeededUse) -> AsNeededUse {
    AsNeededUse { med_id: u.med_id, count: u.count }
}

pub(crate) fn to_dose_change(c: &DoseChangeFact) -> Result<stats::DoseChangeFact, String> {
    Ok(stats::DoseChangeFact {
        id: c.id.clone(),
        med_id: c.med_id.clone(),
        day: parse_day(&c.day)?,
        from_dose: c.from_dose.clone(),
        from_pieces: c.from_pieces,
        from_plan: c.from_plan.clone(),
    })
}

pub(crate) fn to_input(input: StatsInput) -> Result<stats::StatsInput, String> {
    let tasks = input
        .tasks
        .iter()
        .map(|t| {
            Ok(stats::StatTask {
                id: t.id.clone(),
                facts: to_facts(&t.facts)?,
                done_at: t
                    .done_at
                    .iter()
                    .map(|d| {
                        let tz: Tz =
                            d.time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {}", d.time_zone))?;
                        Ok(stats::DoneAt { day: parse_day(&d.day)?, at: at(d.at_ms)?, tz, entered_later: d.entered_later })
                    })
                    .collect::<Result<_, String>>()?,
                homework: t.homework,
            })
        })
        .collect::<Result<_, String>>()?;

    Ok(stats::StatsInput {
        first_day: parse_day(&input.first_day)?,
        today: parse_day(&input.today)?,
        from: parse_day(&input.from)?,
        tasks,
        goals: input.goals.iter().map(to_goal).collect::<Result<_, _>>()?,
        goal_days: input.goal_days.iter().map(to_goal_day).collect::<Result<_, _>>()?,
        auto: input.auto.iter().map(to_auto).collect::<Result<_, _>>()?,
        events: input.events.iter().map(to_event).collect::<Result<_, _>>()?,
        meds: input.meds.iter().map(to_med).collect::<Result<_, _>>()?,
        meds_on: input.meds_on.iter().map(to_on).collect::<Result<_, _>>()?,
        moods: input
            .moods
            .into_iter()
            .map(|m| Ok(stats::MoodDay { day: parse_day(&m.day)?, mood: m.mood, drive: m.drive, word: m.word }))
            .collect::<Result<_, String>>()?,
        sleep: input
            .sleep
            .iter()
            .map(|s| {
                Ok(stats::SleepDay {
                    day: parse_day(&s.day)?,
                    minutes: s.minutes,
                    latency_min: s.latency_min,
                    rested: s.rested,
                })
            })
            .collect::<Result<_, String>>()?,
        anxiety: input
            .anxiety
            .into_iter()
            .map(|a| {
                Ok(stats::AnxietyFact {
                    day: parse_day(&a.day)?,
                    at: at(a.at_ms)?,
                    strength: a.strength,
                    minutes: a.minutes,
                    trigger: a.trigger,
                    helped: a.helped,
                    after: a.after,
                })
            })
            .collect::<Result<_, String>>()?,
        activities: input
            .activities
            .into_iter()
            .map(|a| {
                Ok(stats::ActivityFact {
                    activity_id: a.activity_id,
                    day: parse_day(&a.day)?,
                    before: a.before,
                    after: a.after,
                })
            })
            .collect::<Result<_, String>>()?,
        side_effects: input
            .side_effects
            .into_iter()
            .map(|e| Ok(stats::SideEffectFact { id: e.id, med_id: e.med_id, day: parse_day(&e.day)? }))
            .collect::<Result<_, String>>()?,
        dose_changes: input
            .dose_changes
            .iter()
            .map(to_dose_change)
            .collect::<Result<_, String>>()?,
        med_doses: input.med_doses.into_iter().map(|m| stats::MedDose { med_id: m.med_id, dose: m.dose }).collect(),
        consumption: input
            .consumption
            .iter()
            .map(|c| {
                Ok(stats::ConsumptionFact { day: parse_day(&c.day)?, kind: to_substance(&c.kind), amount: c.amount })
            })
            .collect::<Result<_, String>>()?,
        symptoms: input
            .symptoms
            .iter()
            .map(|s| {
                Ok(stats::SymptomFact { day: parse_day(&s.day)?, kind: to_complaint(&s.kind), strength: s.strength })
            })
            .collect::<Result<_, String>>()?,
        body: input
            .body
            .iter()
            .map(|b| Ok(stats::BodyFact { day: parse_day(&b.day)?, appetite: b.appetite, weight_g: b.weight_g }))
            .collect::<Result<_, String>>()?,
        elevated: input
            .elevated
            .iter()
            .map(|e| Ok(stats::ElevatedFact { day: parse_day(&e.day)?, yes: e.yes }))
            .collect::<Result<_, String>>()?,
        tension: input
            .tension
            .iter()
            .map(|t| Ok(stats::TensionFact { day: parse_day(&t.day)?, value: t.value }))
            .collect::<Result<_, String>>()?,
        diary: input
            .diary
            .into_iter()
            .map(|c| Ok(stats::DiaryFact { day: parse_day(&c.day)?, values: c.values, acted: c.acted }))
            .collect::<Result<_, String>>()?,
        ratings: input.ratings.into_iter().map(to_rating).collect::<Result<_, _>>()?,
        task_notes: input
            .task_notes
            .into_iter()
            .map(|n| Ok(stats::TaskNoteFact { task_id: n.task_id, day: parse_day(&n.day)? }))
            .collect::<Result<_, String>>()?,
        small: to_days(&input.small)?,
    })
}

pub(crate) fn to_subject(s: Subject) -> Result<stats::Subject, String> {
    match (s.task_id, s.activity_id) {
        (Some(id), None) => Ok(stats::Subject::Task(id)),
        (None, Some(id)) => Ok(stats::Subject::Activity(id)),
        _ => Err("Bewertung braucht genau eine Aufgabe oder Aktivität".into()),
    }
}

pub(crate) fn subject(s: stats::Subject) -> Subject {
    match s {
        stats::Subject::Task(id) => Subject { task_id: Some(id), activity_id: None },
        stats::Subject::Activity(id) => Subject { task_id: None, activity_id: Some(id) },
    }
}

pub(crate) fn to_rating(r: RatingFact) -> Result<stats::RatingFact, String> {
    Ok(stats::RatingFact {
        day: parse_day(&r.day)?,
        subject: to_subject(r.subject)?,
        mastery: r.mastery,
        pleasure: r.pleasure,
    })
}

pub fn stats(input: StatsInput) -> Result<Stats, String> {
    let st = stats::stats(&to_input(input)?);
    Ok(Stats {
        statuses: st.statuses.into_iter().map(day_status).collect(),
        done_days: st.done_days.iter().map(bucket).collect(),
        done_weeks: st.done_weeks.iter().map(bucket).collect(),
        mood_weeks: st.mood_weeks.iter().map(mood_week).collect(),
        sleep_weeks: st.sleep_weeks.iter().map(sleep_week).collect(),
        waits: st.waits.into_iter().map(|w| Wait { task_id: w.task_id, due: w.due, left: w.left }).collect(),
        time_of_day: st.time_of_day.map(|p| match p {
            stats::DayPart::Morning => DayPart::Morning,
            stats::DayPart::Midday => DayPart::Midday,
            stats::DayPart::Afternoon => DayPart::Afternoon,
            stats::DayPart::Evening => DayPart::Evening,
            stats::DayPart::Night => DayPart::Night,
        }),
        adherence: st.adherence.into_iter().map(adherence).collect(),
        as_needed: st.as_needed.into_iter().map(as_needed_use).collect(),
        links: st.links.into_iter().map(|l| Link { task_id: l.task_id, diff: l.diff, points: l.points }).collect(),
        milestones: st.milestones.iter().map(|m| MilestoneHit { total: m.total, day: m.day.to_string() }).collect(),
        anxiety: st.anxiety.map(|a| AnxietySummary {
            count: a.count,
            mean_strength: a.mean_strength,
            triggers: a
                .triggers
                .into_iter()
                .map(|t| TriggerStat { word: t.word, count: t.count, mean_strength: t.mean_strength })
                .collect(),
            helped: a
                .helped
                .into_iter()
                .map(|h| HelpStat { word: h.word, count: h.count, mean_drop: h.mean_drop })
                .collect(),
        }),
        activities: st
            .activities
            .into_iter()
            .map(|a| ActivityEffect { activity_id: a.activity_id, complete: a.complete, diff: a.diff })
            .collect(),
    })
}

/// Woche ab `monday` (`JJJJ-MM-TT`) bis höchstens heute.
pub fn week_review(input: StatsInput, monday: String) -> Result<WeekReview, String> {
    let monday = parse_day(&monday)?;
    let w = stats::week_review(&to_input(input)?, monday);
    Ok(WeekReview {
        statuses: w.statuses.into_iter().map(|st| st.map(day_status)).collect(),
        done: w.done,
        moods: w.moods.to_vec(),
        good: w.good.map(|g| match g {
            stats::Good::Word { day, word } => {
                Good { word: Some(GoodWord { day: day.to_string(), word }), activity: None }
            }
            stats::Good::Activity { activity_id, day, before, after } => Good {
                word: None,
                activity: Some(GoodActivity { activity_id, day: day.to_string(), before, after }),
            },
        }),
    })
}

/// Für das PDF: `input.from` bis einschließlich `to`, das höchstens gestern ist.
pub fn report(input: StatsInput, to: String) -> Result<Report, String> {
    let to = parse_day(&to)?;
    let r = stats::report(&to_input(input)?, to);
    let d = r.days;
    Ok(Report {
        days: StatusCounts {
            reached: d.reached,
            rescued: d.rescued,
            rest: d.rest,
            pause: d.pause,
            free: d.free,
            missed: d.missed,
        },
        mood_weeks: r.mood_weeks.iter().map(mood_week).collect(),
        adherence: r.adherence.into_iter().map(adherence).collect(),
        as_needed: r.as_needed.into_iter().map(as_needed_use).collect(),
    })
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::api::motivation::{DoneDay, RuleFrom};
    use crate::api::tasks::{RepeatKind, RepeatRule};

    pub(crate) fn input() -> StatsInput {
        StatsInput {
            first_day: "2026-12-07".into(),
            today: "2026-12-09".into(),
            from: "2026-12-01".into(),
            tasks: vec![StatTask {
                id: "a".into(),
                facts: TaskFacts {
                    rules: vec![RuleFrom {
                        from_day: "2026-12-07".into(),
                        rule: RepeatRule { kind: RepeatKind::Daily, weekdays: 0, per_week: 0, every_n: 0 },
                    }],
                    start_day: "2026-12-07".into(),
                    deleted_day: None,
                    done: vec![DoneDay { day: "2026-12-07".into(), with_proof: false }],
                    aways: vec![],
                },
                // 2026-12-07 15:00 in Berlin
                done_at: vec![DoneAt {
                    day: "2026-12-07".into(),
                    at_ms: 1_796_652_000_000,
                    time_zone: "Europe/Berlin".into(),
                    entered_later: false,
                }],
                homework: false,
            }],
            goals: vec![],
            goal_days: vec![],
            auto: vec![],
            events: vec![],
            meds: vec![],
            meds_on: vec![],
            moods: vec![MoodDay { day: "2026-12-09".into(), mood: Some(4), drive: None, word: Some("Sonne".into()) }],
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

    #[test]
    fn tage_und_wochen_als_text() {
        let st = stats(input()).unwrap();
        assert_eq!(st.statuses.len(), 3);
        assert!(matches!(st.statuses[2], DayStatus::Open));
        let days: Vec<(&str, u32)> = st.done_days.iter().map(|b| (b.start.as_str(), b.done)).collect();
        assert_eq!(days, [("2026-12-07", 1), ("2026-12-08", 0)]);
        assert_eq!(st.mood_weeks[0].start, "2026-12-07");
        assert_eq!(st.mood_weeks[0].mood, Some(4.0));
    }

    #[test]
    fn angst_mit_ausloeser_und_abnahme() {
        let mut inp = input();
        let fear = |helped: Option<&str>, after| AnxietyFact {
            day: "2026-12-07".into(),
            at_ms: 1_796_652_000_000,
            strength: 6,
            minutes: None,
            trigger: Some("Bahn".into()),
            helped: helped.map(String::from),
            after,
        };
        inp.anxiety = (0..3).map(|_| fear(Some("Atmen"), Some(4))).chain([fear(None, None)]).collect();
        let a = stats(inp).unwrap().anxiety.unwrap();
        let (t, h) = (&a.triggers[0], &a.helped[0]);
        assert_eq!((t.word.as_str(), t.count, t.mean_strength), ("Bahn", 4, 6.0));
        assert_eq!((h.word.as_str(), h.count, h.mean_drop), ("Atmen", 3, 2.0));
    }

    #[test]
    fn bericht_bis_einschliesslich_to() {
        let r = report(input(), "2026-12-08".into()).unwrap();
        assert_eq!((r.days.reached, r.days.missed, r.days.free), (1, 1, 0));
        assert_eq!(r.mood_weeks[0].mood, None);
        assert_eq!(report(input(), "8.12.".into()).err().unwrap(), "ungültiger Tag: 8.12.");
    }

    #[test]
    fn wochenrueckblick_mit_wort() {
        let w = week_review(input(), "2026-12-07".into()).unwrap();
        assert_eq!(w.statuses.len(), 7);
        assert!(matches!(w.statuses[2], Some(DayStatus::Open)));
        assert!(w.statuses[3].is_none());
        assert_eq!(w.done, 1);
        let good = w.good.unwrap();
        let word = good.word.unwrap();
        assert_eq!((word.day.as_str(), word.word.as_str()), ("2026-12-09", "Sonne"));
        assert!(good.activity.is_none());
    }

    #[test]
    fn fehler_kommen_als_text_an() {
        let mut inp = input();
        inp.tasks[0].done_at[0].time_zone = "Mond/Krater".into();
        assert_eq!(stats(inp).err().unwrap(), "unbekannte Zeitzone: Mond/Krater");
        let mut inp = input();
        inp.from = "2026-12-32".into();
        assert_eq!(stats(inp).err().unwrap(), "ungültiger Tag: 2026-12-32");
    }
}
