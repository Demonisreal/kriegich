use chrono_tz::Tz;
use domain::wall::{self, Next, Night, Show, WallFacts};

use crate::api::motivation::{at, parse_day};

/// Nur die Zeit, der Titel bleibt in Dart. `shown` ist falsch für alles, was den Tag nur belegt.
pub struct WallEntry {
    pub at_ms: i64,
    pub shown: bool,
}

pub struct WallMeal {
    pub day: String,
    pub name: String,
}

/// `entries` ist `None`, wenn kein Kalender gelesen wurde.
pub struct WallFactsIn {
    pub entries: Option<Vec<WallEntry>>,
    pub meals: Vec<WallMeal>,
    pub leave_ms: Option<i64>,
    pub chore: Option<String>,
}

pub struct WallViewOut {
    pub night: bool,
    pub picture_only: bool,
    pub unknown: bool,
    pub stale: bool,
    pub stamp_ms: Option<i64>,
    pub times_ms: Vec<i64>,
    pub more: u8,
    pub free: bool,
    pub tomorrow_ms: Vec<i64>,
    pub tomorrow_more: u8,
    pub meal: Option<String>,
    pub leave_ms: Option<i64>,
    pub chore: Option<String>,
}

/// Dieselben zwei Schritte wie später zwischen Handy und Tablet, ohne Nacht und Besuch.
#[flutter_rust_bridge::frb(sync)]
pub fn wall_preview(facts: WallFactsIn, now_ms: i64, time_zone: String) -> Result<WallViewOut, String> {
    let tz: Tz = time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {time_zone}"))?;
    let now = at(now_ms)?;
    let entry = |e: WallEntry| Ok(wall::Entry { at: at(e.at_ms)?, shown: e.shown });
    let facts = WallFacts {
        entries: facts.entries.map(|all| all.into_iter().map(entry).collect::<Result<_, String>>()).transpose()?,
        meals: facts.meals.into_iter().filter_map(|m| Some((parse_day(&m.day).ok()?, m.name))).collect(),
        leave: facts.leave_ms.map(at).transpose()?,
        chore: facts.chore,
        spot: None,
    };
    let show = Show { events: true, weather: true, meals: true, next: true };
    let pack = wall::pack(&facts, &show, Night { from_min: 0, to_min: 0 }, None, now, tz);
    let view = wall::view(Some(&pack), None, now, tz);
    let (leave_ms, chore) = match view.next {
        Some(Next::Leave(ms)) => (Some(ms), None),
        Some(Next::Chore(chore)) => (None, Some(chore.title().to_string())),
        None => (None, None),
    };
    Ok(WallViewOut {
        night: view.night,
        picture_only: view.picture_only,
        unknown: view.unknown,
        stale: view.stale,
        stamp_ms: view.stamp_ms,
        times_ms: view.times_ms,
        more: view.more,
        free: view.free,
        tomorrow_ms: view.tomorrow_ms,
        tomorrow_more: view.tomorrow_more,
        meal: view.meal,
        leave_ms,
        chore,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const HOUR: i64 = 3_600_000;
    // 26.12.2026 12:00 in Berlin
    const NOW: i64 = 1_798_282_800_000;

    fn facts() -> WallFactsIn {
        WallFactsIn { entries: Some(vec![]), meals: vec![], leave_ms: None, chore: None }
    }

    fn preview(facts: WallFactsIn, now_ms: i64) -> WallViewOut {
        wall_preview(facts, now_ms, "Europe/Berlin".into()).unwrap()
    }

    #[test]
    fn nachts_nicht_dunkel() {
        let view = preview(facts(), NOW + 11 * HOUR);
        assert!(!view.night && view.free);
        assert!(!preview(WallFactsIn { entries: None, ..facts() }, NOW).free);
    }

    #[test]
    fn verborgenes_belegt_nur_den_tag() {
        let entries = vec![WallEntry { at_ms: NOW + HOUR, shown: false }, WallEntry { at_ms: NOW + 2 * HOUR, shown: true }];
        let view = preview(WallFactsIn { entries: Some(entries), ..facts() }, NOW);
        assert_eq!((&view.times_ms[..], view.free), (&[NOW + 2 * HOUR][..], false));
    }

    #[test]
    fn eigene_titel_bleiben_draussen() {
        let next = |leave_ms, chore: &str| {
            let view = preview(WallFactsIn { leave_ms, chore: Some(chore.into()), ..facts() }, NOW);
            (view.leave_ms, view.chore)
        };
        assert_eq!(next(None, "Staub wischen"), (None, Some("Staub wischen".into())));
        assert_eq!(next(None, "Tabletten holen"), (None, Some("Eine Sache im Haushalt".into())));
        assert_eq!(next(Some(NOW + HOUR), "Staub wischen"), (Some(NOW + HOUR), None));
    }

    #[test]
    fn unlesbarer_tag_faellt_weg() {
        let meal = |day: &str, name: &str| WallMeal { day: day.into(), name: name.into() };
        let meals = vec![meal("heute", "Pizza"), meal("2026-12-26", "Linsensuppe")];
        assert_eq!(preview(WallFactsIn { meals, ..facts() }, NOW).meal.as_deref(), Some("Linsensuppe"));
    }
}
