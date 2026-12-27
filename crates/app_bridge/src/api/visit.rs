use domain::visit;

use crate::api::motivation::at;
use crate::api::tasks::parse_day;
use crate::api::week::{DayBusy, Load, to_busy, to_load};

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Serve {
    Nothing,
    Coffee,
    Meal,
}

/// `early` und `late` sind Tage vor dem Besuch.
#[derive(Clone, Debug, PartialEq)]
pub struct VisitTask {
    pub title: String,
    pub minutes: u16,
    pub must: bool,
    pub early: u8,
    pub late: u8,
}

pub struct VisitDay {
    pub day: String,
    pub title: String,
}

/// `spare` steht unter „Wenn noch Luft ist“.
pub struct VisitPlan {
    pub steps: Vec<VisitDay>,
    pub spare: Vec<String>,
}

#[flutter_rust_bridge::frb(sync)]
pub fn visit_tasks(serve: Serve, repair: bool) -> Vec<VisitTask> {
    let serve = match serve {
        Serve::Nothing => visit::Serve::Nothing,
        Serve::Coffee => visit::Serve::Coffee,
        Serve::Meal => visit::Serve::Meal,
    };
    visit::steps_for(serve, repair)
        .into_iter()
        .map(|s| VisitTask { title: s.id, minutes: s.minutes, must: s.must, early: s.early, late: s.late })
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn visit_plan(
    day: String,
    today: String,
    load: Load,
    must_only: bool,
    busy: Vec<DayBusy>,
    tasks: Vec<VisitTask>,
) -> Result<VisitPlan, String> {
    let steps = tasks
        .into_iter()
        .map(|t| visit::Step { id: t.title, minutes: t.minutes, must: t.must, early: t.early, late: t.late })
        .collect();
    let plan = visit::visit_plan(&visit::VisitAsk {
        at: parse_day(&day)?,
        today: parse_day(&today)?,
        load: to_load(load),
        must_only,
        busy: to_busy(&busy)?,
        steps,
    });
    Ok(VisitPlan {
        steps: plan.steps.into_iter().map(|(day, title)| VisitDay { day: day.to_string(), title }).collect(),
        spare: plan.spare,
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn begin_at(at_ms: i64, minutes: u16) -> Result<i64, String> {
    Ok(visit::begin_at(at(at_ms)?, minutes).timestamp_millis())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plan_mit_tagen_als_text() {
        let tasks = visit_tasks(Serve::Coffee, false);
        let plan = visit_plan("2027-01-16".into(), "2027-01-12".into(), Load::Some, true, vec![], tasks).unwrap();
        assert_eq!((plan.steps[0].day.as_str(), plan.steps[0].title.as_str()), ("2027-01-13", "Einkaufen"));
        assert_eq!((plan.steps.len(), plan.spare.len()), (5, 0));
        assert!(visit_plan("bald".into(), "2027-01-12".into(), Load::Some, true, vec![], vec![]).is_err());
    }

    #[test]
    fn beginn_mit_einer_viertelstunde_luft() {
        // 2027-01-16 18:00 in Berlin
        let visit = 1_800_118_800_000;
        assert_eq!(begin_at(visit, 65).unwrap(), visit - 80 * 60_000);
    }
}
