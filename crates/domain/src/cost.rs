use chrono::NaiveDate;

use crate::food::Unit;
use crate::leftovers::{Food, Shelf, is_staple};
use crate::receipt::bare;
use crate::shop::{Bill, BillLine, FRESH_DAYS, Seen, pack_cents, priced};

/// Eine Zutat; `grams` ist schon umgerechnet, soweit es geht.
#[derive(Debug, Clone, PartialEq)]
pub struct Part {
    pub name: String,
    pub grocery_id: Option<String>,
    pub amount: Option<f32>,
    pub unit: Option<Unit>,
    pub grams: Option<f32>,
}

/// Größe einer gescannten Packung.
#[derive(Debug, Clone, PartialEq)]
pub struct PackSize {
    pub grocery_id: String,
    pub size: f32,
    pub unit: Unit,
}

/// Auf 10 Cent gerundet; `missing` ist im Betrag nicht drin.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DishCost {
    pub cents: i64,
    pub missing: Vec<String>,
}

#[derive(Debug, Clone, Copy)]
struct Paid {
    day: NaiveDate,
    typed: bool,
    cents: i64,
    packed: bool,
    size: Option<(f32, Unit)>,
}

/// „HACKFL GEM 500G“, „MILCH 3,5% 1L“; stehen zwei Größen da oder „6X1,5L“, bleibt es offen.
pub(crate) fn size_of(line: &BillLine, scanned: Option<(f32, Unit)>) -> Option<(f32, Unit)> {
    let name = bare(&line.raw, line.cents);
    let words: Vec<&str> = name.split_whitespace().collect();
    let sizes: Vec<Option<(f32, Unit)>> = words
        .iter()
        .enumerate()
        .filter(|(_, w)| w.starts_with(|c: char| c.is_ascii_digit()))
        .filter_map(|(at, w)| {
            let end = w.find(|c: char| !c.is_ascii_digit() && c != ',' && c != '.').unwrap_or(w.len());
            let unit = if end < w.len() { &w[end..] } else { words.get(at + 1)? };
            let (unit, factor) = match unit.trim_end_matches('.') {
                "G" => (Unit::G, 1.0),
                "KG" => (Unit::G, 1000.0),
                "ML" => (Unit::Ml, 1.0),
                "CL" => (Unit::Ml, 10.0),
                "L" => (Unit::Ml, 1000.0),
                "ST" | "STK" => (Unit::Piece, 1.0),
                many if many == "ER" || many.starts_with(['X', '×', '*']) => return Some(None),
                _ => return None,
            };
            let number = match w[..end].split_once('.') {
                Some((thousand, rest)) if factor == 1.0 && rest.len() == 3 => format!("{thousand}{rest}"),
                _ => w[..end].replace(',', "."),
            };
            let size = number.parse::<f32>().ok()? * factor;
            Some((size > 0.0).then_some((size, unit)))
        })
        .collect();
    match sizes[..] {
        [] => scanned,
        [size] => size,
        _ => None,
    }
}

fn pack_size(packs: &[PackSize], grocery_id: &str) -> Option<(f32, Unit)> {
    let mut sizes = packs.iter().filter(|p| p.grocery_id == grocery_id && p.size > 0.0).map(|p| (p.size, p.unit));
    let first = sizes.next()?;
    sizes.all(|size| size == first).then_some(first)
}

// der jüngste Preis, mit dem sich die Menge rechnen lässt
fn part_cents(part: &Part, paid: &[Paid]) -> Option<f64> {
    let of = |n: f32, p: &Paid, size: f32| f64::from(n) * p.cents as f64 / f64::from(size);
    paid.iter().find_map(|p| match (part.amount, part.unit, p.size) {
        (Some(n), Some(Unit::Pack), _) if p.packed => Some(of(n, p, 1.0)),
        (Some(n), Some(Unit::Piece), Some((size, Unit::Piece))) => Some(of(n, p, size)),
        (_, _, Some((size, Unit::G | Unit::Ml))) => Some(of(part.grams?, p, size)),
        _ => None,
    })
}

