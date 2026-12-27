use domain::purchases;

use crate::api::food::{FoodUnit, unit_in};
use crate::api::tasks::parse_day;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum MarkKind {
    Empty,
    Enough,
}

pub struct BuyFact {
    pub day: String,
    pub packs: u32,
}

pub struct MarkFact {
    pub day: String,
    pub kind: MarkKind,
}

/// `listed` ist jede offene Zeile auf der Einkaufsliste, gleich woher.
pub struct SupplyInput {
    pub household: bool,
    pub purchases: Vec<BuyFact>,
    pub marks: Vec<MarkFact>,
    pub keep: bool,
    pub listed: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum OutlookKind {
    Learning,
    Uneven,
    Lasts,
}

/// `more` fehlende Käufe nur bei `Learning`, `days` je Packung nur bei `Lasts`. `put` heißt: jetzt auf die Liste.
pub struct HomeSupply {
    pub home: bool,
    pub kind: OutlookKind,
    pub more: Option<u32>,
    pub days: Option<u32>,
    pub put: bool,
}

#[flutter_rust_bridge::frb(sync)]
pub fn supply(input: SupplyInput, today: String) -> Result<HomeSupply, String> {
    let today = parse_day(&today)?;
    let buys = input
        .purchases
        .iter()
        .map(|b| Ok(purchases::Purchase { day: parse_day(&b.day)?, packs: b.packs }))
        .collect::<Result<Vec<_>, String>>()?;
    let marks = input
        .marks
        .iter()
        .map(|m| {
            let kind = match m.kind {
                MarkKind::Empty => purchases::MarkKind::Empty,
                MarkKind::Enough => purchases::MarkKind::Enough,
            };
            Ok(purchases::Mark { day: parse_day(&m.day)?, kind })
        })
        .collect::<Result<Vec<_>, String>>()?;
    let grocery = if input.household { purchases::GroceryKind::Household } else { purchases::GroceryKind::Food };
    let outlook = purchases::runs_out(&buys, &marks, today);
    let (kind, more, days) = match outlook {
        purchases::Outlook::Learning { have, need } => (OutlookKind::Learning, Some(need - have), None),
        purchases::Outlook::Uneven => (OutlookKind::Uneven, None, None),
        purchases::Outlook::Lasts { days, .. } => (OutlookKind::Lasts, None, Some(days)),
    };
    Ok(HomeSupply {
        home: purchases::at_home(&buys, &marks, grocery, today),
        kind,
        more,
        days,
        put: purchases::auto_list(outlook, &buys, &marks, input.keep, input.listed),
    })
}

/// Wie viele Packungen ein Haken auf der Einkaufsliste kauft.
#[flutter_rust_bridge::frb(sync)]
pub fn packs_of(amount: Option<f32>, unit: Option<FoodUnit>) -> u32 {
    purchases::packs_of(amount, unit.map(unit_in))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn coffee(days: &[&str], marks: &[(&str, MarkKind)]) -> SupplyInput {
        SupplyInput {
            household: false,
            purchases: days.iter().map(|d| BuyFact { day: d.to_string(), packs: 1 }).collect(),
            marks: marks.iter().map(|(d, kind)| MarkFact { day: d.to_string(), kind: *kind }).collect(),
            keep: true,
            listed: false,
        }
    }

    // Kauf an den Tagen 0, 21, 40 und 62, gerechnet ab dem 1. Januar
    const BOUGHT: [&str; 4] = ["2026-01-01", "2026-01-22", "2026-02-10", "2026-03-04"];

    #[test]
    fn drei_tage_vorher_auf_die_liste() {
        let before = supply(coffee(&BOUGHT, &[]), "2026-03-21".into()).unwrap();
        assert_eq!((before.kind, before.days, before.put), (OutlookKind::Lasts, Some(21), false));
        assert!(before.home);
        assert!(supply(coffee(&BOUGHT, &[]), "2026-03-22".into()).unwrap().put);
        let enough = supply(coffee(&BOUGHT, &[("2026-03-22", MarkKind::Enough)]), "2026-03-28".into()).unwrap();
        assert!(!enough.put);
    }

    #[test]
    fn drei_kaeufe_lernen_noch() {
        let seen = supply(coffee(&BOUGHT[..2], &[]), "2026-02-01".into()).unwrap();
        assert_eq!((seen.kind, seen.more, seen.days, seen.put), (OutlookKind::Learning, Some(2), None, false));
    }

    #[test]
    fn leer_und_schon_auf_der_liste() {
        let gone = supply(coffee(&BOUGHT, &[("2026-03-20", MarkKind::Empty)]), "2026-03-20".into()).unwrap();
        assert!(!gone.home && gone.put);
        let mut listed = coffee(&BOUGHT, &[]);
        listed.listed = true;
        assert!(!supply(listed, "2026-03-22".into()).unwrap().put);
    }

    #[test]
    fn nur_packungen_zaehlen_mehrfach() {
        assert_eq!(packs_of(Some(2.0), Some(FoodUnit::Pack)), 2);
        assert_eq!(packs_of(Some(500.0), Some(FoodUnit::G)), 1);
        assert_eq!(packs_of(None, None), 1);
    }

    #[test]
    fn kaputter_tag_ist_ein_fehler() {
        assert_eq!(supply(coffee(&["bald"], &[]), "2026-03-10".into()).err().unwrap(), "kein Datum: bald");
    }
}
