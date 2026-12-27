use std::cmp::Reverse;
use std::collections::{BTreeMap, BTreeSet, HashMap};

use chrono::NaiveDate;

use crate::cost::size_of;
use crate::food::Unit;
use crate::load::Load;
use crate::receipt::raw_key;
use crate::shop::{Bill, FRESH_DAYS, Seen, pack_cents, priced_at};

const USUAL_DAYS: usize = 5;
const COMPARE_DAYS: i64 = 90;
const LEAST_THINGS: usize = 3;
const EVEN_CENTS: i64 = 200;
const NOW_DAYS: i64 = 60;
const BEFORE_DAYS: i64 = 365;
const LEAST_CHANGE_CENTS: i64 = 10;

const CHAINS: [&str; 8] = ["REWE", "EDEKA", "ALDI", "LIDL", "DM", "ROSSMANN", "PENNY", "KAUFLAND"];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SightFrom {
    Line { bill: u32, line: u32 },
    Typed(u32),
}

#[derive(Debug, Clone, PartialEq)]
pub enum Pack {
    Sized { size: f32, unit: Unit, bio: bool },
    Loose { weight_g: u32, bio: bool },
    Unsized { raw_key: String },
}

#[derive(Debug, Clone, PartialEq)]
pub struct Sight {
    pub from: SightFrom,
    pub grocery_id: String,
    pub shop: String,
    pub day: NaiveDate,
    pub cents: i64,
    pub pack: Pack,
}

type Kind<'a> = (u8, Reverse<u32>, u8, bool, &'a str);

fn kind(pack: &Pack) -> Kind<'_> {
    match pack {
        Pack::Sized { size, unit, bio } => (0, Reverse(size.to_bits()), *unit as u8, *bio, ""),
        Pack::Loose { bio, .. } => (1, Reverse(0), 0, *bio, ""),
        Pack::Unsized { raw_key } => (2, Reverse(0), 0, false, raw_key),
    }
}

fn weight(pack: &Pack) -> u32 {
    if let Pack::Loose { weight_g, .. } = pack { *weight_g } else { 0 }
}

pub fn chain(shop_key: &str) -> &str {
    let words: Vec<&str> = shop_key.split(' ').collect();
    if words.starts_with(&["REWE", "TO", "GO"]) {
        return shop_key;
    }
    if words.starts_with(&["E", "CENTER"]) || words.contains(&"MARKTKAUF") {
        return "EDEKA";
    }
    words.into_iter().find(|w| CHAINS.contains(w)).unwrap_or(shop_key)
}

pub fn sights(bills: &[Bill], typed: &[Seen]) -> Vec<Sight> {
    let billed = bills.iter().enumerate().flat_map(|(at, bill)| {
        priced_at(bill).filter_map(move |(line_at, line)| {
            let raw_key = raw_key(&line.raw, line.cents);
            let bio = raw_key.split(' ').any(|w| w.starts_with("BIO") || w.ends_with("BIO"));
            let (cents, pack) = match line.weight_g {
                Some(0) => return None,
                Some(weight_g) => {
                    (rounded(line.cents as f64 * 1000.0 / f64::from(weight_g)), Pack::Loose { weight_g, bio })
                }
                None => {
                    let pack = match size_of(line, None) {
                        Some((size, unit)) => Pack::Sized { size, unit, bio },
                        None => Pack::Unsized { raw_key },
                    };
                    (pack_cents(line)?, pack)
                }
            };
            Some(Sight {
                from: SightFrom::Line { bill: at as u32, line: line_at as u32 },
                grocery_id: line.grocery_id.clone()?,
                shop: chain(&bill.shop_key).into(),
                day: bill.day,
                cents,
                pack,
            })
        })
    });
    let by_hand = typed.iter().enumerate().filter(|(_, seen)| seen.cents > 0).map(|(at, seen)| Sight {
        from: SightFrom::Typed(at as u32),
        grocery_id: seen.grocery_id.clone(),
        shop: chain(&seen.shop_key).into(),
        day: seen.day,
        cents: seen.cents,
        pack: Pack::Unsized { raw_key: String::new() },
    });
    let all: Vec<Sight> = billed.chain(by_hand).collect();

    let mut highest: HashMap<(&str, &str, NaiveDate, Kind), usize> = HashMap::new();
    for (at, sight) in all.iter().enumerate() {
        let kept = highest.entry((&sight.grocery_id, &sight.shop, sight.day, kind(&sight.pack))).or_insert(at);
        let price = |at: usize| (all[at].cents, weight(&all[at].pack));
        if price(at) > price(*kept) {
            *kept = at;
        }
    }
    let kept: BTreeSet<usize> = highest.into_values().collect();
    kept.into_iter().map(|at| all[at].clone()).collect()
}