/// Was eine Portion kostet. `None`, solange weniger als zwei Drittel der Zutaten einen Preis haben.
pub fn dish_cost(
    parts: &[Part],
    foods: &[Food],
    bills: &[Bill],
    typed: &[Seen],
    packs: &[PackSize],
    servings: u32,
    today: NaiveDate,
) -> Option<DishCost> {
    let paid_for = |id: &str| {
        let scanned = pack_size(packs, id);
        let shelf = typed.iter().filter(|s| s.grocery_id == id && s.cents > 0);
        let shelf = shelf.map(|s| Paid { day: s.day, typed: true, cents: s.cents, packed: true, size: scanned });
        let billed = bills.iter().flat_map(|bill| {
            priced(bill).filter(|l| l.grocery_id.as_deref() == Some(id)).filter_map(|l| {
                let paid = Paid { day: bill.day, typed: false, cents: l.cents, packed: false, size: None };
                Some(match l.weight_g {
                    Some(weight) => Paid { size: (weight > 0).then_some((weight as f32, Unit::G)), ..paid },
                    None => Paid { cents: pack_cents(l)?, packed: true, size: size_of(l, scanned), ..paid },
                })
            })
        });
        let mut paid: Vec<Paid> = shelf.chain(billed).filter(|p| (today - p.day).num_days() <= FRESH_DAYS).collect();
        paid.sort_by_key(|p| std::cmp::Reverse((p.day, p.typed, p.cents)));
        paid
    };
    let shelf = Shelf::of(foods);
    let (mut sum, mut known, mut missing) = (0.0, 0, Vec::new());
    for part in parts.iter().filter(|p| !is_staple(&p.name)) {
        let same = shelf.find(&part.name, part.unit, part.grocery_id.as_deref());
        match same.into_iter().find_map(|id| part_cents(part, &paid_for(id))) {
            Some(cents) => (sum, known) = (sum + cents, known + 1),
            None => missing.push(part.name.clone()),
        }
    }
    if known == 0 || known < 2 * missing.len() || servings == 0 {
        return None;
    }
    let tens = (sum / f64::from(servings) / 10.0).round().max(1.0);
    Some(DishCost { cents: (tens as i64).saturating_mul(10), missing })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::food::{grams, ingredient_line};
    use crate::motivation::tests::day;
    use crate::receipt::LineKind;

    const TODAY: &str = "2026-12-22";

    fn part(line: &str) -> Part {
        let line = ingredient_line(line);
        let grams = grams(line.amount, line.unit, None);
        Part { name: line.name, grocery_id: None, amount: line.amount, unit: line.unit, grams }
    }

    fn foods(names: &[&str]) -> Vec<Food> {
        names.iter().map(|n| Food { grocery_id: (*n).into(), name: (*n).into() }).collect()
    }

    fn bought(food: &str, raw: &str, cents: i64) -> BillLine {
        BillLine {
            raw: raw.into(),
            kind: LineKind::Goods,
            grocery_id: Some(food.into()),
            packs: 1,
            weight_g: None,
            cents,
            check: false,
        }
    }

    fn bill(on: &str, lines: Vec<BillLine>) -> Bill {
        Bill { shop_key: "REWE".into(), day: day(on), total_cents: lines.iter().map(|l| l.cents).sum(), lines }
    }

    fn shelf(food: &str, on: &str, cents: i64) -> Seen {
        Seen { grocery_id: food.into(), shop_key: "REWE".into(), day: day(on), cents, typed: true }
    }

    fn scanned(food: &str, size: f32, unit: Unit) -> PackSize {
        PackSize { grocery_id: food.into(), size, unit }
    }

    fn one(line: &str, bills: &[Bill], typed: &[Seen], packs: &[PackSize]) -> Option<i64> {
        let known = foods(&["Reis", "Eier", "Paprika", "Nudeln", "Milch", "Joghurt"]);
        dish_cost(&[part(line)], &known, bills, typed, packs, 1, day(TODAY)).map(|c| c.cents)
    }

    #[test]
    fn eine_portion_aus_bon_waage_und_regal() {
        let weighed = BillLine { weight_g: Some(800), ..bought("Möhren", "MOEHREN", 160) };
        let bills = [bill("2026-12-20", vec![bought("Hackfleisch", "HACKFL GEM 500G", 499), weighed])];
        let parts = [part("400 g Hackfleisch"), part("200 g Möhren"), part("1 Packung Reis"), part("Salz"), part("2 EL Öl")];
        let known = foods(&["Hackfleisch", "Möhren", "Reis"]);
        let cost = dish_cost(&parts, &known, &bills, &[shelf("Reis", "2026-12-01", 199)], &[], 2, day(TODAY));
        // 399,2 + 40 + 199 durch zwei
        assert_eq!(cost, Some(DishCost { cents: 320, missing: vec![] }));
    }

    #[test]
    fn erst_ab_zwei_dritteln_und_was_fehlt_steht_dabei() {
        let bills = [bill("2026-12-20", vec![bought("Nudeln", "NUDELN 500G", 100), bought("Käse", "GOUDA 200G", 240)])];
        let known = foods(&["Nudeln", "Käse"]);
        let cost = |lines: &[&str]| {
            dish_cost(&lines.iter().map(|l| part(l)).collect::<Vec<_>>(), &known, &bills, &[], &[], 1, day(TODAY))
        };
        let most = cost(&["250 g Nudeln", "100 g Käse", "Butter"]).unwrap();
        assert_eq!((most.cents, &most.missing[..]), (170, &["Butter".to_string()][..]));
        assert_eq!(cost(&["250 g Nudeln", "Butter"]), None);
        assert_eq!(cost(&["250 g Nudeln", "100 g Käse", "Butter", "200 ml Sahne"]), None);
        assert_eq!(cost(&["Salz", "Öl"]), None);
        assert_eq!(cost(&[]), None);
    }

    #[test]
    fn ohne_groesse_oder_mit_altem_preis_keine_zahl() {
        let plain = [bill("2026-12-20", vec![bought("Reis", "REIS", 200)])];
        assert_eq!(one("250 g Reis", &plain, &[], &[]), None);
        assert_eq!(one("1 Packung Reis", &plain, &[], &[]), Some(200));
        assert_eq!(one("250 g Reis", &plain, &[], &[scanned("Reis", 1000.0, Unit::G)]), Some(50));
        let two = [scanned("Reis", 1000.0, Unit::G), scanned("Reis", 500.0, Unit::G)];
        assert_eq!(one("250 g Reis", &plain, &[], &two), None);
        assert_eq!(one("1 Packung Reis", &[], &[shelf("Reis", "2026-06-25", 200)], &[]), Some(200));
        assert_eq!(one("1 Packung Reis", &[], &[shelf("Reis", "2026-06-24", 200)], &[]), None);
    }

    #[test]
    fn juengster_preis_der_sich_rechnen_laesst() {
        let bills = [
            bill("2026-12-01", vec![bought("Reis", "REIS 1KG", 200)]),
            bill("2026-12-10", vec![bought("Reis", "REIS 500 G", 200)]),
        ];
        assert_eq!(one("500 g Reis", &bills, &[], &[]), Some(200));
        assert_eq!(one("500 g Reis", &bills, &[shelf("Reis", "2026-12-20", 900)], &[]), Some(200));
        assert_eq!(one("1 Packung Reis", &bills, &[shelf("Reis", "2026-12-20", 900)], &[]), Some(900));
    }

    #[test]
    fn stueck_nur_aus_gezaehlten_packungen() {
        let eggs = [bill("2026-12-20", vec![bought("Eier", "EIER BODENH. 10ST", 300)])];
        assert_eq!(one("3 Eier", &eggs, &[], &[]), Some(90));
        let loose = [bill("2026-12-20", vec![bought("Eier", "EIER BODENH.", 300)])];
        assert_eq!(one("3 Eier", &loose, &[], &[]), None);
        assert_eq!(one("3 Eier", &loose, &[], &[scanned("Eier", 6.0, Unit::Piece)]), Some(150));
        let weighed = BillLine { weight_g: Some(500), ..bought("Reis", "REIS", 200) };
        assert_eq!(one("1 Packung Reis", &[bill("2026-12-20", vec![weighed])], &[], &[]), None);
    }

    #[test]
    fn stueckzahl_vom_bon_ist_keine_packungsgroesse() {
        let two = |food: &str, raw: &str| [bill("2026-12-20", vec![BillLine { packs: 2, ..bought(food, raw, 198) }])];
        let paprika = two("Paprika", "PAPRIKA 2 STK X 0,99");
        assert_eq!(one("2 Paprika", &paprika, &[], &[]), None);
        assert_eq!(one("2 Paprika", &paprika, &[], &[scanned("Paprika", 1.0, Unit::Piece)]), Some(200));
        assert_eq!(one("250 g Nudeln", &two("Nudeln", "NUDELN 500G 2 x 0,99"), &[], &[]), Some(50));
        assert_eq!(one("250 ml Milch", &two("Milch", "MILCH 500 ML 2 Stk x 0,99"), &[], &[]), Some(50));
        assert_eq!(one("250 ml Milch", &two("Milch", "MILCH 500 ML 2 x 0,99 1,98 B"), &[], &[]), Some(50));
        assert_eq!(one("5 Eier", &two("Eier", "EIER 10ST 2 STK X 0,99"), &[], &[]), Some(50));
    }

    #[test]
    fn gescannte_groesse_nur_wenn_auf_dem_bon_keine_steht() {
        let cup = [scanned("Joghurt", 150.0, Unit::G)];
        for (raw, cents) in [("JOGHURT", Some(200)), ("JOGHURT 4X150G", None), ("JOGHURT 4 X 150 G", None), ("JOGHURT 4ER 150G", None)] {
            let bills = [bill("2026-12-20", vec![bought("Joghurt", raw, 200)])];
            assert_eq!(one("150 g Joghurt", &bills, &[], &cup), cents, "{raw}");
        }
    }

    #[test]
    fn absurde_menge_laeuft_nicht_ueber() {
        let pack = Part { amount: Some(f32::MAX), ..part("1 Packung Reis") };
        let cost = dish_cost(&[pack], &foods(&["Reis"]), &[], &[shelf("Reis", "2026-12-20", 199)], &[], 1, day(TODAY));
        assert_eq!(cost.unwrap().cents, i64::MAX);
    }

    #[test]
    fn preis_auch_unter_einzahl_oder_mehrzahl() {
        let known = foods(&["Zwiebel", "Zwiebeln", "Zwiebelsuppe"]);
        let price = |food: &str| {
            let packs = [scanned(food, 10.0, Unit::Piece)];
            let typed = [shelf(food, "2026-12-20", 200)];
            dish_cost(&[part("1 Zwiebel, gewürfelt")], &known, &[], &typed, &packs, 1, day(TODAY)).map(|c| c.cents)
        };
        assert_eq!((price("Zwiebel"), price("Zwiebeln"), price("Zwiebelsuppe")), (Some(20), Some(20), None));
    }

    #[test]
    fn unsicherer_bon_lehrt_nichts() {
        let line = || bought("Reis", "REIS 1KG", 200);
        let short = Bill { total_cents: 300, ..bill("2026-12-20", vec![line()]) };
        let unclear = bill("2026-12-20", vec![BillLine { check: true, ..line() }]);
        for bad in [short, unclear] {
            assert_eq!(one("500 g Reis", &[bad], &[], &[]), None);
        }
    }

    #[test]
    fn groesse_im_bon_namen() {
        for (raw, size) in [
            ("HACKFL GEM 500G", Some((500.0, Unit::G))),
            ("KAFFEE 500 g", Some((500.0, Unit::G))),
            ("MEHL 1.500G", Some((1500.0, Unit::G))),
            ("WASSER 1.500 ML", Some((1500.0, Unit::Ml))),
            ("MEHL 1.500 KG", Some((1500.0, Unit::G))),
            ("SAFT 1.5L", Some((1500.0, Unit::Ml))),
            ("BIO H-MILCH 1,5% 1L", Some((1000.0, Unit::Ml))),
            ("COLA 0,33L", Some((330.0, Unit::Ml))),
            ("EIER 10ST", Some((10.0, Unit::Piece))),
            ("WASSER 6X1,5L", None),
            ("SAHNE 2 X 200 G", None),
            ("COLA 1,25", None),
            ("PIZZA 0G", None),
            ("", None),
        ] {
            assert_eq!(size_of(&bought("", raw, 100), None), size, "{raw}");
        }
    }
}
