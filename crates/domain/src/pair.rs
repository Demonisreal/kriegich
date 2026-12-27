use std::collections::HashSet;

use chrono::NaiveDate;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::food::{Unit, name_key};
use crate::share_text::{MAX_NAME, is_blank, plain};

pub const MAX_ROWS: usize = 300;
pub const MAX_TRIES: u32 = 3;
pub const LEAST_TARGET: u16 = 2;
pub const MOST_TARGET: u16 = 200;
pub const LEAST_AMOUNT: f32 = 0.01;
pub const MOST_AMOUNT: f32 = 1_000_000.0;
pub const TABLE: &str = "pair";

const FORMAT: u64 = 1;
const KINDS: [&str; 4] = ["item", "task", "goal", "step"];
const ORDER_TITLE: &str = "rezept holen";

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Shared {
    Item(Item),
    Task(Task),
    Goal(Goal),
    Step(Step),
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Item {
    pub name: String,
    pub amount: Option<f32>,
    pub unit: Option<Unit>,
    pub done: bool,
    pub household: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Task {
    pub title: String,
    pub minutes: Option<u16>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Goal {
    pub name: String,
    pub target: u16,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Step {
    pub goal: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Unread {
    Newer,
    Broken,
}

fn short(name: &str) -> Option<String> {
    let name: String = plain(name).chars().take(MAX_NAME).collect();
    let name = name.trim_end();
    (!is_blank(name)).then(|| name.to_owned())
}

fn is_short(name: &str) -> bool {
    short(name).as_deref() == Some(name)
}

impl Item {
    pub fn new(name: &str, amount: Option<f32>, unit: Option<Unit>, done: bool, household: bool) -> Option<Self> {
        let (amount, unit) = match amount.filter(|a| a.is_finite() && *a > 0.0) {
            Some(amount) => (Some(amount.clamp(LEAST_AMOUNT, MOST_AMOUNT)), Some(unit.unwrap_or(Unit::Piece))),
            None if household => (Some(1.0), Some(Unit::Pack)),
            None => (None, None),
        };
        Some(Self { name: short(name)?, amount, unit, done, household })
    }

    fn quantity(&self) -> Option<(f32, Unit)> {
        self.amount.zip(self.unit)
    }

    fn same_thing(&self, other: &Self) -> bool {
        name_key(&self.name) == name_key(&other.name) && self.unit == other.unit
    }
}

impl Task {
    pub fn new(title: &str, minutes: Option<u16>) -> Option<Self> {
        Some(Self { title: short(title)?, minutes })
    }
}

impl Goal {
    pub fn new(name: &str, target: u16) -> Option<Self> {
        let name = short(name)?;
        (LEAST_TARGET..=MOST_TARGET).contains(&target).then_some(Self { name, target })
    }
}

impl Shared {
    fn fits(&self) -> bool {
        match self {
            Self::Item(item) => {
                let measured = item.amount.is_none_or(|a| (LEAST_AMOUNT..=MOST_AMOUNT).contains(&a));
                is_short(&item.name) && measured && item.amount.is_some() == item.unit.is_some()
            }
            Self::Task(task) => is_short(&task.title),
            Self::Goal(goal) => is_short(&goal.name) && (LEAST_TARGET..=MOST_TARGET).contains(&goal.target),
            Self::Step(step) => is_short(&step.goal),
        }
    }

    fn outlives_deletion(&self) -> bool {
        match self {
            Self::Item(item) => !item.done,
            Self::Goal(_) => true,
            Self::Task(_) | Self::Step(_) => false,
        }
    }
}

pub fn write(shared: &Shared) -> String {
    #[derive(Serialize)]
    struct Body<'s> {
        v: u64,
        #[serde(flatten)]
        shared: &'s Shared,
    }
    serde_json::to_string(&Body { v: FORMAT, shared }).expect("nur Texte, Zahlen und feste Schlüssel")
}

pub fn read(body: &str) -> Result<Shared, Unread> {
    let mut fields: Map<String, Value> = serde_json::from_str(body).map_err(|_| Unread::Broken)?;
    match fields.remove("v").as_ref().and_then(Value::as_u64) {
        Some(FORMAT) => {}
        Some(v) if v > FORMAT => return Err(Unread::Newer),
        _ => return Err(Unread::Broken),
    }
    let kind = fields.get("kind").and_then(Value::as_str).ok_or(Unread::Broken)?;
    if !KINDS.contains(&kind) {
        return Err(Unread::Newer);
    }
    let shared: Shared = serde_json::from_value(Value::Object(fields.clone())).map_err(|_| Unread::Broken)?;
    let known = json!(shared);
    if fields.keys().any(|field| known.get(field).is_none()) {
        return Err(Unread::Newer);
    }
    if shared.fits() { Ok(shared) } else { Err(Unread::Broken) }
}

pub fn id_parts(item: &Item) -> [String; 2] {
    let unit = item.unit.map_or(json!(""), |unit| json!(unit));
    [name_key(&item.name), unit.as_str().expect("eine Einheit ist ein Wort").to_owned()]
}

pub fn sealed_id(id: &str, version: u64) -> String {
    format!("{id}:{version}")
}

fn field<T: PartialEq>(base: Option<T>, mine: T, theirs: T, clash: impl FnOnce(T, T) -> T) -> T {
    if mine == theirs || base.as_ref() == Some(&theirs) {
        mine
    } else if base.as_ref() == Some(&mine) {
        theirs
    } else {
        clash(mine, theirs)
    }
}

fn both(base: Option<&Shared>, mine: &Shared, theirs: &Shared) -> Shared {
    match (mine, theirs) {
        (Shared::Item(mine), Shared::Item(theirs)) => {
            let base = match base {
                Some(Shared::Item(base)) => Some(base),
                _ => None,
            };
            let quantity = field(base.map(Item::quantity), mine.quantity(), theirs.quantity(), |m, t| match (m, t) {
                (Some((a, unit)), Some((b, other))) if unit == other => Some((a.max(b), unit)),
                _ => t,
            });
            Shared::Item(Item {
                name: field(base.map(|b| &b.name), &mine.name, &theirs.name, Ord::min).clone(),
                amount: quantity.map(|(amount, _)| amount),
                unit: quantity.map(|(_, unit)| unit),
                done: field(base.map(|b| b.done), mine.done, theirs.done, |m, t| m && t),
                household: field(base.map(|b| b.household), mine.household, theirs.household, |m, t| m || t),
            })
        }
        (Shared::Task(mine), Shared::Task(theirs)) => {
            let base = match base {
                Some(Shared::Task(base)) => Some(base),
                _ => None,
            };
            Shared::Task(Task {
                title: field(base.map(|b| &b.title), &mine.title, &theirs.title, Ord::min).clone(),
                minutes: field(base.map(|b| b.minutes), mine.minutes, theirs.minutes, Ord::max),
            })
        }
        (Shared::Goal(mine), Shared::Goal(theirs)) => {
            let base = match base {
                Some(Shared::Goal(base)) => Some(base),
                _ => None,
            };
            Shared::Goal(Goal {
                name: field(base.map(|b| &b.name), &mine.name, &theirs.name, Ord::min).clone(),
                target: field(base.map(|b| b.target), mine.target, theirs.target, Ord::max),
            })
        }
        _ => mine.clone(),
    }
}

pub fn merge(base: Option<&Shared>, mine: Option<&Shared>, theirs: Option<&Shared>) -> Option<Shared> {
    if mine == base {
        return theirs.cloned();
    }
    if theirs == base {
        return mine.cloned();
    }
    match (mine, theirs) {
        (Some(mine), Some(theirs)) => Some(both(base, mine, theirs)),
        (Some(left), None) | (None, Some(left)) => left.outlives_deletion().then(|| left.clone()),
        (None, None) => None,
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Arrival {
    Link(String),
    New,
    Later,
    Skip,
}

pub fn arrive(theirs: &Item, open: &[(String, Item)], shared: usize) -> Arrival {
    if theirs.done {
        return Arrival::Skip;
    }
    if shared >= MAX_ROWS {
        return Arrival::Later;
    }
    let own = open.iter().find(|(_, own)| own.same_thing(theirs) && own.amount <= theirs.amount);
    own.map_or(Arrival::New, |(id, _)| Arrival::Link(id.clone()))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TheirTick {
    Buy,
    Enough,
    Nothing,
}

pub fn their_tick(same_home: bool, back_soon: bool) -> TheirTick {
    match (same_home, back_soon) {
        (true, _) => TheirTick::Buy,
        (false, true) => TheirTick::Enough,
        (false, false) => TheirTick::Nothing,
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Buy {
    pub id: String,
    pub day: NaiveDate,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reopen {
    SameRow,
    Unbuy,
    NewRow,
}

pub fn reopen(buys: &[Buy], their_buy: Option<&str>, today: NaiveDate) -> Reopen {
    if buys.is_empty() {
        Reopen::SameRow
    } else if buys.iter().all(|buy| Some(buy.id.as_str()) == their_buy && buy.day == today) {
        Reopen::Unbuy
    } else {
        Reopen::NewRow
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OwnTask {
    pub title: String,
    pub once: bool,
    pub homework: bool,
    pub body: bool,
}

pub fn may_share(task: &OwnTask) -> bool {
    task.once && !task.homework && !task.body && !name_key(&plain(&task.title)).starts_with(ORDER_TITLE)
}

pub fn steps_done(goal: &str, steps: &[(String, Step)]) -> u32 {
    let ids: HashSet<&str> = steps.iter().filter(|(_, step)| step.goal == goal).map(|(id, _)| id.as_str()).collect();
    ids.len() as u32
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use super::*;

    fn item(amount: f32, done: bool) -> Shared {
        Shared::Item(Item::new("Milch", Some(amount * 1000.0), Some(Unit::Ml), done, false).unwrap())
    }

    fn unmeasured(name: &str, done: bool) -> Item {
        Item::new(name, None, None, done, false).unwrap()
    }

    fn task(title: &str, minutes: u16) -> Shared {
        Shared::Task(Task::new(title, Some(minutes)).unwrap())
    }

    fn goal(target: u16) -> Shared {
        Shared::Goal(Goal::new("Draußen", target).unwrap())
    }

    #[track_caller]
    fn meets(base: Option<Shared>, one: Option<Shared>, other: Option<Shared>, end: Option<Shared>) {
        assert_eq!(merge(base.as_ref(), one.as_ref(), other.as_ref()), end);
        assert_eq!(merge(base.as_ref(), other.as_ref(), one.as_ref()), end, "andersherum");
    }

    #[test]
    fn nur_einer_hat_geaendert() {
        meets(Some(item(1.0, false)), Some(item(1.0, false)), Some(item(0.5, false)), Some(item(0.5, false)));
        meets(Some(item(1.0, false)), Some(item(1.0, false)), Some(item(1.0, true)), Some(item(1.0, true)));
        meets(Some(item(1.0, false)), Some(item(1.0, false)), None, None);
        meets(None, None, Some(item(1.0, false)), Some(item(1.0, false)));
    }

    #[test]
    fn beide_die_menge_die_groessere_gilt() {
        meets(Some(item(1.0, false)), Some(item(2.0, false)), Some(item(3.0, false)), Some(item(3.0, false)));
        meets(Some(item(4.0, false)), Some(item(2.0, false)), Some(item(3.0, false)), Some(item(3.0, false)));
    }

    #[test]
    fn bei_verschiedenen_einheiten_gilt_der_server() {
        let base = item(1.0, false);
        let packs = Shared::Item(Item::new("Milch", Some(2.0), Some(Unit::Pack), false, false).unwrap());
        let any = Shared::Item(unmeasured("Milch", false));
        let litres = item(2.0, false);
        for (mine, theirs) in [(&litres, &packs), (&packs, &litres), (&packs, &any), (&any, &packs)] {
            assert_eq!(merge(Some(&base), Some(mine), Some(theirs)).as_ref(), Some(theirs));
        }
    }

    #[test]
    fn abhaken_und_menge_heisst_abgehakt() {
        meets(Some(item(1.0, false)), Some(item(1.0, true)), Some(item(2.0, false)), Some(item(2.0, true)));
    }

    #[test]
    fn loeschen_und_menge_bleibt_mit_der_neuen_menge() {
        meets(Some(item(1.0, false)), None, Some(item(2.0, false)), Some(item(2.0, false)));
    }

    #[test]
    fn loeschen_und_abhaken_ist_weg() {
        meets(Some(item(1.0, false)), None, Some(item(1.0, true)), None);
        meets(Some(item(1.0, false)), None, Some(item(2.0, true)), None);
    }

    #[test]
    fn beide_neu_ohne_gemeinsamen_stand() {
        meets(None, Some(item(1.0, false)), Some(item(2.0, false)), Some(item(2.0, false)));
        meets(None, Some(item(2.0, true)), Some(item(1.0, false)), Some(item(2.0, false)));
        meets(None, Some(item(1.0, true)), Some(item(1.0, true)), Some(item(1.0, true)));
        let (upper, lower) = (Shared::Item(unmeasured("Milch", false)), Shared::Item(unmeasured("milch ", false)));
        meets(None, Some(lower), Some(upper.clone()), Some(upper));
        let bags = |household| Item::new("Müllbeutel", Some(1.0), Some(Unit::Pack), false, household).map(Shared::Item);
        meets(None, bags(true), bags(false), bags(true));
        meets(bags(true), bags(true), bags(false), bags(false));
    }

    #[test]
    fn mittwoch_wieder_aufgeschrieben() {
        meets(Some(item(1.0, true)), Some(item(1.0, true)), Some(item(2.0, false)), Some(item(2.0, false)));
        meets(Some(item(1.0, true)), None, Some(item(1.0, false)), Some(item(1.0, false)));
    }

    #[test]
    fn aufgabe_behaelt_beide_haken_und_kommt_nicht_wieder() {
        meets(Some(task("Glas wegbringen", 10)), None, None, None);
        meets(Some(task("Glas wegbringen", 10)), None, Some(task("Altglas wegbringen", 10)), None);
        meets(
            Some(task("Glas", 10)),
            Some(task("Glas wegbringen", 10)),
            Some(task("Glas", 20)),
            Some(task("Glas wegbringen", 20)),
        );
    }

    #[test]
    fn ziel_und_schritt() {
        meets(Some(goal(20)), Some(goal(30)), Some(goal(25)), Some(goal(30)));
        meets(Some(goal(20)), None, Some(goal(25)), Some(goal(25)));
        let step = Shared::Step(Step { goal: "ziel".into() });
        meets(Some(step.clone()), None, Some(step.clone()), None);
        meets(None, None, Some(step.clone()), Some(step));
    }

    #[test]
    fn eine_andere_art_unter_derselben_id_gilt_nicht() {
        let (mine, theirs) = (item(2.0, false), goal(20));
        assert_eq!(merge(Some(&item(1.0, false)), Some(&mine), Some(&theirs)), Some(mine));
    }

    #[test]
    fn jede_mischung_ist_gleich_herum_und_andersherum_dieselbe() {
        let (litres, packs) = (Some(Unit::Ml), Some(Unit::Pack));
        let mut all = vec![None];
        for name in ["Milch", "milch"] {
            for (amount, unit) in [(None, None), (Some(1.0), litres), (Some(2.0), litres), (Some(1.0), packs)] {
                for (done, household) in [(false, false), (true, false), (false, true), (true, true)] {
                    all.push(Item::new(name, amount, unit, done, household).map(Shared::Item));
                }
            }
        }
        let unit = |shared: &Option<Shared>| match shared {
            Some(Shared::Item(item)) => item.unit,
            _ => None,
        };
        for base in &all {
            for mine in &all {
                for theirs in &all {
                    let end = merge(base.as_ref(), mine.as_ref(), theirs.as_ref());
                    // Danach ist `theirs` der gemeinsame Stand, ein zweiter Versuch ändert nichts mehr
                    assert_eq!(merge(theirs.as_ref(), end.as_ref(), theirs.as_ref()), end);
                    if mine.is_none() || theirs.is_none() || unit(mine) == unit(theirs) {
                        let turned = merge(base.as_ref(), theirs.as_ref(), mine.as_ref());
                        assert_eq!(end, turned, "{base:?} {mine:?} {theirs:?}");
                    }
                }
            }
        }
    }

    #[test]
    fn gleiches_wird_eins() {
        let parts = |name: &str, amount, unit, household| {
            id_parts(&Item::new(name, amount, unit, false, household).unwrap())
        };
        let litres = parts("Milch", Some(2000.0), Some(Unit::Ml), false);
        assert_eq!(litres, ["milch", "ml"]);
        assert_eq!(parts("milch ", Some(500.0), Some(Unit::Ml), false), litres);
        assert_eq!(parts("Milch", Some(1.0), Some(Unit::Pack), false), ["milch", "pack"]);
        assert_eq!(parts("Milch", None, None, false), ["milch", ""]);
        assert_eq!(parts("Müllbeutel", None, None, true), parts("Müllbeutel", Some(3.0), Some(Unit::Pack), false));
        // Die Wörter stecken in schon vergebenen IDs
        let words = [Unit::G, Unit::Ml, Unit::Piece, Unit::Tbsp, Unit::Tsp, Unit::Pinch, Unit::Pack]
            .map(|unit| parts("x", Some(1.0), Some(unit), false)[1].clone());
        assert_eq!(words, ["g", "ml", "piece", "tbsp", "tsp", "pinch", "pack"]);
    }

    #[test]
    fn eingang_verknuepft_statt_zu_verdoppeln() {
        let milk = |litres: f32| Item::new("Milch", Some(litres * 1000.0), Some(Unit::Ml), false, false).unwrap();
        let own = |item: Item| vec![("a".to_owned(), unmeasured("Brot", false)), ("b".to_owned(), item)];
        let link = Arrival::Link("b".into());
        assert_eq!(arrive(&milk(2.0), &own(milk(2.0)), 0), link);
        assert_eq!(arrive(&milk(2.0), &own(milk(1.0)), 0), link);
        assert_eq!(arrive(&milk(2.0), &own(milk(3.0)), 0), Arrival::New);
        assert_eq!(arrive(&milk(2.0), &own(unmeasured("Milch", false)), 0), Arrival::New);
        assert_eq!(arrive(&unmeasured("milch", false), &own(unmeasured("Milch", false)), 0), link);
        assert_eq!(arrive(&Item { done: true, ..milk(2.0) }, &own(milk(2.0)), 0), Arrival::Skip);
        assert_eq!(arrive(&milk(2.0), &[], MAX_ROWS - 1), Arrival::New);
    }

    #[test]
    fn was_nicht_mehr_passt_kommt_spaeter() {
        let own = [("a".to_owned(), unmeasured("Brot", false))];
        for full in [MAX_ROWS, MAX_ROWS + 1] {
            assert_eq!(arrive(&unmeasured("Milch", false), &own, full), Arrival::Later);
            assert_eq!(arrive(&unmeasured("Brot", false), &own, full), Arrival::Later);
            assert_eq!(arrive(&unmeasured("Milch", true), &own, full), Arrival::Skip);
        }
        assert_eq!(arrive(&unmeasured("Milch", false), &own, MAX_ROWS - 1), Arrival::New);
    }

    #[test]
    fn haken_vom_anderen() {
        assert_eq!([false, true].map(|back_soon| their_tick(true, back_soon)), [TheirTick::Buy; 2]);
        assert_eq!(their_tick(false, false), TheirTick::Nothing);
        assert_eq!(their_tick(false, true), TheirTick::Enough);
    }

    #[test]
    fn haken_zurueck_laut_fixtures() {
        #[derive(Deserialize)]
        struct Case {
            fall: String,
            buys: Vec<(String, String)>,
            their_buy: Option<String>,
            today: String,
            expect: String,
        }
        let day = |text: &str| text.parse::<NaiveDate>().unwrap();
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/pair_reopen");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 8);

        let mut fails = vec![];
        for path in &paths {
            let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap();
            let buys: Vec<_> = case.buys.into_iter().map(|(id, on)| Buy { id, day: day(&on) }).collect();
            let got = match reopen(&buys, case.their_buy.as_deref(), day(&case.today)) {
                Reopen::SameRow => "same_row",
                Reopen::Unbuy => "unbuy",
                Reopen::NewRow => "new_row",
            };
            if got != case.expect {
                fails.push(format!("{}: ist {got}, erwartet {}", case.fall, case.expect));
            }
        }
        assert!(fails.is_empty(), "{}", fails.join("\n"));
    }

    #[test]
    fn acht_und_drei_und_zwei_sind_dreizehn() {
        let taps = |who: &str, n: usize| (0..n).map(|i| (format!("{who}{i}"), Step { goal: "z".into() })).collect();
        let (before, mika, kim): (Vec<_>, Vec<_>, Vec<_>) = (taps("alt", 8), taps("l", 3), taps("k", 2));
        let mut steps = [before, mika.clone(), kim].concat();
        assert_eq!(steps_done("z", &steps), 13);
        steps.extend(mika);
        steps.push(("fremd".into(), Step { goal: "anderes".into() }));
        assert_eq!(steps_done("z", &steps), 13);
    }

    #[test]
    fn ziele_gehen_von_2_bis_200() {
        let made = [1, 2, 200, 201].map(|target| Goal::new("Neue Orte", target).is_some());
        assert_eq!(made, [false, true, true, false]);
    }

    #[test]
    fn nur_einmaliges_ohne_therapie_koerper_und_rezept() {
        let fine = OwnTask { title: "Paket abholen".into(), once: true, homework: false, body: false };
        assert!(may_share(&fine));
        assert!(!may_share(&OwnTask { once: false, ..fine.clone() }));
        assert!(!may_share(&OwnTask { homework: true, ..fine.clone() }));
        assert!(!may_share(&OwnTask { body: true, ..fine.clone() }));
        for title in ["Rezept holen: Beispiel 10 mg", " rezept  holen", "Rezept\u{200b} holen"] {
            assert!(!may_share(&OwnTask { title: title.into(), ..fine.clone() }), "{title}");
        }
    }

    #[test]
    fn umschlag_hin_und_zurueck() {
        for n in 1..2000 {
            let shared = item(n as f32 / 7.0, n % 2 == 0);
            assert_eq!(read(&write(&shared)), Ok(shared));
        }
        for shared in [task("Paket abholen", 15), goal(20), Shared::Step(Step { goal: "z".into() })] {
            assert_eq!(read(&write(&shared)), Ok(shared));
        }
        let body = r#"{"v":1,"kind":"item","name":"Milch","amount":2000.0,"unit":"ml","done":false,"household":false}"#;
        assert_eq!(write(&item(2.0, false)), body);
        let bags = Shared::Item(Item::new("Müllbeutel", None, None, false, true).unwrap());
        let body = r#"{"v":1,"kind":"item","name":"Müllbeutel","amount":1.0,"unit":"pack","done":false,"household":true}"#;
        assert_eq!(write(&bags), body);
        assert_eq!(read(body), Ok(bags));
        assert_eq!(write(&task("Paket", 5)), r#"{"v":1,"kind":"task","title":"Paket","minutes":5}"#);
    }

    #[test]
    fn neueres_und_kaputtes_bleibt_liegen() {
        for newer in [
            r#"{"v":2,"kind":"item","name":"Milch","amount":null,"unit":null,"done":false,"household":false}"#,
            r#"{"v":1,"kind":"note","text":"Hallo"}"#,
            r#"{"v":1,"kind":"item","name":"Milch","amount":null,"unit":null,"done":false,"household":false,"shop":"Markt"}"#,
        ] {
            assert_eq!(read(newer), Err(Unread::Newer), "{newer}");
        }
        let long = format!(r#"{{"v":1,"kind":"task","title":"{}","minutes":null}}"#, "a".repeat(MAX_NAME + 1));
        for broken in [
            "",
            "[]",
            r#"{"kind":"goal","name":"Draußen","target":20}"#,
            r#"{"v":1,"name":"Milch"}"#,
            r#"{"v":1,"kind":"goal","name":"Draußen","target":201}"#,
            r#"{"v":1,"kind":"item","name":"Milch","amount":1e39,"unit":"ml","done":false,"household":false}"#,
            r#"{"v":1,"kind":"item","name":"Milch","amount":-1,"unit":"ml","done":false,"household":false}"#,
            r#"{"v":1,"kind":"item","name":"Milch","amount":1,"unit":null,"done":false,"household":false}"#,
            r#"{"v":1,"kind":"item","name":"Milch","amount":1,"unit":"fass","done":false,"household":false}"#,
            r#"{"v":1,"kind":"item","name":"","amount":null,"unit":null,"done":false,"household":false}"#,
            r#"{"v":1,"kind":"item","name":"Mi\nlch","amount":null,"unit":null,"done":false,"household":false}"#,
            "{\"v\":1,\"kind\":\"item\",\"name\":\"\u{202e}Milch\",\"amount\":null,\"unit\":null,\"done\":false,\"household\":false}",
            &long,
        ] {
            assert_eq!(read(broken), Err(Unread::Broken), "{broken}");
        }
    }

    #[test]
    fn eigenes_passt_immer_in_den_umschlag() {
        let name = format!(" \u{202e}{}\n{}", "ä".repeat(79), "b".repeat(50));
        let long = Item::new(&name, Some(f32::NAN), Some(Unit::G), false, false).unwrap();
        assert_eq!((long.name.as_str(), long.amount, long.unit), ("ä".repeat(79).as_str(), None, None));
        let quotes = "\"".repeat(MAX_NAME);
        let widest = Shared::Item(Item::new(&quotes, Some(f32::MAX), Some(Unit::Piece), true, false).unwrap());
        assert_eq!(read(&write(&widest)), Ok(widest.clone()));
        assert!(write(&widest).len() < 512);
        assert_eq!(Item::new(" \u{200b}", None, None, false, false), None);
    }

    #[test]
    fn unsichtbare_namen_gelten_nicht() {
        let fillers = "\u{115f}\u{1160}\u{ffa0}\u{34f}";
        for name in ["\u{200d}", "\u{3164}", "\u{2800}", "\u{3164} \u{200d}\u{fe0f}", fillers] {
            assert_eq!(Item::new(name, None, None, false, false), None, "{name:?}");
            assert_eq!(Task::new(name, None), None, "{name:?}");
            assert_eq!(Goal::new(name, 20), None, "{name:?}");
            let body = format!(r#"{{"v":1,"kind":"goal","name":"{name}","target":20}}"#);
            assert_eq!(read(&body), Err(Unread::Broken), "{name:?}");
        }
        assert_eq!(Goal::new("👨\u{200d}🍳 kochen", 20).unwrap().name, "👨\u{200d}🍳 kochen");
        let late = Goal::new(&format!("{}Milch", "\u{200d}".repeat(MAX_NAME)), 20);
        assert_eq!(late, None);
    }

    #[test]
    fn mengen_haben_grenzen() {
        let amount = |a: f32| Item::new("Mehl", Some(a), Some(Unit::G), false, false).unwrap().amount;
        assert_eq!([3.4e38, 1e-44, 250.0].map(amount), [Some(1_000_000.0), Some(0.01), Some(250.0)]);
        for line in ["⅛ TL Salz", "0,01 g Safran", "1 Prise Salz", "1000 kg Mehl"] {
            let line = crate::food::ingredient_line(line);
            let item = Item::new(&line.name, line.amount, line.unit, false, false).unwrap();
            assert_eq!(item.amount, line.amount);
            assert_eq!(read(&write(&Shared::Item(item.clone()))), Ok(Shared::Item(item)));
        }
        for wild in ["3.4e38", "1e-44", "0.009", "1000001"] {
            let sent = write(&item(1.0, false)).replace("1000.0", wild);
            assert_eq!(read(&sent), Err(Unread::Broken), "{wild}");
        }
    }
}
