use chrono::NaiveDate;
use domain::energy;

use crate::api::money::{MoneyFact, to_item};
use crate::api::tasks::parse_day;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum MeterKind {
    Power,
    Gas,
    Water,
    Heat,
}

/// `Both` heißt Heizen und Warmwasser.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum MeterPurpose {
    Daily,
    Heating,
    Both,
    Unknown,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum MeterUnit {
    Kwh,
    Mwh,
    M3,
}

/// `Guessed` hat der Versorger geschätzt, `Fresh` ist der erste Stand eines neuen Zählers.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum ReadingMark {
    Read,
    Guessed,
    Fresh,
}

/// Tausendstel der Einheit; `low` ist das zweite Zählwerk.
pub struct MeterStand {
    pub day: String,
    pub high: i64,
    pub low: Option<i64>,
    pub mark: ReadingMark,
}

/// Arbeitspreise in Tausendstel Cent, `base` in Cent im Jahr, Brennwert in Tausendsteln, Zustandszahl in Zehntausendsteln.
pub struct MeterPrice {
    pub from: String,
    pub high: i64,
    pub low: Option<i64>,
    pub base: i64,
    pub heat_value: Option<i64>,
    pub state: Option<i64>,
}

/// `stands` in der Reihenfolge, in der sie eingetragen wurden.
pub struct MeterFact {
    pub kind: MeterKind,
    pub purpose: MeterPurpose,
    pub unit: MeterUnit,
    pub stands: Vec<MeterStand>,
    pub prices: Vec<MeterPrice>,
}

pub struct EnergyAdvance {
    pub from: String,
    pub cents: i64,
}

/// `end` ist der letzte Tag, ohne ihn gilt ein Jahr. Im `free_month` (1 bis 12) wird nichts abgebucht.
pub struct EnergyBill {
    pub start: String,
    pub end: Option<String>,
    pub free_month: Option<u32>,
    pub advances: Vec<EnergyAdvance>,
}

/// Verbrauch vom Stand an `from` bis zum Stand an `to`.
pub struct MeterStretch {
    pub from: String,
    pub to: String,
    pub high: i64,
    pub low: Option<i64>,
}

/// `odd` sind die Tage der Stände, die nicht zu den anderen passen.
pub struct MeterStretches {
    pub parts: Vec<MeterStretch>,
    pub odd: Vec<String>,
}

/// Warum es keine Zahl gibt.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum EnergyWhy {
    NoReading,
    Odd,
    Early,
    Old,
    NoPrice,
    LatePrice,
    NoHeatValue,
    Gap,
    GuessedStart,
    AskAdvance,
    PeriodOver,
    EndFirst,
    Cancelled,
}

/// `meter` ist die Stelle des Zählers, an dem es liegt. `day` ist je nach Grund der Tag des Stands, der erste mögliche
/// Tag, der Beginn des Preises oder das Ende der Abrechnung, `until` nur bei `Gap`, `cents` nur bei `AskAdvance`.
pub struct EnergyQuiet {
    pub why: EnergyWhy,
    pub meter: Option<u32>,
    pub day: Option<String>,
    pub until: Option<String>,
    pub cents: Option<i64>,
}

/// Verbrauch in einem Jahr in Tausendsteln, oder `quiet`.
pub struct EnergyYear {
    pub high: Option<i64>,
    pub low: Option<i64>,
    pub quiet: Option<EnergyQuiet>,
}

/// Kosten im Monat, oder `quiet`.
pub struct EnergyMonth {
    pub cents: Option<i64>,
    pub quiet: Option<EnergyQuiet>,
}

/// `Short`: Es fehlt etwas, `Left`: Es bleibt etwas übrig.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum EnergyVerdict {
    Fits,
    Short,
    Left,
}

/// `apart` ist bei `Fits` null, sonst auf 10 € gerundet.
pub struct EnergySettled {
    pub end: String,
    pub cost: i64,
    pub paid: i64,
    pub count: u32,
    pub verdict: EnergyVerdict,
    pub apart: i64,
}

pub struct EnergyOutcome {
    pub settled: Option<EnergySettled>,
    pub quiet: Option<EnergyQuiet>,
}

/// `now` und `expected` je Tag in Tausendsteln, beide Zählwerke zusammen.
pub struct EnergyChange {
    pub since: String,
    pub less: bool,
    pub now: i64,
    pub expected: i64,
}

/// `Below`: kleiner als ein früherer Stand, `Above`: größer als ein späterer.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum MeterDoubt {
    Below,
    Above,
    TooMuch,
}

