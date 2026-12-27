use domain::{cost, shop};

use crate::api::food::{FoodUnit, NamedFood, named_foods, unit_in};
use crate::api::receipt::{LineKind, to_line_kind};
use crate::api::tasks::parse_day;

/// Gang im Laden. `Other` ist „Sonstiges“ und steht immer am Ende.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Aisle {
    Produce,
    Bread,
    Chilled,
    Meat,
    Pantry,
    Breakfast,
    Snacks,
    Drinks,
    Drugstore,
    Household,
    Frozen,
    Other,
}

const AISLES: [(Aisle, shop::Aisle); 12] = [
    (Aisle::Produce, shop::Aisle::Produce),
    (Aisle::Bread, shop::Aisle::Bread),
    (Aisle::Chilled, shop::Aisle::Chilled),
    (Aisle::Meat, shop::Aisle::Meat),
    (Aisle::Pantry, shop::Aisle::Pantry),
    (Aisle::Breakfast, shop::Aisle::Breakfast),
    (Aisle::Snacks, shop::Aisle::Snacks),
    (Aisle::Drinks, shop::Aisle::Drinks),
    (Aisle::Drugstore, shop::Aisle::Drugstore),
    (Aisle::Household, shop::Aisle::Household),
    (Aisle::Frozen, shop::Aisle::Frozen),
    (Aisle::Other, shop::Aisle::Other),
];

pub(crate) fn to_aisle(aisle: Aisle) -> shop::Aisle {
    AISLES.iter().find(|(a, _)| *a == aisle).map_or(shop::Aisle::Other, |(_, there)| *there)
}

fn to_aisles(aisles: &[Aisle]) -> Vec<shop::Aisle> {
    aisles.iter().map(|aisle| to_aisle(*aisle)).collect()
}

fn from_aisles(aisles: &[shop::Aisle]) -> Vec<Aisle> {
    aisles.iter().filter_map(|there| AISLES.iter().find(|(_, a)| a == there).map(|(a, _)| *a)).collect()
}

/// `saved` darf leer oder unvollständig sein, zurück kommen immer alle zwölf.
#[flutter_rust_bridge::frb(sync)]
pub fn aisle_order(saved: Vec<Aisle>, drugstore: bool) -> Vec<Aisle> {
    from_aisles(&shop::aisle_order(&to_aisles(&saved), drugstore))
}

/// `visits` älteste zuerst, je Einkauf die Gänge in der Folge der Haken; `order` kommt aus `aisle_order`.
#[flutter_rust_bridge::frb(sync)]
pub fn walked(visits: Vec<Vec<Aisle>>, order: Vec<Aisle>) -> Option<Vec<Aisle>> {
    let visits: Vec<_> = visits.iter().map(|visit| to_aisles(visit)).collect();
    shop::walked(&visits, &to_aisles(&order)).map(|new| from_aisles(&new))
}

/// Was eine Packung an einem Tag in einem Laden gekostet hat.
pub struct SeenPrice {
    pub grocery_id: String,
    pub shop_key: String,
    pub day: String,
    pub cents: i64,
    /// von Hand eingetragen, nicht vom Bon
    pub typed: bool,
}

/// `here` ist falsch, wenn der Preis aus einem anderen Laden ist.
pub struct ShelfPriceAt {
    pub cents: i64,
    pub shop_key: String,
    pub here: bool,
}

pub struct CartLine {
    pub cents: Option<i64>,
    pub packs: u32,
}

pub struct CartTotal {
    pub cents: i64,
    pub missing: u16,
}

pub struct BillLine {
    pub raw: String,
    pub kind: LineKind,
    pub grocery_id: Option<String>,
    pub packs: u32,
    pub weight_g: Option<u32>,
    pub cents: i64,
    pub check: bool,
}

pub struct Bill {
    pub shop_key: String,
    pub day: String,
    pub total_cents: i64,
    pub lines: Vec<BillLine>,
}

