use std::collections::HashMap;

use chrono::{Datelike, Days, NaiveDate};

const MAX_SHOWN: usize = 5;
const FEW_DAYS: u64 = 3;
const LEARN_DAYS: i64 = 200;
const LEAST_WAIT: u16 = 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlantAct {
    Watered,
    Moist,
    Trouble,
    Photo,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LastWatered {
    Today,
    FewDays,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlantFact {
    pub id: String,
    pub summer_days: u16,
    pub winter_days: u16,
    pub added: NaiveDate,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlantEvent {
    pub plant_id: String,
    pub day: NaiveDate,
    pub what: PlantAct,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Look {
    pub plant_id: String,
    pub on: NaiveDate,
    pub every: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ToFeel {
    pub shown: Vec<String>,
    pub more: u32,
}

pub fn first_watered(when: LastWatered, today: NaiveDate) -> Option<NaiveDate> {
    match when {
        LastWatered::Today => Some(today),
        LastWatered::FewDays => today.checked_sub_days(Days::new(FEW_DAYS)),
        LastWatered::Unknown => None,
    }
}

fn is_winter(day: NaiveDate) -> bool {
    matches!(day.month(), 11 | 12 | 1 | 2)
}

fn same_season(a: NaiveDate, b: NaiveDate) -> bool {
    let start_year = |day: NaiveDate| day.year() - i32::from(day.month() <= 2);
    is_winter(a) == is_winter(b) && start_year(a) == start_year(b)
}

fn plus(day: NaiveDate, days: u16) -> NaiveDate {
    day.checked_add_days(Days::new(days.into())).unwrap_or(NaiveDate::MAX)
}

fn learned(watered: &[NaiveDate], base: u16) -> Option<u16> {
    let last = *watered.last()?;
    let mut gaps: Vec<u16> = watered
        .windows(2)
        .rev()
        .take_while(|gap| (last - gap[0]).num_days() < LEARN_DAYS)
        .filter(|gap| same_season(gap[0], gap[1]) && is_winter(gap[1]) == is_winter(last))
        .take(3)
        .map(|gap| (gap[1] - gap[0]).num_days() as u16)
        .collect();
    gaps.sort_unstable();
    let [_, middle, _] = gaps[..] else { return None };
    Some(middle.clamp(base.div_ceil(2), base.saturating_mul(2)))
}

fn look<'a>(plant: &PlantFact, log: impl Iterator<Item = &'a PlantEvent>, today: NaiveDate) -> Look {
    let mut watered = Vec::new();
    let mut moist = None;
    for e in log.filter(|e| e.day <= today) {
        match e.what {
            PlantAct::Watered => watered.push(e.day),
            PlantAct::Moist => moist = moist.max(Some(e.day)),
            PlantAct::Trouble | PlantAct::Photo => {}
        }
    }
    watered.sort_unstable();
    watered.dedup();

    let last = watered.last().copied();
    let base = if is_winter(last.unwrap_or(plant.added)) { plant.winter_days } else { plant.summer_days }.max(1);
    let every = learned(&watered, base).unwrap_or(base);
    let dry = last.map_or(plant.added, |day| plus(day, every));
    let on = moist.map_or(dry, |day| dry.max(plus(day, (every / 4).max(LEAST_WAIT))));
    Look { plant_id: plant.id.clone(), on, every }
}

pub fn next_look(plant: &PlantFact, log: &[PlantEvent], today: NaiveDate) -> Look {
    look(plant, log.iter().filter(|e| e.plant_id == plant.id), today)
}

pub fn to_feel(plants: &[PlantFact], log: &[PlantEvent], today: NaiveDate) -> ToFeel {
    let mut by_plant: HashMap<&str, Vec<&PlantEvent>> = HashMap::new();
    for e in log {
        by_plant.entry(&e.plant_id).or_default().push(e);
    }
    let mut dry: Vec<Look> = plants
        .iter()
        .map(|p| look(p, by_plant.get(p.id.as_str()).into_iter().flatten().copied(), today))
        .filter(|l| l.on <= today)
        .collect();
    dry.sort_by(|a, b| (a.on, &a.plant_id).cmp(&(b.on, &b.plant_id)));
    let more = dry.len().saturating_sub(MAX_SHOWN) as u32;
    ToFeel { shown: dry.into_iter().take(MAX_SHOWN).map(|l| l.plant_id).collect(), more }
}

#[cfg(test)]
mod tests {
    use std::collections::{BTreeMap, HashSet};
    use std::fs;
    use std::path::Path;
    use std::time::{Duration, Instant};

    use chrono::NaiveTime;
    use chrono_tz::Tz;
    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::local_day;
    use crate::motivation::tests::{day, local};

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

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
        NextLook(LookArgs),
        ToFeel(FeelArgs),
        FirstWatered(FirstArgs),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct LookArgs {
        today: String,
        plant: (String, u16, u16, String),
        log: Vec<(String, String, String)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct FeelArgs {
        today: String,
        plants: Vec<(String, u16, u16, String)>,
        log: Vec<(String, String, String)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct FirstArgs {
        when: String,
        today: String,
    }

    fn fact((id, summer_days, winter_days, added): &(String, u16, u16, String)) -> PlantFact {
        PlantFact { id: id.clone(), summer_days: *summer_days, winter_days: *winter_days, added: day(added) }
    }

    fn event(plant_id: &str, on: NaiveDate, what: PlantAct) -> PlantEvent {
        PlantEvent { plant_id: plant_id.into(), day: on, what }
    }

    fn events(rows: &[(String, String, String)]) -> Vec<PlantEvent> {
        rows.iter()
            .map(|(id, on, what)| {
                let what = match what.as_str() {
                    "watered" => PlantAct::Watered,
                    "moist" => PlantAct::Moist,
                    "trouble" => PlantAct::Trouble,
                    "photo" => PlantAct::Photo,
                    other => panic!("unbekannter Eintrag {other}"),
                };
                event(id, day(on), what)
            })
            .collect()
    }

    fn monstera() -> PlantFact {
        PlantFact { id: "monstera".into(), summer_days: 7, winter_days: 14, added: day("2026-09-01") }
    }

    fn watered(days: &[&str]) -> Vec<PlantEvent> {
        days.iter().map(|d| event("monstera", day(d), PlantAct::Watered)).collect()
    }

    fn run(call: Call) -> Value {
        match call {
            Call::NextLook(a) => {
                let look = next_look(&fact(&a.plant), &events(&a.log), day(&a.today));
                assert_eq!(look.plant_id, a.plant.0);
                json!({ "on": look.on.to_string(), "every": look.every })
            }
            Call::ToFeel(a) => {
                let plants: Vec<PlantFact> = a.plants.iter().map(fact).collect();
                let feel = to_feel(&plants, &events(&a.log), day(&a.today));
                json!({ "shown": feel.shown, "more": feel.more })
            }
            Call::FirstWatered(a) => {
                let when = match a.when.as_str() {
                    "today" => LastWatered::Today,
                    "few_days" => LastWatered::FewDays,
                    "unknown" => LastWatered::Unknown,
                    other => panic!("unbekannte Antwort {other}"),
                };
                first_watered(when, day(&a.today)).map(|d| d.to_string()).into()
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/plants");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 44);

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

    #[test]
    fn ohne_neuen_eintrag_bleibt_der_tag_stehen() {
        // auch wenn die Gießtage nach und nach älter als 200 Tage werden
        let log = watered(&["2026-11-01", "2026-11-19", "2026-12-09", "2026-12-27"]);
        for today in day("2026-12-27").iter_days().take(500) {
            let look = next_look(&monstera(), &log, today);
            assert_eq!((look.on, look.every), (day("2027-01-14"), 18), "am {today}");
        }
    }

    #[test]
    fn liste_haengt_neue_hinten_an() {
        let plants: Vec<PlantFact> =
            ["d", "b", "a", "c"].map(|id| PlantFact { id: id.into(), ..monstera() }).to_vec();
        let log: Vec<PlantEvent> = [("d", "2026-12-20"), ("b", "2026-12-21"), ("a", "2026-12-22"), ("c", "2026-12-22")]
            .map(|(id, on)| event(id, day(on), PlantAct::Watered))
            .to_vec();
        let mut before = Vec::new();
        for today in day("2026-12-30").iter_days().take(30) {
            let ToFeel { shown, more } = to_feel(&plants, &log, today);
            assert!(shown.starts_with(&before), "am {today}: {before:?}, dann {shown:?}");
            assert_eq!(more, 0);
            before = shown;
        }
        assert_eq!(before, ["d", "b", "a", "c"]);

        let (plants, log): (Vec<_>, Vec<_>) = (plants.into_iter().rev().collect(), log.into_iter().rev().collect());
        assert_eq!(to_feel(&plants, &log, day("2027-01-28")).shown, before);
    }

    #[test]
    fn liste_und_einzelne_pflanze_sind_sich_einig() {
        let plants = [monstera(), PlantFact { id: "efeu".into(), summer_days: 5, winter_days: 8, ..monstera() }];
        let mut log = watered(&["2026-10-20", "2026-11-02", "2026-11-15"]);
        log.push(event("efeu", day("2026-11-10"), PlantAct::Watered));
        log.push(event("efeu", day("2026-11-18"), PlantAct::Moist));
        for today in day("2026-10-15").iter_days().take(60) {
            let shown = to_feel(&plants, &log, today).shown;
            for plant in &plants {
                let on = next_look(plant, &log, today).on;
                assert_eq!(shown.contains(&plant.id), on <= today, "{} am {today}", plant.id);
            }
        }
    }

    #[test]
    fn tagesgrenze_um_vier() {
        let four = NaiveTime::from_hms_opt(4, 0, 0).unwrap();
        let app_day = |at| local_day(local(BERLIN, at), BERLIN, four);
        // nachts um halb vier gegossen zählt noch zum 10.12.
        let log = [event("monstera", app_day("2026-12-11T03:30"), PlantAct::Watered)];
        let shown = |at| to_feel(&[monstera()], &log, app_day(at)).shown.len();
        assert_eq!(shown("2026-12-24T03:59"), 0);
        assert_eq!(shown("2026-12-24T04:00"), 1);
    }

    #[test]
    fn zeitumstellung_verschiebt_keinen_tag() {
        let four = NaiveTime::from_hms_opt(4, 0, 0).unwrap();
        let app_day = |at| local_day(local(BERLIN, at), BERLIN, four);
        for (at, before, from) in [
            ("2026-10-24T23:30", "2026-10-31T03:59", "2026-10-31T04:00"),
            ("2027-03-27T23:30", "2027-04-03T03:59", "2027-04-03T04:00"),
        ] {
            let log = [event("monstera", app_day(at), PlantAct::Watered)];
            assert!(to_feel(&[monstera()], &log, app_day(before)).shown.is_empty(), "{before}");
            assert_eq!(to_feel(&[monstera()], &log, app_day(from)).shown, ["monstera"], "{from}");
        }
    }

    #[test]
    fn unsinnige_werte_ohne_absturz() {
        let edges = [NaiveDate::MIN, day("2026-12-22"), NaiveDate::MAX];
        for days in [0, 1, u16::MAX] {
            for added in edges {
                let plant = PlantFact { id: String::new(), summer_days: days, winter_days: days, added };
                for today in edges {
                    for what in [PlantAct::Watered, PlantAct::Moist] {
                        let log: Vec<PlantEvent> = edges.iter().map(|d| event("", *d, what)).collect();
                        let look = next_look(&plant, &log, today);
                        assert!(look.every >= 1, "{days} Tage, angelegt {added}, heute {today}");
                        to_feel(std::slice::from_ref(&plant), &log, today);
                    }
                    first_watered(LastWatered::FewDays, today);
                }
            }
        }
        let log: Vec<PlantEvent> = (0..4)
            .map(|n| event("monstera", NaiveDate::MAX - Days::new(3 * n), PlantAct::Watered))
            .collect();
        assert_eq!(next_look(&monstera(), &log, NaiveDate::MAX).on, NaiveDate::MAX);
    }

    #[test]
    fn viele_pflanzen_und_jahre_sind_schnell() {
        let plants: Vec<PlantFact> =
            (0..1000).map(|n| PlantFact { id: format!("p{n:04}"), ..monstera() }).collect();
        let log: Vec<PlantEvent> = plants
            .iter()
            .flat_map(|p| (0..200).map(|n| event(&p.id, day("2026-12-01") - Days::new(9 * n), PlantAct::Watered)))
            .collect();
        let start = Instant::now();
        let ToFeel { shown, more } = to_feel(&plants, &log, day("2026-12-22"));
        assert!(start.elapsed() < Duration::from_secs(5), "{:?}", start.elapsed());
        assert_eq!(shown, ["p0000", "p0001", "p0002", "p0003", "p0004"]);
        assert_eq!(more, 995);
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct SpeciesFile {
        arten: Vec<Species>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Species {
        name: String,
        botanisch: String,
        sommer: u16,
        winter: u16,
        licht: String,
        toxic: BTreeMap<String, String>,
    }

    fn species() -> Vec<Species> {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../app/assets/plants/de.json");
        serde_json::from_str::<SpeciesFile>(&fs::read_to_string(path).unwrap()).unwrap().arten
    }

    #[test]
    fn artenliste_passt_zu_den_regeln() {
        let all = species();
        assert!(!all.is_empty());
        let mut fails = Vec::new();
        let mut names = HashSet::new();
        for s in &all {
            let mut check = |ok: bool, what: String| {
                if !ok {
                    fails.push(format!("{}: {what}", s.name));
                }
            };
            check(names.insert(s.name.to_lowercase()), "steht doppelt da".into());
            for text in [&s.name, &s.botanisch, &s.licht] {
                check(!text.is_empty() && text.trim() == text, format!("Text „{text}“"));
            }
            check((1..=60).contains(&s.sommer), format!("Sommer {}", s.sommer));
            check((1..=60).contains(&s.winter), format!("Winter {}", s.winter));
            check(s.winter >= s.sommer, format!("im Winter öfter als im Sommer, {} / {}", s.sommer, s.winter));
            check(s.toxic.keys().eq(["cat", "dog", "human"]), format!("Giftigkeit für {:?}", s.toxic.keys()));
            for level in s.toxic.values() {
                check(["yes", "no", "unknown"].contains(&level.as_str()), format!("Giftigkeit „{level}“"));
            }

            let plant = PlantFact {
                id: "monstera".into(),
                summer_days: s.sommer,
                winter_days: s.winter,
                added: day("2026-01-01"),
            };
            for (on, base) in [(day("2026-07-01"), s.sommer), (day("2026-12-10"), s.winter)] {
                let mut log = vec![event("monstera", on, PlantAct::Watered)];
                let look = next_look(&plant, &log, on);
                let fresh = (on + Days::new(base.into()), base);
                check((look.on, look.every) == fresh, format!("nach dem Gießen {look:?}"));

                log.push(event("monstera", look.on, PlantAct::Moist));
                let felt = next_look(&plant, &log, look.on);
                check(felt.on >= look.on + Days::new(2), format!("nach „Noch feucht“ {felt:?}"));

                let daily: Vec<PlantEvent> =
                    (0..4).map(|n| event("monstera", on + Days::new(n), PlantAct::Watered)).collect();
                let learned = next_look(&plant, &daily, on + Days::new(3)).every;
                check(2 * learned >= base && learned <= base, format!("täglich gegossen, alle {learned} Tage"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn giftigkeit_hat_einen_beleg() {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../app/assets/plants/HERKUNFT.md");
        let sources = fs::read_to_string(path).unwrap();
        let mut fails = Vec::new();
        for s in species() {
            let start = format!("| {} |", s.name);
            let Some(row) = sources.lines().find(|l| l.starts_with(&start)) else {
                fails.push(format!("{}: fehlt in HERKUNFT.md", s.name));
                continue;
            };
            let cells: Vec<&str> = row.split('|').map(str::trim).collect();
            for (who, cell) in ["cat", "dog", "human"].iter().zip(&cells[3..]) {
                let backed = match s.toxic[*who].as_str() {
                    "yes" => cell.starts_with("giftig: [") && cell.contains("](https://"),
                    "no" => cell.starts_with("nicht giftig: [") && cell.contains("](https://"),
                    _ => *cell == "unknown: kein Beleg",
                };
                if !backed {
                    fails.push(format!("{} {who} ist {}, belegt ist „{cell}“", s.name, s.toxic[*who]));
                }
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }
}