/// `stand` nur bei `Below` und `Above`, `per_day` und `usual` nur bei `TooMuch`.
pub struct MeterQuestion {
    pub doubt: MeterDoubt,
    pub stand: Option<MeterStand>,
    pub per_day: Option<i64>,
    pub usual: Option<i64>,
}

fn kind_in(kind: MeterKind) -> energy::Kind {
    match kind {
        MeterKind::Power => energy::Kind::Power,
        MeterKind::Gas => energy::Kind::Gas,
        MeterKind::Water => energy::Kind::Water,
        MeterKind::Heat => energy::Kind::Heat,
    }
}

fn purpose_in(purpose: MeterPurpose) -> energy::Purpose {
    match purpose {
        MeterPurpose::Daily => energy::Purpose::Daily,
        MeterPurpose::Heating => energy::Purpose::Heating,
        MeterPurpose::Both => energy::Purpose::Both,
        MeterPurpose::Unknown => energy::Purpose::Unknown,
    }
}

fn unit_in(unit: MeterUnit) -> energy::Unit {
    match unit {
        MeterUnit::Kwh => energy::Unit::Kwh,
        MeterUnit::Mwh => energy::Unit::Mwh,
        MeterUnit::M3 => energy::Unit::M3,
    }
}

fn mark_in(mark: ReadingMark) -> energy::Mark {
    match mark {
        ReadingMark::Read => energy::Mark::Read,
        ReadingMark::Guessed => energy::Mark::Guessed,
        ReadingMark::Fresh => energy::Mark::Fresh,
    }
}

fn mark_out(mark: energy::Mark) -> ReadingMark {
    match mark {
        energy::Mark::Read => ReadingMark::Read,
        energy::Mark::Guessed => ReadingMark::Guessed,
        energy::Mark::Fresh => ReadingMark::Fresh,
    }
}

fn stand_in(stand: MeterStand) -> Result<energy::Reading, String> {
    Ok(energy::Reading {
        day: parse_day(&stand.day)?,
        high: stand.high,
        low: stand.low,
        mark: mark_in(stand.mark),
    })
}

fn stand_out(stand: energy::Reading) -> MeterStand {
    MeterStand { day: stand.day.to_string(), high: stand.high, low: stand.low, mark: mark_out(stand.mark) }
}

fn price_in(price: MeterPrice) -> Result<energy::Rate, String> {
    Ok(energy::Rate {
        from: parse_day(&price.from)?,
        high: price.high,
        low: price.low,
        base: price.base,
        heat_value: price.heat_value,
        state: price.state,
    })
}

fn meter_in(meter: MeterFact) -> Result<energy::Metered, String> {
    Ok(energy::Metered {
        meter: energy::Meter {
            kind: kind_in(meter.kind),
            purpose: purpose_in(meter.purpose),
            unit: unit_in(meter.unit),
        },
        readings: meter.stands.into_iter().map(stand_in).collect::<Result<_, _>>()?,
        rates: meter.prices.into_iter().map(price_in).collect::<Result<_, _>>()?,
    })
}

fn quiet_out(quiet: energy::Quiet, meter: Option<usize>) -> EnergyQuiet {
    use energy::Quiet;
    let day = |day: NaiveDate| Some(day.to_string());
    let (why, first, until, cents) = match quiet {
        Quiet::NoReading => (EnergyWhy::NoReading, None, None, None),
        Quiet::Odd(at) => (EnergyWhy::Odd, day(at), None, None),
        Quiet::Early { ready } => (EnergyWhy::Early, ready.and_then(day), None, None),
        Quiet::Old(at) => (EnergyWhy::Old, day(at), None, None),
        Quiet::NoPrice => (EnergyWhy::NoPrice, None, None, None),
        Quiet::LatePrice(from) => (EnergyWhy::LatePrice, day(from), None, None),
        Quiet::NoHeatValue => (EnergyWhy::NoHeatValue, None, None, None),
        Quiet::Gap(from, to) => (EnergyWhy::Gap, day(from), day(to), None),
        Quiet::GuessedStart => (EnergyWhy::GuessedStart, None, None, None),
        Quiet::AskAdvance { cents } => (EnergyWhy::AskAdvance, None, None, Some(cents)),
        Quiet::PeriodOver(end) => (EnergyWhy::PeriodOver, day(end), None, None),
        Quiet::EndFirst(end) => (EnergyWhy::EndFirst, day(end), None, None),
        Quiet::Cancelled(end) => (EnergyWhy::Cancelled, day(end), None, None),
    };
    EnergyQuiet { why, meter: meter.map(|i| i as u32), day: first, until, cents }
}

