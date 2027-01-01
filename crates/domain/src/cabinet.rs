use std::cmp::Reverse;
use std::collections::BTreeMap;

use chrono::{Days, Months, NaiveDate};

use crate::food::name_key;

const QUIET: Days = Days::new(90);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Remedy,
    Supply,
}

/// Die festen Wörter aus der Checkliste der ABDA, nie ein Mittel.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Basic {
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

pub(crate) const BASICS: [Basic; 12] = [
    Basic::Plaster,
    Basic::Thermometer,
    Basic::GauzeBandage,
    Basic::ElasticBandage,
    Basic::DressingPack,
    Basic::TriangularBandage,
    Basic::ColdPack,
    Basic::Scissors,
    Basic::Tweezers,
    Basic::SafetyPins,
    Basic::Gloves,
    Basic::Disinfectant,
];

pub fn shop_word(basic: Basic) -> &'static str {
    match basic {
        Basic::Plaster => "Pflaster",
        Basic::Thermometer => "Fieberthermometer",
        Basic::GauzeBandage => "Mullbinden",
        Basic::ElasticBandage => "Elastische Binde",
        Basic::DressingPack => "Verbandpäckchen",
        Basic::TriangularBandage => "Dreiecktuch",
        Basic::ColdPack => "Kühlkompresse",
        Basic::Scissors => "Schere",
        Basic::Tweezers => "Pinzette",
        Basic::SafetyPins => "Sicherheitsnadeln",
        Basic::Gloves => "Einmalhandschuhe",
        Basic::Disinfectant => "Desinfektionsmittel",
    }
}

/// Nur das Wort allein: „Pflaster gegen Blasen“ ist keins mehr.
pub fn basic_of(name: &str) -> Option<Basic> {
    let key = name_key(name);
    BASICS.into_iter().find(|b| name_key(shop_word(*b)) == key)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    pub id: String,
    pub name: String,
    pub kind: Kind,
    /// `JJJJ-MM`
    pub expires: Option<String>,
    pub missing: bool,
}

/// Mit dem letzten Tag des Monats.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Keeps {
    Unknown,
    Until(NaiveDate),
    Over(NaiveDate),
}

pub fn last_day(month: &str) -> Option<NaiveDate> {
    // chrono nähme auch „2027-3“ und „+027-03“
    let strict = month.len() == 7 && month.bytes().enumerate().all(|(at, b)| at == 4 || b.is_ascii_digit());
    if !strict {
        return None;
    }
    let first = NaiveDate::parse_from_str(&format!("{month}-01"), "%Y-%m-%d").ok()?;
    first.checked_add_months(Months::new(1))?.pred_opt()
}

pub fn keeps(expires: Option<&str>, today: NaiveDate) -> Keeps {
    match expires.and_then(last_day) {
        None => Keeps::Unknown,
        Some(last) if today > last => Keeps::Over(last),
        Some(last) => Keeps::Until(last),
    }
}

/// Je Karte die `id`s in der Reihenfolge der Seite.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Shelf {
    pub over: Vec<String>,
    pub remedies: Vec<String>,
    pub supplies: Vec<String>,
    pub missing: Vec<String>,
    /// noch nicht eingetragen
    pub open: Vec<Basic>,
}

pub fn shelf(items: &[Item], today: NaiveDate) -> Shelf {
    let mut sorted: Vec<&Item> = items.iter().collect();
    sorted.sort_by_cached_key(|i| {
        let last = i.expires.as_deref().and_then(last_day);
        (name_key(&i.name), last.is_none(), last, i.id.clone())
    });

    let mut shelf = Shelf::default();
    for item in sorted {
        let card = match item.kind {
            Kind::Supply if item.missing => &mut shelf.missing,
            _ if matches!(keeps(item.expires.as_deref(), today), Keeps::Over(_)) => &mut shelf.over,
            Kind::Remedy => &mut shelf.remedies,
            Kind::Supply => &mut shelf.supplies,
        };
        card.push(item.id.clone());
    }
    let known: Vec<Basic> = items.iter().filter_map(|i| basic_of(&i.name)).collect();
    shelf.open = BASICS.into_iter().filter(|b| !known.contains(b)).collect();
    shelf
}

/// Ob „Heute“ die Zeile zeigt.
pub fn speaks_up(items: &[Item], today: NaiveDate, quiet_until: Option<NaiveDate>) -> bool {
    quiet_until.is_none_or(|until| until <= today) && !shelf(items, today).over.is_empty()
}

pub fn quiet_until(today: NaiveDate) -> NaiveDate {
    today + QUIET
}

