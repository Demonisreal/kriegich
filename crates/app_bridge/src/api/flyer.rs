use domain::flyer;

use crate::api::food::{FoodUnit, unit_in, unit_out};
use crate::api::photo::Bar;
use crate::api::prices::{Sight, UsualPrice, sights_in, usual_out};
use crate::api::tasks::parse_day;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct DayMonth {
    pub day: u8,
    pub month: u8,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FlyerPer {
    Pack,
    Kilo,
    G100,
    Other,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FlyerUnit {
    G,
    Kg,
    Ml,
    L,
    Piece,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FlyerBase {
    Kilo,
    G100,
    Litre,
    Ml100,
    Piece,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FlyerWeekday {
    Monday,
    Tuesday,
    Wednesday,
    Thursday,
    Friday,
    Saturday,
    Sunday,
}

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

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FlyerTrust {
    Sure,
    NoVerdict,
    Unsure,
    Torn,
}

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
    pub unit: Option<FoodUnit>,
    pub trust: FlyerTrust,
    pub from: Option<DayMonth>,
    pub until: Option<DayMonth>,
    pub from_weekday: Option<FlyerWeekday>,
}

pub struct FlyerKept {
    pub index: u32,
    pub trust: FlyerTrust,
}

pub struct FlyerDays {
    pub from: String,
    pub until: String,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FlyerFit {
    Same,
    Ask,
    No,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FlyerVerdict {
    Unknown,
    Even,
    Cheaper,
    Dearer,
}

pub struct FlyerWorth {
    pub verdict: FlyerVerdict,
    pub usual: Option<UsualPrice>,
    pub same_size: bool,
}

pub struct FlyerParts {
    pub too_long: bool,
    pub jpegs: Vec<Vec<u8>>,
}

fn printed_in(printed: Option<DayMonth>) -> Option<flyer::DayMonth> {
    printed.map(|DayMonth { day, month }| flyer::DayMonth { day, month })
}

fn printed_out(printed: Option<flyer::DayMonth>) -> Option<DayMonth> {
    printed.map(|flyer::DayMonth { day, month }| DayMonth { day, month })
}

fn per_in(per: FlyerPer) -> flyer::FlyerPer {
    match per {
        FlyerPer::Pack => flyer::FlyerPer::Pack,
        FlyerPer::Kilo => flyer::FlyerPer::Kilo,
        FlyerPer::G100 => flyer::FlyerPer::G100,
        FlyerPer::Other => flyer::FlyerPer::Other,
    }
}

fn per_out(per: flyer::FlyerPer) -> FlyerPer {
    match per {
        flyer::FlyerPer::Pack => FlyerPer::Pack,
        flyer::FlyerPer::Kilo => FlyerPer::Kilo,
        flyer::FlyerPer::G100 => FlyerPer::G100,
        flyer::FlyerPer::Other => FlyerPer::Other,
    }
}

fn weekday_in(weekday: FlyerWeekday) -> flyer::FlyerWeekday {
    match weekday {
        FlyerWeekday::Monday => flyer::FlyerWeekday::Monday,
        FlyerWeekday::Tuesday => flyer::FlyerWeekday::Tuesday,
        FlyerWeekday::Wednesday => flyer::FlyerWeekday::Wednesday,
        FlyerWeekday::Thursday => flyer::FlyerWeekday::Thursday,
        FlyerWeekday::Friday => flyer::FlyerWeekday::Friday,
        FlyerWeekday::Saturday => flyer::FlyerWeekday::Saturday,
        FlyerWeekday::Sunday => flyer::FlyerWeekday::Sunday,
    }
}

fn weekday_out(weekday: flyer::FlyerWeekday) -> FlyerWeekday {
    match weekday {
        flyer::FlyerWeekday::Monday => FlyerWeekday::Monday,
        flyer::FlyerWeekday::Tuesday => FlyerWeekday::Tuesday,
        flyer::FlyerWeekday::Wednesday => FlyerWeekday::Wednesday,
        flyer::FlyerWeekday::Thursday => FlyerWeekday::Thursday,
        flyer::FlyerWeekday::Friday => FlyerWeekday::Friday,
        flyer::FlyerWeekday::Saturday => FlyerWeekday::Saturday,
        flyer::FlyerWeekday::Sunday => FlyerWeekday::Sunday,
    }
}

fn trust_in(trust: FlyerTrust) -> flyer::FlyerTrust {
    match trust {
        FlyerTrust::Sure => flyer::FlyerTrust::Sure,
        FlyerTrust::NoVerdict => flyer::FlyerTrust::NoVerdict,
        FlyerTrust::Unsure => flyer::FlyerTrust::Unsure,
        FlyerTrust::Torn => flyer::FlyerTrust::Torn,
    }
}

fn trust_out(trust: flyer::FlyerTrust) -> FlyerTrust {
    match trust {
        flyer::FlyerTrust::Sure => FlyerTrust::Sure,
        flyer::FlyerTrust::NoVerdict => FlyerTrust::NoVerdict,
        flyer::FlyerTrust::Unsure => FlyerTrust::Unsure,
        flyer::FlyerTrust::Torn => FlyerTrust::Torn,
    }
}

fn read_in(read: FlyerRead) -> flyer::FlyerRead {
    flyer::FlyerRead {
        image: read.image,
        raw: read.raw,
        brand: read.brand,
        name: read.name,
        also: read.also,
        cents: read.cents,
        card_cents: read.card_cents,
        starts_at: read.starts_at,
        for_packs: read.for_packs,
        min_packs: read.min_packs,
        per: per_in(read.per),
        count: read.count,
        size: read.size,
        unit: read.unit.map(|unit| match unit {
            FlyerUnit::G => flyer::FlyerUnit::G,
            FlyerUnit::Kg => flyer::FlyerUnit::Kg,
            FlyerUnit::Ml => flyer::FlyerUnit::Ml,
            FlyerUnit::L => flyer::FlyerUnit::L,
            FlyerUnit::Piece => flyer::FlyerUnit::Piece,
        }),
        base_cents: read.base_cents,
        base_per: read.base_per.map(|per| match per {
            FlyerBase::Kilo => flyer::FlyerBase::Kilo,
            FlyerBase::G100 => flyer::FlyerBase::G100,
            FlyerBase::Litre => flyer::FlyerBase::Litre,
            FlyerBase::Ml100 => flyer::FlyerBase::Ml100,
            FlyerBase::Piece => flyer::FlyerBase::Piece,
        }),
        was_cents: read.was_cents,
        sure: read.sure,
        from: printed_in(read.from),
        until: printed_in(read.until),
        from_weekday: read.from_weekday.map(weekday_in),
    }
}

fn offer_in(offer: FlyerOffer) -> flyer::FlyerOffer {
    flyer::FlyerOffer {
        raw: offer.raw,
        brand: offer.brand,
        name: offer.name,
        also: offer.also,
        cents: offer.cents,
        card_cents: offer.card_cents,
        for_packs: offer.for_packs,
        min_packs: offer.min_packs,
        per: per_in(offer.per),
        size: offer.size,
        unit: offer.unit.map(unit_in),
        trust: trust_in(offer.trust),
        from: printed_in(offer.from),
        until: printed_in(offer.until),
        from_weekday: offer.from_weekday.map(weekday_in),
    }
}

fn days_in(days: FlyerDays) -> Result<flyer::FlyerDays, String> {
    Ok(flyer::FlyerDays { from: parse_day(&days.from)?, until: parse_day(&days.until)? })
}

fn days_out(days: flyer::FlyerDays) -> FlyerDays {
    FlyerDays { from: days.from.to_string(), until: days.until.to_string() }
}

#[flutter_rust_bridge::frb(sync)]
pub fn flyer_take(read: FlyerRead) -> FlyerOffer {
    let offer = flyer::take(&read_in(read));
    FlyerOffer {
        raw: offer.raw,
        brand: offer.brand,
        name: offer.name,
        also: offer.also,
        cents: offer.cents,
        card_cents: offer.card_cents,
        for_packs: offer.for_packs,
        min_packs: offer.min_packs,
        per: per_out(offer.per),
        size: offer.size,
        unit: offer.unit.map(unit_out),
        trust: trust_out(offer.trust),
        from: printed_out(offer.from),
        until: printed_out(offer.until),
        from_weekday: offer.from_weekday.map(weekday_out),
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn flyer_merge(offers: Vec<FlyerOffer>) -> Vec<FlyerKept> {
    let offers: Vec<_> = offers.into_iter().map(offer_in).collect();
    flyer::merge(&offers).into_iter().map(|(index, trust)| FlyerKept { index, trust: trust_out(trust) }).collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn flyer_days(from: Option<DayMonth>, until: Option<DayMonth>, today: String) -> Result<Option<FlyerDays>, String> {
    Ok(flyer::flyer_days(printed_in(from), printed_in(until), parse_day(&today)?).map(days_out))
}

#[flutter_rust_bridge::frb(sync)]
pub fn flyer_offer_days(offer: FlyerOffer, flyer: FlyerDays) -> Result<Option<FlyerDays>, String> {
    Ok(flyer::offer_days(&offer_in(offer), days_in(flyer)?).map(days_out))
}

#[flutter_rust_bridge::frb(sync)]
pub fn flyer_fits(thing: String, offer: FlyerOffer, said: Option<bool>) -> FlyerFit {
    match flyer::fits(&thing, &offer_in(offer), said) {
        flyer::FlyerFit::Same => FlyerFit::Same,
        flyer::FlyerFit::Ask => FlyerFit::Ask,
        flyer::FlyerFit::No => FlyerFit::No,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn flyer_worth(
    offer: FlyerOffer,
    shop_key: String,
    days: FlyerDays,
    grocery_id: String,
    sights: Vec<Sight>,
    today: String,
) -> Result<FlyerWorth, String> {
    let (days, sights) = (days_in(days)?, sights_in(sights)?);
    let worth = flyer::worth(&offer_in(offer), &shop_key, days, &grocery_id, &sights, parse_day(&today)?);
    Ok(FlyerWorth {
        verdict: match worth.verdict {
            flyer::FlyerVerdict::Unknown => FlyerVerdict::Unknown,
            flyer::FlyerVerdict::Even => FlyerVerdict::Even,
            flyer::FlyerVerdict::Cheaper => FlyerVerdict::Cheaper,
            flyer::FlyerVerdict::Dearer => FlyerVerdict::Dearer,
        },
        usual: worth.usual.map(usual_out),
        same_size: worth.same_size,
    })
}

pub fn flyer_parts(jpeg: Vec<u8>, top: f32, bottom: f32, bars: Vec<Bar>) -> Result<FlyerParts, String> {
    let bars: Vec<_> = bars.into_iter().map(|b| (b.from, b.to)).collect();
    let jpegs = vision::flyer(&jpeg, top, bottom, &bars)?;
    Ok(FlyerParts { too_long: jpegs.is_none(), jpegs: jpegs.unwrap_or_default() })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::prices::sights;
    use crate::api::receipt::LineKind;
    use crate::api::shop::{Bill, BillLine};

    fn butter() -> FlyerRead {
        FlyerRead {
            image: 1,
            raw: "Kerrygold Original Irische Butter".into(),
            brand: Some("Kerrygold".into()),
            name: "Butter".into(),
            also: None,
            cents: Some(149),
            card_cents: None,
            starts_at: false,
            for_packs: 1,
            min_packs: 1,
            per: FlyerPer::Pack,
            count: Some(1),
            size: Some(0.25),
            unit: Some(FlyerUnit::Kg),
            base_cents: Some(596),
            base_per: Some(FlyerBase::Kilo),
            was_cents: Some(249),
            sure: true,
            from: None,
            until: None,
            from_weekday: Some(FlyerWeekday::Thursday),
        }
    }

    fn week() -> FlyerDays {
        let printed = |day, month| Some(DayMonth { day, month });
        flyer_days(printed(28, 12), printed(2, 1), "2026-12-26".into()).unwrap().unwrap()
    }

    #[test]
    fn vom_gelesenen_zum_urteil() {
        let offer = flyer_take(butter());
        assert_eq!((offer.size, offer.unit, offer.trust), (Some(250.0), Some(FoodUnit::G), FlyerTrust::Sure));
        assert_eq!(flyer_fits("Butter".into(), flyer_take(butter()), None), FlyerFit::Same);
        let days = flyer_offer_days(offer, week()).unwrap().unwrap();
        assert_eq!((days.from.as_str(), days.until.as_str()), ("2026-12-31", "2027-01-02"));

        let bills = ["2026-12-05", "2026-12-19"].map(|day| Bill {
            shop_key: "ALDI".into(),
            day: day.into(),
            total_cents: 199,
            lines: vec![BillLine {
                raw: "BUTTER 250G".into(),
                kind: LineKind::Goods,
                grocery_id: Some("butter".into()),
                packs: 1,
                weight_g: None,
                cents: 199,
                check: false,
            }],
        });
        let seen = sights(bills.into(), vec![]).unwrap();
        let (shop, grocery, today) = ("EDEKA".into(), "butter".into(), "2026-12-26".into());
        let worth = flyer_worth(flyer_take(butter()), shop, days, grocery, seen, today).unwrap();
        assert_eq!((worth.verdict, worth.usual.unwrap().cents, worth.same_size), (FlyerVerdict::Cheaper, 199, true));
    }

    #[test]
    fn doppeltes_behaelt_die_stelle() {
        let twice = vec![flyer_take(butter()), flyer_take(FlyerRead { cents: Some(150), ..butter() })];
        let kept = flyer_merge(twice);
        assert_eq!((kept.len(), kept[0].index, kept[0].trust), (1, 1, FlyerTrust::Torn));
    }

    #[test]
    fn kaputtes_bild_kommt_als_fehler_an() {
        assert_eq!(flyer_parts(vec![1, 2, 3], 0.0, 0.0, vec![]).err().unwrap(), "kein vollständiges JPEG");
    }
}