#[flutter_rust_bridge::frb(sync)]
pub fn meter_stretches(stands: Vec<MeterStand>) -> Result<MeterStretches, String> {
    let stands = stands.into_iter().map(stand_in).collect::<Result<Vec<_>, _>>()?;
    let found = energy::stretches(&stands);
    let parts = found.parts.into_iter();
    Ok(MeterStretches {
        parts: parts
            .map(|p| MeterStretch { from: p.from.to_string(), to: p.to.to_string(), high: p.high, low: p.low })
            .collect(),
        odd: found.odd.into_iter().map(|day| day.to_string()).collect(),
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn energy_year(meter: MeterFact, today: String) -> Result<EnergyYear, String> {
    let m = meter_in(meter)?;
    Ok(match energy::usual(&m.meter, &m.readings, parse_day(&today)?) {
        Ok(usual) => EnergyYear { high: Some(usual.high), low: usual.low, quiet: None },
        Err(quiet) => EnergyYear { high: None, low: None, quiet: Some(quiet_out(quiet, None)) },
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn energy_month(meter: MeterFact, today: String) -> Result<EnergyMonth, String> {
    let m = meter_in(meter)?;
    Ok(match energy::per_month(&m.meter, &m.readings, &m.rates, parse_day(&today)?) {
        Ok(cents) => EnergyMonth { cents: Some(cents), quiet: None },
        Err(quiet) => EnergyMonth { cents: None, quiet: Some(quiet_out(quiet, None)) },
    })
}

/// `cancelled` ist der letzte Tag des Postens in „Geld“.
#[flutter_rust_bridge::frb(sync)]
pub fn energy_last_day(start: String, end: Option<String>, cancelled: Option<String>) -> Result<String, String> {
    let day = |day: Option<String>| day.as_deref().map(parse_day).transpose();
    Ok(energy::last_day(parse_day(&start)?, day(end)?, day(cancelled)?).to_string())
}

/// `paid_by` ist der Posten mit dem Abschlag aus „Geld“.
#[flutter_rust_bridge::frb(sync)]
pub fn energy_settle(
    bill: EnergyBill,
    meters: Vec<MeterFact>,
    paid_by: MoneyFact,
    today: String,
) -> Result<EnergyOutcome, String> {
    let deal = energy::Deal {
        start: parse_day(&bill.start)?,
        end: bill.end.as_deref().map(parse_day).transpose()?,
        free_month: bill.free_month,
        advances: bill
            .advances
            .iter()
            .map(|a| Ok((parse_day(&a.from)?, a.cents)))
            .collect::<Result<_, String>>()?,
    };
    let meters = meters.into_iter().map(meter_in).collect::<Result<Vec<_>, _>>()?;
    Ok(match energy::settle(&deal, &meters, &to_item(&paid_by)?, parse_day(&today)?) {
        Ok(year) => {
            let (verdict, apart) = match year.verdict {
                energy::Verdict::Fits => (EnergyVerdict::Fits, 0),
                energy::Verdict::Short(cents) => (EnergyVerdict::Short, cents),
                energy::Verdict::Left(cents) => (EnergyVerdict::Left, cents),
            };
            let (end, count) = (year.end.to_string(), year.count as u32);
            let settled = EnergySettled { end, cost: year.cost, paid: year.paid, count, verdict, apart };
            EnergyOutcome { settled: Some(settled), quiet: None }
        }
        Err((meter, quiet)) => EnergyOutcome { settled: None, quiet: Some(quiet_out(quiet, meter)) },
    })
}

/// `fine` ist der Tag, an dem „Ist gut so“ angetippt wurde.
#[flutter_rust_bridge::frb(sync)]
pub fn energy_changed(meter: MeterFact, fine: Option<String>, today: String) -> Result<Option<EnergyChange>, String> {
    let m = meter_in(meter)?;
    let fine = fine.as_deref().map(parse_day).transpose()?;
    Ok(energy::changed(&m.meter, &m.readings, fine, parse_day(&today)?).map(|c| EnergyChange {
        since: c.since.to_string(),
        less: c.less,
        now: c.now,
        expected: c.expected,
    }))
}

/// `meter` ohne den Stand, der gerade geändert wird.
#[flutter_rust_bridge::frb(sync)]
pub fn meter_doubt(meter: MeterFact, fresh: MeterStand) -> Result<Option<MeterQuestion>, String> {
    let m = meter_in(meter)?;
    Ok(energy::doubt(&m.meter, &m.readings, &stand_in(fresh)?).map(|doubt| {
        let (doubt, stand, per_day, usual) = match doubt {
            energy::Doubt::Below(stand) => (MeterDoubt::Below, Some(stand_out(stand)), None, None),
            energy::Doubt::Above(stand) => (MeterDoubt::Above, Some(stand_out(stand)), None, None),
            energy::Doubt::TooMuch { per_day, usual } => (MeterDoubt::TooMuch, None, Some(per_day), Some(usual)),
        };
        MeterQuestion { doubt, stand, per_day, usual }
    }))
}

/// Fragt „Stimmt das so?“ nach Brennwert und Zustandszahl.
#[flutter_rust_bridge::frb(sync)]
pub fn unlikely_gas(heat_value: i64, state: Option<i64>) -> bool {
    energy::unlikely_gas(heat_value, state)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::money::MoneyFlow;

    fn stand(day: &str, kwh: i64) -> MeterStand {
        MeterStand { day: day.into(), high: kwh * 1000, low: None, mark: ReadingMark::Read }
    }

    // 2.400 kWh im Jahr zu 35 Cent, dazu 120 € Grundpreis
    fn meter() -> MeterFact {
        MeterFact {
            kind: MeterKind::Power,
            purpose: MeterPurpose::Daily,
            unit: MeterUnit::Kwh,
            stands: vec![stand("2025-03-01", 10_000), stand("2026-03-01", 12_400)],
            prices: vec![MeterPrice {
                from: "2025-01-01".into(),
                high: 35_000,
                low: None,
                base: 12_000,
                heat_value: None,
                state: None,
            }],
        }
    }

    #[test]
    fn jahr_monat_und_abrechnung() {
        let today = || "2026-03-01".to_string();
        assert_eq!(energy_year(meter(), today()).unwrap().high, Some(2_400_000));
        assert_eq!(energy_month(meter(), today()).unwrap().cents, Some(8000));
        let settle = |cents, known| {
            let paid_by = MoneyFact {
                id: "abschlag".into(),
                flow: MoneyFlow::Cost,
                cents,
                every_months: 1,
                anchor: "2026-10-01".into(),
                end: None,
            };
            let advances = vec![EnergyAdvance { from: "2026-03-01".into(), cents: known }];
            let bill = EnergyBill { start: "2026-03-01".into(), end: None, free_month: None, advances };
            energy_settle(bill, vec![meter()], paid_by, today()).unwrap()
        };
        let year = settle(5000, 5000).settled.unwrap();
        assert_eq!((year.count, year.paid, year.verdict), (12, 60_000, EnergyVerdict::Short));
        assert_eq!((year.end.as_str(), year.apart), ("2027-02-28", 36_000));
        let quiet = settle(6000, 5000).quiet.unwrap();
        assert_eq!((quiet.why, quiet.cents, quiet.meter), (EnergyWhy::AskAdvance, Some(6000), None));
    }

    #[test]
    fn letzter_tag_der_abrechnung() {
        let last = |start: &str, own: Option<&str>, cancelled: Option<&str>| {
            energy_last_day(start.into(), own.map(Into::into), cancelled.map(Into::into)).unwrap()
        };
        assert_eq!(last("2026-03-01", None, None), "2027-02-28");
        assert_eq!(last("2028-02-29", None, None), "2029-02-27");
        assert_eq!(last("2026-03-01", None, Some("2026-11-30")), "2026-11-30");
        assert_eq!(last("2026-03-01", Some("2026-10-31"), Some("2026-11-30")), "2026-10-31");
        assert_eq!(last("2026-03-01", Some("2027-01-31"), Some("2026-11-30")), "2026-11-30");
        // eine Kündigung davor sagt nichts über diese Abrechnung
        assert_eq!(last("2026-03-01", None, Some("2026-02-28")), "2027-02-28");
    }

    #[test]
    fn rueckfrage_und_schweigen() {
        let below = meter_doubt(meter(), stand("2026-04-01", 12_000)).unwrap().unwrap();
        assert_eq!((below.doubt, below.stand.unwrap().high), (MeterDoubt::Below, 12_400_000));
        assert_eq!(meter_doubt(meter(), stand("2026-04-01", 30_000)).unwrap().unwrap().doubt, MeterDoubt::TooMuch);
        assert!(meter_doubt(meter(), stand("2026-04-01", 12_600)).unwrap().is_none());
        let none = energy_month(MeterFact { prices: vec![], ..meter() }, "2026-03-01".into()).unwrap();
        assert_eq!(none.quiet.unwrap().why, EnergyWhy::NoPrice);
        assert_eq!(meter_stretches(meter().stands).unwrap().parts[0].high, 2_400_000);
        assert!(energy_year(meter(), "gestern".into()).is_err());
    }
}
