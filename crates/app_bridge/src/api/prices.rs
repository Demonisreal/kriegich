use domain::prices;

use crate::api::food::{FoodUnit, unit_in, unit_out};
use crate::api::shop::{Bill, SeenPrice, bill_in, seen_in};
use crate::api::tasks::parse_day;
use crate::api::week::{Load, to_load};

/// `Sized`: Größe steht im Bon-Namen. `Loose`: Ware nach Gewicht. `Unsized`: Größe unbekannt.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum PackKind {
    Sized,
    Loose,
    Unsized,
}

/// `size` und `unit` nur bei `Sized`, `weight_g` nur bei `Loose`, `raw_key` nur bei `Unsized` (leer, wenn von Hand).
pub struct PricePack {
    pub kind: PackKind,
    pub size: Option<f32>,
    pub unit: Option<FoodUnit>,
    pub weight_g: Option<u32>,
    pub raw_key: Option<String>,
    pub bio: bool,
}

/// Ein Preis und seine Stelle in den Listen für `sights`: `bill` mit `line` oder `typed`. Lose Ware steht je Kilo da.
pub struct Sight {
    pub bill: Option<u32>,
    pub line: Option<u32>,
    pub typed: Option<u32>,
    pub grocery_id: String,
    pub shop: String,
    pub day: String,
    pub cents: i64,
    pub pack: PricePack,
}

pub struct SizedCount {
    pub known: u16,
    pub all: u16,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Per {
    Kilo,
    Litre,
    Piece,
}

pub struct UnitPrice {
    pub cents: i64,
    pub per: Per,
}

/// Nur `Usual` trägt einen Vergleich.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Trust {
    Once,
    Unsure,
    Usual,
    Old,
}

pub struct UsualPrice {
    pub shop: String,
    pub pack: PricePack,
    pub cents: i64,
    pub trust: Trust,
    pub last_cents: i64,
    pub last_day: String,
    pub days: u16,
}

pub struct Wanted {
    pub grocery_id: String,
    pub packs: u32,
}

/// Aus Sicht des anderen Ladens. `Moving`: Die letzten Preise ergeben ein anderes Urteil.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum ShopVerdict {
    Unknown,
    Moving,
    Even,
    Cheaper,
    Dearer,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum SkipReason {
    NoPrice,
    Old,
    NoSize,
    Once,
    Unsure,
    OtherKind,
    OtherSize,
}

pub struct Counted {
    pub grocery_id: String,
    pub usual_cents: i64,
    pub other_cents: i64,
}

pub struct Skipped {
    pub grocery_id: String,
    pub reason: SkipReason,
}

/// `less_cents` ist über 0, wenn der andere Laden günstiger ist, und 0 bei `Unknown` und `Moving`.
pub struct ShopVs {
    pub shop: String,
    pub verdict: ShopVerdict,
    pub less_cents: i64,
    pub counted: Vec<Counted>,
    pub skipped: Vec<Skipped>,
}

pub struct Comparison {
    pub usual_shop: Option<String>,
    pub of: u16,
    pub others: Vec<ShopVs>,
}

/// `things` sind die IDs der Sachen, der größte Unterschied zuerst.
pub struct SecondShop {
    pub shop: String,
    pub less_cents: i64,
    pub things: Vec<String>,
}

pub struct PriceChange {
    pub grocery_id: String,
    pub shop: String,
    pub pack: PricePack,
    pub before_cents: i64,
    pub before_day: String,
    pub now_cents: i64,
    pub now_day: String,
}

fn pack_in(pack: PricePack) -> Result<prices::Pack, String> {
    let bio = pack.bio;
    let missing = |what: &str| format!("Packung ohne {what}");
    Ok(match pack.kind {
        PackKind::Sized => prices::Pack::Sized {
            size: pack.size.ok_or_else(|| missing("Größe"))?,
            unit: unit_in(pack.unit.ok_or_else(|| missing("Einheit"))?),
            bio,
        },
        PackKind::Loose => prices::Pack::Loose { weight_g: pack.weight_g.ok_or_else(|| missing("Gewicht"))?, bio },
        PackKind::Unsized => prices::Pack::Unsized { raw_key: pack.raw_key.ok_or_else(|| missing("Bon-Namen"))? },
    })
}

