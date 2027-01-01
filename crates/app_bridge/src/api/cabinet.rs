use domain::cabinet;

use crate::api::tasks::parse_day;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum CabinetKind {
    Remedy,
    Supply,
}

/// Die zwölf festen Wörter, nur sie dürfen auf die Einkaufsliste.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum CabinetBasic {
    Plaster,
    Thermometer,
    GauzeBandage,
    ElasticBandage,
    DressingPack,
    TriangularBandage,
    ColdPack,
    Scissors,
    Tweezers,
    SafetyPins,
    Gloves,
    Disinfectant,
}

/// `expires` ist `JJJJ-MM`.
pub struct CabinetItem {
    pub id: String,
    pub name: String,
    pub kind: CabinetKind,
    pub expires: Option<String>,
    pub missing: bool,
}

/// Je Karte die `id`s in der Reihenfolge der Seite; `open` ist noch nicht eingetragen.
pub struct CabinetShelf {
    pub over: Vec<String>,
    pub remedies: Vec<String>,
    pub supplies: Vec<String>,
    pub missing: Vec<String>,
    pub open: Vec<CabinetBasic>,
}

/// `last_day` ist der letzte Tag des Monats, ohne Monat leer.
pub struct CabinetKeeps {
    pub last_day: Option<String>,
    pub over: bool,
}

pub struct CabinetStamp {
    pub id: String,
    pub changed_ms: i64,
}

/// `saved`: Die Zeile aus der Sicherung gilt, sonst die vom Handy.
pub struct CabinetPick {
    pub id: String,
    pub saved: bool,
}

fn basic_in(basic: CabinetBasic) -> cabinet::Basic {
    match basic {
        CabinetBasic::Plaster => cabinet::Basic::Plaster,
        CabinetBasic::Thermometer => cabinet::Basic::Thermometer,
        CabinetBasic::GauzeBandage => cabinet::Basic::GauzeBandage,
        CabinetBasic::ElasticBandage => cabinet::Basic::ElasticBandage,
        CabinetBasic::DressingPack => cabinet::Basic::DressingPack,
        CabinetBasic::TriangularBandage => cabinet::Basic::TriangularBandage,
        CabinetBasic::ColdPack => cabinet::Basic::ColdPack,
        CabinetBasic::Scissors => cabinet::Basic::Scissors,
        CabinetBasic::Tweezers => cabinet::Basic::Tweezers,
        CabinetBasic::SafetyPins => cabinet::Basic::SafetyPins,
        CabinetBasic::Gloves => cabinet::Basic::Gloves,
        CabinetBasic::Disinfectant => cabinet::Basic::Disinfectant,
    }
}

fn basic_out(basic: cabinet::Basic) -> CabinetBasic {
    match basic {
        cabinet::Basic::Plaster => CabinetBasic::Plaster,
        cabinet::Basic::Thermometer => CabinetBasic::Thermometer,
        cabinet::Basic::GauzeBandage => CabinetBasic::GauzeBandage,
        cabinet::Basic::ElasticBandage => CabinetBasic::ElasticBandage,
        cabinet::Basic::DressingPack => CabinetBasic::DressingPack,
        cabinet::Basic::TriangularBandage => CabinetBasic::TriangularBandage,
        cabinet::Basic::ColdPack => CabinetBasic::ColdPack,
        cabinet::Basic::Scissors => CabinetBasic::Scissors,
        cabinet::Basic::Tweezers => CabinetBasic::Tweezers,
        cabinet::Basic::SafetyPins => CabinetBasic::SafetyPins,
        cabinet::Basic::Gloves => CabinetBasic::Gloves,
        cabinet::Basic::Disinfectant => CabinetBasic::Disinfectant,
    }
}

fn items_in(items: Vec<CabinetItem>) -> Vec<cabinet::Item> {
    items
        .into_iter()
        .map(|i| cabinet::Item {
            id: i.id,
            name: i.name,
            kind: match i.kind {
                CabinetKind::Remedy => cabinet::Kind::Remedy,
                CabinetKind::Supply => cabinet::Kind::Supply,
            },
            expires: i.expires,
            missing: i.missing,
        })
        .collect()
}

