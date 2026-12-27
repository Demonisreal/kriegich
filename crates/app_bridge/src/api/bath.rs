use domain::bath;

use crate::api::tasks::parse_day;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum BathPart {
    Shower,
    Teeth,
    Skin,
    Hair,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum BathLength {
    Long,
    Short,
    TwoMin,
}

pub struct BathStep {
    pub id: String,
    pub part: BathPart,
    pub secs: u32,
    pub long: bool,
    pub short: bool,
    pub two: bool,
    pub position: u32,
}

#[derive(Debug, PartialEq)]
pub enum CareKind {
    Ask,
    Unknown,
    Later,
    Due,
    Booked,
}

/// `day` fehlt bei `Unknown` und `Due`.
pub struct BarberCare {
    pub kind: CareKind,
    pub day: Option<String>,
}

fn to_part(part: &BathPart) -> bath::Part {
    match part {
        BathPart::Shower => bath::Part::Shower,
        BathPart::Teeth => bath::Part::Teeth,
        BathPart::Skin => bath::Part::Skin,
        BathPart::Hair => bath::Part::Hair,
    }
}

fn asked(
    steps: Vec<BathStep>,
    length: BathLength,
    parts: Vec<BathPart>,
) -> (Vec<bath::BathStep>, bath::Length, Vec<bath::Part>) {
    let steps = steps
        .into_iter()
        .map(|s| bath::BathStep {
            part: to_part(&s.part),
            id: s.id,
            secs: s.secs,
            long: s.long,
            short: s.short,
            two: s.two,
            position: s.position,
        })
        .collect();
    let length = match length {
        BathLength::Long => bath::Length::Long,
        BathLength::Short => bath::Length::Short,
        BathLength::TwoMin => bath::Length::TwoMin,
    };
    (steps, length, parts.iter().map(to_part).collect())
}

/// IDs der Schritte in ihrer Reihenfolge.
#[flutter_rust_bridge::frb(sync)]
pub fn bath_round(steps: Vec<BathStep>, length: BathLength, parts: Vec<BathPart>) -> Vec<String> {
    let (steps, length, parts) = asked(steps, length, parts);
    bath::round(&steps, length, &parts)
}

/// 0 heißt, es bleibt kein Schritt.
#[flutter_rust_bridge::frb(sync)]
pub fn bath_minutes(steps: Vec<BathStep>, length: BathLength, parts: Vec<BathPart>) -> u32 {
    let (steps, length, parts) = asked(steps, length, parts);
    bath::minutes(&steps, length, &parts)
}

/// `past` ist der letzte Friseurtermin vor heute, `booked` der nächste ab heute.
#[flutter_rust_bridge::frb(sync)]
pub fn barber_care(
    last: Option<String>,
    every_weeks: u8,
    past: Option<String>,
    asked: Option<String>,
    booked: Option<String>,
    today: String,
) -> Result<BarberCare, String> {
    let on = |day: Option<String>| day.as_deref().map(parse_day).transpose();
    let care = bath::care(on(last)?, every_weeks, on(past)?, on(asked)?, on(booked)?, parse_day(&today)?);
    let (kind, day) = match care {
        bath::Care::Ask(day) => (CareKind::Ask, Some(day)),
        bath::Care::Unknown => (CareKind::Unknown, None),
        bath::Care::Later(day) => (CareKind::Later, Some(day)),
        bath::Care::Due => (CareKind::Due, None),
        bath::Care::Booked(day) => (CareKind::Booked, Some(day)),
    };
    Ok(BarberCare { kind, day: day.map(|d| d.to_string()) })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn step(id: &str, part: BathPart, position: u32) -> BathStep {
        BathStep { id: id.into(), part, secs: 90, long: true, short: position == 1, two: false, position }
    }

    #[test]
    fn schritte_und_minuten() {
        let steps = || vec![step("b", BathPart::Teeth, 2), step("a", BathPart::Shower, 1)];
        let all = || vec![BathPart::Shower, BathPart::Teeth, BathPart::Skin, BathPart::Hair];
        assert_eq!(bath_round(steps(), BathLength::Long, all()), ["a", "b"]);
        assert_eq!(bath_round(steps(), BathLength::Short, all()), ["a"]);
        assert_eq!(bath_minutes(steps(), BathLength::Long, vec![BathPart::Teeth]), 2);
        assert_eq!(bath_minutes(steps(), BathLength::TwoMin, all()), 0);
    }

    #[test]
    fn friseur_mit_tagen_als_text() {
        let on = |day: &str| Some(day.to_string());
        let later = barber_care(on("2026-11-10"), 6, None, None, None, "2026-12-21".into()).unwrap();
        assert_eq!((later.kind, later.day.as_deref()), (CareKind::Later, Some("2026-12-22")));
        let due = barber_care(on("2026-11-10"), 6, None, None, None, "2026-12-22".into()).unwrap();
        assert_eq!((due.kind, due.day), (CareKind::Due, None));
        assert!(barber_care(on("neulich"), 6, None, None, None, "2026-12-22".into()).is_err());
    }
}