fn pack_out(pack: prices::Pack) -> PricePack {
    let empty = PricePack { kind: PackKind::Unsized, size: None, unit: None, weight_g: None, raw_key: None, bio: false };
    match pack {
        prices::Pack::Sized { size, unit, bio } => {
            PricePack { kind: PackKind::Sized, size: Some(size), unit: Some(unit_out(unit)), bio, ..empty }
        }
        prices::Pack::Loose { weight_g, bio } => {
            PricePack { kind: PackKind::Loose, weight_g: Some(weight_g), bio, ..empty }
        }
        prices::Pack::Unsized { raw_key } => PricePack { raw_key: Some(raw_key), ..empty },
    }
}

fn sight_in(s: Sight) -> Result<prices::Sight, String> {
    let from = match (s.bill, s.line, s.typed) {
        (Some(bill), Some(line), None) => prices::SightFrom::Line { bill, line },
        (None, None, Some(typed)) => prices::SightFrom::Typed(typed),
        _ => return Err(format!("Preis ohne Herkunft: {}", s.grocery_id)),
    };
    Ok(prices::Sight {
        from,
        grocery_id: s.grocery_id,
        shop: s.shop,
        day: parse_day(&s.day)?,
        cents: s.cents,
        pack: pack_in(s.pack)?,
    })
}

fn sight_out(s: prices::Sight) -> Sight {
    let (bill, line, typed) = match s.from {
        prices::SightFrom::Line { bill, line } => (Some(bill), Some(line), None),
        prices::SightFrom::Typed(typed) => (None, None, Some(typed)),
    };
    Sight {
        bill,
        line,
        typed,
        grocery_id: s.grocery_id,
        shop: s.shop,
        day: s.day.to_string(),
        cents: s.cents,
        pack: pack_out(s.pack),
    }
}

pub(crate) fn sights_in(sights: Vec<Sight>) -> Result<Vec<prices::Sight>, String> {
    sights.into_iter().map(sight_in).collect()
}

pub(crate) fn usual_out(p: prices::UsualPrice) -> UsualPrice {
    UsualPrice {
        shop: p.shop,
        pack: pack_out(p.pack),
        cents: p.cents,
        trust: match p.trust {
            prices::Trust::Once => Trust::Once,
            prices::Trust::Unsure => Trust::Unsure,
            prices::Trust::Usual => Trust::Usual,
            prices::Trust::Old => Trust::Old,
        },
        last_cents: p.last_cents,
        last_day: p.last_day.to_string(),
        days: p.days,
    }
}

fn wanted_in(list: Vec<Wanted>) -> Vec<prices::Wanted> {
    list.into_iter().map(|w| prices::Wanted { grocery_id: w.grocery_id, packs: w.packs }).collect()
}

/// Jeder Preis aus den Bons und vom Regal, `typed` sind die vom Regal.
#[flutter_rust_bridge::frb(sync)]
pub fn sights(bills: Vec<Bill>, typed: Vec<SeenPrice>) -> Result<Vec<Sight>, String> {
    let bills = bills.into_iter().map(bill_in).collect::<Result<Vec<_>, String>>()?;
    let typed = typed.into_iter().map(seen_in).collect::<Result<Vec<_>, String>>()?;
    Ok(prices::sights(&bills, &typed).into_iter().map(sight_out).collect())
}

/// Aus „REWE MARKT GMBH“ wird „REWE“, unbekannte Läden behalten ihren Schlüssel.
#[flutter_rust_bridge::frb(sync)]
pub fn shop_chain(shop_key: String) -> String {
    prices::chain(&shop_key).into()
}

/// Bei wie vielen Sachen die Größe bekannt ist.
#[flutter_rust_bridge::frb(sync)]
pub fn sized_count(sights: Vec<Sight>) -> Result<SizedCount, String> {
    let (known, all) = prices::sized(&sights_in(sights)?);
    Ok(SizedCount { known, all })
}

