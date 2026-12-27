use std::cmp::Reverse;

use chrono::NaiveDate;

use crate::receipt::{LineKind, balance, counted};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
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

// zwei Gänge sagen noch nichts über den Weg
const MIN_AISLES: usize = 3;

const START: [Aisle; 11] = [
    Aisle::Produce,
    Aisle::Bread,
    Aisle::Chilled,
    Aisle::Meat,
    Aisle::Pantry,
    Aisle::Breakfast,
    Aisle::Snacks,
    Aisle::Drinks,
    Aisle::Drugstore,
    Aisle::Household,
    Aisle::Frozen,
];

fn once<'a>(aisles: impl IntoIterator<Item = &'a Aisle>) -> Vec<Aisle> {
    let mut order = Vec::with_capacity(START.len() + 1);
    for aisle in aisles {
        if *aisle != Aisle::Other && !order.contains(aisle) {
            order.push(*aisle);
        }
    }
    order
}

pub fn aisle_order(saved: &[Aisle], drugstore: bool) -> Vec<Aisle> {
    let first: &[Aisle] = if drugstore { &[Aisle::Drugstore, Aisle::Household] } else { &[] };
    let mut order = once(saved.iter().chain(first).chain(&START));
    order.push(Aisle::Other);
    order
}

/// `visits` älteste zuerst. `None` heißt, es gibt nichts umzusortieren.
pub fn walked(visits: &[Vec<Aisle>], order: &[Aisle]) -> Option<Vec<Aisle>> {
    let mut walks = visits.iter().rev().map(once).filter(|walk| walk.len() >= MIN_AISLES);
    let walk = walks.next()?;
    let shelves = once(order);
    if walks.next()? != walk || shelves.iter().filter(|a| walk.contains(a)).eq(&walk) {
        return None;
    }
    let skipped = |a: &&Aisle| !walk.contains(a);
    let mut new: Vec<Aisle> = shelves.iter().take_while(skipped).copied().collect();
    for aisle in &walk {
        new.push(*aisle);
        new.extend(shelves.iter().skip_while(|a| *a != aisle).skip(1).take_while(skipped));
    }
    if order.contains(&Aisle::Other) {
        new.push(Aisle::Other);
    }
    Some(new)
}

// älter ist kein Anhalt mehr
pub(crate) const FRESH_DAYS: i64 = 180;