fn stamps_in(stamps: Vec<CabinetStamp>) -> Vec<cabinet::Stamp> {
    stamps.into_iter().map(|s| cabinet::Stamp { id: s.id, changed_ms: s.changed_ms }).collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn cabinet_shelf(items: Vec<CabinetItem>, today: String) -> Result<CabinetShelf, String> {
    let shelf = cabinet::shelf(&items_in(items), parse_day(&today)?);
    Ok(CabinetShelf {
        over: shelf.over,
        remedies: shelf.remedies,
        supplies: shelf.supplies,
        missing: shelf.missing,
        open: shelf.open.into_iter().map(basic_out).collect(),
    })
}

/// Ob „Heute“ die Zeile zeigt.
#[flutter_rust_bridge::frb(sync)]
pub fn cabinet_speaks_up(
    items: Vec<CabinetItem>,
    today: String,
    quiet_until: Option<String>,
) -> Result<bool, String> {
    let quiet_until = quiet_until.as_deref().map(parse_day).transpose()?;
    Ok(cabinet::speaks_up(&items_in(items), parse_day(&today)?, quiet_until))
}

#[flutter_rust_bridge::frb(sync)]
pub fn cabinet_quiet_until(today: String) -> Result<String, String> {
    Ok(cabinet::quiet_until(parse_day(&today)?).to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn cabinet_keeps(expires: Option<String>, today: String) -> Result<CabinetKeeps, String> {
    Ok(match cabinet::keeps(expires.as_deref(), parse_day(&today)?) {
        cabinet::Keeps::Unknown => CabinetKeeps { last_day: None, over: false },
        cabinet::Keeps::Until(day) => CabinetKeeps { last_day: Some(day.to_string()), over: false },
        cabinet::Keeps::Over(day) => CabinetKeeps { last_day: Some(day.to_string()), over: true },
    })
}

/// Nur das Wort allein: „Pflaster gegen Blasen“ ist keins mehr.
#[flutter_rust_bridge::frb(sync)]
pub fn cabinet_basic(name: String) -> Option<CabinetBasic> {
    cabinet::basic_of(&name).map(basic_out)
}

#[flutter_rust_bridge::frb(sync)]
pub fn cabinet_word(basic: CabinetBasic) -> String {
    cabinet::shop_word(basic_in(basic)).into()
}

/// Was weder ins Monatsheft noch zu Claude darf; `names` auch von Gelöschtem und bei ausgeschaltetem Bereich.
#[flutter_rust_bridge::frb(sync)]
pub fn cabinet_hidden(names: Vec<String>) -> Vec<String> {
    cabinet::hidden_names(&names)
}

/// Je `id` gilt beim Einspielen der neuere Stand, bei Gleichstand das Handy.
#[flutter_rust_bridge::frb(sync)]
pub fn cabinet_merge(phone: Vec<CabinetStamp>, saved: Vec<CabinetStamp>) -> Vec<CabinetPick> {
    cabinet::merge(&stamps_in(phone), &stamps_in(saved))
        .into_iter()
        .map(|(id, side)| CabinetPick { id, saved: side == cabinet::Side::Saved })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(id: &str, name: &str, kind: CabinetKind, expires: Option<&str>) -> CabinetItem {
        CabinetItem { id: id.into(), name: name.into(), kind, expires: expires.map(Into::into), missing: false }
    }

    #[test]
    fn abgelaufenes_meldet_sich_und_gibt_dann_ruhe() {
        let items = || {
            vec![
                item("a", "Beispielin", CabinetKind::Remedy, Some("2026-11")),
                item("b", "Pflaster", CabinetKind::Supply, None),
            ]
        };
        let today = || "2026-12-31".to_string();
        let shelf = cabinet_shelf(items(), today()).unwrap();
        assert_eq!((shelf.over, shelf.supplies), (vec!["a".into()], vec!["b".into()]));
        assert_eq!(shelf.open.len(), 11);
        assert!(cabinet_speaks_up(items(), today(), None).unwrap());
        let quiet = cabinet_quiet_until(today()).unwrap();
        assert_eq!(quiet, "2027-03-31");
        assert!(!cabinet_speaks_up(items(), today(), Some(quiet)).unwrap());
        assert!(cabinet_shelf(vec![], "gestern".into()).is_err());
    }

    #[test]
    fn monat_wort_und_sperre() {
        let keeps = cabinet_keeps(Some("2027-02".into()), "2027-02-28".into()).unwrap();
        assert_eq!((keeps.last_day.as_deref(), keeps.over), (Some("2027-02-28"), false));
        for basic in cabinet_shelf(vec![], "2026-12-31".into()).unwrap().open {
            assert_eq!(cabinet_basic(cabinet_word(basic)), Some(basic));
        }
        assert_eq!(cabinet_hidden(vec!["Pflaster".into(), "Beispielin".into()]), ["Beispielin"]);
        let stamp = |changed_ms| vec![CabinetStamp { id: "a".into(), changed_ms }];
        assert!(cabinet_merge(stamp(1), stamp(2))[0].saved);
        assert!(!cabinet_merge(stamp(2), stamp(2))[0].saved);
    }
}