#[flutter_rust_bridge::frb(sync)]
pub fn unit_price(cents: i64, pack: PricePack) -> Result<Option<UnitPrice>, String> {
    Ok(prices::unit_price(cents, &pack_in(pack)?).map(|(cents, per)| {
        let per = match per {
            prices::Per::Kilo => Per::Kilo,
            prices::Per::Litre => Per::Litre,
            prices::Per::Piece => Per::Piece,
        };
        UnitPrice { cents, per }
    }))
}

/// Eine Zeile je Packung, die mit dem jüngsten Kauf zuerst. `shop` ist der aus `Sight`.
#[flutter_rust_bridge::frb(sync)]
pub fn usual_prices(
    sights: Vec<Sight>,
    grocery_id: String,
    shop: String,
    today: String,
) -> Result<Vec<UsualPrice>, String> {
    Ok(prices::usual(&sights_in(sights)?, &grocery_id, &shop, parse_day(&today)?).into_iter().map(usual_out).collect())
}

/// Jeder Laden nur gegen den üblichen, alphabetisch.
#[flutter_rust_bridge::frb(sync)]
pub fn compare_shops(list: Vec<Wanted>, sights: Vec<Sight>, today: String) -> Result<Comparison, String> {
    let compared = prices::compare_shops(&wanted_in(list), &sights_in(sights)?, parse_day(&today)?);
    Ok(Comparison {
        usual_shop: compared.usual_shop,
        of: compared.of,
        others: compared.others.into_iter().map(shop_vs).collect(),
    })
}

fn shop_vs(other: prices::ShopVs) -> ShopVs {
    let verdict = match other.verdict {
        prices::Verdict::Unknown => ShopVerdict::Unknown,
        prices::Verdict::Moving => ShopVerdict::Moving,
        prices::Verdict::Even => ShopVerdict::Even,
        prices::Verdict::Cheaper => ShopVerdict::Cheaper,
        prices::Verdict::Dearer => ShopVerdict::Dearer,
    };
    let reason = |skip| match skip {
        prices::Skip::NoPrice => SkipReason::NoPrice,
        prices::Skip::Old => SkipReason::Old,
        prices::Skip::NoSize => SkipReason::NoSize,
        prices::Skip::Once => SkipReason::Once,
        prices::Skip::Unsure => SkipReason::Unsure,
        prices::Skip::OtherKind => SkipReason::OtherKind,
        prices::Skip::OtherSize => SkipReason::OtherSize,
    };
    ShopVs {
        shop: other.shop,
        verdict,
        less_cents: other.less_cents,
        counted: other
            .counted
            .into_iter()
            .map(|c| Counted { grocery_id: c.grocery_id, usual_cents: c.usual_cents, other_cents: c.other_cents })
            .collect(),
        skipped: other
            .skipped
            .into_iter()
            .map(|(grocery_id, skip)| Skipped { grocery_id, reason: reason(skip) })
            .collect(),
    }
}

/// `least_cents` 0 heißt „Nie“, dann bleibt es leer, ebenso bei wenig Antrieb und nach „Heute geht nichts“.
#[flutter_rust_bridge::frb(sync)]
pub fn second_shops(
    list: Vec<Wanted>,
    sights: Vec<Sight>,
    load: Load,
    quiet: bool,
    least_cents: i64,
    today: String,
) -> Result<Vec<SecondShop>, String> {
    let (list, sights) = (wanted_in(list), sights_in(sights)?);
    Ok(prices::second_shops(&list, &sights, to_load(load), quiet, least_cents, parse_day(&today)?)
        .into_iter()
        .map(|s| SecondShop { shop: s.shop, less_cents: s.less_cents, things: s.things })
        .collect())
}

