use domain::household;

use crate::api::tasks::parse_day;

/// `every` 2 bis 90 Tage ab dem letzten Abhaken, `done` lokale Tage.
pub struct Chore {
    pub id: String,
    pub every: u16,
    pub minutes: Option<u16>,
    pub start: String,
    pub done: Vec<String>,
}

pub struct ChorePick {
    pub id: String,
    pub more: bool,
}

/// `drive` von heute, sonst von gestern; `off` ist `Standing.quiet_today`, `skipped` die heute übersprungenen IDs.
#[flutter_rust_bridge::frb(sync)]
pub fn chore_pick(
    chores: Vec<Chore>,
    today: String,
    drive: Option<u8>,
    off: bool,
    skipped: Vec<String>,
) -> Result<Option<ChorePick>, String> {
    let chores = chores
        .into_iter()
        .map(|c| {
            Ok(household::Chore {
                start: parse_day(&c.start)?,
                done: c.done.iter().map(|d| parse_day(d)).collect::<Result<_, _>>()?,
                id: c.id,
                every: c.every,
                minutes: c.minutes,
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    Ok(household::pick(&chores, parse_day(&today)?, drive, off, &skipped)
        .map(|p| ChorePick { id: p.id, more: p.more }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sink(id: &str, done: &[&str]) -> Chore {
        Chore {
            id: id.into(),
            every: 7,
            minutes: Some(5),
            start: "2026-12-01".into(),
            done: done.iter().map(|d| d.to_string()).collect(),
        }
    }

    #[test]
    fn vorschlag_mit_tagen_als_text() {
        let chores = || vec![sink("a", &["2026-12-14"]), sink("b", &["2026-12-20"])];
        let pick = chore_pick(chores(), "2026-12-22".into(), Some(2), false, vec![]).unwrap().unwrap();
        assert_eq!((pick.id.as_str(), pick.more), ("a", false));
        assert!(chore_pick(chores(), "2026-12-22".into(), None, false, vec!["a".into()]).unwrap().is_none());
        assert!(chore_pick(chores(), "2026-12-22".into(), None, true, vec![]).unwrap().is_none());
    }

    #[test]
    fn kaputter_tag_kommt_als_fehler_an() {
        assert_eq!(
            chore_pick(vec![sink("a", &["gestern"])], "2026-12-22".into(), None, false, vec![]).err().unwrap(),
            "kein Datum: gestern"
        );
    }
}
