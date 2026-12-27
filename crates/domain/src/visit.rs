use std::cmp::Reverse;
use std::collections::BTreeMap;

use chrono::{DateTime, Days, NaiveDate, TimeDelta, Utc};

use crate::load::{Load, busy_on, room};

const AIR_MIN: u32 = 15;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Serve {
    Nothing,
    Coffee,
    Meal,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Step {
    pub id: String,
    pub minutes: u16,
    pub must: bool,
    pub early: u8,
    pub late: u8,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VisitAsk {
    pub at: NaiveDate,
    pub today: NaiveDate,
    pub load: Load,
    pub must_only: bool,
    pub busy: Vec<(NaiveDate, u32)>,
    pub steps: Vec<Step>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct VisitPlan {
    pub steps: Vec<(NaiveDate, String)>,
    pub spare: Vec<String>,
}

pub fn steps_for(serve: Serve, repair: bool) -> Vec<Step> {
    let step = |id: &str, minutes, must, early, late| Step { id: id.to_string(), minutes, must, early, late };
    let air = step("Lüften", 5, true, 0, 0);
    if repair {
        return vec![step("Platz zum Arbeiten freiräumen", 10, true, 1, 0), air];
    }
    let mut steps = Vec::new();
    if serve != Serve::Nothing {
        steps.push(step("Einkaufen", 45, true, 3, 1));
    }
    steps.extend([
        step("Platz zum Sitzen freiräumen", 10, true, 2, 0),
        step("Bad kurz putzen", 10, true, 1, 0),
        step("Müll rausbringen", 5, true, 1, 0),
        step("Staubsaugen", 15, false, 2, 1),
        step("Küche aufräumen", 15, false, 1, 0),
        step("Flur freiräumen", 5, false, 1, 0),
        step("Frisches Handtuch hinhängen", 5, false, 1, 0),
    ]);
    if serve == Serve::Meal {
        steps.push(step("Kochen", 60, true, 0, 0));
    }
    steps.push(air);
    steps
}

pub fn visit_plan(ask: &VisitAsk) -> VisitPlan {
    let mut plan = VisitPlan::default();
    if ask.at < ask.today {
        return plan;
    }
    let must_only = ask.must_only || ask.at == ask.today;
    let mut order: Vec<(usize, &Step)> = ask.steps.iter().enumerate().filter(|(_, s)| s.must || !must_only).collect();
    order.sort_by_key(|(_, s)| (!s.must, s.early - s.late));

    let ahead = ask.today.iter_days().take_while(|d| *d <= ask.at);
    let mut left: BTreeMap<NaiveDate, i32> =
        ahead.map(|d| (d, room(ask.load, busy_on(&ask.busy, d), false).into())).collect();
    let mut placed = Vec::new();
    for (row, step) in order {
        let window = left.range(ask.at - Days::new(step.early.into())..=ask.at - Days::new(step.late.into()));
        let minutes = i32::from(step.minutes);
        let day = match window.clone().find(|(_, left)| **left >= minutes) {
            Some((day, _)) => *day,
            None if step.must => window.min_by_key(|(_, left)| Reverse(**left)).map_or(ask.today, |(day, _)| *day),
            None => {
                plan.spare.push(step.id.clone());
                continue;
            }
        };
        *left.get_mut(&day).unwrap() -= minutes;
        placed.push((day, !step.must, row));
    }
    placed.sort_unstable();
    plan.steps = placed.into_iter().map(|(day, _, row)| (day, ask.steps[row].id.clone())).collect();
    plan
}

pub fn begin_at(at: DateTime<Utc>, minutes: u16) -> DateTime<Utc> {
    at - TimeDelta::minutes((u32::from(minutes) + AIR_MIN).into())
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use chrono_tz::Tz;
    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::load::tests::CaseLoad;
    use crate::motivation::tests::{day, local};
    use crate::{clock, local_day};

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case", deny_unknown_fields)]
    enum Call {
        StepsFor { serve: CaseServe, repair: bool },
        VisitPlan(PlanArgs),
        BeginAt { at: String, minutes: u16 },
    }

    #[derive(Deserialize, Clone, Copy)]
    #[serde(rename_all = "snake_case")]
    enum CaseServe {
        Nothing,
        Coffee,
        Meal,
    }

    type CaseStep = (String, u16, bool, u8, u8);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PlanArgs {
        at: String,
        today: String,
        load: CaseLoad,
        must_only: bool,
        busy: Vec<(String, u32)>,
        serve: Option<CaseServe>,
        #[serde(default)]
        repair: bool,
        #[serde(default)]
        steps: Vec<CaseStep>,
    }

    fn served(serve: CaseServe, repair: bool) -> Vec<Step> {
        let serve = match serve {
            CaseServe::Nothing => Serve::Nothing,
            CaseServe::Coffee => Serve::Coffee,
            CaseServe::Meal => Serve::Meal,
        };
        steps_for(serve, repair)
    }

    fn at(s: &str) -> DateTime<Utc> {
        s.parse().unwrap_or_else(|_| panic!("keine Zeit: {s}"))
    }

    fn run(call: Call) -> Value {
        match call {
            Call::StepsFor { serve, repair } => {
                served(serve, repair).iter().map(|s| json!([s.id, s.minutes, s.must, s.early, s.late])).collect()
            }
            Call::VisitPlan(a) => {
                let own = a
                    .steps
                    .into_iter()
                    .map(|(id, minutes, must, early, late)| Step { id, minutes, must, early, late });
                let plan = visit_plan(&VisitAsk {
                    at: day(&a.at),
                    today: day(&a.today),
                    load: a.load.into(),
                    must_only: a.must_only,
                    busy: a.busy.iter().map(|(d, min)| (day(d), *min)).collect(),
                    steps: a.serve.map_or_else(|| own.collect(), |serve| served(serve, a.repair)),
                });
                let steps: Vec<Value> = plan.steps.iter().map(|(d, id)| json!([d.to_string(), id])).collect();
                json!({ "steps": steps, "spare": plan.spare })
            }
            Call::BeginAt { at: visit, minutes } => {
                begin_at(at(&visit), minutes).with_timezone(&BERLIN).to_rfc3339().into()
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/visit");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 30);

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
    fn besuch_nach_mitternacht_zaehlt_zum_abend_davor() {
        let visit = local_day(local(BERLIN, "2027-01-17T00:30"), BERLIN, clock(4 * 60));
        assert_eq!(visit, day("2027-01-16"));
        let steps = steps_for(Serve::Nothing, true);
        let ask = VisitAsk { at: visit, today: visit, load: Load::Some, must_only: false, busy: vec![], steps };
        let plan = visit_plan(&ask);
        assert!(plan.steps.len() == 2 && plan.steps.iter().all(|(d, _)| *d == visit));
    }

    #[test]
    fn noetiges_steht_immer_da_und_freiwilliges_nur_wo_platz_ist() {
        let visit = day("2027-01-02");
        for (ahead, turn) in (0..6).flat_map(|ahead| (0..5).map(move |turn| (ahead, turn))) {
            let today = visit - Days::new(ahead);
            let minutes = [0, 130, 300, 60, 240].into_iter().cycle().skip(turn);
            let busy: Vec<_> = today.iter_days().take(6).zip(minutes).collect();
            for load in [Load::Little, Load::Some, Load::Much] {
                for serve in [Serve::Nothing, Serve::Coffee, Serve::Meal] {
                    let steps = steps_for(serve, false);
                    let ask = VisitAsk { at: visit, today, load, must_only: false, busy: busy.clone(), steps };
                    let must_only = visit_plan(&VisitAsk { must_only: true, ..ask.clone() });
                    let plan = visit_plan(&ask);
                    let known = |id: &String| ask.steps.iter().find(|s| s.id == *id).unwrap();

                    let must = |plan: &VisitPlan| -> Vec<(NaiveDate, String)> {
                        plan.steps.iter().filter(|(_, id)| known(id).must).cloned().collect()
                    };
                    assert_eq!(must(&plan).len(), ask.steps.iter().filter(|s| s.must).count());
                    assert_eq!((&must_only.steps, must_only.spare.len()), (&must(&plan), 0));
                    if ahead > 0 {
                        assert_eq!(plan.steps.len() + plan.spare.len(), ask.steps.len());
                    }
                    for day in today.iter_days().take_while(|d| *d <= visit) {
                        let there: Vec<&Step> =
                            plan.steps.iter().filter(|(d, _)| *d == day).map(|(_, id)| known(id)).collect();
                        let sum: u16 = there.iter().map(|s| s.minutes).sum();
                        let fits = sum <= room(load, busy_on(&busy, day), false);
                        assert!(fits || there.iter().all(|s| s.must), "{today} {load:?} {serve:?}: {plan:?}");
                    }
                }
            }
        }
    }
}
