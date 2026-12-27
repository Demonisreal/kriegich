use chrono::NaiveDate;
use domain::{car, receipt};

use crate::api::money::{MoneyDue, MoneyFact, MoneySpend, days, from_due, to_item, to_spend};
use crate::api::receipt::{LineKind, to_line_kind};
use crate::api::tasks::parse_day;

pub struct CarFill {
    pub id: String,
    pub day: String,
    pub km: Option<i64>,
    pub ml: Option<i64>,
    pub full: bool,
    pub gap_before: bool,
    pub cents: Option<i64>,
}

pub struct CarUsage {
    pub average_dl: Option<i64>,
    pub last_dl: Option<i64>,
    pub odd_km: Vec<String>,
}

#[derive(Debug, PartialEq)]
pub enum CarDoubtKind {
    OtherKm,
    OddKm,
    GapBefore,
}

pub struct CarDoubt {
    pub kind: CarDoubtKind,
    pub km: Option<i64>,
}

pub struct CarKm {
    pub day: String,
    pub km: i64,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum CarWork {
    Repair,
    Service,
    Inspection,
    Tires,
    Wash,
    Other,
}

pub struct CarJob {
    pub work: CarWork,
    pub day: String,
    pub cents: i64,
    pub lasts_months: Option<u32>,
}

pub enum CarCostKind {
    Fixed,
    Fuel,
    Job,
}

pub struct CarCost {
    pub kind: CarCostKind,
    pub item: Option<String>,
    pub work: Option<CarWork>,
    pub cents: i64,
}

pub struct CarMonth {
    pub parts: Vec<CarCost>,
    pub fixed: i64,
    pub total: i64,
    pub about: Option<i64>,
    pub cents_per_km: Option<i64>,
    pub unpriced: u32,
}

pub struct CarInspection {
    pub last: String,
    pub hint: bool,
    pub over: bool,
}

pub struct CarService {
    pub day: String,
    pub hint: bool,
}

pub enum CarTires {
    Winter,
    Summer,
}

pub struct FuelLine {
    pub raw: String,
    pub kind: LineKind,
    pub cents: i64,
}

pub struct FuelFound {
    pub line: u32,
    pub cents: i64,
    pub ml: Option<i64>,
}

pub struct SamePayment {
    pub spend: Option<String>,
    pub due: Option<MoneyDue>,
}

fn to_fill(fill: CarFill) -> Result<car::Fill, String> {
    Ok(car::Fill {
        day: parse_day(&fill.day)?,
        id: fill.id,
        km: fill.km,
        ml: fill.ml,
        full: fill.full,
        gap_before: fill.gap_before,
        cents: fill.cents,
    })
}

fn to_fills(fills: Vec<CarFill>) -> Result<Vec<car::Fill>, String> {
    fills.into_iter().map(to_fill).collect()
}

fn to_km(reading: &CarKm) -> Result<car::Odometer, String> {
    Ok(car::Odometer { day: parse_day(&reading.day)?, km: reading.km })
}

fn to_kms(readings: &[CarKm]) -> Result<Vec<car::Odometer>, String> {
    readings.iter().map(to_km).collect()
}

fn to_work(work: CarWork) -> car::Work {
    match work {
        CarWork::Repair => car::Work::Repair,
        CarWork::Service => car::Work::Service,
        CarWork::Inspection => car::Work::Inspection,
        CarWork::Tires => car::Work::Tires,
        CarWork::Wash => car::Work::Wash,
        CarWork::Other => car::Work::Other,
    }
}

fn from_work(work: car::Work) -> CarWork {
    match work {
        car::Work::Repair => CarWork::Repair,
        car::Work::Service => CarWork::Service,
        car::Work::Inspection => CarWork::Inspection,
        car::Work::Tires => CarWork::Tires,
        car::Work::Wash => CarWork::Wash,
        car::Work::Other => CarWork::Other,
    }
}

fn from_part((part, cents): (car::CostPart, i64)) -> CarCost {
    let (kind, item, work) = match part {
        car::CostPart::Fixed(item) => (CarCostKind::Fixed, Some(item), None),
        car::CostPart::Fuel => (CarCostKind::Fuel, None, None),
        car::CostPart::Job(work) => (CarCostKind::Job, None, Some(from_work(work))),
    };
    CarCost { kind, item, work, cents }
}

fn parse_month(month: &str) -> Result<NaiveDate, String> {
    format!("{month}-01").parse().map_err(|_| format!("kein Monat: {month}"))
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_usage(fills: Vec<CarFill>, today: String) -> Result<CarUsage, String> {
    let car::Usage { average_dl, last_dl, odd_km } = car::usage(&to_fills(fills)?, parse_day(&today)?);
    Ok(CarUsage { average_dl, last_dl, odd_km })
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_doubt(fills: Vec<CarFill>, fill: CarFill, today: String) -> Result<Option<CarDoubt>, String> {
    let doubt = car::doubt(&to_fills(fills)?, &to_fill(fill)?, parse_day(&today)?);
    Ok(doubt.map(|doubt| match doubt {
        car::Doubt::OtherKm { km } => CarDoubt { kind: CarDoubtKind::OtherKm, km: Some(km) },
        car::Doubt::OddKm => CarDoubt { kind: CarDoubtKind::OddKm, km: None },
        car::Doubt::GapBefore => CarDoubt { kind: CarDoubtKind::GapBefore, km: None },
    }))
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_km_conflict(readings: Vec<CarKm>, reading: CarKm) -> Result<Option<u32>, String> {
    Ok(car::km_conflict(&to_kms(&readings)?, to_km(&reading)?).map(|i| i as u32))
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_ml_or_price(cents: i64, price_or_ml: i64) -> Option<i64> {
    car::ml_or_price(cents, price_or_ml)
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_month(
    items: Vec<MoneyFact>,
    fills: Vec<CarFill>,
    jobs: Vec<CarJob>,
    readings: Vec<CarKm>,
    today: String,
) -> Result<CarMonth, String> {
    let items = items.iter().map(to_item).collect::<Result<Vec<_>, _>>()?;
    let jobs = jobs
        .into_iter()
        .map(|job| {
            let (work, day) = (to_work(job.work), parse_day(&job.day)?);
            Ok(car::Job { work, day, cents: job.cents, lasts_months: job.lasts_months })
        })
        .collect::<Result<Vec<_>, String>>()?;
    let month = car::monthly(&items, &to_fills(fills)?, &jobs, &to_kms(&readings)?, parse_day(&today)?);
    Ok(CarMonth {
        parts: month.parts.into_iter().map(from_part).collect(),
        fixed: month.fixed,
        total: month.total,
        about: month.about,
        cents_per_km: month.cents_per_km,
        unpriced: month.unpriced as u32,
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_inspection(plaque: String, today: String) -> Result<CarInspection, String> {
    let car::Inspection { last, hint, over } = car::inspection(parse_month(&plaque)?, parse_day(&today)?);
    Ok(CarInspection { last: last.to_string(), hint, over })
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_next_plaque(inspected: String) -> Result<String, String> {
    Ok(car::next_inspection(parse_day(&inspected)?).format("%Y-%m").to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_ping_days(last_days: Vec<String>, silent: Vec<String>) -> Result<Vec<String>, String> {
    let silent = days(&silent)?;
    let pings = car::car_pings(&days(&last_days)?, |day| silent.contains(&day));
    Ok(pings.into_iter().map(|day| day.to_string()).collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_service(
    day: Option<String>,
    km: Option<i64>,
    readings: Vec<CarKm>,
    today: String,
) -> Result<Option<CarService>, String> {
    let day = day.as_deref().map(parse_day).transpose()?;
    Ok(car::service(day, km, &to_kms(&readings)?, parse_day(&today)?)
        .map(|s| CarService { day: s.day.to_string(), hint: s.hint }))
}

#[flutter_rust_bridge::frb(sync)]
pub fn car_tires(winter_on: Option<bool>, today: String) -> Result<Option<CarTires>, String> {
    Ok(car::tires(winter_on, parse_day(&today)?).map(|tires| match tires {
        car::Tires::Winter => CarTires::Winter,
        car::Tires::Summer => CarTires::Summer,
    }))
}

#[flutter_rust_bridge::frb(sync)]
pub fn fuel_on(lines: Vec<FuelLine>) -> Option<FuelFound> {
    let lines: Vec<_> = lines
        .into_iter()
        .map(|l| receipt::ReceiptLine {
            raw: l.raw,
            kind: to_line_kind(l.kind),
            packs: 1,
            weight_g: None,
            cents: l.cents,
            for_line: None,
            guess: None,
            household: false,
            check: false,
        })
        .collect();
    car::fuel_on(&lines).map(|fuel| FuelFound { line: fuel.line as u32, cents: fuel.cents, ml: fuel.ml })
}

#[flutter_rust_bridge::frb(sync)]
pub fn same_spend(
    cents: i64,
    day: String,
    spends: Vec<MoneySpend>,
    items: Vec<MoneyFact>,
    taken: Vec<String>,
) -> Result<Option<SamePayment>, String> {
    let spends = spends.into_iter().map(to_spend).collect::<Result<Vec<_>, _>>()?;
    let items = items.iter().map(to_item).collect::<Result<Vec<_>, _>>()?;
    Ok(car::same_spend(cents, parse_day(&day)?, &spends, &items, &taken).map(|paid| match paid {
        car::Paid::Spend(id) => SamePayment { spend: Some(id), due: None },
        car::Paid::Due(due) => SamePayment { spend: None, due: Some(from_due(due)) },
    }))
}