/// Der größte Unterschied zuerst.
#[flutter_rust_bridge::frb(sync)]
pub fn price_changes(sights: Vec<Sight>, today: String) -> Result<Vec<PriceChange>, String> {
    Ok(prices::price_changes(&sights_in(sights)?, parse_day(&today)?)
        .into_iter()
        .map(|c| PriceChange {
            grocery_id: c.grocery_id,
            shop: c.shop,
            pack: pack_out(c.pack),
            before_cents: c.before_cents,
            before_day: c.before_day.to_string(),
            now_cents: c.now_cents,
            now_day: c.now_day.to_string(),
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::receipt::LineKind;
    use crate::api::shop::BillLine;

    const TODAY: &str = "2026-12-26";

    fn bill(shop: &str, day: &str, lines: &[(&str, &str, i64, Option<u32>)]) -> Bill {
        let lines: Vec<_> = lines
            .iter()
            .map(|&(id, raw, cents, weight_g)| BillLine {
                raw: raw.into(),
                kind: LineKind::Goods,
                grocery_id: Some(id.into()),
                packs: 1,
                weight_g,
                cents,
                check: false,
            })
            .collect();
        let total_cents = lines.iter().map(|l| l.cents).sum();
        Bill { shop_key: shop.into(), day: day.into(), total_cents, lines }
    }

    fn seen() -> Vec<Sight> {
        let shelf = SeenPrice {
            grocery_id: "brot".into(),
            shop_key: "ALDI".into(),
            day: "2026-12-20".into(),
            cents: 179,
            typed: true,
        };
        let basket = |butter, milk, noodles| {
            [
                ("butter", "BUTTER 250G", butter, None),
                ("milch", "BIO MILCH 1L", milk, None),
                ("nudeln", "NUDELN 500G", noodles, None),
            ]
        };
        let bills = vec![
            bill("REWE MARKT GMBH", "2026-12-03", &basket(329, 215, 199)),
            bill("REWE", "2026-12-19", &basket(329, 215, 199)),
            bill("REWE", "2026-12-20", &[("aepfel", "AEPFEL", 159, Some(640))]),
            bill("ALDI", "2026-12-04", &basket(199, 105, 79)),
            bill("ALDI", "2026-12-18", &basket(199, 105, 79)),
        ];
        sights(bills, vec![shelf]).unwrap()
    }

    #[test]
    fn vom_bon_zum_ueblichen_preis() {
        let all = seen();
        let apples = all.iter().find(|s| s.grocery_id == "aepfel").unwrap();
        assert_eq!((apples.cents, apples.pack.kind, apples.pack.weight_g), (248, PackKind::Loose, Some(640)));
        let bread = all.iter().find(|s| s.grocery_id == "brot").unwrap();
        assert_eq!((bread.bill, bread.typed, bread.pack.raw_key.as_deref()), (None, Some(0), Some("")));

        let butter = usual_prices(seen(), "butter".into(), "REWE".into(), TODAY.into()).unwrap();
        assert_eq!((butter.len(), butter[0].cents, butter[0].trust, butter[0].days), (1, 329, Trust::Usual, 2));
        let kilo = unit_price(229, butter.into_iter().next().unwrap().pack).unwrap().unwrap();
        assert_eq!((kilo.cents, kilo.per), (916, Per::Kilo));
        let count = sized_count(seen()).unwrap();
        assert_eq!((count.known, count.all), (4, 5));
        assert_eq!(shop_chain("REWE MARKT GMBH".into()), "REWE");
    }

    #[test]
    fn zwei_laeden_und_der_extraweg() {
        let list = || ["butter", "milch", "nudeln"].map(|id| Wanted { grocery_id: id.into(), packs: 1 }).into();
        let compared = compare_shops(list(), seen(), TODAY.into()).unwrap();
        assert_eq!((compared.usual_shop.as_deref(), compared.of), (Some("REWE"), 3));
        let aldi = &compared.others[0];
        assert_eq!((aldi.verdict, aldi.less_cents, aldi.counted.len()), (ShopVerdict::Cheaper, 360, 3));
        let worth = |load, least| second_shops(list(), seen(), load, false, least, TODAY.into()).unwrap();
        assert_eq!(worth(Load::Much, 300)[0].things, ["butter", "nudeln", "milch"]);
        assert!(worth(Load::Much, 0).is_empty() && worth(Load::Little, 300).is_empty());
        assert!(price_changes(seen(), TODAY.into()).unwrap().is_empty());
    }

    #[test]
    fn halbe_angaben_sind_ein_fehler() {
        let mut all = seen();
        all[0].line = None;
        assert_eq!(sized_count(all).err().unwrap(), "Preis ohne Herkunft: butter");
        let pack = PricePack { kind: PackKind::Loose, size: None, unit: None, weight_g: None, raw_key: None, bio: false };
        assert_eq!(unit_price(199, pack).err().unwrap(), "Packung ohne Gewicht");
    }
}