/// Was weder ins Monatsheft noch zu Claude darf; `names` auch von Gelöschtem und bei ausgeschaltetem Bereich.
pub fn hidden_names(names: &[String]) -> Vec<String> {
    let mut hidden: BTreeMap<String, &String> = BTreeMap::new();
    for name in names.iter().filter(|n| basic_of(n).is_none()) {
        let key = name_key(name);
        if !key.is_empty() {
            hidden.entry(key).or_insert(name);
        }
    }
    hidden.into_values().cloned().collect()
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Stamp {
    pub id: String,
    pub changed_ms: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Side {
    Saved,
    Phone,
}

/// Beim Einspielen je ID die Seite mit dem neueren Stand, bei Gleichstand das Handy.
pub fn merge(phone: &[Stamp], saved: &[Stamp]) -> Vec<(String, Side)> {
    let mut all: Vec<(&Stamp, Side)> = saved.iter().map(|s| (s, Side::Saved)).collect();
    all.extend(phone.iter().map(|s| (s, Side::Phone)));
    all.sort_by_key(|(s, side)| (&s.id, Reverse((s.changed_ms, *side))));
    all.dedup_by_key(|(s, _)| &s.id);
    all.into_iter().map(|(s, side)| (s.id.clone(), side)).collect()
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::fridge::{SendName, food_only};
    use crate::motivation::tests::day;

    /// id, name, kind, expires, missing
    type ItemRow = (String, String, String, Option<String>, bool);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        Keeps { months: Vec<Option<String>>, today: String },
        Shelf { items: Vec<ItemRow>, today: String },
        SpeaksUp { items: Vec<ItemRow>, today: String, quiet_until: Vec<Option<String>> },
        QuietUntil { today: String },
        HiddenNames { names: Vec<String> },
        BasicOf { names: Vec<String> },
        Merge { phone: Vec<(String, i64)>, saved: Vec<(String, i64)> },
    }

    fn items(rows: &[ItemRow]) -> Vec<Item> {
        rows.iter()
            .map(|(id, name, kind, expires, missing)| Item {
                id: id.clone(),
                name: name.clone(),
                kind: match kind.as_str() {
                    "mittel" => Kind::Remedy,
                    "verband" => Kind::Supply,
                    _ => panic!("{kind}"),
                },
                expires: expires.clone(),
                missing: *missing,
            })
            .collect()
    }

    fn stamps(rows: Vec<(String, i64)>) -> Vec<Stamp> {
        rows.into_iter().map(|(id, changed_ms)| Stamp { id, changed_ms }).collect()
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Keeps { months, today } => months
                .iter()
                .map(|month| match keeps(month.as_deref(), day(&today)) {
                    Keeps::Unknown => json!("unbekannt"),
                    Keeps::Until(last) => json!(["bis", last.to_string()]),
                    Keeps::Over(last) => json!(["vorbei", last.to_string()]),
                })
                .collect(),
            Call::Shelf { items: rows, today } => {
                let Shelf { over, remedies, supplies, missing, open } = shelf(&items(&rows), day(&today));
                let open = open.len();
                json!({ "over": over, "remedies": remedies, "supplies": supplies, "missing": missing, "open": open })
            }
            Call::SpeaksUp { items: rows, today, quiet_until } => quiet_until
                .iter()
                .map(|until| speaks_up(&items(&rows), day(&today), until.as_deref().map(day)))
                .collect(),
            Call::QuietUntil { today } => json!(quiet_until(day(&today)).to_string()),
            Call::HiddenNames { names } => json!(hidden_names(&names)),
            Call::BasicOf { names } => names.iter().map(|n| basic_of(n).map(shop_word)).collect(),
            Call::Merge { phone, saved } => merge(&stamps(phone), &stamps(saved))
                .into_iter()
                .map(|(id, side)| json!([id, if side == Side::Phone { "handy" } else { "sicherung" }]))
                .collect(),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/cabinet");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 27);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    fn mixed() -> Vec<Item> {
        let months = [None, Some("2026-11"), Some("2027-06"), Some("kaputt")];
        let names = ["Ibuprofen", "pflaster", "Schere", ""];
        let mut all = Vec::new();
        for (m, month) in months.into_iter().enumerate() {
            for (n, name) in names.into_iter().enumerate() {
                for kind in [Kind::Remedy, Kind::Supply] {
                    for missing in [false, true] {
                        let id = format!("{m}{n}{kind:?}{missing}");
                        all.push(Item { id, name: name.into(), kind, expires: month.map(Into::into), missing });
                    }
                }
            }
        }
        all
    }

    #[test]
    fn jede_zeile_steht_auf_genau_einer_karte() {
        let all = mixed();
        let shelf = shelf(&all, day("2027-01-10"));
        let mut shown = [shelf.over, shelf.remedies, shelf.supplies, shelf.missing].concat();
        shown.sort();
        let mut ids: Vec<_> = all.into_iter().map(|i| i.id).collect();
        ids.sort();
        assert_eq!(shown, ids);
    }

    #[test]
    fn die_reihenfolge_der_eingabe_aendert_nichts() {
        let mut all = mixed();
        let names = |all: &[Item]| hidden_names(&all.iter().map(|i| i.name.clone()).collect::<Vec<_>>());
        let today = day("2027-01-10");
        let (before, hidden) = (shelf(&all, today), names(&all));
        for _ in 0..all.len() {
            all.rotate_left(5);
            assert_eq!(shelf(&all, today), before);
            assert_eq!(names(&all), hidden);
        }
        all.reverse();
        assert_eq!(shelf(&all, today), before);
    }

    /// Absicht: Nur diese Wörter dürfen auf die Einkaufsliste, und auch von dort nie zu Claude.
    #[test]
    fn kein_festes_wort_geht_zu_claude() {
        let send = |basic: Basic| SendName {
            name: shop_word(basic).into(),
            aisle: None,
            household: false,
            seen: false,
            facts: false,
        };
        let words = BASICS.map(send);
        assert_eq!(food_only(&words, &[], &[]).send, Vec::<String>::new());
        for basic in BASICS {
            assert_eq!(basic_of(shop_word(basic)), Some(basic));
        }
    }

    /// Ein Eintrag mit verkehrter Art gibt seinen Namen trotzdem nicht her.
    #[test]
    fn verborgenes_bleibt_vor_claude_verborgen() {
        let hidden = hidden_names(&["Quastenflosser".into(), "Pflaster".into()]);
        let names =
            [SendName { name: "Quastenflosser".into(), aisle: None, household: false, seen: false, facts: true }];
        assert_eq!(food_only(&names, &[], &[]).send, ["Quastenflosser"]);
        assert_eq!(food_only(&names, &[], &hidden).kept, ["Quastenflosser"]);
    }
}
