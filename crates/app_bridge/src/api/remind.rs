use chrono_tz::Tz;
use domain::remind;
use flutter_rust_bridge::frb;

use crate::api::motivation::{
    at, minute, parse_day, to_auto, to_days, to_event, to_facts, to_goal, to_goal_day, to_med, to_on, AutoFrom,
    GoalDay, GoalFrom, MedFacts, MotivationEvent, OnFrom, TaskFacts,
};
use crate::api::wake::{to_alarm, WakeAlarm};

pub enum Level {
    Off,
    Gentle,
    Normal,
    Persistent,
}

#[frb]
pub struct RemindTask {
    pub id: String,
    pub facts: TaskFacts,
    pub level: Level,
    pub time_min: Option<u16>,
    /// „Rezept holen“, erinnert auch in der kleineren Ansicht
    #[frb(default = false)]
    pub order: bool,
}

pub struct Busy {
    pub from_ms: i64,
    pub to_ms: i64,
}

/// Ein Termin aus schritt, leer wenn der Bereich Termine aus ist. `id` kommt in `Ping.task_ids` zurück.
pub struct PrepFact {
    pub id: String,
    pub at_ms: i64,
}

/// Eine laufende oder abgelaufene Fokus-Sitzung, `day` ist der App-Tag ihres Abschlusses.
pub struct FocusFact {
    pub task_id: String,
    pub day: String,
    pub ends_at_ms: i64,
}

/// Zeiten in Millisekunden seit Epoch, Minuten ab lokaler Mitternacht. Der Rest wie bei `standing`.
#[frb]
pub struct RemindInput {
    pub now_ms: i64,
    pub time_zone: String,
    pub day_start_min: u16,
    pub quiet_from_min: u16,
    pub quiet_to_min: u16,
    pub first_day: String,
    pub goals: Vec<GoalFrom>,
    pub goal_days: Vec<GoalDay>,
    pub auto: Vec<AutoFrom>,
    pub events: Vec<MotivationEvent>,
    pub reminders_on: bool,
    pub tasks: Vec<RemindTask>,
    pub busy: Vec<Busy>,
    pub meds: Vec<MedFacts>,
    pub meds_on: Vec<OnFrom>,
    pub preps: Vec<PrepFact>,
    /// die eingeschalteten Wecker, leer wenn der Wecker aus ist
    pub alarms: Vec<WakeAlarm>,
    /// wann heute ein Wecker beendet wurde
    pub alarm_off_ms: Option<i64>,
    /// wann die App heute zum ersten Mal offen war
    pub opened_ms: Option<i64>,
    #[frb(default = "const []")]
    pub small: Vec<String>,
    pub focus: Option<FocusFact>,
}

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

/// `evening` ist gesetzt, sobald der Abendhinweis im Bündel steckt, auch wenn `kind` etwas anderes ist.
pub struct Ping {
    pub at_ms: i64,
    pub id: i32,
    pub kind: PingKind,
    pub evening: bool,
    pub task_ids: Vec<String>,
    pub count: u16,
}

/// Zu jedem Ping aus `plan` die IDs der Mittel, in derselben Reihenfolge.
pub fn ping_meds(input: RemindInput) -> Result<Vec<Vec<String>>, String> {
    Ok(remind::ping_meds(&to_input(input)?))
}

fn to_input(input: RemindInput) -> Result<remind::RemindInput, String> {
    let tz: Tz = input
        .time_zone
        .parse()
        .map_err(|_| format!("unbekannte Zeitzone: {}", input.time_zone))?;
    let tasks = input
        .tasks
        .iter()
        .map(|t| {
            Ok(remind::RemindTask {
                id: t.id.clone(),
                facts: to_facts(&t.facts)?,
                level: match t.level {
                    Level::Off => remind::Level::Off,
                    Level::Gentle => remind::Level::Gentle,
                    Level::Normal => remind::Level::Normal,
                    Level::Persistent => remind::Level::Persistent,
                },
                time_min: t.time_min.map(minute).transpose()?,
                order: t.order,
            })
        })
        .collect::<Result<_, String>>()?;

    Ok(remind::RemindInput {
        now_utc: at(input.now_ms)?,
        tz,
        day_start_min: minute(input.day_start_min)?,
        quiet_from_min: minute(input.quiet_from_min)?,
        quiet_to_min: minute(input.quiet_to_min)?,
        first_day: parse_day(&input.first_day)?,
        goals: input.goals.iter().map(to_goal).collect::<Result<_, _>>()?,
        goal_days: input.goal_days.iter().map(to_goal_day).collect::<Result<_, _>>()?,
        auto: input.auto.iter().map(to_auto).collect::<Result<_, _>>()?,
        events: input.events.iter().map(to_event).collect::<Result<_, _>>()?,
        reminders_on: input.reminders_on,
        tasks,
        busy: input.busy.iter().map(|b| Ok((at(b.from_ms)?, at(b.to_ms)?))).collect::<Result<_, String>>()?,
        meds: input.meds.iter().map(to_med).collect::<Result<_, _>>()?,
        meds_on: input.meds_on.iter().map(to_on).collect::<Result<_, _>>()?,
        preps: input
            .preps
            .iter()
            .map(|p| Ok(remind::PrepFact { id: p.id.clone(), at: at(p.at_ms)? }))
            .collect::<Result<_, String>>()?,
        alarms: input.alarms.into_iter().filter_map(to_alarm).collect(),
        alarm_off: input.alarm_off_ms.map(at).transpose()?,
        opened: input.opened_ms.map(at).transpose()?,
        small: to_days(&input.small)?,
        focus: input
            .focus
            .map(|f| Ok::<_, String>(remind::FocusFact { task_id: f.task_id, day: parse_day(&f.day)?, ends_at: at(f.ends_at_ms)? }))
            .transpose()?,
    })
}