/// Was eine Packung an einem Tag in einem Laden gekostet hat.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Seen {
    pub grocery_id: String,
    pub shop_key: String,
    pub day: NaiveDate,
    pub cents: i64,
    pub typed: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Price {
    pub cents: i64,
    pub shop_key: String,
    pub here: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Total {
    pub cents: i64,
    pub missing: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BillLine {
    pub raw: String,
    pub kind: LineKind,
    pub grocery_id: Option<String>,
    pub packs: u32,
    pub weight_g: Option<u32>,
    pub cents: i64,
    /// Die Menge ist nicht sicher.
    pub check: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Bill {
    pub shop_key: String,
    pub day: NaiveDate,
    pub total_cents: i64,
    pub lines: Vec<BillLine>,
}

/// Geht die Summe nicht auf, ist etwas geschwärzt oder falsch gelesen, dann lehrt der Bon keinen Preis.
pub(crate) fn priced(bill: &Bill) -> impl Iterator<Item = &BillLine> {
    priced_at(bill).map(|(_, l)| l)
}

pub(crate) fn priced_at(bill: &Bill) -> impl Iterator<Item = (usize, &BillLine)> {
    let cents: Vec<i64> = bill.lines.iter().map(|l| l.cents).collect();
    let settled = !bill.shop_key.is_empty() && balance(&cents, bill.total_cents).diff == 0;
    let lines = bill.lines.iter().enumerate();
    lines.filter(move |(_, l)| settled && l.kind == LineKind::Goods && !l.check && l.cents > 0)
}

/// Was eine Packung gekostet hat, bei Gewichtsware nichts.
pub(crate) fn pack_cents(line: &BillLine) -> Option<i64> {
    // „2 x 1,29“ steht im Text, wurde aber nicht als Menge gelesen
    if line.weight_g.is_some() || line.packs <= 1 && counted(&line.raw) {
        return None;
    }
    let packs = i64::from(line.packs.max(1));
    Some((line.cents + packs - 1) / packs)
}

pub fn seen_on(bill: &Bill) -> Vec<Seen> {
    priced(bill)
        .filter_map(|l| {
            Some(Seen {
                grocery_id: l.grocery_id.clone()?,
                shop_key: bill.shop_key.clone(),
                day: bill.day,
                cents: pack_cents(l)?,
                typed: false,
            })
        })
        .collect()
}

pub fn price_at(seen: &[Seen], grocery_id: &str, shop_key: &str, today: NaiveDate) -> Option<Price> {
    seen.iter()
        .filter(|s| s.grocery_id == grocery_id && s.cents > 0 && (today - s.day).num_days() <= FRESH_DAYS)
        .max_by_key(|s| (s.shop_key == shop_key, s.day, s.typed, s.cents, Reverse(&s.shop_key)))
        .map(|s| Price { cents: s.cents, shop_key: s.shop_key.clone(), here: s.shop_key == shop_key })
}

/// Je Zeile der Preis einer Packung und die Zahl der Packungen.
pub fn total(lines: &[(Option<i64>, u32)]) -> Total {
    lines.iter().fold(Total { cents: 0, missing: 0 }, |sum, (cents, packs)| match cents {
        Some(cents) => Total { cents: sum.cents.saturating_add(cents.saturating_mul((*packs).into())), ..sum },
        None => Total { missing: sum.missing.saturating_add(1), ..sum },
    })
}

#[cfg(test)]
pub(crate) mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

    const NAMES: [(&str, Aisle); 12] = [
        ("produce", Aisle::Produce),
        ("bread", Aisle::Bread),
        ("chilled", Aisle::Chilled),
        ("meat", Aisle::Meat),
        ("pantry", Aisle::Pantry),
        ("breakfast", Aisle::Breakfast),
        ("snacks", Aisle::Snacks),
        ("drinks", Aisle::Drinks),
        ("drugstore", Aisle::Drugstore),
        ("household", Aisle::Household),
        ("frozen", Aisle::Frozen),
        ("other", Aisle::Other),
    ];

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
        AisleOrder { saved: Vec<String>, drugstore: bool },
        Walked { visits: Vec<Vec<String>>, order: Vec<String> },
        PriceAt {
            seen: Vec<(String, String, String, i64)>,
            #[serde(default)]
            typed: Vec<usize>,
            grocery: String,
            shop: String,
            today: String,
        },
        Total { lines: Vec<(Option<i64>, u32)> },
        SeenOn { shop: String, total: i64, lines: Vec<Line> },
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Line {
        raw: String,
        cents: i64,
        grocery: Option<String>,
        #[serde(default = "goods")]
        kind: String,
        #[serde(default = "one")]
        packs: u32,
        weight_g: Option<u32>,
        #[serde(default)]
        check: bool,
    }

    fn goods() -> String {
        "goods".into()
    }

    fn one() -> u32 {
        1
    }

    fn kind(name: &str) -> LineKind {
        match name {
            "goods" => LineKind::Goods,
            "deposit" => LineKind::Deposit,
            "deposit_return" => LineKind::DepositReturn,
            "discount" => LineKind::Discount,
            other => panic!("keine Art: {other}"),
        }
    }

    fn answer(call: Call) -> Value {
        match call {
            Call::AisleOrder { saved, drugstore } => {
                json!(names(&aisle_order(&aisles(&saved), drugstore)))
            }
            Call::Walked { visits, order } => {
                let visits: Vec<_> = visits.iter().map(|v| aisles(v)).collect();
                json!(walked(&visits, &aisles(&order)).map(|new| names(&new)))
            }
            Call::PriceAt { seen, typed, grocery, shop, today } => {
                let seen: Vec<_> = seen
                    .into_iter()
                    .enumerate()
                    .map(|(i, (grocery_id, shop_key, on, cents))| Seen {
                        grocery_id,
                        shop_key,
                        day: day(&on),
                        cents,
                        typed: typed.contains(&i),
                    })
                    .collect();
                let price = price_at(&seen, &grocery, &shop, day(&today));
                json!(price.map(|p| json!({"cents": p.cents, "shop": p.shop_key, "here": p.here})))
            }
            Call::Total { lines } => {
                let Total { cents, missing } = total(&lines);
                json!({"cents": cents, "missing": missing})
            }
            Call::SeenOn { shop, total, lines } => {
                let lines = lines.into_iter().map(|l| BillLine {
                    raw: l.raw,
                    kind: kind(&l.kind),
                    grocery_id: l.grocery,
                    packs: l.packs,
                    weight_g: l.weight_g,
                    cents: l.cents,
                    check: l.check,
                });
                let bill =
                    Bill { shop_key: shop, day: day("2026-12-22"), total_cents: total, lines: lines.collect() };
                json!(seen_on(&bill).iter().map(|s| json!([s.grocery_id, s.cents])).collect::<Vec<_>>())
            }
        }
    }

    pub(crate) fn aisles(names: &[String]) -> Vec<Aisle> {
        names
            .iter()
            .map(|name| NAMES.iter().find(|(n, _)| n == name).unwrap_or_else(|| panic!("kein Gang: {name}")).1)
            .collect()
    }

    fn names(aisles: &[Aisle]) -> Vec<&'static str> {
        aisles.iter().map(|a| NAMES.iter().find(|(_, there)| there == a).unwrap().0).collect()
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/shop");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 41);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = answer(call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }
}
