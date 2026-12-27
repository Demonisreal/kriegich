use std::cmp::Reverse;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::ops::RangeInclusive;

use chrono::{Datelike, NaiveDate};
use serde::{Deserialize, Serialize};

use crate::food::{Unit, name_key};
use crate::leftovers::{same_food, same_word};
use crate::prices::{FLAWS, Pack, Sight, UsualPrice, chain, has_flaw, nearness, usual};

const PRICES: RangeInclusive<i64> = 5..=50_000;
const BASE_OFF_CENTS: f64 = 2.0;
const BASE_OFF: f64 = 0.02;
const MOST_DAYS: i64 = 42;
const LEAST_CENTS: i64 = 10;
const LEAST_PERCENT: i64 = 10;
const TOO_CHEAP: i64 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct DayMonth {
    pub day: u8,
    pub month: u8,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FlyerPer {
    Pack,
    Kilo,
    G100,
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FlyerUnit {
    G,
    Kg,
    Ml,
    L,
    Piece,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FlyerBase {
    Kilo,
    G100,
    Litre,
    Ml100,
    Piece,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FlyerWeekday {
    Monday,
    Tuesday,
    Wednesday,
    Thursday,
    Friday,
    Saturday,
    Sunday,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FlyerRead {
    pub image: u8,
    pub raw: String,
    pub brand: Option<String>,
    pub name: String,
    pub also: Option<String>,
    pub cents: Option<i64>,
    pub card_cents: Option<i64>,
    pub starts_at: bool,
    pub for_packs: u8,
    pub min_packs: u8,
    pub per: FlyerPer,
    pub count: Option<u8>,
    pub size: Option<f32>,
    pub unit: Option<FlyerUnit>,
    pub base_cents: Option<i64>,
    pub base_per: Option<FlyerBase>,
    pub was_cents: Option<i64>,
    pub sure: bool,
    pub from: Option<DayMonth>,
    pub until: Option<DayMonth>,
    pub from_weekday: Option<FlyerWeekday>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FlyerTrust {
    Sure,
    NoVerdict,
    Unsure,
    Torn,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FlyerOffer {
    pub raw: String,
    pub brand: Option<String>,
    pub name: String,
    pub also: Option<String>,
    pub cents: Option<i64>,
    pub card_cents: Option<i64>,
    pub for_packs: u8,
    pub min_packs: u8,
    pub per: FlyerPer,
    pub size: Option<f32>,
    pub unit: Option<Unit>,
    pub trust: FlyerTrust,
    pub from: Option<DayMonth>,
    pub until: Option<DayMonth>,
    pub from_weekday: Option<FlyerWeekday>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FlyerDays {
    pub from: NaiveDate,
    pub until: NaiveDate,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FlyerFit {
    Same,
    Ask,
    No,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FlyerVerdict {
    Unknown,
    Even,
    Cheaper,
    Dearer,
}

#[derive(Debug, Clone, PartialEq)]
pub struct FlyerWorth {
    pub verdict: FlyerVerdict,
    pub usual: Option<UsualPrice>,
    pub same_size: bool,
}

fn unit_price(offer: &FlyerOffer, cents: i64, per: FlyerBase) -> Option<f64> {
    let (amount, unit) = match offer.per {
        FlyerPer::Pack => (f64::from(offer.size?), offer.unit?),
        FlyerPer::Kilo => (1000.0, Unit::G),
        FlyerPer::G100 => (100.0, Unit::G),
        FlyerPer::Other => return None,
    };
    let (many, of) = match per {
        FlyerBase::Kilo => (1000.0, Unit::G),
        FlyerBase::G100 => (100.0, Unit::G),
        FlyerBase::Litre => (1000.0, Unit::Ml),
        FlyerBase::Ml100 => (100.0, Unit::Ml),
        FlyerBase::Piece => (1.0, Unit::Piece),
    };
    (unit == of).then(|| cents as f64 / f64::from(offer.for_packs) * many / amount)
}

fn trust(read: &FlyerRead, offer: &FlyerOffer) -> FlyerTrust {
    let Some(price) = read.cents.or(read.card_cents) else { return FlyerTrust::Unsure };
    if !read.sure
        || read.starts_at
        || read.per == FlyerPer::Other
        || read.for_packs > 1 && read.min_packs > 1
        || [read.cents, read.card_cents].into_iter().flatten().any(|cents| !PRICES.contains(&cents))
        || read.was_cents.is_some_and(|was| was <= price)
        || read.card_cents.is_some_and(|card| read.cents.is_some_and(|cents| card >= cents))
    {
        return FlyerTrust::Unsure;
    }
    let Some((base, per)) = read.base_cents.zip(read.base_per) else { return FlyerTrust::Sure };
    let base = base as f64;
    let fits = |cents: Option<i64>| {
        let off = (unit_price(offer, cents?, per)? - base).abs();
        Some(off <= BASE_OFF_CENTS.max(BASE_OFF * base))
    };
    match (fits(read.cents), fits(read.card_cents)) {
        (Some(true), _) => FlyerTrust::Sure,
        (_, Some(true)) | (None, None) => FlyerTrust::NoVerdict,
        _ => FlyerTrust::Unsure,
    }
}

pub fn take(read: &FlyerRead) -> FlyerOffer {
    let sized = read.size.zip(read.unit).map(|(size, unit)| {
        let (factor, unit) = match unit {
            FlyerUnit::G => (1.0, Unit::G),
            FlyerUnit::Kg => (1000.0, Unit::G),
            FlyerUnit::Ml => (1.0, Unit::Ml),
            FlyerUnit::L => (1000.0, Unit::Ml),
            FlyerUnit::Piece => (1.0, Unit::Piece),
        };
        (size * factor * f32::from(read.count.unwrap_or(1)), unit)
    });
    let mut offer = FlyerOffer {
        raw: read.raw.clone(),
        brand: read.brand.clone(),
        name: read.name.clone(),
        also: read.also.clone(),
        cents: read.cents,
        card_cents: read.card_cents,
        for_packs: read.for_packs,
        min_packs: read.min_packs,
        per: read.per,
        size: sized.map(|(size, _)| size),
        unit: sized.map(|(_, unit)| unit),
        trust: FlyerTrust::Unsure,
        from: read.from,
        until: read.until,
        from_weekday: read.from_weekday,
    };
    offer.trust = trust(read, &offer);
    offer
}

fn settle(offers: &[FlyerOffer], twins: &[usize]) -> Option<(u32, FlyerTrust)> {
    let readable: Vec<usize> = twins.iter().copied().filter(|at| offers[*at].trust != FlyerTrust::Unsure).collect();
    let left = if readable.is_empty() { twins } else { &readable };
    let prices: HashSet<_> = readable.iter().map(|at| (offers[*at].cents, offers[*at].card_cents)).collect();
    let any = |trust| readable.iter().any(|at| offers[*at].trust == trust);
    let trust = match prices.len() {
        0 => FlyerTrust::Unsure,
        1 if any(FlyerTrust::Torn) => FlyerTrust::Torn,
        1 if any(FlyerTrust::Sure) => FlyerTrust::Sure,
        1 => FlyerTrust::NoVerdict,
        _ => FlyerTrust::Torn,
    };
    let fullest = left.iter().max_by_key(|at| {
        let FlyerOffer { raw, brand, name, also, cents, card_cents, .. } = &offers[**at];
        (also.is_some(), raw.chars().count(), raw, also, name, brand, cents, card_cents, Reverse(**at))
    })?;
    Some((*fullest as u32, trust))
}

pub fn merge(offers: &[FlyerOffer]) -> Vec<(u32, FlyerTrust)> {
    let mut things: HashMap<_, BTreeMap<_, Vec<usize>>> = HashMap::new();
    for (at, offer) in offers.iter().enumerate() {
        let thing = (
            (offer.brand.as_deref().map(name_key), name_key(&offer.name)),
            (offer.per, offer.for_packs, offer.min_packs),
            (offer.from, offer.until, offer.from_weekday),
        );
        let size = offer.size.zip(offer.unit).map(|(size, unit)| (size.to_bits(), unit as u8));
        things.entry(thing).or_default().entry(size).or_default().push(at);
    }
    let mut kept = Vec::new();
    for mut sizes in things.into_values() {
        let sizeless = sizes.remove(&None).and_then(|twins| settle(offers, &twins));
        let sized: Vec<_> = sizes.values().filter_map(|twins| settle(offers, twins)).collect();
        let cut_off = |trust| sized.iter().any(|(_, t)| *t != FlyerTrust::Unsure || trust == FlyerTrust::Unsure);
        kept.extend(sizeless.filter(|(_, trust)| !cut_off(*trust)));
        kept.extend(sized);
    }
    kept.sort_by_key(|(at, _)| *at);
    kept
}

fn dates(printed: DayMonth, years: RangeInclusive<i32>) -> impl Iterator<Item = NaiveDate> {
    years.filter_map(move |year| NaiveDate::from_ymd_opt(year, printed.month.into(), printed.day.into()))
}

fn nearest(printed: DayMonth, today: NaiveDate) -> Option<NaiveDate> {
    dates(printed, today.year() - 1..=today.year() + 1).min_by_key(|day| (*day - today).num_days().abs())
}

pub fn flyer_days(from: Option<DayMonth>, until: Option<DayMonth>, today: NaiveDate) -> Option<FlyerDays> {
    let days = match from {
        Some(from) => {
            let from = nearest(from, today)?;
            FlyerDays { from, until: dates(until?, from.year()..=from.year() + 1).find(|day| *day >= from)? }
        }
        None => {
            let until = nearest(until?, today)?;
            FlyerDays { from: today.min(until), until }
        }
    };
    ((days.until - days.from).num_days() <= MOST_DAYS).then_some(days)
}

pub fn offer_days(offer: &FlyerOffer, flyer: FlyerDays) -> Option<FlyerDays> {
    let valid = || flyer.from.iter_days().take_while(|day| *day <= flyer.until);
    let on = |printed: DayMonth| {
        valid().find(|day| (day.day(), day.month()) == (printed.day.into(), printed.month.into()))
    };
    let mut days = flyer;
    if let Some(from) = offer.from {
        days.from = on(from)?;
    }
    if let Some(until) = offer.until {
        days.until = on(until)?;
    }
    if let Some(weekday) = offer.from_weekday {
        let mut named = valid().filter(|day| day.weekday().num_days_from_monday() == weekday as u32);
        let (Some(first), None) = (named.next(), named.next()) else { return None };
        if offer.from.is_some() && days.from != first {
            return None;
        }
        days.from = first;
    }
    (days.from <= days.until).then_some(days)
}

fn words(text: &str) -> Vec<String> {
    name_key(text).split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(String::from).collect()
}

fn is_bio(text: &str) -> bool {
    words(text).iter().any(|w| w.starts_with("bio") || w.ends_with("bio"))
}

pub fn fits(thing: &str, offer: &FlyerOffer, said: Option<bool>) -> FlyerFit {
    if let Some(fitting) = said {
        return if fitting { FlyerFit::Same } else { FlyerFit::No };
    }
    let (key, wanted) = (name_key(thing), words(thing));
    let same = |name: &str| same_food(&key, &name_key(name)) && wanted.len() == words(name).len();
    let named = same(&offer.name) || offer.brand.as_ref().is_some_and(|brand| same(&format!("{brand} {}", offer.name)));
    if named && (is_bio(&offer.raw) || !is_bio(thing)) {
        return FlyerFit::Same;
    }
    let printed = words(&offer.name);
    let (short, long) = if wanted.len() <= printed.len() { (&wanted, &printed) } else { (&printed, &wanted) };
    let within = !short.is_empty() && short.iter().all(|w| long.iter().any(|other| same_word(w, other)));
    if named || within || offer.also.as_deref().is_some_and(same) { FlyerFit::Ask } else { FlyerFit::No }
}

fn pack(offer: &FlyerOffer) -> Option<Pack> {
    let bio = is_bio(&offer.raw);
    match offer.per {
        FlyerPer::Pack => Some(Pack::Sized { size: offer.size?, unit: offer.unit?, bio }),
        FlyerPer::Kilo | FlyerPer::G100 => Some(Pack::Loose { weight_g: 0, bio }),
        FlyerPer::Other => None,
    }
}

fn amount(pack: &Pack) -> f64 {
    if let Pack::Sized { size, .. } = pack { f64::from(*size) } else { 1.0 }
}

fn resized(a: &Pack, b: &Pack) -> bool {
    match (a, b) {
        (Pack::Sized { unit, bio, .. }, Pack::Sized { unit: other, bio: same, .. }) => unit == other && bio == same,
        _ => false,
    }
}

fn lowest(
    prices: &[UsualPrice],
    fitting: impl Fn(&Pack) -> bool,
    cents: fn(&UsualPrice) -> i64,
) -> Option<&UsualPrice> {
    let each = |price: &UsualPrice| cents(price) as f64 / amount(&price.pack);
    prices.iter().filter(|p| fitting(&p.pack)).min_by(|a, b| each(a).total_cmp(&each(b)))
}

fn verdict(now: i64, before: i64) -> FlyerVerdict {
    let off = (now - before).abs();
    if off < LEAST_CENTS || 100 * off < LEAST_PERCENT * before {
        FlyerVerdict::Even
    } else if now < before {
        FlyerVerdict::Cheaper
    } else {
        FlyerVerdict::Dearer
    }
}

pub fn worth(
    offer: &FlyerOffer,
    shop_key: &str,
    days: FlyerDays,
    grocery_id: &str,
    sights: &[Sight],
    today: NaiveDate,
) -> FlyerWorth {
    let unknown = |other_size: Option<&UsualPrice>| FlyerWorth {
        verdict: FlyerVerdict::Unknown,
        usual: other_size.cloned(),
        same_size: other_size.is_none(),
    };
    let (Some(cents), FlyerTrust::Sure, Some(pack)) = (offer.cents, offer.trust, pack(offer)) else {
        return unknown(None);
    };
    let bought_here = |s: &Sight| s.shop == chain(shop_key) && (days.from..=days.until).contains(&s.day);
    let bought: Vec<Sight> =
        sights.iter().filter(|s| s.grocery_id == grocery_id && !bought_here(s)).cloned().collect();
    let shops: BTreeSet<&str> = bought.iter().map(|s| s.shop.as_str()).collect();
    let mut sure: Vec<_> = shops.into_iter().flat_map(|shop| usual(&bought, grocery_id, shop, today)).collect();
    sure.retain(|price| !FLAWS.into_iter().any(|flaw| has_flaw(price, flaw, today)));

    let near = |other: &Pack| nearness(&pack, other).is_some();
    let (Some(usual), Some(last)) = (lowest(&sure, near, |p| p.cents), lowest(&sure, near, |p| p.last_cents)) else {
        return unknown(lowest(&sure, |other| resized(&pack, other), |p| p.cents));
    };
    let hundreds = if offer.per == FlyerPer::G100 { 10.0 } else { 1.0 };
    let each = cents as f64 * hundreds / f64::from(offer.for_packs) / amount(&pack);
    let as_big_as = |price: &UsualPrice| (each * amount(&price.pack)).round() as i64;
    let now = as_big_as(usual);
    let found = verdict(now, usual.cents);
    if TOO_CHEAP * now < usual.cents || found != verdict(as_big_as(last), last.last_cents) {
        return unknown(None);
    }
    FlyerWorth { verdict: found, usual: Some(usual.clone()), same_size: amount(&pack) == amount(&usual.pack) }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::{Path, PathBuf};

    use serde::de::DeserializeOwned;
    use serde_json::{Map, Value, json};

    use super::*;
    use crate::motivation::tests::day;
    use crate::prices::sights;
    use crate::prices::tests::{Bought, bills, name};

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    // Angebote nennen nur, was von `plain_read` und `plain_offer` abweicht
    type Row = Map<String, Value>;
    // Tag, Monat
    type Printed = Option<(u8, u8)>;

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case", deny_unknown_fields)]
    enum Call {
        Take { read: Vec<Row> },
        Merge { offers: Vec<Row> },
        FlyerDays { today: String, printed: Vec<(Printed, Printed)> },
        OfferDays { flyer: (String, String), offers: Vec<Row> },
        // Sache auf der Liste, Angebot, Mikas Antwort
        Fits { pairs: Vec<(String, Row, Option<bool>)> },
        Worth {
            today: String,
            shop: String,
            days: (String, String),
            grocery: String,
            bought: Vec<Bought>,
            offers: Vec<Row>,
        },
    }

    fn plain_read() -> Value {
        json!({
            "image": 1, "raw": "Kerrygold Original Irische Butter", "brand": "Kerrygold", "name": "Butter", "also": null,
            "cents": null, "card_cents": null, "starts_at": false, "for_packs": 1, "min_packs": 1, "per": "pack",
            "count": null, "size": null, "unit": null, "base_cents": null, "base_per": null, "was_cents": null,
            "sure": true, "from": null, "until": null, "from_weekday": null,
        })
    }

    fn plain_offer() -> Value {
        json!({
            "raw": "Kerrygold Original Irische Butter", "brand": "Kerrygold", "name": "Butter", "also": null,
            "cents": 149, "card_cents": null, "for_packs": 1, "min_packs": 1, "per": "pack", "size": null, "unit": null,
            "trust": "sure", "from": null, "until": null, "from_weekday": null,
        })
    }

    fn filled<T: DeserializeOwned>(mut plain: Value, row: Row) -> T {
        for (field, printed) in row {
            *plain.get_mut(&field).unwrap_or_else(|| panic!("kein Feld: {field}")) = printed;
        }
        serde_json::from_value(plain).unwrap()
    }

    fn offers(rows: Vec<Row>) -> Vec<FlyerOffer> {
        rows.into_iter().map(|row| filled(plain_offer(), row)).collect()
    }

    fn span((from, until): &(String, String)) -> FlyerDays {
        FlyerDays { from: day(from), until: day(until) }
    }

    fn span_json(days: Option<FlyerDays>) -> Value {
        json!(days.map(|d| (d.from.to_string(), d.until.to_string())))
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Take { read } => read
                .into_iter()
                .map(|row| {
                    let offer = take(&filled(plain_read(), row));
                    json!([offer.trust, offer.cents, offer.card_cents, offer.size, offer.unit])
                })
                .collect(),
            Call::Merge { offers: rows } => json!(merge(&offers(rows))),
            Call::FlyerDays { today, printed } => {
                let date = |printed: Printed| printed.map(|(day, month)| DayMonth { day, month });
                let days = printed.iter().map(|(from, until)| flyer_days(date(*from), date(*until), day(&today)));
                days.map(span_json).collect()
            }
            Call::OfferDays { flyer, offers: rows } => {
                offers(rows).iter().map(|offer| span_json(offer_days(offer, span(&flyer)))).collect()
            }
            Call::Fits { pairs } => pairs
                .into_iter()
                .map(|(thing, row, said)| name(fits(&thing, &filled(plain_offer(), row), said)))
                .collect(),
            Call::Worth { today, shop, days, grocery, bought, offers: rows } => {
                let sights = sights(&bills(&bought), &[]);
                let judged = offers(rows);
                let judged = judged.iter().map(|o| worth(o, &shop, span(&days), &grocery, &sights, day(&today)));
                judged.map(|w| json!([name(w.verdict), w.usual.map(|u| (u.shop, u.cents)), w.same_size])).collect()
            }
        }
    }

    fn dir() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/flyer")
    }

    #[test]
    fn alle_fixtures() {
        let mut paths: Vec<_> = fs::read_dir(dir()).unwrap().map(|e| e.unwrap().path()).collect();
        paths.retain(|path| !path.ends_with("antwort.json"));
        paths.sort();
        assert_eq!(paths.len(), 52);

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

    #[test]
    fn die_antwort_des_servers_geht_durch_take() {
        #[derive(Deserialize)]
        struct Answer {
            offers: Vec<FlyerRead>,
        }
        let Answer { offers } = serde_json::from_str(&fs::read_to_string(dir().join("antwort.json")).unwrap()).unwrap();
        let offers: Vec<_> = offers.iter().map(take).collect();
        let [butter, gouda] = &offers[..] else { panic!("{offers:?}") };
        assert_eq!((butter.cents, butter.card_cents, butter.trust), (Some(179), Some(149), FlyerTrust::Sure));
        assert_eq!((butter.size, butter.unit, butter.brand.as_deref()), (Some(250.0), Some(Unit::G), Some("Kerrygold")));
        assert_eq!((gouda.trust, gouda.per, gouda.also.as_deref()), (FlyerTrust::Sure, FlyerPer::G100, Some("Käse")));
        assert_eq!(merge(&offers), [(0, FlyerTrust::Sure), (1, FlyerTrust::Sure)]);

        let flyer = span(&("2026-12-28".into(), "2027-01-02".into()));
        assert_eq!(offer_days(butter, flyer), Some(flyer));
        assert_eq!(offer_days(gouda, flyer), Some(span(&("2026-12-29".into(), "2026-12-31".into()))));
    }

    struct Dice(u32);

    impl Dice {
        fn roll(&mut self, sides: u32) -> usize {
            self.0 = self.0.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            ((self.0 >> 16) % sides) as usize
        }

        fn offer(&mut self) -> FlyerOffer {
            let size = [None, Some(250.0), Some(500.0)][self.roll(3)];
            FlyerOffer {
                raw: ["Butter", "Irische Butter", "Butter mild"][self.roll(3)].into(),
                also: [None, Some("Streichfett".into())][self.roll(2)].clone(),
                cents: [Some(149), Some(179)][self.roll(2)],
                card_cents: [None, None, Some(129)][self.roll(3)],
                size,
                unit: size.map(|_| Unit::G),
                trust: [FlyerTrust::Sure, FlyerTrust::Sure, FlyerTrust::NoVerdict, FlyerTrust::Unsure][self.roll(4)],
                from_weekday: [None, None, Some(FlyerWeekday::Monday)][self.roll(3)],
                ..filled(plain_offer(), Row::new())
            }
        }
    }

    fn stored(before: &[FlyerOffer]) -> Vec<FlyerOffer> {
        merge(before).into_iter().map(|(at, trust)| FlyerOffer { trust, ..before[at as usize].clone() }).collect()
    }

    #[test]
    fn reihenfolge_und_aufteilung_aendern_nichts() {
        let sorted = |offers: Vec<FlyerOffer>| {
            let mut rows: Vec<String> = offers.iter().map(|o| format!("{o:?}")).collect();
            rows.sort();
            rows
        };
        let mut dice = Dice(7);
        let mut trusts = Vec::new();
        for _ in 0..20_000 {
            let mut read: Vec<FlyerOffer> = (0..2 + dice.roll(6)).map(|_| dice.offer()).collect();
            let at_once = sorted(stored(&read));
            trusts.extend(stored(&read).iter().map(|o| o.trust));
            for at in (1..read.len()).rev() {
                read.swap(at, dice.roll(at as u32 + 1));
            }
            let mut kept = Vec::new();
            let mut rest = &read[..];
            while !rest.is_empty() {
                let (request, later) = rest.split_at(1 + dice.roll(rest.len() as u32));
                kept.extend_from_slice(request);
                kept = stored(&kept);
                rest = later;
            }
            assert_eq!(sorted(kept), at_once, "{read:?}");
        }
        for trust in [FlyerTrust::Sure, FlyerTrust::NoVerdict, FlyerTrust::Unsure, FlyerTrust::Torn] {
            assert!(trusts.contains(&trust), "{trust:?}");
        }
    }

    #[test]
    fn unsicheres_traegt_nie_ein_urteil() {
        let paid = json!([["2026-11-20", 199], ["2026-12-05", 199]]);
        let row = json!({"shop": "ALDI", "grocery": "butter", "raw": "BUTTER 250G", "paid": paid});
        let sights = sights(&bills(&[serde_json::from_value(row).unwrap()]), &[]);
        let days = span(&("2026-12-28".into(), "2027-01-02".into()));
        let judged = |cents, trust| {
            let row = json!({"cents": cents, "size": 250, "unit": "g", "trust": trust});
            let offer = filled(plain_offer(), row.as_object().unwrap().clone());
            worth(&offer, "EDEKA", days, "butter", &sights, day("2026-12-26")).verdict
        };
        for cents in 5..600 {
            for trust in [FlyerTrust::NoVerdict, FlyerTrust::Unsure, FlyerTrust::Torn] {
                assert_eq!(judged(cents, trust), FlyerVerdict::Unknown, "{cents} {trust:?}");
            }
        }
        assert_eq!(judged(149, FlyerTrust::Sure), FlyerVerdict::Cheaper);
    }

    #[test]
    fn der_oberbegriff_allein_ist_nie_dasselbe() {
        let things = ["Käse", "Milch", "Butter", "Bio-Milch", "Eier", "Tomaten aus der Dose", "Kerrygold Butter"];
        for (thing, also) in things.iter().flat_map(|thing| things.map(|also| (*thing, also))) {
            let row = json!({"name": "Gouda jung", "brand": null, "raw": "Gouda jung", "also": also});
            let offer: FlyerOffer = filled(plain_offer(), row.as_object().unwrap().clone());
            assert_ne!(fits(thing, &offer, None), FlyerFit::Same, "{thing} {also}");
            assert!(thing != also || fits(thing, &offer, None) == FlyerFit::Ask, "{thing}");
            assert_eq!(fits(thing, &offer, Some(true)), FlyerFit::Same);
            assert_eq!(fits(thing, &offer, Some(false)), FlyerFit::No);
        }
    }
}