pub fn plan(input: RemindInput) -> Result<Vec<Ping>, String> {
    Ok(remind::plan(&to_input(input)?)
        .into_iter()
        .map(|p| Ping {
            at_ms: p.at_utc.timestamp_millis(),
            id: p.id,
            kind: match p.kind {
                remind::PingKind::Task => PingKind::Task,
                remind::PingKind::Followup => PingKind::Followup,
                remind::PingKind::Evening => PingKind::Evening,
                remind::PingKind::Sparse => PingKind::Sparse,
                remind::PingKind::Med => PingKind::Med,
                remind::PingKind::MedQuiet => PingKind::MedQuiet,
                remind::PingKind::Stock => PingKind::Stock,
                remind::PingKind::Prep => PingKind::Prep,
                remind::PingKind::Focus => PingKind::Focus,
            },
            evening: p.evening,
            task_ids: p.task_ids,
            count: p.count,
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::motivation::RuleFrom;
    use crate::api::tasks::{RepeatKind, RepeatRule};

    fn input(time_min: Option<u16>) -> RemindInput {
        RemindInput {
            // 2026-12-08 07:00 in Berlin
            now_ms: 1_796_709_600_000,
            time_zone: "Europe/Berlin".into(),
            day_start_min: 240,
            quiet_from_min: 22 * 60,
            quiet_to_min: 8 * 60,
            first_day: "2026-12-07".into(),
            goals: vec![GoalFrom { from_day: "2026-12-07".into(), goal: 1 }],
            goal_days: vec![],
            auto: vec![],
            events: vec![],
            reminders_on: true,
            tasks: vec![RemindTask {
                id: "a".into(),
                facts: TaskFacts {
                    rules: vec![RuleFrom {
                        from_day: "2026-12-07".into(),
                        rule: RepeatRule { kind: RepeatKind::Daily, weekdays: 0, per_week: 0, every_n: 0 },
                    }],
                    start_day: "2026-12-07".into(),
                    deleted_day: None,
                    done: vec![],
                    aways: vec![],
                },
                level: Level::Gentle,
                time_min,
                order: false,
            }],
            busy: vec![],
            meds: vec![],
            meds_on: vec![],
            preps: vec![],
            alarms: vec![],
            alarm_off_ms: None,
            opened_ms: None,
            small: vec![],
            focus: None,
        }
    }

    #[test]
    fn zeiten_als_millisekunden() {
        let pings = plan(input(Some(10 * 60))).unwrap();
        let first = &pings[0];
        assert_eq!(first.at_ms, 1_796_720_400_000);
        assert_eq!(first.id, 341_000);
        assert!(matches!(first.kind, PingKind::Task));
        assert_eq!(first.task_ids, ["a"]);
    }

    #[test]
    fn termin_schiebt_den_ping() {
        let mut inp = input(Some(10 * 60));
        inp.busy = vec![Busy { from_ms: 1_796_720_400_000, to_ms: 1_796_724_000_000 }];
        assert_eq!(plan(inp).unwrap()[0].at_ms, 1_796_724_000_000);
    }

    #[test]
    fn termin_kommt_zwei_stunden_vorher() {
        let mut inp = input(None);
        inp.tasks.clear();
        // 2026-12-08 14:00 in Berlin
        inp.preps = vec![PrepFact { id: "t".into(), at_ms: 1_796_734_800_000 }];
        let pings = plan(inp).unwrap();
        assert_eq!(pings.len(), 1);
        assert!(matches!(pings[0].kind, PingKind::Prep));
        assert_eq!((pings[0].at_ms, pings[0].id), (1_796_727_600_000, 341_880));
        assert_eq!(pings[0].task_ids, ["t"]);
    }

    #[test]
    fn fokus_kommt_zum_ende() {
        let mut inp = input(Some(10 * 60));
        // 2026-12-08 09:00 in Berlin
        inp.focus = Some(FocusFact { task_id: "a".into(), day: "2026-12-08".into(), ends_at_ms: 1_796_716_800_000 });
        let pings = plan(inp).unwrap();
        assert!(matches!(pings[0].kind, PingKind::Focus));
        assert_eq!((pings[0].at_ms, pings[0].id), (1_796_716_800_000, 341_888));
        assert_eq!(pings[0].task_ids, ["a"]);
        assert_eq!(pings[1].id, 342_000);
    }

    #[test]
    fn fehler_kommen_als_text_an() {
        let mut inp = input(None);
        inp.time_zone = "Mond/Krater".into();
        assert_eq!(plan(inp).err().unwrap(), "unbekannte Zeitzone: Mond/Krater");
        assert_eq!(plan(input(Some(1440))).err().unwrap(), "Minute außerhalb 0–1439: 1440");
    }
}