/// `grams` wie bei den Kalorien, leer, wenn sich die Menge nicht umrechnen lässt.
pub struct CostPart {
    pub name: String,
    pub grocery_id: Option<String>,
    pub amount: Option<f32>,
    pub unit: Option<FoodUnit>,
    pub grams: Option<f32>,
}

pub struct PackSize {
    pub grocery_id: String,
    pub size: f32,
    pub unit: FoodUnit,
}

/// Eine Portion, auf 10 Cent gerundet; was in `missing` steht, ist nicht mitgerechnet.
pub struct DishCost {
    pub cents: i64,
    pub missing: Vec<String>,
}

pub(crate) fn bill_in(bill: Bill) -> Result<shop::Bill, String> {
    let lines = bill
        .lines
        .into_iter()
        .map(|l| shop::BillLine {
            raw: l.raw,
            kind: to_line_kind(l.kind),
            grocery_id: l.grocery_id,
            packs: l.packs,
            weight_g: l.weight_g,
            cents: l.cents,
            check: l.check,
        })
        .collect();
    Ok(shop::Bill { shop_key: bill.shop_key, day: parse_day(&bill.day)?, total_cents: bill.total_cents, lines })
}

pub(crate) fn seen_in(s: SeenPrice) -> Result<shop::Seen, String> {
    let day = parse_day(&s.day)?;
    Ok(shop::Seen { grocery_id: s.grocery_id, shop_key: s.shop_key, day, cents: s.cents, typed: s.typed })
}

