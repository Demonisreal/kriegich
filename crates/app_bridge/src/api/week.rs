use chrono::{Days, NaiveDate, Weekday};
use domain::{load, week};

use crate::api::household::Chore;
use crate::api::tasks::parse_day;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Load {
    Little,
    Some,
    Much,
}

pub struct DayBusy {
    pub day: String,
    pub minutes: u32,
}

/// `free` ist der Ruhetag, 1 Montag bis 7 Sonntag, 0 heißt keiner. `planned` sind Tage, an denen schon ein Gericht steht,
/// `small` Tage der kleineren Ansicht.
pub struct WeekAsk {
    pub today: String,
    pub quiet: bool,
    pub load: Load,
    pub free: u8,
    pub busy: Vec<DayBusy>,
    pub chores: Vec<Chore>,
    pub dishes: Vec<String>,
    pub planned: Vec<String>,
    pub small: Vec<String>,
}

/// Entweder `chore` oder `dish`.
#[derive(Debug, PartialEq)]
pub struct WeekEntry {
    pub day: String,
    pub chore: Option<String>,
    pub dish: Option<String>,
}

pub struct WeekPlan {
    pub from: String,
    pub to: String,
    pub entries: Vec<WeekEntry>,
}

pub(crate) fn to_load(load: Load) -> load::Load {
    match load {
        Load::Little => load::Load::Little,
        Load::Some => load::Load::Some,
        Load::Much => load::Load::Much,
    }
}

pub(crate) fn to_busy(busy: &[DayBusy]) -> Result<Vec<(NaiveDate, u32)>, String> {
    busy.iter().map(|b| Ok((parse_day(&b.day)?, b.minutes))).collect()
}

fn week_chores(chores: Vec<Chore>) -> Result<Vec<week::WeekChore>, String> {
    chores
        .into_iter()
        .map(|c| {
            let done = c.done.iter().map(|d| parse_day(d)).collect::<Result<Vec<_>, _>>()?;
            let due = match done.iter().max() {
                Some(last) => *last + Days::new(c.every.into()),
                None => parse_day(&c.start)?,
            };
            Ok(week::WeekChore { id: c.id, due, minutes: c.minutes })
        })
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn load_from(drive: Option<u8>) -> Load {
    match load::load_from(drive) {
        load::Load::Little => Load::Little,
        load::Load::Some => Load::Some,
        load::Load::Much => Load::Much,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn week_plan(ask: WeekAsk) -> Result<WeekPlan, String> {
    let free = match ask.free {
        0 => None,
        n => Some(Weekday::try_from(n - 1).map_err(|_| format!("kein Wochentag: {n}"))?),
    };
    let plan = week::week_plan(&week::WeekAsk {
        today: parse_day(&ask.today)?,
        quiet: ask.quiet,
        done_today: ask.chores.iter().any(|c| c.done.contains(&ask.today)),
        load: to_load(ask.load),
        free,
        busy: to_busy(&ask.busy)?,
        chores: week_chores(ask.chores)?,
        dishes: ask.dishes,
        planned: ask.planned.iter().map(|d| parse_day(d)).collect::<Result<_, _>>()?,
        small: ask.small.iter().map(|d| parse_day(d)).collect::<Result<_, _>>()?,
    });
    let entries = plan.entries.into_iter().map(|e| {
        let (chore, dish) = match e.what {
            week::WeekWhat::Chore(id) => (Some(id), None),
            week::WeekWhat::Dish(id) => (None, Some(id)),
        };
        WeekEntry { day: e.day.to_string(), chore, dish }
    });
    Ok(WeekPlan { from: plan.from.to_string(), to: plan.to.to_string(), entries: entries.collect() })
}

/// Sachen für „Etwas anderes“, die bis `by` dran sind.
#[flutter_rust_bridge::frb(sync)]
pub fn week_others(chores: Vec<Chore>, load: Load, by: String) -> Result<Vec<String>, String> {
    Ok(week::others(&week_chores(chores)?, to_load(load), parse_day(&by)?))
}

/// Die geplante Sache für heute, `planned` in der Reihenfolge des Plans. `None` heißt, `chore_pick` sucht aus.
#[flutter_rust_bridge::frb(sync)]
pub fn chore_today(
    chores: Vec<Chore>,
    planned: Vec<String>,
    today: String,
    drive: Option<u8>,
    off: bool,
    skipped: Vec<String>,
) -> Option<String> {
    let minutes = |id: &String| chores.iter().find(|c| c.id == *id).map(|c| (c.id.clone(), c.minutes));
    week::chore_today(&week::TodayAsk {
        planned: planned.iter().filter_map(minutes).collect(),
        drive,
        off,
        done_today: chores.iter().any(|c| c.done.contains(&today)),
        skipped,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn chore(id: &str, every: u16, start: &str, done: &[&str]) -> Chore {
        Chore {
            id: id.into(),
            every,
            minutes: Some(5),
            start: start.into(),
            done: done.iter().map(|d| d.to_string()).collect(),
        }
    }

    fn ask(free: u8, chores: Vec<Chore>) -> WeekAsk {
        WeekAsk {
            today: "2026-12-27".into(),
            quiet: false,
            load: Load::Some,
            free,
            busy: vec![DayBusy { day: "2026-12-28".into(), minutes: 300 }],
            chores,
            dishes: vec!["chili".into()],
            planned: vec![],
            small: vec![],
        }
    }

    #[test]
    fn woche_mit_tagen_als_text() {
        // zuletzt am 22., nach sieben Tagen also am 29. wieder dran
        let sink = chore("a", 7, "2026-12-01", &["2026-12-10", "2026-12-22"]);
        let plan = week_plan(ask(7, vec![sink])).unwrap();
        assert_eq!((plan.from.as_str(), plan.to.as_str()), ("2026-12-28", "2027-01-03"));
        let entry = |day: &str, chore: Option<&str>, dish: Option<&str>| WeekEntry {
            day: day.into(),
            chore: chore.map(Into::into),
            dish: dish.map(Into::into),
        };
        assert_eq!(plan.entries, [
            entry("2026-12-29", Some("a"), None),
            entry("2026-12-29", None, Some("chili")),
        ]);
    }

    #[test]
    fn ruhetag_null_bis_sieben() {
        assert!(week_plan(ask(0, vec![])).is_ok());
        assert_eq!(week_plan(ask(8, vec![])).err().unwrap(), "kein Wochentag: 8");
    }

    #[test]
    fn geplantes_kommt_zuerst() {
        let today = |planned: &[&str], done: &[&str]| {
            let chores = vec![chore("a", 7, "2026-12-01", done), chore("b", 7, "2026-12-01", &[])];
            let planned = planned.iter().map(|p| p.to_string()).collect();
            chore_today(chores, planned, "2026-12-28".into(), None, false, vec![])
        };
        assert_eq!(today(&["weg", "b"], &[]).as_deref(), Some("b"));
        assert_eq!(today(&["b"], &["2026-12-28"]), None);
        assert_eq!(today(&[], &[]), None);
    }
}
