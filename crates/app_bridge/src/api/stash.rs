use domain::stash;

use crate::api::tasks::parse_day;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Shelf {
    Freezer,
    Pantry,
    Other,
}

/// Nur Essen. `left` sind Portionen, `since` der Tag, seit dem es liegt.
pub struct StashFact {
    pub id: String,
    pub shelf: Shelf,
    pub left: u32,
    pub since: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct StashReady {
    pub id: String,
    pub shelf: Shelf,
}

fn place(shelf: Shelf) -> stash::Place {
    match shelf {
        Shelf::Freezer => stash::Place::Freezer,
        Shelf::Pantry => stash::Place::Pantry,
        Shelf::Other => stash::Place::Other,
    }
}

pub(crate) fn ready_in(ready: StashReady) -> stash::Ready {
    stash::Ready { id: ready.id, place: place(ready.shelf) }
}

/// Was nach „Heute geht nichts“ auf „Heute“ steht.
#[flutter_rust_bridge::frb(sync)]
pub fn ready_food(items: Vec<StashFact>) -> Result<Option<StashReady>, String> {
    let items = items
        .into_iter()
        .map(|s| {
            Ok(stash::StashItem {
                id: s.id,
                kind: stash::StashKind::Food,
                place: place(s.shelf),
                left: s.left.try_into().unwrap_or(u16::MAX),
                since: parse_day(&s.since)?,
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    Ok(stash::ready_food(&items).map(|ready| StashReady {
        id: ready.id,
        shelf: match ready.place {
            stash::Place::Freezer => Shelf::Freezer,
            stash::Place::Pantry => Shelf::Pantry,
            stash::Place::Other => Shelf::Other,
        },
    }))
}

/// Ob „einfrieren“ bei den Resten steht. `planned` sind Portionen, die noch frisch gegessen werden sollen.
#[flutter_rust_bridge::frb(sync)]
pub fn freeze_hint(cooked: String, left: f32, planned: u32, today: String) -> Result<bool, String> {
    Ok(stash::freeze_hint(parse_day(&cooked)?, left, planned, parse_day(&today)?))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::food::{DishDay, DishFact, Effort, FoodRowInput, food_row};

    fn fact(id: &str, shelf: Shelf, left: u32, since: &str) -> StashFact {
        StashFact { id: id.into(), shelf, left, since: since.into() }
    }

    // 22.12.2026, 12:00 in Berlin
    fn noon(quiet: bool, stash: Option<StashReady>) -> FoodRowInput {
        FoodRowInput {
            now_ms: 1_797_937_200_000,
            time_zone: "Europe/Berlin".into(),
            day_start_min: 240,
            drive: Some(2),
            quiet,
            dishes: vec![DishFact { id: "curry".into(), effort: Effort::Cook }],
            meals: vec![],
            plan: vec![DishDay { day: "2026-12-22".into(), dish_id: "curry".into() }],
            pots: vec![],
            dismissed: false,
            others_visible: false,
            stash,
            ready: vec![],
        }
    }

    #[test]
    fn das_aelteste_aus_gefrierfach_oder_schrank() {
        let items = vec![
            fact("suppe", Shelf::Freezer, 1, "2026-12-01"),
            fact("chili", Shelf::Freezer, 2, "2026-11-10"),
            fact("reis", Shelf::Other, 2, "2026-10-01"),
            fact("brot", Shelf::Pantry, 0, "2026-09-01"),
        ];
        assert_eq!(ready_food(items).unwrap(), Some(StashReady { id: "chili".into(), shelf: Shelf::Freezer }));
        assert_eq!(ready_food(vec![]).unwrap(), None);
        assert!(ready_food(vec![fact("suppe", Shelf::Freezer, 1, "neulich")]).is_err());
    }

    #[test]
    fn heute_nennt_den_vorrat_statt_des_gerichts() {
        let ready = StashReady { id: "suppe".into(), shelf: Shelf::Freezer };
        for quiet in [true, false] {
            let row = food_row(noon(quiet, Some(ready.clone()))).unwrap().unwrap();
            assert_eq!((row.stash_id.as_deref(), row.dish_id, row.planned), (Some("suppe"), None, false));
        }
        let row = food_row(noon(false, None)).unwrap().unwrap();
        assert_eq!((row.stash_id, row.dish_id.as_deref(), row.planned), (None, Some("curry"), true));
        assert!(food_row(noon(true, None)).unwrap().is_none());
    }

    #[test]
    fn einfrieren_zwei_oder_drei_tage_nach_dem_kochen() {
        let hint = |left, today: &str| freeze_hint("2026-12-20".into(), left, 0, today.into()).unwrap();
        assert!(!hint(2.0, "2026-12-21") && hint(2.0, "2026-12-22") && hint(1.0, "2026-12-23"));
        assert!(!hint(2.0, "2026-12-24") && !hint(0.5, "2026-12-22"));
    }
}