/// Leer, wenn die Zeilen nicht zur Summe passen. Dann ist etwas geschwärzt oder falsch gelesen.
#[flutter_rust_bridge::frb(sync)]
pub fn bill_prices(bill: Bill) -> Result<Vec<SeenPrice>, String> {
    Ok(shop::seen_on(&bill_in(bill)?)
        .into_iter()
        .map(|s| SeenPrice {
            grocery_id: s.grocery_id,
            shop_key: s.shop_key,
            day: s.day.to_string(),
            cents: s.cents,
            typed: s.typed,
        })
        .collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn price_at(
    seen: Vec<SeenPrice>,
    grocery_id: String,
    shop_key: String,
    today: String,
) -> Result<Option<ShelfPriceAt>, String> {
    let seen = seen.into_iter().map(seen_in).collect::<Result<Vec<_>, String>>()?;
    Ok(shop::price_at(&seen, &grocery_id, &shop_key, parse_day(&today)?).map(|p| ShelfPriceAt {
        cents: p.cents,
        shop_key: p.shop_key,
        here: p.here,
    }))
}

/// Leer, solange für zu viele Zutaten kein Preis da ist. `typed` sind die Preise vom Regal.
#[flutter_rust_bridge::frb(sync)]
pub fn dish_cost(
    parts: Vec<CostPart>,
    foods: Vec<NamedFood>,
    bills: Vec<Bill>,
    typed: Vec<SeenPrice>,
    packs: Vec<PackSize>,
    servings: u32,
    today: String,
) -> Result<Option<DishCost>, String> {
    let parts: Vec<_> = parts
        .into_iter()
        .map(|p| cost::Part {
            name: p.name,
            grocery_id: p.grocery_id,
            amount: p.amount,
            unit: p.unit.map(unit_in),
            grams: p.grams,
        })
        .collect();
    let bills = bills.into_iter().map(bill_in).collect::<Result<Vec<_>, String>>()?;
    let typed = typed.into_iter().map(seen_in).collect::<Result<Vec<_>, String>>()?;
    let packs: Vec<_> = packs
        .into_iter()
        .map(|p| cost::PackSize { grocery_id: p.grocery_id, size: p.size, unit: unit_in(p.unit) })
        .collect();
    let cost = cost::dish_cost(&parts, &named_foods(foods), &bills, &typed, &packs, servings, parse_day(&today)?);
    Ok(cost.map(|c| DishCost { cents: c.cents, missing: c.missing }))
}

#[flutter_rust_bridge::frb(sync)]
pub fn cart_total(lines: Vec<CartLine>) -> CartTotal {
    let lines: Vec<_> = lines.iter().map(|l| (l.cents, l.packs)).collect();
    let shop::Total { cents, missing } = shop::total(&lines);
    CartTotal { cents, missing }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vom_bon_zur_summe() {
        let line = |id: &str, packs, cents| BillLine {
            raw: id.into(),
            kind: LineKind::Goods,
            grocery_id: Some(id.into()),
            packs,
            weight_g: None,
            cents,
            check: false,
        };
        let bill = |total| {
            let lines = vec![line("milch", 2, 378), line("brot", 1, 249)];
            bill_prices(Bill { shop_key: "REWE".into(), day: "2026-12-01".into(), total_cents: total, lines }).unwrap()
        };
        assert!(bill(700).is_empty());
        let milk = price_at(bill(627), "milch".into(), "LIDL".into(), "2026-12-22".into()).unwrap().unwrap();
        assert_eq!((milk.cents, milk.shop_key.as_str(), milk.here), (189, "REWE", false));
        let sum = cart_total(vec![CartLine { cents: Some(189), packs: 3 }, CartLine { cents: None, packs: 1 }]);
        assert_eq!((sum.cents, sum.missing), (567, 1));
        assert!(price_at(bill(627), "milch".into(), "REWE".into(), "gestern".into()).is_err());
    }

    #[test]
    fn portion_aus_bon_und_packung() {
        let reis = |amount, unit, grams| CostPart {
            name: "Reis".into(),
            grocery_id: Some("reis".into()),
            amount,
            unit,
            grams,
        };
        let cost = |part, day: &str| {
            let line = BillLine {
                raw: "REIS".into(),
                kind: LineKind::Goods,
                grocery_id: Some("reis".into()),
                packs: 1,
                weight_g: None,
                cents: 249,
                check: false,
            };
            let bill = Bill { shop_key: "REWE".into(), day: day.into(), total_cents: 249, lines: vec![line] };
            let foods = vec![NamedFood { grocery_id: "reis".into(), name: "Reis".into() }];
            let packs = vec![PackSize { grocery_id: "reis".into(), size: 1000.0, unit: FoodUnit::G }];
            dish_cost(vec![part], foods, vec![bill], vec![], packs, 2, "2026-12-22".into())
        };
        let grams = || reis(Some(400.0), Some(FoodUnit::G), Some(400.0));
        assert_eq!(cost(grams(), "2026-12-01").unwrap().unwrap().cents, 50);
        assert!(cost(reis(None, None, None), "2026-12-01").unwrap().is_none());
        assert!(cost(grams(), "gestern").is_err());
    }

    #[test]
    fn eigene_reihenfolge_zuerst_sonstiges_zuletzt() {
        let order = aisle_order(vec![Aisle::Other, Aisle::Frozen, Aisle::Bread, Aisle::Frozen], false);
        assert_eq!((order.len(), &order[..3]), (12, &[Aisle::Frozen, Aisle::Bread, Aisle::Produce][..]));
        assert_eq!(order[11], Aisle::Other);
    }

    #[test]
    fn zweimal_anders_gelaufen() {
        let visit = || vec![Aisle::Bread, Aisle::Produce, Aisle::Chilled];
        let order = || aisle_order(vec![], false);
        assert_eq!(walked(vec![visit()], order()), None);
        let new = walked(vec![visit(), visit()], order()).unwrap();
        assert_eq!((new.len(), &new[..4]), (12, &[Aisle::Bread, Aisle::Produce, Aisle::Chilled, Aisle::Meat][..]));
        assert_eq!(walked(vec![visit(), visit()], new), None);
    }

    #[test]
    fn drogeriemarkt_beginnt_mit_drogerie_und_haushalt() {
        assert_eq!(aisle_order(vec![], true)[..3], [Aisle::Drugstore, Aisle::Household, Aisle::Produce]);
        assert_eq!(aisle_order(vec![], false)[0], Aisle::Produce);
    }
}