pub fn sized(sights: &[Sight]) -> (u16, u16) {
    let things = |known: fn(&Pack) -> bool| {
        sights.iter().filter(|s| known(&s.pack)).map(|s| &s.grocery_id).collect::<BTreeSet<_>>().len() as u16
    };
    (things(|pack| !matches!(pack, Pack::Unsized { .. })), things(|_| true))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Per {
    Kilo,
    Litre,
    Piece,
}

fn rounded(cents: f64) -> i64 {
    cents.round() as i64
}

pub fn unit_price(cents: i64, pack: &Pack) -> Option<(i64, Per)> {
    let (size, unit) = match pack {
        Pack::Loose { .. } => return Some((cents, Per::Kilo)),
        Pack::Sized { size, unit, .. } => (f64::from(*size), unit),
        Pack::Unsized { .. } => return None,
    };
    let (many, per) = match unit {
        Unit::G => (1000.0, Per::Kilo),
        Unit::Ml => (1000.0, Per::Litre),
        Unit::Piece => (1.0, Per::Piece),
        _ => return None,
    };
    Some((rounded(cents as f64 * many / size), per))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Trust {
    Once,
    Unsure,
    Usual,
    Old,
}

#[derive(Debug, Clone, PartialEq)]
pub struct UsualPrice {
    pub shop: String,
    pub pack: Pack,
    pub cents: i64,
    pub trust: Trust,
    pub last_cents: i64,
    pub last_day: NaiveDate,
    pub days: u16,
}

pub fn usual(sights: &[Sight], grocery_id: &str, shop: &str, today: NaiveDate) -> Vec<UsualPrice> {
    let mut by_kind: BTreeMap<Kind, Vec<&Sight>> = BTreeMap::new();
    for sight in sights.iter().filter(|s| s.grocery_id == grocery_id && s.shop == shop) {
        by_kind.entry(kind(&sight.pack)).or_default().push(sight);
    }
    let mut prices: Vec<UsualPrice> = by_kind
        .into_values()
        .map(|mut seen| {
            seen.sort_by_key(|s| Reverse(s.day));
            let last = seen[0];
            let fresh = seen.iter().filter(|s| (today - s.day).num_days() <= FRESH_DAYS);
            let mut cents: Vec<i64> = fresh.take(USUAL_DAYS).map(|s| s.cents).collect();
            cents.sort();
            let middle = cents.get(cents.len() / 2).copied().unwrap_or(last.cents);
            let (cents_now, trust) = match cents[..] {
                [] => (last.cents, Trust::Old),
                [_] => (last.cents, Trust::Once),
                [low, high] | [low, _, high] if 4 * (high - low) > high => (last.cents, Trust::Unsure),
                _ => (middle, Trust::Usual),
            };
            UsualPrice {
                shop: shop.into(),
                pack: last.pack.clone(),
                cents: cents_now,
                trust,
                last_cents: last.cents,
                last_day: last.day,
                days: cents.len() as u16,
            }
        })
        .collect();
    prices.sort_by_key(|p| Reverse(p.last_day));
    prices
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Wanted {
    pub grocery_id: String,
    pub packs: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Unknown,
    Moving,
    Even,
    Cheaper,
    Dearer,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Skip {
    NoPrice,
    Old,
    NoSize,
    Once,
    Unsure,
    OtherKind,
    OtherSize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Counted {
    pub grocery_id: String,
    pub usual_cents: i64,
    pub other_cents: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ShopVs {
    pub shop: String,
    pub verdict: Verdict,
    pub less_cents: i64,
    pub counted: Vec<Counted>,
    pub skipped: Vec<(String, Skip)>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Comparison {
    pub usual_shop: Option<String>,
    pub of: u16,
    pub others: Vec<ShopVs>,
}

struct Pair {
    grocery_id: String,
    usual: (i64, i64),
    last: (i64, i64),
}

pub(crate) const FLAWS: [Skip; 4] = [Skip::Old, Skip::NoSize, Skip::Once, Skip::Unsure];

pub(crate) fn has_flaw(price: &UsualPrice, flaw: Skip, today: NaiveDate) -> bool {
    match flaw {
        Skip::Old => price.trust == Trust::Old || (today - price.last_day).num_days() > COMPARE_DAYS,
        Skip::NoSize => matches!(price.pack, Pack::Unsized { .. }),
        Skip::Once => price.trust == Trust::Once,
        Skip::Unsure => price.trust == Trust::Unsure,
        _ => false,
    }
}

fn flaw(prices: &[UsualPrice], today: NaiveDate) -> Option<Skip> {
    if prices.is_empty() {
        return Some(Skip::NoPrice);
    }
    let first = |p: &UsualPrice| FLAWS.into_iter().find(|f| has_flaw(p, *f, today));
    let furthest = prices.iter().map(first).collect::<Option<Vec<Skip>>>()?.into_iter().max();
    FLAWS.into_iter().find(|f| prices.iter().all(|p| has_flaw(p, *f, today))).or(furthest)
}

fn is_bio(pack: &Pack) -> bool {
    matches!(pack, Pack::Sized { bio: true, .. } | Pack::Loose { bio: true, .. })
}

pub(crate) fn nearness(a: &Pack, b: &Pack) -> Option<f32> {
    let near = match (a, b) {
        (Pack::Sized { size: a, unit, .. }, Pack::Sized { size: b, unit: other, .. }) if unit == other => {
            a.min(*b) / a.max(*b)
        }
        (Pack::Loose { .. }, Pack::Loose { .. }) => 1.0,
        _ => return None,
    };
    (is_bio(a) == is_bio(b) && near >= 0.75).then_some(near)
}

fn amounts(cents: (i64, i64), packs: (&Pack, &Pack), count: u32) -> (i64, i64) {
    let (here, there) = (cents.0 as f64, cents.1 as f64);
    match packs {
        (Pack::Sized { size, .. }, Pack::Sized { size: other, .. }) => {
            let same = f64::from(*size) / f64::from(*other);
            (cents.0 * i64::from(count), rounded(there * same * f64::from(count)))
        }
        (loose, _) => {
            let kilos = f64::from(weight(loose)) / 1000.0;
            (rounded(here * kilos), rounded(there * kilos))
        }
    }
}

fn pair(wanted: &Wanted, here: &[UsualPrice], there: &[UsualPrice], today: NaiveDate) -> Result<Pair, Skip> {
    if let Some(skip) = [here, there].into_iter().filter_map(|prices| flaw(prices, today)).min() {
        return Err(skip);
    }
    let sure = |p: &&UsualPrice| FLAWS.iter().all(|f| !has_flaw(p, *f, today));
    let fitting = here.iter().filter(sure).find_map(|a| {
        let near = there.iter().filter(sure).filter_map(|b| Some((nearness(&a.pack, &b.pack)?, b)));
        near.min_by(|(x, _), (y, _)| y.total_cmp(x)).map(|(_, b)| (a, b))
    });
    let Some((a, b)) = fitting else {
        let same_kind = here.iter().filter(sure).any(|a| {
            there.iter().filter(sure).any(|b| is_bio(&a.pack) == is_bio(&b.pack))
        });
        return Err(if same_kind { Skip::OtherSize } else { Skip::OtherKind });
    };
    let packs = (&a.pack, &b.pack);
    Ok(Pair {
        grocery_id: wanted.grocery_id.clone(),
        usual: amounts((a.cents, b.cents), packs, wanted.packs),
        last: amounts((a.last_cents, b.last_cents), packs, wanted.packs),
    })
}

fn judge(pairs: &[Pair], of: usize) -> (Verdict, i64) {
    if pairs.len() < LEAST_THINGS || 2 * pairs.len() < of {
        return (Verdict::Unknown, 0);
    }
    let less = |amount: fn(&Pair) -> (i64, i64)| pairs.iter().map(amount).map(|(here, there)| here - there).sum();
    let (usual, last): (i64, i64) = (less(|p| p.usual), less(|p| p.last));
    let verdict = |less: i64| match less {
        EVEN_CENTS.. => Verdict::Cheaper,
        ..=0 if less <= -EVEN_CENTS => Verdict::Dearer,
        _ => Verdict::Even,
    };
    if verdict(usual) != verdict(last) {
        return (Verdict::Moving, 0);
    }
    (verdict(usual), if last.abs() < usual.abs() { last } else { usual })
}

fn is_fresh(sight: &Sight, today: NaiveDate) -> bool {
    (today - sight.day).num_days() <= FRESH_DAYS
}

fn usual_shop(sights: &[Sight], today: NaiveDate) -> Option<&str> {
    let mut days: BTreeMap<&str, BTreeSet<NaiveDate>> = BTreeMap::new();
    for sight in sights.iter().filter(|s| is_fresh(s, today) && matches!(s.from, SightFrom::Line { .. })) {
        days.entry(&sight.shop).or_default().insert(sight.day);
    }
    days.into_iter().max_by_key(|(shop, days)| (days.len(), days.last().copied(), Reverse(*shop))).map(|(shop, _)| shop)
}

struct Versus<'a> {
    shop: &'a str,
    pairs: Vec<Pair>,
    skipped: Vec<(String, Skip)>,
}

fn versus<'a>(list: &[Wanted], sights: &'a [Sight], home: &str, today: NaiveDate) -> Vec<Versus<'a>> {
    let shops: BTreeSet<&str> = sights.iter().filter(|s| is_fresh(s, today)).map(|s| s.shop.as_str()).collect();
    let here: Vec<_> = list.iter().map(|w| (w, usual(sights, &w.grocery_id, home, today))).collect();
    let mut others = Vec::new();
    for shop in shops.into_iter().filter(|shop| *shop != home) {
        let (mut pairs, mut skipped) = (Vec::new(), Vec::new());
        for (wanted, here) in &here {
            match pair(wanted, here, &usual(sights, &wanted.grocery_id, shop, today), today) {
                Ok(both) => pairs.push(both),
                Err(skip) => skipped.push((wanted.grocery_id.clone(), skip)),
            }
        }
        others.push(Versus { shop, pairs, skipped });
    }
    others
}

fn once_each(list: &[Wanted]) -> Vec<Wanted> {
    let mut once: Vec<Wanted> = Vec::new();
    for wanted in list {
        match once.iter_mut().find(|w| w.grocery_id == wanted.grocery_id) {
            Some(same) => same.packs = same.packs.saturating_add(wanted.packs),
            None => once.push(wanted.clone()),
        }
    }
    once
}

pub fn compare_shops(list: &[Wanted], sights: &[Sight], today: NaiveDate) -> Comparison {
    let list = once_each(list);
    let home = usual_shop(sights, today);
    let others = home.map(|home| versus(&list, sights, home, today)).unwrap_or_default();
    let others = others.into_iter().map(|Versus { shop, pairs, skipped }| {
        let (verdict, less_cents) = judge(&pairs, list.len());
        let counted = pairs.into_iter().map(|Pair { grocery_id, usual: (usual_cents, other_cents), .. }| Counted {
            grocery_id,
            usual_cents,
            other_cents,
        });
        ShopVs { shop: shop.into(), verdict, less_cents, counted: counted.collect(), skipped }
    });
    Comparison { usual_shop: home.map(String::from), of: list.len() as u16, others: others.collect() }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SecondShop {
    pub shop: String,
    pub less_cents: i64,
    pub things: Vec<String>,
}

pub fn second_shops(
    list: &[Wanted],
    sights: &[Sight],
    load: Load,
    quiet: bool,
    least_cents: i64,
    today: NaiveDate,
) -> Vec<SecondShop> {
    let Some(home) = usual_shop(sights, today) else { return Vec::new() };
    if load == Load::Little || quiet || least_cents <= 0 {
        return Vec::new();
    }
    let list = once_each(list);
    let mut worth = Vec::new();
    for Versus { shop, pairs, .. } in versus(&list, sights, home, today) {
        if matches!(judge(&pairs, list.len()).0, Verdict::Unknown | Verdict::Moving) {
            continue;
        }
        let less = |p: &Pair| (p.usual.0 - p.usual.1).min(p.last.0 - p.last.1);
        let mut cheaper: Vec<(Reverse<i64>, String)> =
            pairs.into_iter().map(|p| (Reverse(less(&p)), p.grocery_id)).filter(|(less, _)| less.0 > 0).collect();
        cheaper.sort();
        let less_cents: i64 = cheaper.iter().map(|(less, _)| less.0).sum();
        if less_cents >= least_cents {
            let things = cheaper.into_iter().map(|(_, id)| id).collect();
            worth.push(SecondShop { shop: shop.into(), less_cents, things });
        }
    }
    worth
}

#[derive(Debug, Clone, PartialEq)]
pub struct PriceChange {
    pub grocery_id: String,
    pub shop: String,
    pub pack: Pack,
    pub before_cents: i64,
    pub before_day: NaiveDate,
    pub now_cents: i64,
    pub now_day: NaiveDate,
}

pub fn price_changes(sights: &[Sight], today: NaiveDate) -> Vec<PriceChange> {
    let mut groups: BTreeMap<(&str, &str, Kind), Vec<&Sight>> = BTreeMap::new();
    for sight in sights.iter().filter(|s| matches!(s.from, SightFrom::Line { .. })) {
        groups.entry((&sight.grocery_id, &sight.shop, kind(&sight.pack))).or_default().push(sight);
    }
    let mut changes: Vec<PriceChange> = groups
        .into_values()
        .filter_map(|mut seen| {
            seen.sort_by_key(|s| Reverse(s.day));
            let age = |s: &Sight| (today - s.day).num_days();
            let [now, second, ..] = seen[..] else { return None };
            let before: Vec<&Sight> =
                seen.iter().filter(|s| (NOW_DAYS + 1..=BEFORE_DAYS).contains(&age(s))).copied().collect();
            if age(second) > NOW_DAYS || before.len() < 2 {
                return None;
            }
            let mut cents: Vec<i64> = before.iter().map(|s| s.cents).collect();
            cents.sort();
            let (low, high) = (cents[(cents.len() - 1) / 2], cents[cents.len() / 2]);
            let far = |less: i64, more: i64, from: i64| more - less >= LEAST_CHANGE_CENTS && 10 * (more - less) >= from;
            let dearer = [now, second].iter().all(|s| far(high, s.cents, high));
            let cheaper = [now, second].iter().all(|s| far(s.cents, low, low));
            if !dearer && !cheaper {
                return None;
            }
            let before_cents = if dearer { high } else { low };
            Some(PriceChange {
                grocery_id: now.grocery_id.clone(),
                shop: now.shop.clone(),
                pack: now.pack.clone(),
                before_cents,
                before_day: before.iter().find(|s| s.cents == before_cents)?.day,
                now_cents: now.cents,
                now_day: now.day,
            })
        })
        .collect();
    let share = |c: &PriceChange| (c.now_cents - c.before_cents).abs() as f64 / c.before_cents as f64;
    changes.sort_by(|a, b| share(b).total_cmp(&share(a)));
    changes
}

#[cfg(test)]
pub(crate) mod tests {
    use std::fs;
    use std::path::Path;
    use std::time::{Duration, Instant};

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::load::tests::CaseLoad;
    use crate::motivation::tests::day;
    use crate::receipt::LineKind;
    use crate::shop::BillLine;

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
        Sights {
            #[serde(default)]
            bills: Vec<BillRow>,
            #[serde(default)]
            typed: Vec<TypedRow>,
        },
        // Sachen mit Größe, alle Sachen
        Sized { bought: Vec<Bought> },
        Chain { shops: Vec<String> },
        UnitPrice { bought: Vec<Bought> },
        Usual { today: String, bought: Vec<Bought>, #[serde(default)] typed: Vec<TypedRow>, grocery: String, shop: String },
        CompareShops { today: String, list: Vec<(String, u32)>, bought: Vec<Bought>, #[serde(default)] typed: Vec<TypedRow> },
        SecondShops {
            today: String,
            list: Vec<(String, u32)>,
            bought: Vec<Bought>,
            load: CaseLoad,
            #[serde(default)]
            quiet: bool,
            least: i64,
        },
        PriceChanges { today: String, bought: Vec<Bought>, #[serde(default)] typed: Vec<TypedRow> },
    }

    // Sache, Laden, Tag, Cent
    type TypedRow = (String, String, String, i64);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct BillRow {
        shop: String,
        day: String,
        total: i64,
        lines: Vec<LineRow>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct LineRow {
        raw: String,
        cents: i64,
        grocery: Option<String>,
        #[serde(default)]
        kind: Option<String>,
        #[serde(default = "one")]
        packs: u32,
        weight_g: Option<u32>,
        #[serde(default)]
        check: bool,
    }

    fn one() -> u32 {
        1
    }

    // dieselbe Sache mehrmals, jedes Mal ein eigener Bon; `loose` ist Tag, Cent, Gramm
    #[derive(Deserialize, Clone)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct Bought {
        shop: String,
        grocery: String,
        raw: String,
        #[serde(default)]
        paid: Vec<(String, i64)>,
        #[serde(default)]
        loose: Vec<(String, i64, u32)>,
    }

    fn line(raw: &str, grocery: &str, cents: i64, weight_g: Option<u32>) -> BillLine {
        BillLine {
            raw: raw.into(),
            kind: LineKind::Goods,
            grocery_id: Some(grocery.into()),
            packs: 1,
            weight_g,
            cents,
            check: false,
        }
    }

    pub(crate) fn bills(bought: &[Bought]) -> Vec<Bill> {
        let bill = |b: &Bought, on: &str, cents: i64, weight_g| Bill {
            shop_key: b.shop.clone(),
            day: day(on),
            total_cents: cents,
            lines: vec![line(&b.raw, &b.grocery, cents, weight_g)],
        };
        let all = bought.iter().flat_map(|b| {
            let packs = b.paid.iter().map(move |(on, cents)| bill(b, on, *cents, None));
            packs.chain(b.loose.iter().map(move |(on, cents, grams)| bill(b, on, *cents, Some(*grams))))
        });
        all.collect()
    }

    fn typed(rows: Vec<TypedRow>) -> Vec<Seen> {
        rows.into_iter()
            .map(|(grocery_id, shop_key, on, cents)| Seen { grocery_id, shop_key, day: day(&on), cents, typed: true })
            .collect()
    }

    fn wanted(list: Vec<(String, u32)>) -> Vec<Wanted> {
        list.into_iter().map(|(grocery_id, packs)| Wanted { grocery_id, packs }).collect()
    }

    fn read_bill(row: BillRow) -> Bill {
        let lines = row.lines.into_iter().map(|l| BillLine {
            kind: match l.kind.as_deref() {
                None => LineKind::Goods,
                Some("deposit") => LineKind::Deposit,
                Some("discount") => LineKind::Discount,
                Some("other") => LineKind::Other,
                Some(other) => panic!("keine Art: {other}"),
            },
            raw: l.raw,
            grocery_id: l.grocery,
            packs: l.packs,
            weight_g: l.weight_g,
            cents: l.cents,
            check: l.check,
        });
        Bill { shop_key: row.shop, day: day(&row.day), total_cents: row.total, lines: lines.collect() }
    }

    fn pack_json(pack: &Pack) -> Value {
        match pack {
            Pack::Sized { size, unit, bio } => json!({"size": size, "unit": unit, "bio": bio}),
            Pack::Loose { weight_g, bio } => json!({"weight_g": weight_g, "bio": bio}),
            Pack::Unsized { raw_key } => json!(raw_key),
        }
    }

    pub(crate) fn name(debug: impl std::fmt::Debug) -> String {
        let mut snake = String::new();
        for c in format!("{debug:?}").chars() {
            if c.is_uppercase() && !snake.is_empty() {
                snake.push('_');
            }
            snake.push(c.to_ascii_lowercase());
        }
        snake
    }

    fn versus_json(vs: &ShopVs) -> Value {
        let counted: Vec<_> = vs.counted.iter().map(|c| json!([c.grocery_id, c.usual_cents, c.other_cents])).collect();
        let skipped: Vec<_> = vs.skipped.iter().map(|(id, why)| json!([id, name(why)])).collect();
        json!({"shop": vs.shop, "verdict": name(vs.verdict), "less": vs.less_cents, "counted": counted, "skipped": skipped})
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Sights { bills, typed: rows } => {
                let bills: Vec<_> = bills.into_iter().map(read_bill).collect();
                let from = |from| match from {
                    SightFrom::Line { bill, line } => json!([bill, line]),
                    SightFrom::Typed(at) => json!(at),
                };
                let row = |s: &Sight| json!([from(s.from), s.grocery_id, s.shop, s.cents, pack_json(&s.pack)]);
                sights(&bills, &typed(rows)).iter().map(row).collect()
            }
            Call::Sized { bought } => json!(sized(&sights(&bills(&bought), &[]))),
            Call::Chain { shops } => shops.iter().map(|shop| chain(shop)).collect(),
            Call::UnitPrice { bought } => sights(&bills(&bought), &[])
                .iter()
                .map(|s| json!(unit_price(s.cents, &s.pack).map(|(cents, per)| (cents, name(per)))))
                .collect(),
            Call::Usual { today, bought, typed: rows, grocery, shop } => {
                usual(&sights(&bills(&bought), &typed(rows)), &grocery, &shop, day(&today))
                    .iter()
                    .map(|p| {
                        json!({
                            "pack": pack_json(&p.pack),
                            "trust": name(p.trust),
                            "cents": p.cents,
                            "last": [p.last_day.to_string(), p.last_cents],
                            "days": p.days,
                        })
                    })
                    .collect()
            }
            Call::CompareShops { today, list, bought, typed: rows } => {
                let sights = sights(&bills(&bought), &typed(rows));
                let Comparison { usual_shop, of, others } = compare_shops(&wanted(list), &sights, day(&today));
                let others: Vec<_> = others.iter().map(versus_json).collect();
                json!({"usual": usual_shop, "of": of, "others": others})
            }
            Call::SecondShops { today, list, bought, load, quiet, least } => {
                let sights = sights(&bills(&bought), &[]);
                second_shops(&wanted(list), &sights, load.into(), quiet, least, day(&today))
                    .iter()
                    .map(|s| json!([s.shop, s.less_cents, s.things]))
                    .collect()
            }
            Call::PriceChanges { today, bought, typed: rows } => {
                price_changes(&sights(&bills(&bought), &typed(rows)), day(&today))
                    .iter()
                    .map(|c| {
                        json!({
                            "grocery": c.grocery_id,
                            "shop": c.shop,
                            "pack": pack_json(&c.pack),
                            "before": [c.before_day.to_string(), c.before_cents],
                            "now": [c.now_day.to_string(), c.now_cents],
                        })
                    })
                    .collect()
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/prices");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 89);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    const TODAY: &str = "2026-12-26";
    const THINGS: [(&str, &str, i64); 6] = [
        ("butter", "BUTTER 250G", 229),
        ("milch", "MILCH 1L", 115),
        ("nudeln", "NUDELN 500G", 99),
        ("eier", "EIER 10ST", 249),
        ("kaese", "KAESE 400G", 279),
        ("aepfel", "AEPFEL", 200),
    ];

    // bunt gemischt, aber immer dasselbe: Preise und Größen schwanken je Laden
    fn many(shops: &[&str], days: u64) -> Vec<Bill> {
        let mut all = Vec::new();
        for back in 0..days {
            let shop = back as usize % shops.len();
            let lines: Vec<BillLine> = THINGS
                .iter()
                .enumerate()
                .filter(|(at, _)| !(back as usize + at).is_multiple_of(7))
                .map(|(at, (id, raw, cents))| {
                    let swing = (back as i64 * 7 + at as i64 * 13) % 31 - 12 * shop as i64;
                    line(raw, id, cents + swing, (*id == "aepfel").then_some(500 + back as u32 * 3))
                })
                .collect();
            all.push(Bill {
                shop_key: shops[shop].into(),
                day: day(TODAY) - chrono::Days::new(back * 2),
                total_cents: lines.iter().map(|l| l.cents).sum(),
                lines,
            });
        }
        all
    }

    fn whole_list() -> Vec<Wanted> {
        THINGS.iter().enumerate().map(|(at, (id, ..))| Wanted { grocery_id: (*id).into(), packs: at as u32 + 1 }).collect()
    }

    #[test]
    fn reihenfolge_der_bons_aendert_nichts() {
        let (today, list) = (day(TODAY), whole_list());
        let bills = many(&["REWE", "ALDI", "LIDL", "REWE"], 160);
        let answer = |bills: &[Bill]| {
            let sights = sights(bills, &[]);
            let second = second_shops(&list, &sights, Load::Some, false, 1, today);
            let usual = usual(&sights, "aepfel", "ALDI", today);
            (compare_shops(&list, &sights, today), second, price_changes(&sights, today), usual)
        };
        let before = answer(&bills);
        assert!(before.0.others.iter().all(|o| o.counted.len() == 6) && !before.1.is_empty());
        for turn in [1, 7, 80] {
            let mut turned = bills.clone();
            turned.rotate_left(turn);
            assert_eq!(answer(&turned), before);
            turned.reverse();
            assert_eq!(answer(&turned), before);
        }
    }

    #[test]
    fn dritter_laden_aendert_den_vergleich_nicht() {
        let today = day(TODAY);
        let bills = many(&["REWE", "ALDI", "REWE", "LIDL", "REWE"], 100);
        let two: Vec<Bill> = bills.iter().filter(|b| b.shop_key != "LIDL").cloned().collect();
        let aldi = |bills: &[Bill]| {
            let all = compare_shops(&whole_list(), &sights(bills, &[]), today);
            assert_eq!(all.usual_shop.as_deref(), Some("REWE"));
            all.others.into_iter().find(|o| o.shop == "ALDI")
        };
        assert!(aldi(&two).is_some());
        assert_eq!(aldi(&two), aldi(&bills));
    }

    #[test]
    fn ein_einzelner_bon_loest_keine_aenderung_aus() {
        let today = day(TODAY);
        let steady = |back: u64, cents: i64| Bill {
            shop_key: "REWE".into(),
            day: today - chrono::Days::new(back),
            total_cents: cents,
            lines: vec![line("BUTTER 250G", "butter", cents, None)],
        };
        let old: Vec<Bill> = (0..12).map(|n| steady(n * 25, 200)).collect();
        for (back, cents) in (0..=366).step_by(3).flat_map(|back| [1, 90, 400].map(|cents| (back, cents))) {
            let mut bills = old.clone();
            bills.push(steady(back, cents));
            assert_eq!(price_changes(&sights(&bills, &[]), today), [], "{back} {cents}");
        }
    }

    #[test]
    fn unter_der_haelfte_kein_urteil() {
        let sights = sights(&many(&["REWE", "ALDI", "REWE"], 90), &[]);
        for unknown in 0..12 {
            let mut list = whole_list();
            list.extend((0..unknown).map(|n| Wanted { grocery_id: format!("fremd {n}"), packs: 1 }));
            for vs in compare_shops(&list, &sights, day(TODAY)).others {
                let known = 2 * vs.counted.len() >= list.len();
                assert_eq!(vs.verdict == Verdict::Unknown, !known, "{unknown}: {vs:?}");
                assert_eq!(vs.counted.len() + vs.skipped.len(), list.len());
                assert!(known || vs.less_cents == 0);
            }
        }
    }

    #[test]
    fn zweitausend_zeilen() {
        let bills: Vec<Bill> = (0..3).flat_map(|_| many(&["REWE", "ALDI", "LIDL", "DM"], 180)).collect();
        assert!(bills.iter().map(|b| b.lines.len()).sum::<usize>() > 2000);
        let start = Instant::now();
        let sights = sights(&bills, &[]);
        compare_shops(&whole_list(), &sights, day(TODAY));
        second_shops(&whole_list(), &sights, Load::Some, false, 500, day(TODAY));
        price_changes(&sights, day(TODAY));
        assert!(start.elapsed() < Duration::from_secs(1), "{:?}", start.elapsed());
    }
}
