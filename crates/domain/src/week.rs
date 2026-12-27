use chrono::{Datelike, NaiveDate, Weekday};

use crate::household::{LOW_DRIVE, SHORT_MIN};
use crate::load::{HALF_DAY_MIN, Load, busy_on, room, spread};

const UNKNOWN_MIN: u16 = 20;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WeekChore {
    pub id: String,
    pub due: NaiveDate,
    pub minutes: Option<u16>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WeekAsk {
    pub today: NaiveDate,
    pub quiet: bool,
    pub done_today: bool,
    pub load: Load,
    pub free: Option<Weekday>,
    pub busy: Vec<(NaiveDate, u32)>,
    pub chores: Vec<WeekChore>,
    pub dishes: Vec<String>,
    pub planned: Vec<NaiveDate>,
    /// Tage der kleineren Ansicht, dort liegt nichts
    pub small: Vec<NaiveDate>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WeekWhat {
    Chore(String),
    Dish(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WeekEntry {
    pub day: NaiveDate,
    pub what: WeekWhat,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WeekPlan {
    pub from: NaiveDate,
    pub to: NaiveDate,
    pub entries: Vec<WeekEntry>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TodayAsk {
    pub planned: Vec<(String, Option<u16>)>,
    pub drive: Option<u8>,
    pub off: bool,
    pub done_today: bool,
    pub skipped: Vec<String>,
}

pub fn week_plan(ask: &WeekAsk) -> WeekPlan {
    let tomorrow = ask.quiet || ask.today.weekday() == Weekday::Sun;
    let from = if tomorrow { ask.today.succ_opt().unwrap() } else { ask.today };
    let to = from.week(Weekday::Mon).last_day();
    let days: Vec<NaiveDate> = from.iter_days().take_while(|d| *d <= to).filter(|d| !ask.small.contains(d)).collect();
    let rests = |day: NaiveDate| ask.free == Some(day.weekday());
    let (most_dishes, most_chores): (usize, usize) = match ask.load {
        Load::Little => (1, 3),
        Load::Some => (2, 5),
        Load::Much => (3, 6),
    };

    let (taken, open): (Vec<NaiveDate>, Vec<NaiveDate>) = days.iter().copied().partition(|d| ask.planned.contains(d));
    let kitchen: Vec<NaiveDate> =
        open.into_iter().filter(|d| !rests(*d) && busy_on(&ask.busy, *d) < HALF_DAY_MIN).collect();
    let most = ask.dishes.len().min(most_dishes.saturating_sub(taken.len()));
    let cooking: Vec<NaiveDate> = spread(kitchen.len(), most).into_iter().map(|i| kitchen[i]).collect();

    let cooks = |day: &NaiveDate| taken.contains(day) || cooking.contains(day);
    let kept_free =
        |day: &NaiveDate| ask.load == Load::Little && cooks(day) || ask.done_today && *day == ask.today;
    let slots: Vec<(NaiveDate, u16)> = days
        .iter()
        .filter(|d| !kept_free(d))
        .map(|d| (*d, room(ask.load, busy_on(&ask.busy, *d), rests(*d))))
        .filter(|(_, room)| *room > 0)
        .collect();
    let widest = slots.iter().map(|(_, room)| *room).max().unwrap_or(0);
    let mut waiting: Vec<(NaiveDate, &str, u16)> = ask
        .chores
        .iter()
        .map(|c| (c.due, c.id.as_str(), c.minutes.unwrap_or(UNKNOWN_MIN)))
        .filter(|(due, _, minutes)| *due <= to && *minutes <= widest)
        .collect();
    waiting.sort_unstable();

    let mut entries = Vec::new();
    for i in spread(slots.len(), waiting.len().min(most_chores)) {
        let (day, room) = slots[i];
        if let Some(next) = waiting.iter().position(|(due, _, minutes)| *due <= day && *minutes <= room) {
            entries.push(WeekEntry { day, what: WeekWhat::Chore(waiting.remove(next).1.to_string()) });
        }
    }
    let meals = cooking.iter().zip(&ask.dishes);
    entries.extend(meals.map(|(day, id)| WeekEntry { day: *day, what: WeekWhat::Dish(id.clone()) }));
    entries.sort_by_key(|e| e.day);
    WeekPlan { from, to, entries }
}

pub fn chore_today(ask: &TodayAsk) -> Option<String> {
    if ask.off || ask.done_today {
        return None;
    }
    let short = ask.drive.is_some_and(|d| d <= LOW_DRIVE);
    let fits = |minutes: Option<u16>| !short || minutes.is_some_and(|min| min <= SHORT_MIN);
    ask.planned.iter().find(|(id, minutes)| fits(*minutes) && !ask.skipped.contains(id)).map(|(id, _)| id.clone())
}

/// Für „Etwas anderes“: bis `by` dran und kurz genug für einen Tag ohne Termine, wie in `week_plan` sortiert.
pub fn others(chores: &[WeekChore], load: Load, by: NaiveDate) -> Vec<String> {
    let most = room(load, 0, false);
    let mut fitting: Vec<(NaiveDate, &str)> = chores
        .iter()
        .filter(|c| c.due <= by && c.minutes.unwrap_or(UNKNOWN_MIN) <= most)
        .map(|c| (c.due, c.id.as_str()))
        .collect();
    fitting.sort_unstable();
    fitting.into_iter().map(|(_, id)| id.to_string()).collect()
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use chrono::Days;
    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::load::tests::CaseLoad;
    use crate::motivation::tests::day;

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
        WeekPlan(PlanArgs),
        ChoreToday(TodayArgs),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PlanArgs {
        today: String,
        #[serde(default)]
        quiet: bool,
        #[serde(default)]
        done_today: bool,
        load: CaseLoad,
        free: Option<String>,
        busy: Vec<(String, u32)>,
        chores: Vec<CaseChore>,
        dishes: Vec<String>,
        planned: Vec<String>,
        #[serde(default)]
        small: Vec<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseChore {
        id: String,
        due: String,
        minutes: Option<u16>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct TodayArgs {
        planned: Vec<(String, Option<u16>)>,
        drive: Option<u8>,
        off: bool,
        done_today: bool,
        skipped: Vec<String>,
    }

    impl PlanArgs {
        fn ask(self) -> WeekAsk {
            WeekAsk {
                today: day(&self.today),
                quiet: self.quiet,
                done_today: self.done_today,
                load: self.load.into(),
                free: self.free.map(|d| d.parse().unwrap()),
                busy: self.busy.iter().map(|(d, min)| (day(d), *min)).collect(),
                chores: self
                    .chores
                    .into_iter()
                    .map(|c| WeekChore { id: c.id, due: day(&c.due), minutes: c.minutes })
                    .collect(),
                dishes: self.dishes,
                planned: self.planned.iter().map(|d| day(d)).collect(),
                small: self.small.iter().map(|d| day(d)).collect(),
            }
        }
    }

    fn run(call: Call) -> Value {
        match call {
            Call::WeekPlan(a) => {
                let plan = week_plan(&a.ask());
                let row = |e: &WeekEntry| match &e.what {
                    WeekWhat::Chore(id) => json!([e.day.to_string(), "chore", id]),
                    WeekWhat::Dish(id) => json!([e.day.to_string(), "dish", id]),
                };
                let entries: Vec<Value> = plan.entries.iter().map(row).collect();
                json!({ "from": plan.from.to_string(), "to": plan.to.to_string(), "entries": entries })
            }
            Call::ChoreToday(a) => chore_today(&TodayAsk {
                planned: a.planned,
                drive: a.drive,
                off: a.off,
                done_today: a.done_today,
                skipped: a.skipped,
            })
            .into(),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/week");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 47);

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
    fn etwas_anderes_nach_faelligkeit_und_kraft() {
        let chore = |id: &str, due: &str, minutes| WeekChore { id: id.into(), due: day(due), minutes };
        let chores = [
            chore("b", "2026-12-27", Some(5)),
            chore("a", "2026-12-27", Some(20)),
            chore("lang", "2026-12-01", Some(30)),
            chore("ohne", "2026-12-20", None),
            chore("spaeter", "2027-01-04", Some(5)),
        ];
        let by = day("2027-01-03");
        assert_eq!(others(&chores, Load::Little, by), ["b"]);
        assert_eq!(others(&chores, Load::Some, by), ["ohne", "a", "b"]);
        assert_eq!(others(&chores, Load::Much, by), ["lang", "ohne", "a", "b"]);
    }

    #[test]
    fn nie_mehr_als_der_tag_hergibt() {
        let start = day("2026-12-21");
        let minutes = [Some(5), Some(40), None, Some(10), Some(20), Some(15), Some(5)];
        let chores: Vec<WeekChore> = (0..)
            .zip(minutes)
            .map(|(i, minutes)| WeekChore { id: format!("s{i}"), due: start + Days::new(2 * i), minutes })
            .collect();
        for today in start.iter_days().take(14) {
            for load in [Load::Little, Load::Some, Load::Much] {
                for turn in 0..5 {
                    let minutes = [0, 130, 300, 60, 240].into_iter().cycle().skip(turn);
                    let busy: Vec<_> = today.iter_days().take(8).zip(minutes).collect();
                    let plan = week_plan(&WeekAsk {
                        today,
                        quiet: turn == 1,
                        done_today: turn == 2,
                        load,
                        free: Some(Weekday::Sun),
                        busy: busy.clone(),
                        chores: chores.clone(),
                        dishes: ["Chili", "Curry", "Suppe"].map(String::from).to_vec(),
                        planned: vec![],
                        small: vec![],
                    });
                    assert_eq!(plan.to.weekday(), Weekday::Sun);
                    let (mut days, mut ids) = (vec![], vec![]);
                    for WeekEntry { day, what } in &plan.entries {
                        assert!((plan.from..=plan.to).contains(day) && day.weekday() != Weekday::Sun);
                        if let WeekWhat::Chore(id) = what {
                            let chore = chores.iter().find(|c| c.id == *id).unwrap();
                            assert!(chore.due <= *day && !days.contains(day) && !ids.contains(id), "{today} {plan:?}");
                            let room = room(load, busy_on(&busy, *day), false);
                            assert!(chore.minutes.unwrap_or(20) <= room, "{today} {id}");
                            days.push(*day);
                            ids.push(id.clone());
                        }
                    }
                }
            }
        }
    }
}
