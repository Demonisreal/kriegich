use std::collections::BTreeSet;

use chrono::{Datelike, Days, Months, NaiveDate, TimeDelta};

use crate::food::visible;
use crate::money::{Due, Flow, Item, SPEND_DAYS, Spend, dues, period_end};
use crate::receipt::{LineKind, ReceiptLine};

pub const INSPECTION_PING_DAYS: [i64; 2] = [28, 10];
pub const SERVICE_HINT_DAYS: i64 = 28;

const LOOK_BACK: i64 = 365;
const SHOWN_KM: i128 = 300;
const FUEL_DAYS: i64 = 60;
const PACE_DAYS: i64 = 30;
const TIRE_DAYS: i64 = 28;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Fill {
    pub id: String,
    pub day: NaiveDate,
    pub km: Option<i64>,
    pub ml: Option<i64>,
    pub full: bool,
    pub gap_before: bool,
    pub cents: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Usage {
    pub average_dl: Option<i64>,
    pub last_dl: Option<i64>,
    pub odd_km: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Doubt {
    OtherKm { km: i64 },
    OddKm,
    GapBefore,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Work {
    Repair,
    Service,
    Inspection,
    Tires,
    Wash,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Job {
    pub work: Work,
    pub day: NaiveDate,
    pub cents: i64,
    pub lasts_months: Option<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Odometer {
    pub day: NaiveDate,
    pub km: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CostPart {
    Fixed(String),
    Fuel,
    Job(Work),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Monthly {
    pub parts: Vec<(CostPart, i64)>,
    pub fixed: i64,
    pub total: i64,
    pub about: Option<i64>,
    pub cents_per_km: Option<i64>,
    pub unpriced: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Inspection {
    pub last: NaiveDate,
    pub hint: bool,
    pub over: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Service {
    pub day: NaiveDate,
    pub hint: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Tires {
    Winter,
    Summer,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Fuel {
    pub line: usize,
    pub cents: i64,
    pub ml: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Paid {
    Spend(String),
    Due(Due),
}

struct Leg<'a> {
    fill: &'a str,
    day: NaiveDate,
    km: i128,
    ml: i128,
}

impl Leg<'_> {
    fn plausible(&self) -> bool {
        (20 * self.km..=300 * self.km).contains(&self.ml)
    }
}

fn rounded(top: i128, bottom: i128) -> i64 {
    (top + bottom / 2).div_euclid(bottom).clamp(i64::MIN.into(), i64::MAX.into()) as i64
}

fn recent(day: NaiveDate, today: NaiveDate) -> bool {
    (today - day).num_days() <= LOOK_BACK
}

fn believable(kms: &[i64]) -> Vec<bool> {
    let mut chain = vec![1; kms.len()];
    for i in (0..kms.len()).rev() {
        let next = (i + 1..kms.len()).filter(|j| kms[*j] > kms[i]).map(|j| chain[j]).max();
        chain[i] = 1 + next.unwrap_or(0);
    }
    let mut left = chain.iter().copied().max().unwrap_or(0);
    let mut fits = vec![false; kms.len()];
    let mut at = chain.iter().position(|long| *long == left);
    while let Some(i) = at {
        fits[i] = true;
        left -= 1;
        at = (i + 1..kms.len()).filter(|j| chain[*j] == left && kms[*j] > kms[i]).min_by_key(|j| kms[*j]);
    }
    fits
}

fn legs<'a>(fills: impl IntoIterator<Item = &'a Fill>) -> Vec<Leg<'a>> {
    let mut fills: Vec<&Fill> = fills.into_iter().collect();
    fills.sort_by_key(|f| (f.day, f.km.unwrap_or(i64::MAX)));
    let mut legs = Vec::new();
    let mut start: Option<i64> = None;
    let mut fits = believable(&fills.iter().filter_map(|f| f.km).collect::<Vec<_>>()).into_iter();
    let mut burned = 0;
    for f in fills {
        let km = f.km.filter(|_| fits.next() == Some(true));
        match f.ml.filter(|_| !f.gap_before) {
            Some(ml) => burned += i128::from(ml),
            None => start = None,
        }
        let Some(km) = km.filter(|_| f.full) else { continue };
        if let Some(start) = start {
            legs.push(Leg { fill: &f.id, day: f.day, km: i128::from(km) - i128::from(start), ml: burned });
        }
        (start, burned) = (Some(km), 0);
    }
    legs
}

fn driven(legs: &[Leg]) -> Option<(i128, i128)> {
    let km = legs.iter().map(|l| l.km).sum();
    (km >= SHOWN_KM).then(|| (km, legs.iter().map(|l| l.ml).sum()))
}

pub fn usage(fills: &[Fill], today: NaiveDate) -> Usage {
    let (good, odd): (Vec<Leg>, Vec<Leg>) =
        legs(fills).into_iter().filter(|l| recent(l.day, today)).partition(Leg::plausible);
    Usage {
        average_dl: driven(&good).map(|(km, ml)| rounded(ml, km)),
        last_dl: good.last().map(|l| rounded(l.ml, l.km)),
        odd_km: odd.iter().map(|l| l.fill.to_string()).collect(),
    }
}

pub fn km_conflict(readings: &[Odometer], new: Odometer) -> Option<usize> {
    let earlier: Vec<Odometer> = readings.iter().filter(|r| r.day < new.day).copied().collect();
    let later: Vec<Odometer> = readings.iter().filter(|r| r.day > new.day).copied().collect();
    let before = climbing(&earlier).pop().filter(|before| new.km < before.km);
    let other = before.or_else(|| climbing(&later).first().copied().filter(|after| new.km > after.km))?;
    readings.iter().position(|r| *r == other)
}

pub fn doubt(fills: &[Fill], new: &Fill, today: NaiveDate) -> Option<Doubt> {
    let others = || fills.iter().filter(|f| f.id != new.id);
    let readings: Vec<Odometer> = others().filter_map(|f| Some(Odometer { day: f.day, km: f.km? })).collect();
    if let Some(at) = new.km.and_then(|km| km_conflict(&readings, Odometer { day: new.day, km })) {
        return Some(Doubt::OtherKm { km: readings[at].km });
    }
    let leg = legs(others().chain([new])).into_iter().find(|l| l.fill == new.id)?;
    if !leg.plausible() {
        return Some(Doubt::OddKm);
    }
    let good: Vec<Leg> = legs(others()).into_iter().filter(|l| recent(l.day, today) && l.plausible()).collect();
    let (km, ml) = driven(&good)?;
    (10 * leg.ml * km < 6 * ml * leg.km).then_some(Doubt::GapBefore)
}

pub fn ml_or_price(cents: i64, price_or_ml: i64) -> Option<i64> {
    (price_or_ml > 0).then(|| rounded(i128::from(cents) * 10_000, price_or_ml.into()))
}

fn lasts(job: &Job) -> u32 {
    let usual = match job.work {
        Work::Inspection => 24,
        Work::Tires => 48,
        Work::Repair | Work::Service | Work::Wash | Work::Other => 12,
    };
    job.lasts_months.unwrap_or(usual).max(1)
}

struct FuelCost {
    monthly: i64,
    last: NaiveDate,
    end: NaiveDate,
}

fn fuel_monthly(fills: &[Fill], today: NaiveDate) -> Option<FuelCost> {
    let mut paid: Vec<(NaiveDate, i64)> =
        fills.iter().filter(|f| recent(f.day, today)).filter_map(|f| Some((f.day, f.cents?))).collect();
    paid.sort();
    let [(first, _), later @ ..] = &paid[..] else { return None };
    let (last, _) = later.last().filter(|_| later.len() >= 2)?;
    let apart = (*last - *first).num_days() / later.len() as i64;
    let end = today.checked_sub_signed(TimeDelta::days(apart)).map_or(*last, |day| day.max(*last));
    let days = (end - *first).num_days();
    let cents: i128 = later.iter().map(|(_, cents)| i128::from(*cents)).sum();
    (days >= FUEL_DAYS).then(|| FuelCost {
        monthly: rounded(cents * 304_375, i128::from(days) * 10_000),
        last: *last,
        end,
    })
}

fn climbing(readings: &[Odometer]) -> Vec<Odometer> {
    let mut readings = readings.to_vec();
    readings.sort_by_key(|r| (r.day, r.km));
    let mut fits = believable(&readings.iter().map(|r| r.km).collect::<Vec<_>>()).into_iter();
    readings.retain(|_| fits.next() == Some(true));
    readings
}

fn pace(readings: &[Odometer], today: NaiveDate) -> Option<(i128, i64)> {
    let mut year = readings.iter().filter(|r| recent(r.day, today));
    let (first, last) = (year.next()?, year.next_back()?);
    let (km, days) = (i128::from(last.km) - i128::from(first.km), (last.day - first.day).num_days());
    (km >= SHOWN_KM && days >= PACE_DAYS).then_some((km, days))
}

pub fn monthly(items: &[Item], fills: &[Fill], jobs: &[Job], readings: &[Odometer], today: NaiveDate) -> Monthly {
    let mut parts: Vec<(CostPart, i64)> = items
        .iter()
        .filter(|it| it.flow == Flow::Cost && it.end.is_none_or(|end| end >= today))
        .map(|it| (CostPart::Fixed(it.id.clone()), rounded(it.cents.into(), it.every_months.max(1).into())))
        .collect();
    let sum = |parts: &[(CostPart, i64)]| parts.iter().fold(0, |sum: i64, (_, cents)| sum.saturating_add(*cents));
    let fixed = sum(&parts);
    let fuel = fuel_monthly(fills, today);
    parts.extend(fuel.as_ref().map(|fuel| (CostPart::Fuel, fuel.monthly)));

    let running = |job: &&Job| {
        job.day <= today && job.day.checked_add_months(Months::new(lasts(job))).is_none_or(|end| today < end)
    };
    let mut running: Vec<&Job> = jobs.iter().filter(running).collect();
    running.sort_by_key(|job| job.work);
    for same in running.chunk_by(|a, b| a.work == b.work) {
        let cents = same
            .iter()
            .fold(0, |sum: i64, job| sum.saturating_add(rounded(job.cents.into(), lasts(job).into())));
        parts.push((CostPart::Job(same[0].work), cents));
    }

    let total = sum(&parts);
    let per_km = |fuel: &FuelCost| {
        let readings = climbing(readings);
        let (km, days) = pace(&readings, today)?;
        let idle = (fuel.end - fuel.last.max(readings.last()?.day)).num_days().max(0);
        Some(rounded(i128::from(total) * i128::from(days + idle) * 10_000, km * 304_375))
    };
    Monthly {
        parts,
        fixed,
        total,
        about: fuel.as_ref().map(|_| rounded(total.into(), 500).saturating_mul(500)),
        cents_per_km: fuel.as_ref().and_then(per_km),
        unpriced: fills.iter().filter(|f| f.cents.is_none() && recent(f.day, today)).count(),
    }
}

pub fn inspection(plaque: NaiveDate, today: NaiveDate) -> Inspection {
    let last = period_end(plaque, 1);
    let from = last.with_day(1).and_then(|day| day.checked_sub_months(Months::new(1)));
    Inspection { last, hint: from.is_none_or(|from| today >= from), over: today > last }
}

pub fn next_inspection(inspected: NaiveDate) -> NaiveDate {
    period_end(inspected.checked_add_months(Months::new(24)).unwrap_or(inspected), 1)
}

pub fn car_pings(last_days: &[NaiveDate], silent: impl Fn(NaiveDate) -> bool) -> BTreeSet<NaiveDate> {
    let [first, second] = INSPECTION_PING_DAYS;
    let before = |by: &NaiveDate, days: i64| by.checked_sub_signed(TimeDelta::days(days)).unwrap_or(*by);
    last_days
        .iter()
        .flat_map(|by| {
            let moved = (second + 1..=first).rev().map(|n| before(by, n)).find(|day| !silent(*day));
            moved.into_iter().chain([before(by, second)])
        })
        .collect()
}

pub fn service(day: Option<NaiveDate>, km: Option<i64>, readings: &[Odometer], today: NaiveDate) -> Option<Service> {
    let readings = climbing(readings);
    let by_km = |km: i64| {
        let last = readings.last()?;
        if last.km >= km {
            return Some(last.day);
        }
        let (driven, days) = pace(&readings, today)?;
        let wait = (i128::from(km) - i128::from(last.km)) * i128::from(days) / driven;
        last.day.checked_add_days(Days::new(wait.try_into().ok()?))
    };
    let day = day.into_iter().chain(km.and_then(by_km)).min()?;
    Some(Service { day, hint: (day - today).num_days() <= SERVICE_HINT_DAYS })
}

fn easter(year: i32) -> Option<NaiveDate> {
    let (a, b, c) = (year % 19, year / 100, year % 100);
    let d = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15) % 30;
    let e = (32 + 2 * (b % 4) + 2 * (c / 4) - d - c % 4) % 7;
    let f = d + e - 7 * ((a + 11 * d + 22 * e) / 451) + 114;
    NaiveDate::from_ymd_opt(year, u32::try_from(f / 31).ok()?, u32::try_from(f % 31 + 1).ok()?)
}

pub fn tires(winter_on: Option<bool>, today: NaiveDate) -> Option<Tires> {
    if matches!(today.month(), 10 | 11) {
        return (winter_on != Some(true)).then_some(Tires::Winter);
    }
    let since = (today - easter(today.year())?).num_days();
    ((0..TIRE_DAYS).contains(&since) && winter_on != Some(false)).then_some(Tires::Summer)
}

const FUEL_WORDS: [&str; 7] = ["DIESEL", "E10", "E5", "BENZIN", "AUTOGAS", "LPG", "KRAFTSTOFF"];

fn decimals(raw: &str) -> Vec<(i64, usize)> {
    raw.split(|c: char| !c.is_ascii_digit() && c != ',' && c != '.')
        .filter_map(|word| {
            let (whole, part) = word.trim_end_matches([',', '.']).split_once([',', '.'])?;
            let fits = (1..=3).contains(&part.len()) && whole.len() <= 4;
            let whole: i64 = whole.parse().ok().filter(|_| fits)?;
            Some((whole * 1000 + format!("{part:0<3}").parse::<i64>().ok()?, part.len()))
        })
        .collect()
}

pub fn fuel_on(lines: &[ReceiptLine]) -> Option<Fuel> {
    lines.iter().enumerate().find_map(|(line, l)| {
        if !matches!(l.kind, LineKind::Goods | LineKind::Other) || l.cents <= 0 {
            return None;
        }
        let raw = visible(&l.raw).to_uppercase();
        let numbers = decimals(&raw);
        let prices: Vec<i64> =
            numbers.iter().filter(|(n, places)| *places == 3 && (300..=5000).contains(n)).map(|(n, _)| *n).collect();
        let mut words = raw.split(|c: char| !c.is_alphanumeric());
        if !words.any(|w| FUEL_WORDS.contains(&w) || w.starts_with("SUPER") && !prices.is_empty()) {
            return None;
        }
        let fits = |ml: i64, price: i64| rounded((ml * price).into(), 10_000).abs_diff(l.cents) <= 1;
        let ml = numbers.iter().map(|(ml, _)| *ml).filter(|ml| prices.iter().any(|price| fits(*ml, *price))).max();
        Some(Fuel { line, cents: l.cents, ml })
    })
}

pub fn same_spend(cents: i64, day: NaiveDate, spends: &[Spend], items: &[Item], taken: &[String]) -> Option<Paid> {
    let apart = |other: NaiveDate| (other - day).num_days().abs();
    let spent = spends
        .iter()
        .filter(|s| s.cents == cents && apart(s.at.date()) <= SPEND_DAYS && !taken.contains(&s.id))
        .map(|s| (apart(s.at.date()), Paid::Spend(s.id.clone())));
    let from = day.checked_sub_signed(TimeDelta::days(SPEND_DAYS)).unwrap_or(day);
    let to = day.checked_add_signed(TimeDelta::days(SPEND_DAYS)).unwrap_or(day);
    let booked = items
        .iter()
        .filter(|it| it.flow == Flow::Cost && it.cents == cents)
        .flat_map(|it| dues(it, from, to).into_iter().map(|day| Due { day, item: it.id.clone() }))
        .map(|due| (apart(due.day), Paid::Due(due)));
    spent.chain(booked).min_by_key(|(apart, _)| *apart).map(|(_, paid)| paid)
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use chrono::NaiveDateTime;
    use serde::Deserialize;
    use serde::de::DeserializeOwned;
    use serde_json::{Value, json};

    use super::*;
    use crate::money::{After, Cancel, Contract, Notice, NoticeUnit, cancel};
    use crate::motivation::tests::day;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        call: String,
        args: Value,
        expect: Value,
    }

    /// id, day, km, ml, full, gap, cents
    type FillRow = (String, String, Option<i64>, Option<i64>, bool, bool, Option<i64>);

    /// id, flow, cents, every_months, anchor, end
    type ItemRow = (String, String, i64, u32, String, Option<String>);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct FillArgs {
        today: String,
        fills: Vec<FillRow>,
        new: Option<FillRow>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct MonthArgs {
        today: String,
        items: Vec<ItemRow>,
        fills: Vec<FillRow>,
        /// work, day, cents, lasts_months
        jobs: Vec<(String, String, i64, Option<u32>)>,
        km: Vec<(String, i64)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ServiceArgs {
        today: String,
        day: Option<String>,
        km: Option<i64>,
        km_read: Vec<(String, i64)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PaidArgs {
        cents: i64,
        day: String,
        /// id, at, cents
        spends: Vec<(String, String, i64)>,
        items: Vec<ItemRow>,
        taken: Vec<String>,
    }

    const WORKS: [(&str, Work); 6] = [
        ("repair", Work::Repair),
        ("service", Work::Service),
        ("inspection", Work::Inspection),
        ("tires", Work::Tires),
        ("wash", Work::Wash),
        ("other", Work::Other),
    ];

    fn take<T: DeserializeOwned>(args: Value) -> T {
        serde_json::from_value(args).unwrap()
    }

    fn fill((id, on, km, ml, full, gap, cents): &FillRow) -> Fill {
        Fill { id: id.clone(), day: day(on), km: *km, ml: *ml, full: *full, gap_before: *gap, cents: *cents }
    }

    fn items(rows: &[ItemRow]) -> Vec<Item> {
        rows.iter()
            .map(|(id, flow, cents, every_months, anchor, end)| Item {
                id: id.clone(),
                flow: match flow.as_str() {
                    "cost" => Flow::Cost,
                    "income" => Flow::Income,
                    other => panic!("keine Richtung: {other}"),
                },
                cents: *cents,
                every_months: *every_months,
                anchor: day(anchor),
                end: end.as_deref().map(day),
            })
            .collect()
    }

    fn odometer(rows: &[(String, i64)]) -> Vec<Odometer> {
        rows.iter().map(|(d, km)| Odometer { day: day(d), km: *km }).collect()
    }

    fn bon(raw: &str, kind: &str, cents: i64) -> ReceiptLine {
        let kind = match kind {
            "goods" => LineKind::Goods,
            "discount" => LineKind::Discount,
            other => panic!("keine Art: {other}"),
        };
        ReceiptLine {
            raw: raw.into(),
            kind,
            packs: 1,
            weight_g: None,
            cents,
            for_line: None,
            guess: None,
            household: false,
            check: false,
        }
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "usage" => {
                let a: FillArgs = take(args);
                let usage = usage(&a.fills.iter().map(fill).collect::<Vec<_>>(), day(&a.today));
                json!({ "average": usage.average_dl, "last": usage.last_dl, "odd": usage.odd_km })
            }
            "doubt" => {
                let a: FillArgs = take(args);
                let fills: Vec<Fill> = a.fills.iter().map(fill).collect();
                match doubt(&fills, &fill(&a.new.unwrap()), day(&a.today)) {
                    None => Value::Null,
                    Some(Doubt::OtherKm { km }) => json!({ "other_km": km }),
                    Some(Doubt::OddKm) => json!("odd_km"),
                    Some(Doubt::GapBefore) => json!("gap_before"),
                }
            }
            "km_conflict" => {
                let readings = odometer(&take::<Vec<(String, i64)>>(args["km_read"].clone()));
                let new = odometer(&take::<Vec<(String, i64)>>(args["new"].clone()));
                new.into_iter().map(|new| json!(km_conflict(&readings, new))).collect()
            }
            "ml_or_price" => {
                let rows: Vec<(i64, i64)> = take(args["rows"].clone());
                rows.into_iter().map(|(cents, known)| json!(ml_or_price(cents, known))).collect()
            }
            "monthly" => {
                let a: MonthArgs = take(args);
                let jobs: Vec<Job> = a
                    .jobs
                    .iter()
                    .map(|(work, on, cents, lasts_months)| Job {
                        work: WORKS.iter().find(|(name, _)| name == work).unwrap().1,
                        day: day(on),
                        cents: *cents,
                        lasts_months: *lasts_months,
                    })
                    .collect();
                let fills: Vec<Fill> = a.fills.iter().map(fill).collect();
                let m = monthly(&items(&a.items), &fills, &jobs, &odometer(&a.km), day(&a.today));
                let parts: Vec<(&str, i64)> = m
                    .parts
                    .iter()
                    .map(|(part, cents)| {
                        let name = match part {
                            CostPart::Fixed(id) => id,
                            CostPart::Fuel => "fuel",
                            CostPart::Job(work) => WORKS.iter().find(|(_, w)| w == work).unwrap().0,
                        };
                        (name, *cents)
                    })
                    .collect();
                json!({
                    "parts": parts,
                    "fixed": m.fixed,
                    "total": m.total,
                    "about": m.about,
                    "per_km": m.cents_per_km,
                    "unpriced": m.unpriced,
                })
            }
            "inspection" => take::<Vec<(String, String)>>(args["rows"].clone())
                .iter()
                .map(|(month, today)| {
                    let Inspection { last, hint, over } = inspection(day(&format!("{month}-15")), day(today));
                    json!([last.to_string(), hint, over])
                })
                .collect(),
            "next_inspection" => take::<Vec<String>>(args["days"].clone())
                .iter()
                .map(|d| next_inspection(day(d)).to_string())
                .collect(),
            "car_pings" => {
                let days = |rows: &Value| take::<Vec<String>>(rows.clone()).iter().map(|d| day(d)).collect::<Vec<_>>();
                let silent = days(&args["silent"]);
                car_pings(&days(&args["last_days"]), |d| silent.contains(&d)).iter().map(|d| d.to_string()).collect()
            }
            "insurance" => {
                let contract = Contract {
                    term_end: Some(day("2027-12-31")),
                    notice: Some(Notice { count: 1, unit: NoticeUnit::Months }),
                    renew_months: Some(12),
                    end: None,
                    keep_until: None,
                };
                take::<Vec<String>>(args["rows"].clone())
                    .iter()
                    .map(|today| match cancel(&contract, day(today)) {
                        Some(Cancel::Until { by, hint, after: After::Renews { .. }, .. }) => {
                            json!([by.to_string(), hint])
                        }
                        other => panic!("{other:?}"),
                    })
                    .collect()
            }
            "service" => {
                let a: ServiceArgs = take(args);
                service(a.day.as_deref().map(day), a.km, &odometer(&a.km_read), day(&a.today))
                    .map_or(Value::Null, |s| json!([s.day.to_string(), s.hint]))
            }
            "easter" => take::<Vec<i32>>(args["years"].clone())
                .into_iter()
                .map(|year| easter(year).unwrap().to_string())
                .collect(),
            "tires" => take::<Vec<(String, Option<bool>)>>(args["rows"].clone())
                .iter()
                .map(|(today, winter_on)| match tires(*winter_on, day(today)) {
                    None => Value::Null,
                    Some(Tires::Winter) => json!("winter"),
                    Some(Tires::Summer) => json!("summer"),
                })
                .collect(),
            "fuel_on" => {
                let rows: Vec<(String, String, i64)> = take(args["lines"].clone());
                let lines: Vec<ReceiptLine> = rows.iter().map(|(raw, kind, cents)| bon(raw, kind, *cents)).collect();
                fuel_on(&lines).map_or(Value::Null, |f| json!([f.line, f.cents, f.ml]))
            }
            "same_spend" => {
                let a: PaidArgs = take(args);
                let spends: Vec<Spend> = a
                    .spends
                    .iter()
                    .map(|(id, at, cents)| Spend {
                        id: id.clone(),
                        at: NaiveDateTime::parse_from_str(at, "%Y-%m-%dT%H:%M").unwrap(),
                        cents: *cents,
                    })
                    .collect();
                match same_spend(a.cents, day(&a.day), &spends, &items(&a.items), &a.taken) {
                    None => Value::Null,
                    Some(Paid::Spend(id)) => json!(id),
                    Some(Paid::Due(due)) => json!([due.day.to_string(), due.item]),
                }
            }
            other => panic!("kein Aufruf: {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/car");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 76);

        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, args, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_eq!(run(&call, args), expect, "{name} ({fall})");
        }
    }

    #[test]
    fn ostern_ist_immer_ein_sonntag_im_fruehling() {
        for year in 1583..=4000 {
            let sunday = easter(year).unwrap();
            assert_eq!(sunday.weekday(), chrono::Weekday::Sun, "{year}");
            assert!((NaiveDate::from_ymd_opt(year, 3, 22)..=NaiveDate::from_ymd_opt(year, 4, 25)).contains(&Some(sunday)));
        }
    }

    #[test]
    fn riesige_zahlen_ohne_absturz() {
        let days = [NaiveDate::MIN, day("2026-12-22"), NaiveDate::MAX];
        for n in [i64::MIN, 0, 1, i64::MAX] {
            let fills: Vec<Fill> = days
                .iter()
                .chain([&day("2026-10-01"), &day("2026-11-01")])
                .map(|d| Fill { id: d.to_string(), day: *d, km: Some(n), ml: Some(n), full: true, gap_before: false, cents: Some(n) })
                .collect();
            let readings: Vec<Odometer> = fills
                .iter()
                .flat_map(|f| [Odometer { day: f.day, km: n }, Odometer { day: f.day, km: 0 }])
                .collect();
            let tax = Item {
                id: "steuer".into(),
                flow: Flow::Cost,
                cents: n,
                every_months: 0,
                anchor: day("2026-01-01"),
                end: None,
            };
            for today in days {
                usage(&fills, today);
                doubt(&fills, &Fill { id: "neu".into(), km: Some(i64::MAX), ..fills[1].clone() }, today);
                for lasts_months in [None, Some(0), Some(u32::MAX)] {
                    let job = Job { work: Work::Repair, day: today, cents: n, lasts_months };
                    monthly(std::slice::from_ref(&tax), &fills, &[job.clone(), job], &readings, today);
                }
                service(None, Some(i64::MAX), &readings, today);
                inspection(today, today);
                next_inspection(today);
                tires(None, today);
                car_pings(&[today], |_| true);
                same_spend(n, today, &[], std::slice::from_ref(&tax), &[]);
            }
            ml_or_price(n, n);
            fuel_on(&[bon("DIESEL 9999,999 L x 5,000 99999999999999999999,00 1,2,3 ,5 7,", "goods", n)]);
        }
    }
}
