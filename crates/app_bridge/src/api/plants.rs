use domain::plants;

use crate::api::tasks::parse_day;

pub enum PlantAct {
    Watered,
    Moist,
    Trouble,
    Photo,
}

pub enum LastWatered {
    Today,
    FewDays,
    Unknown,
}

pub struct PlantFact {
    pub id: String,
    pub summer_days: u16,
    pub winter_days: u16,
    pub added: String,
}

pub struct PlantMark {
    pub plant_id: String,
    pub day: String,
    pub what: PlantAct,
}

/// `more` sind die, die nicht mehr in `shown` passen.
pub struct ToFeel {
    pub shown: Vec<String>,
    pub more: u32,
}

/// Bei `Unknown` gibt es keinen Tag und damit keinen Eintrag.
#[flutter_rust_bridge::frb(sync)]
pub fn first_watered(when: LastWatered, today: String) -> Result<Option<String>, String> {
    let when = match when {
        LastWatered::Today => plants::LastWatered::Today,
        LastWatered::FewDays => plants::LastWatered::FewDays,
        LastWatered::Unknown => plants::LastWatered::Unknown,
    };
    Ok(plants::first_watered(when, parse_day(&today)?).map(|d| d.to_string()))
}

#[flutter_rust_bridge::frb(sync)]
pub fn plants_to_feel(plants: Vec<PlantFact>, log: Vec<PlantMark>, today: String) -> Result<ToFeel, String> {
    let facts = plants
        .into_iter()
        .map(|p| {
            Ok(plants::PlantFact {
                added: parse_day(&p.added)?,
                id: p.id,
                summer_days: p.summer_days,
                winter_days: p.winter_days,
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    let log = log
        .into_iter()
        .map(|e| {
            Ok(plants::PlantEvent {
                day: parse_day(&e.day)?,
                plant_id: e.plant_id,
                what: match e.what {
                    PlantAct::Watered => plants::PlantAct::Watered,
                    PlantAct::Moist => plants::PlantAct::Moist,
                    PlantAct::Trouble => plants::PlantAct::Trouble,
                    PlantAct::Photo => plants::PlantAct::Photo,
                },
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    let feel = plants::to_feel(&facts, &log, parse_day(&today)?);
    Ok(ToFeel { shown: feel.shown, more: feel.more })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn monstera(added: &str) -> PlantFact {
        PlantFact { id: "m".into(), summer_days: 7, winter_days: 14, added: added.into() }
    }

    fn mark(day: &str, what: PlantAct) -> PlantMark {
        PlantMark { plant_id: "m".into(), day: day.into(), what }
    }

    #[test]
    fn gegossen_und_noch_feucht_kommen_richtig_an() {
        let shown = |log, today: &str| plants_to_feel(vec![monstera("2026-12-01")], log, today.into()).unwrap().shown;
        let watered = || vec![mark("2026-12-10", PlantAct::Watered)];
        assert!(shown(watered(), "2026-12-23").is_empty());
        assert_eq!(shown(watered(), "2026-12-24"), ["m"]);
        let moist = || vec![mark("2026-12-10", PlantAct::Watered), mark("2026-12-24", PlantAct::Moist)];
        assert!(shown(moist(), "2026-12-26").is_empty());
        assert_eq!(shown(moist(), "2026-12-27"), ["m"]);
    }

    #[test]
    fn erster_giesstag_als_text() {
        let first = |when| first_watered(when, "2027-01-02".into()).unwrap();
        assert_eq!(first(LastWatered::Today).as_deref(), Some("2027-01-02"));
        assert_eq!(first(LastWatered::FewDays).as_deref(), Some("2026-12-30"));
        assert_eq!(first(LastWatered::Unknown), None);
    }

    #[test]
    fn kaputter_tag_kommt_als_fehler_an() {
        let err = plants_to_feel(vec![monstera("neulich")], vec![], "2026-12-22".into()).err().unwrap();
        assert_eq!(err, "kein Datum: neulich");
    }
}
