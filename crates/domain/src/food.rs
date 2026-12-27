use std::cmp::Reverse;
use std::collections::{BTreeMap, BTreeSet, HashMap};

use chrono::{DateTime, NaiveDate, NaiveTime, TimeDelta, Timelike, Utc};
use chrono_tz::Tz;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::stash::Ready;
use crate::{clock, local_day};

pub const LOW_DRIVE: u8 = 2;
pub const FLOOR_KCAL: u32 = 1500;
pub const MAX_STEPS: usize = 20_000;
pub const MAX_PAGE: usize = 3 * 1024 * 1024;

const BLS: &str = include_str!("../data/bls.tsv");
const EVERYDAY: &str = include_str!("../data/alltag.tsv");

const IDEA_FROM_MIN: u16 = 11 * 60;
const EATEN_DAYS: i64 = 3;
const PLANNED_DAYS: i64 = 7;
const DISLIKED_DAYS: i64 = 60;
const LONGEST_WAIT: i64 = 60;
const NEVER_EATEN: i64 = 30;
const ENOUGH_RATINGS: i64 = 2;
const MAX_HITS: usize = 5;
const MAX_LINES: usize = 200;
const MAX_LINE: usize = 500;
const MAX_SERVINGS: u32 = 100;
const EVERYDAY_LETTERS: usize = 3;
const LEAST_ACTIVITY: f64 = 1.4;
const THIN_BMI: f64 = 18.5;
const AIM_KCAL: u32 = 300;
// enger wird keine Schätzung vom Foto, die eigentliche Spanne macht der Server
const PHOTO_SPREAD: f64 = 0.1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Effort {
    None,
    Quick,
    Cook,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Unit {
    G,
    Ml,
    Piece,
    Tbsp,
    Tsp,
    Pinch,
    Pack,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ShareKind {
    Portion,
    Fraction,
    Grams,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Formula {
    M,
    F,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DishFact {
    pub id: String,
    pub effort: Effort,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MealFact {
    pub day: NaiveDate,
    pub dish_id: Option<String>,
    pub liked: Option<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DishDay {
    pub day: NaiveDate,
    pub dish_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Suggestion {
    pub dish_id: String,
    pub last_day: Option<NaiveDate>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Eaten {
    pub day: NaiveDate,
    pub name: String,
    pub dish_id: Option<String>,
    pub liked: Option<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KnownDish {
    pub id: String,
    pub name: String,
    pub deleted: bool,
}

/// `share` ist der Anteil am häufigsten Gericht, `dish_id` fehlt, wenn es das Gericht nicht mehr gibt.
#[derive(Debug, Clone, PartialEq)]
pub struct DishCount {
    pub name: String,
    pub dish_id: Option<String>,
    pub times: u32,
    pub last_day: NaiveDate,
    pub ratings: u32,
    pub liked: Option<u8>,
    pub share: f32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DishStats {
    pub often: Vec<DishCount>,
    pub favorites: Vec<DishCount>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReadyDish {
    pub dish_id: String,
    // None: aus dem Gefrierfach
    pub cooked: Option<NaiveDate>,
    pub fridge_days: u8,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FoodRowInput {
    pub now: DateTime<Utc>,
    pub tz: Tz,
    pub day_start: NaiveTime,
    pub drive: Option<u8>,
    pub quiet: bool,
    pub dishes: Vec<DishFact>,
    pub meals: Vec<MealFact>,
    pub plan: Vec<DishDay>,
    pub pots: Vec<DishDay>,
    pub dismissed: bool,
    pub others_visible: bool,
    pub stash: Option<Ready>,
    pub ready: Vec<ReadyDish>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FoodRow {
    Planned(String),
    Warm(String),
    Idea(Suggestion),
    Stash(Ready),
}

#[derive(Debug, Clone, PartialEq)]
pub struct IngredientLine {
    pub amount: Option<f32>,
    pub unit: Option<Unit>,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Ingredient {
    pub id: Option<String>,
    pub raw: String,
    pub name: String,
    pub amount: Option<f32>,
    pub unit: Option<Unit>,
    pub grocery_id: Option<String>,
    pub grams: Option<f32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecipeDraft {
    pub name: String,
    pub servings: Option<u32>,
    pub ingredients: Vec<String>,
    pub steps: Vec<String>,
    pub cut: bool,
}

// ohne Nummer ist es eine Überschrift wie „Für den Teig:“
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CookStep {
    pub number: Option<u32>,
    pub text: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Macros<T> {
    pub protein: T,
    pub fat: T,
    pub carbs: T,
}

impl<T> Macros<T> {
    fn each<U>(sum: impl Fn(fn(&Macros<T>) -> &T) -> U) -> Macros<U> {
        Macros { protein: sum(|m| &m.protein), fat: sum(|m| &m.fat), carbs: sum(|m| &m.carbs) }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct FoodHit {
    pub key: String,
    pub name: String,
    pub kcal100: f32,
    pub macros100: Macros<Option<f32>>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ShopRow {
    pub id: String,
    pub grocery_id: String,
    pub amount: Option<f32>,
    pub unit: Option<Unit>,
    pub done: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ShopNeed {
    pub grocery_id: String,
    pub amount: Option<f32>,
    pub unit: Option<Unit>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ShopChange {
    pub id: Option<String>,
    pub grocery_id: String,
    pub amount: Option<f32>,
    pub unit: Option<Unit>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PotPart {
    pub grams: Option<f32>,
    pub kcal100: Option<f32>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PotKcal {
    pub kcal: Option<f32>,
    pub missing: Vec<usize>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MacroPart {
    pub grams: Option<f32>,
    pub per100: Macros<Option<f32>>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct PotGrams {
    pub grams: Option<f32>,
    pub missing: Vec<usize>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Pot<P = PotPart> {
    pub parts: Vec<P>,
    pub servings: f32,
    pub weight_g: Option<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct KcalRange {
    pub min: f32,
    pub max: f32,
    pub at_least: bool,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum MealKcal {
    Range(KcalRange),
    NeedsWeight,
    Unknown,
}

pub type GramRange = KcalRange;
pub type MealGrams = MealKcal;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DayGrams {
    pub min: u32,
    pub max: u32,
    pub unknown: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DaySum {
    pub min: u32,
    pub max: u32,
    pub unknown: u32,
    pub over: Option<u32>,
}

/// `days` sind die Tage, die mitzählen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DayAverage {
    pub days: u32,
    pub min: u32,
    pub max: u32,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct NeedInput {
    pub weight_kg: Option<f32>,
    pub height_cm: Option<u32>,
    pub age: Option<u32>,
    pub formula: Option<Formula>,
    pub activity: Option<f32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Need {
    pub rest: Option<u32>,
    pub daily: Option<u32>,
    pub floor: u32,
    pub goal: Option<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Aim {
    Keep,
    Lose,
    Gain,
}

/// `floored`: gerechnet wäre es weniger als die Untergrenze.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AimGoal {
    pub kcal: u32,
    pub floored: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Ean {
    Product(String),
    Store,
    Invalid,
}

pub(crate) struct Past {
    last_day: Option<NaiveDate>,
    pub(crate) ratings: i64,
    pub(crate) liked: i64,
    disliked: bool,
}

pub(crate) fn past(id: &str, meals: &[MealFact], today: NaiveDate) -> Past {
    let mut eaten: Vec<&MealFact> = meals.iter().filter(|m| m.dish_id.as_deref() == Some(id)).collect();
    eaten.sort_by_key(|m| m.day);
    let rated: Vec<(NaiveDate, i64)> =
        eaten.iter().rev().filter_map(|m| Some((m.day, m.liked?.into()))).take(3).collect();
    let (ratings, liked) = (rated.len() as i64, rated.iter().map(|(_, liked)| liked).sum::<i64>());
    let disliked =
        ratings >= ENOUGH_RATINGS && 2 * liked < 3 * ratings && (today - rated[0].0).num_days() < DISLIKED_DAYS;
    Past { last_day: eaten.last().map(|m| m.day), ratings, liked, disliked }
}

/// 3 gern, 2 ging so, 1 eher nicht; `liked` ist die Summe aus `ratings` Bewertungen.
pub(crate) fn taste(liked: i64, ratings: i64) -> u8 {
    match ratings {
        n if 2 * liked >= 5 * n => 3,
        n if liked >= 2 * n => 2,
        _ => 1,
    }
}

/// Wie `taste`, aber erst unter 1,5 „eher nicht“: über Monate soll eine schlechte Bewertung nicht kippen.
fn verdict(liked: i64, ratings: i64) -> u8 {
    match 2 * liked {
        twice if twice >= 5 * ratings => 3,
        twice if twice >= 3 * ratings => 2,
        _ => 1,
    }
}

pub fn suggest(
    dishes: &[DishFact],
    meals: &[MealFact],
    plan: &[DishDay],
    today: NaiveDate,
    max_effort: Effort,
) -> Vec<Suggestion> {
    let planned =
        |id: &str| plan.iter().any(|p| p.dish_id == id && (0..=PLANNED_DAYS).contains(&(p.day - today).num_days()));
    let mut ranked: Vec<(i64, Suggestion)> = dishes
        .iter()
        .filter(|d| d.effort <= max_effort && !planned(&d.id))
        .filter_map(|d| {
            let Past { last_day, ratings, liked, disliked } = past(&d.id, meals, today);
            let wait = last_day.map_or(NEVER_EATEN, |last| (today - last).num_days());
            if disliked || last_day.is_some() && wait <= EATEN_DAYS {
                return None;
            }
            let taste = if ratings == 0 { 2 } else { taste(liked, ratings) };
            Some((wait.min(LONGEST_WAIT) * i64::from(taste), Suggestion { dish_id: d.id.clone(), last_day }))
        })
        .collect();
    ranked.sort_by(|(a, x), (b, y)| b.cmp(a).then_with(|| x.dish_id.cmp(&y.dish_id)));
    ranked.into_iter().map(|(_, s)| s).collect()
}

/// Für ruhige Tage, wenn `suggest` nichts mehr hergibt: was am längsten her ist zuerst.
pub fn longest_ago(dishes: &[DishFact], meals: &[MealFact], today: NaiveDate, max_effort: Effort) -> Vec<Suggestion> {
    let mut ranked: Vec<(bool, Option<NaiveDate>, &String)> = dishes
        .iter()
        .filter(|d| d.effort <= max_effort)
        .map(|d| {
            let Past { last_day, disliked, .. } = past(&d.id, meals, today);
            (disliked, last_day, &d.id)
        })
        .collect();
    ranked.sort();
    ranked.into_iter().map(|(_, last_day, id)| Suggestion { dish_id: id.clone(), last_day }).collect()
}

#[derive(Default)]
struct Tally<'a> {
    name: &'a str,
    days: BTreeSet<NaiveDate>,
    ratings: i64,
    liked: i64,
}

/// Häufigste zuerst und liebste zuerst, je Gericht und Tag einmal gezählt; `from` und `today` zählen mit.
pub fn dish_stats(meals: &[Eaten], dishes: &[KnownDish], from: NaiveDate, today: NaiveDate) -> DishStats {
    let by_id: HashMap<&str, &KnownDish> = dishes.iter().map(|d| (d.id.as_str(), d)).collect();
    let mut live: HashMap<String, &KnownDish> = HashMap::new();
    for dish in dishes.iter().filter(|d| !d.deleted) {
        live.entry(name_key(&dish.name)).or_insert(dish);
    }

    let mut tallies: BTreeMap<String, Tally> = BTreeMap::new();
    for m in meals.iter().filter(|m| (from..=today).contains(&m.day)) {
        let dish = m.dish_id.as_deref().and_then(|id| by_id.get(id));
        let name = dish.map_or(&m.name, |d| &d.name);
        let tally = tallies.entry(name_key(name)).or_default();
        if tally.days.last().is_none_or(|last| *last <= m.day) {
            tally.name = name;
        }
        tally.days.insert(m.day);
        if let Some(liked) = m.liked {
            tally.ratings += 1;
            tally.liked += i64::from(liked);
        }
    }

    let most = tallies.values().map(|t| t.days.len()).max().unwrap_or_default();
    let mut rows: Vec<(f64, DishCount)> = tallies
        .iter()
        .filter_map(|(key, t)| {
            let dish = live.get(key);
            // zwei „ging so“ dazu, damit zwei „gern“ nicht vor zwanzig stehen
            let smoothed = (t.liked + 4) as f64 / (t.ratings + 2) as f64;
            let count = DishCount {
                name: dish.map_or(t.name, |d| &d.name).into(),
                dish_id: dish.map(|d| d.id.clone()),
                times: t.days.len() as u32,
                last_day: *t.days.last()?,
                ratings: t.ratings as u32,
                liked: (t.ratings >= ENOUGH_RATINGS).then(|| verdict(t.liked, t.ratings)),
                share: t.days.len() as f32 / most as f32,
            };
            Some((smoothed, count))
        })
        .collect();
    // bei Gleichstand bleibt die Reihenfolge davor stehen, zuerst die nach dem Namen
    rows.sort_by_key(|(_, c)| Reverse((c.times, c.last_day)));
    let often = rows.iter().map(|(_, c)| c.clone()).collect();
    rows.retain(|(_, c)| c.liked.is_some());
    rows.sort_by(|(a, x), (b, y)| y.liked.cmp(&x.liked).then(b.total_cmp(a)));
    DishStats { often, favorites: rows.into_iter().map(|(_, c)| c).collect() }
}

pub fn food_row(input: &FoodRowInput) -> Option<FoodRow> {
    let today = local_day(input.now, input.tz, input.day_start);
    let eaten = input.meals.iter().any(|m| m.day == today);
    let idea = |max_effort| {
        let ideas = suggest(&input.dishes, &input.meals, &input.plan, today, max_effort);
        ideas.into_iter().next()
    };
    // ab der Tagesgrenze gezählt, sonst läge 00:30 vor 11:00
    let shift = TimeDelta::seconds(input.day_start.num_seconds_from_midnight().into());
    let early = input.now.with_timezone(&input.tz).time() - shift < clock(IDEA_FROM_MIN) - shift;
    let stash = input.stash.clone().filter(|_| !eaten && !early).map(FoodRow::Stash);
    if input.dismissed {
        return None;
    }
    let had = |id: &String| {
        input.pots.iter().any(|p| p.day == today && p.dish_id == *id)
            || input.meals.iter().any(|m| m.day == today && m.dish_id.as_ref() == Some(id))
    };
    let warm = |id: &String| {
        input.ready.iter().any(|r| {
            r.dish_id == *id && r.cooked.is_none_or(|day| (0..=r.fridge_days.into()).contains(&(today - day).num_days()))
        })
    };
    let open = || input.plan.iter().filter(|p| p.day == today && !had(&p.dish_id));
    let heated = open().find(|p| warm(&p.dish_id)).map(|p| FoodRow::Warm(p.dish_id.clone()));
    if input.quiet {
        if eaten {
            return None;
        }
        return heated.or(stash).or_else(|| {
            idea(Effort::None)
                .or_else(|| longest_ago(&input.dishes, &input.meals, today, Effort::None).into_iter().next())
                .map(FoodRow::Idea)
        });
    }
    if input.others_visible {
        return None;
    }
    if heated.is_some() {
        return heated;
    }
    let low = input.drive.is_some_and(|d| d <= LOW_DRIVE);
    let to_cook = |id: &str| input.dishes.iter().any(|d| d.id == id && d.effort == Effort::Cook);
    let planned = open().next();
    if low && stash.is_some() && planned.is_none_or(|p| to_cook(&p.dish_id)) {
        return stash;
    }
    if let Some(p) = planned {
        return Some(FoodRow::Planned(p.dish_id.clone()));
    }
    if eaten || early {
        return None;
    }
    idea(if low { Effort::Quick } else { Effort::Cook }).map(FoodRow::Idea)
}

pub(crate) fn squeeze(text: &str) -> String {
    let words = text.split(|c: char| c.is_whitespace() || c.is_control()).filter(|w| !w.is_empty());
    words.collect::<Vec<_>>().join(" ")
}

// „Dr.Oetker“ gilt wie „Dr. Oetker“, „1.5 %“ bleibt eine Zahl
pub fn name_key(name: &str) -> String {
    let lower: Vec<char> = squeeze(name).to_lowercase().chars().collect();
    let mut key = String::new();
    for (at, c) in lower.iter().enumerate() {
        let glued = at > 1 && lower[at - 1] == '.' && lower[at - 2].is_alphabetic() && c.is_alphabetic();
        if glued {
            key.push(' ');
        }
        key.push(*c);
    }
    key
}

const FRACTIONS: [(char, f32); 9] = [
    ('½', 0.5),
    ('⅓', 1.0 / 3.0),
    ('⅔', 2.0 / 3.0),
    ('¼', 0.25),
    ('¾', 0.75),
    ('⅕', 0.2),
    ('⅙', 1.0 / 6.0),
    ('⅛', 0.125),
    ('⅜', 0.375),
];

const UNITS: [(&[&str], Unit, f32); 11] = [
    (&["g", "gr", "gramm"], Unit::G, 1.0),
    (&["kg", "kilo", "kilogramm"], Unit::G, 1000.0),
    (&["ml", "milliliter"], Unit::Ml, 1.0),
    (&["cl"], Unit::Ml, 10.0),
    (&["dl"], Unit::Ml, 100.0),
    (&["l", "liter"], Unit::Ml, 1000.0),
    (&["stück", "stk"], Unit::Piece, 1.0),
    (&["el", "esslöffel", "eßlöffel"], Unit::Tbsp, 1.0),
    (&["tl", "teelöffel"], Unit::Tsp, 1.0),
    (&["prise", "prisen"], Unit::Pinch, 1.0),
    (&["packung", "packungen", "päckchen", "paket", "pakete", "pck", "pkg", "pkt"], Unit::Pack, 1.0),
];

const ONE_PACK: [&str; 8] = ["dose", "glas", "flasche", "beutel", "packung", "päckchen", "paket", "pck"];
const NO_NAME: [&str; 10] = ["bis", "oder", "und", "mit", "ohne", "für", "zum", "zur", "aus", "von"];
const TINNED: &str = " aus der Dose";

fn packaging(word: &str) -> Option<Unit> {
    match word.to_lowercase().as_str() {
        "dose" | "dosen" | "glas" | "gläser" | "beutel" => Some(Unit::Pack),
        // „3 Packungen Wasser“ wären Sechserträger
        "flasche" | "flaschen" => Some(Unit::Piece),
        _ => None,
    }
}

// Tomaten aus der Dose liegen woanders als frische und heißen so auch in den Vorlagen
fn unpacked(packaging: &str, name: &str) -> String {
    if !packaging.to_lowercase().starts_with("dose") || name.to_lowercase().contains("dose") {
        return name.into();
    }
    let end = [", ", " ("].iter().filter_map(|cut| name.find(cut)).min().unwrap_or(name.len());
    format!("{}{TINNED}{}", &name[..end], &name[end..])
}

// „Dose Tomaten“ ist eine
fn one_pack(line: &str) -> Option<IngredientLine> {
    let (word, name) = line.split_once(' ')?;
    let start = name.split(' ').next().unwrap_or_default().to_lowercase();
    let counts = ONE_PACK.contains(&word.trim_end_matches('.').to_lowercase().as_str());
    (counts && name.starts_with(char::is_alphabetic) && !NO_NAME.contains(&start.as_str()))
        .then(|| IngredientLine {
            amount: Some(1.0),
            unit: packaging(word).or(Some(Unit::Pack)),
            name: unpacked(word, name),
        })
}

fn int(text: &str) -> Option<(f32, &str)> {
    let end = text.find(|c: char| !c.is_ascii_digit()).unwrap_or(text.len());
    Some((text[..end].parse().ok()?, &text[end..]))
}

fn fraction(text: &str) -> Option<(f32, &str)> {
    let first = text.chars().next()?;
    if let Some((_, part)) = FRACTIONS.iter().find(|(sign, _)| *sign == first) {
        return Some((*part, &text[first.len_utf8()..]));
    }
    let (over, rest) = int(text)?;
    let (under, rest) = int(rest.strip_prefix(['/', '⁄'])?)?;
    (under > 0.0).then_some((over / under, rest))
}

fn number(text: &str) -> Option<(f32, &str)> {
    if let Some(part) = fraction(text) {
        return Some(part);
    }
    let (whole, rest) = int(text)?;
    if let Some((_, tail)) = rest.strip_prefix([',', '.']).and_then(int) {
        let maybe_thousands = rest.starts_with('.') && rest.len() - tail.len() == ".000".len();
        if maybe_thousands {
            return None;
        }
        return Some((text[..text.len() - tail.len()].replace(',', ".").parse().ok()?, tail));
    }
    Some(match fraction(rest.trim_start()) {
        Some((part, tail)) if part < 1.0 => (whole + part, tail),
        _ => (whole, rest),
    })
}

fn unit_of(word: &str) -> Option<(Unit, f32)> {
    let word = word.trim_end_matches(['.', ',']).to_lowercase();
    UNITS.iter().find(|(names, ..)| names.contains(&word.as_str())).map(|(_, unit, factor)| (*unit, *factor))
}

fn measured(line: &str) -> Option<IngredientLine> {
    let (mut amount, mut rest) = number(line)?;
    let after = rest.trim_start();
    if let Some(upper) = after.strip_prefix(['-', '–', '—']).or_else(|| after.strip_prefix("bis ")) {
        let (to, tail) = number(upper.trim_start())?;
        amount = amount.min(to);
        rest = tail;
    }
    let text = rest.trim_start();
    let (word, tail) = text.split_once(' ').unwrap_or((text, ""));
    // „2 gr. Zwiebeln“ sind große, keine Gramm
    if ["x", "oder", "gr."].contains(&word.to_lowercase().as_str()) {
        return None;
    }
    let held = packaging(word).filter(|_| !tail.is_empty()).map(|unit| (unit, 1.0));
    let (unit, factor, name) = match unit_of(word).or(held) {
        Some((unit, factor)) => (unit, factor, tail),
        None if rest.starts_with(' ') && tail.split(' ').next().and_then(unit_of).is_none() => (Unit::Piece, 1.0, text),
        None => return None,
    };
    let named = match unit {
        Unit::Piece => name.starts_with(char::is_alphabetic),
        _ => name.starts_with(|c: char| c.is_alphanumeric() || c == '('),
    };
    let start = name.split(' ').next().unwrap_or_default().to_lowercase();
    let amount = amount * factor;
    (named && !["bis", "oder"].contains(&start.as_str()) && amount > 0.0 && amount.is_finite())
        .then(|| IngredientLine { amount: Some(amount), unit: Some(unit), name: unpacked(word, name) })
}

pub fn ingredient_line(line: &str) -> IngredientLine {
    let line = squeeze(line);
    measured(&line).or_else(|| one_pack(&line)).unwrap_or(IngredientLine { amount: None, unit: None, name: line })
}

struct Typed<'text> {
    raw: &'text str,
    line: IngredientLine,
    key: String,
}

struct Saved<'old> {
    row: &'old Ingredient,
    line: IngredientLine,
    key: String,
}

fn same_amount(typed: &Typed, saved: &Saved) -> bool {
    (typed.line.amount, typed.line.unit) == (saved.line.amount, saved.line.unit)
}

pub fn match_ingredients(old: &[Ingredient], text: &str) -> Vec<Ingredient> {
    let typed: Vec<Typed> = text
        .lines()
        .map(str::trim)
        .filter(|raw| !raw.is_empty())
        .map(|raw| {
            let line = ingredient_line(raw);
            Typed { raw, key: name_key(&line.name), line }
        })
        .collect();
    // Name und Einheit können noch von früher sein, „Dosen Tomaten“ als Stück
    let mut left: Vec<Saved> = old
        .iter()
        .map(|row| {
            let line = ingredient_line(&row.raw);
            Saved { row, key: name_key(&line.name), line }
        })
        .collect();
    let mut found: Vec<Option<Saved>> = typed.iter().map(|_| None).collect();
    // erst alle unveränderten Zeilen, sonst nimmt ihnen eine geänderte davor den Eintrag weg
    let rounds: [fn(&Typed, &Saved) -> bool; 3] =
        [|t, o| o.row.raw.trim() == t.raw, |t, o| o.key == t.key && same_amount(t, o), |t, o| o.key == t.key];
    for fits in rounds {
        for (t, slot) in typed.iter().zip(&mut found).filter(|(_, slot)| slot.is_none()) {
            *slot = left.iter().position(|o| fits(t, o)).map(|at| left.remove(at));
        }
    }
    typed
        .into_iter()
        .zip(found)
        .map(|(t, found)| {
            let grams = found.as_ref().filter(|o| same_amount(&t, o)).and_then(|o| o.row.grams);
            let known = found.map(|o| o.row);
            if let Some(row) = known.filter(|row| row.raw.trim() == t.raw) {
                return row.clone();
            }
            let IngredientLine { amount, unit, name } = t.line;
            Ingredient {
                id: known.and_then(|row| row.id.clone()),
                raw: t.raw.into(),
                name,
                amount,
                unit,
                grocery_id: known.and_then(|row| row.grocery_id.clone()),
                grams,
            }
        })
        .collect()
}

const WINDOWS_1252: [char; 32] = [
    '€', '\u{81}', '‚', 'ƒ', '„', '…', '†', '‡', 'ˆ', '‰', 'Š', '‹', 'Œ', '\u{8d}', 'Ž', '\u{8f}', '\u{90}', '‘', '’',
    '“', '”', '•', '–', '—', '˜', '™', 'š', '›', 'œ', '\u{9d}', 'ž', 'Ÿ',
];

fn charset(text: &str) -> Option<&str> {
    let (_, label) = text.split_once("charset")?;
    let label = label.trim_start().strip_prefix('=')?.trim_start_matches([' ', '"', '\'']);
    label.split(|c: char| !c.is_ascii_alphanumeric() && c != '-').next().filter(|name| !name.is_empty())
}

pub fn page_text(page: &[u8], content_type: Option<&str>) -> String {
    let page = &page[..page.len().min(MAX_PAGE)];
    let head = String::from_utf8_lossy(&page[..page.len().min(4096)]).to_ascii_lowercase();
    let header = content_type.unwrap_or_default().to_ascii_lowercase();
    let label = charset(&header)
        .or_else(|| head.split("<meta").skip(1).find_map(|tag| charset(tag.split('>').next()?)))
        .unwrap_or("utf-8");
    match label {
        "iso-8859-1" | "iso8859-1" | "iso-8859-15" | "latin1" | "latin-1" | "windows-1252" | "cp1252" => page
            .iter()
            .map(|b| match b {
                0x80..=0x9f => WINDOWS_1252[usize::from(b - 0x80)],
                _ => char::from(*b),
            })
            .collect(),
        _ => String::from_utf8_lossy(page).into_owned(),
    }
}

pub fn recipe_from_html(html: &str) -> Option<RecipeDraft> {
    if html.len() > 3 * MAX_PAGE {
        return None;
    }
    let lower = html.to_ascii_lowercase();
    let mut from = 0;
    while let Some(at) = lower[from..].find("<script") {
        let tag = from + at;
        let open = tag + lower[tag..].find('>')? + 1;
        let close = open + lower[open..].find("</script")?;
        if unescape(&lower[tag..open]).contains("application/ld+json")
            && let Some(draft) = recipe_from_json(&html[open..close])
        {
            return Some(draft);
        }
        from = close;
    }
    None
}

fn recipe_from_json(block: &str) -> Option<RecipeDraft> {
    // viele Seiten haben rohe Zeilenumbrüche im Text, die JSON verbietet
    let json = block.replace(|c: char| c.is_ascii_control(), " ");
    let json = json.trim_start_matches(['\u{feff}', ' ']);
    let (first, last) = if json.starts_with('[') { ('[', ']') } else { ('{', '}') };
    let json = json.get(json.find(first)?..=json.rfind(last)?)?;
    draft_in(&serde_json::from_str(json).ok()?)
}

const NUMBER_WORDS: [(&[&str], f32); 16] = [
    (&["ein", "eine", "einen", "einem", "einer", "eins"], 1.0),
    (&["zwei"], 2.0),
    (&["drei"], 3.0),
    (&["vier"], 4.0),
    (&["fünf"], 5.0),
    (&["sechs"], 6.0),
    (&["sieben"], 7.0),
    (&["acht"], 8.0),
    (&["neun"], 9.0),
    (&["zehn"], 10.0),
    (&["elf"], 11.0),
    (&["zwölf", "dutzend"], 12.0),
    (&["halb", "halbe", "halben", "halber", "halbes"], 0.5),
    (&["anderthalb", "eineinhalb"], 1.5),
    (&["viertel"], 0.25),
    (&["dreiviertel"], 0.75),
];

#[derive(Debug, Clone, PartialEq)]
enum Token {
    Number(f32),
    Word(String),
    Break,
}

fn tokens(line: &str) -> Vec<Token> {
    let mut found = Vec::new();
    let mut rest = line;
    while let Some(c) = rest.chars().next() {
        rest = if let Some((n, tail)) = number(rest).or_else(|| thousands(rest)) {
            found.push(Token::Number(n));
            tail
        } else if c.is_alphabetic() {
            let end = rest.find(|c: char| !c.is_alphabetic()).unwrap_or(rest.len());
            let word = spelled(&rest[..end]);
            found.push(match number_word(&word) {
                Some(n) => Token::Number(n),
                None => Token::Word(word),
            });
            &rest[end..]
        } else {
            let tail = &rest[c.len_utf8()..];
            // Spalten: „200 g Mehl    100 g Zucker“
            let gap = c == '\t' || c.is_whitespace() && tail.starts_with(char::is_whitespace);
            if gap || [',', ';', '|', '•', '·'].contains(&c) {
                found.push(Token::Break);
            }
            tail
        };
    }
    found
}

// „Wuerstchen“ wie „Würstchen“, „suess“ wie „süß“
fn spelled(word: &str) -> String {
    word.to_lowercase().replace("ae", "ä").replace("oe", "ö").replace("ue", "ü").replace('ß', "ss")
}

fn number_word(word: &str) -> Option<f32> {
    NUMBER_WORDS.iter().find(|(words, _)| words.contains(&word)).map(|(_, n)| *n)
}

const NO_AMOUNT: [&str; 13] = [
    "min", "minute", "minuten", "std", "stunde", "stunden", "sek", "sekunden", "tag", "tage", "uhr", "grad", "c",
];

// „30 Minuten“ und „180 °C“ sind keine Mengen
fn numbers(span: &[Token]) -> impl Iterator<Item = f32> {
    span.iter().enumerate().filter_map(|(i, t)| {
        let Token::Number(n) = t else { return None };
        let next = span[i + 1..].iter().find(|t| !matches!(t, Token::Number(_)));
        (!matches!(next, Some(Token::Word(w)) if NO_AMOUNT.contains(&w.as_str()))).then_some(*n)
    })
}

fn words(span: &[Token]) -> impl Iterator<Item = &str> {
    span.iter().filter_map(|t| match t {
        Token::Word(word) => Some(word.as_str()),
        _ => None,
    })
}

fn numbers_in(text: &str) -> Vec<f32> {
    text.lines().flat_map(|line| numbers(&tokens(line)).collect::<Vec<_>>()).collect()
}

fn has(numbers: &[f32], n: f32) -> bool {
    numbers.iter().any(|k| (k - n).abs() < 0.01)
}

// „200 g Mehl“, „100 g Zucker“: was Kommas oder „und“ trennen
fn bits(span: &[Token]) -> impl DoubleEndedIterator<Item = &[Token]> {
    span.split(|t| matches!(t, Token::Break) || matches!(t, Token::Word(w) if w == "und" || w == "sowie"))
        .filter(|bit| !bit.is_empty())
}

// „Zwiebel“ und „Zwiebeln“, „Nuss“ und „Nüsse“, aber nicht „Butter“ und „Buttermilch“
fn same_word(a: &str, b: &str) -> bool {
    let (a, b) = (without_umlauts(a), without_umlauts(b));
    let (short, long) = if a.len() < b.len() { (&a, &b) } else { (&b, &a) };
    a == b || short.len() > 1 && long.strip_prefix(short.as_str()).is_some_and(|end| end.chars().count() <= 2)
}

fn without_umlauts(word: &str) -> String {
    word.replace('ä', "a").replace('ö', "o").replace('ü', "u")
}

struct Named {
    words: Vec<String>,
    unit: String,
}

impl Named {
    fn of(read: &ReadIngredient) -> Self {
        let all: Vec<&str> = read
            .name
            .split(|c: char| !c.is_alphabetic())
            .filter(|w| !w.is_empty() && number_word(&spelled(w)).is_none())
            .collect();
        // „frische Petersilie, gehackt“ steht im Text oft anders, das Hauptwort nicht
        let nouns: Vec<&str> = all.iter().copied().filter(|w| w.starts_with(char::is_uppercase)).collect();
        let words = if nouns.is_empty() { all } else { nouns };
        Named {
            words: words.iter().map(|w| spelled(w)).collect(),
            unit: spelled(read.unit.as_deref().unwrap_or_default()),
        }
    }

    // „Knoblauchzehen“ sind „Zehen“ vom „Knoblauch“
    fn fits(&self, own: &str, word: &str) -> bool {
        same_word(own, word) || !self.unit.is_empty() && word.strip_prefix(own) == Some(&self.unit)
    }

    fn all_in(&self, span: &[Token]) -> bool {
        !self.words.is_empty() && self.words.iter().all(|own| words(span).any(|w| self.fits(own, w)))
    }

    fn any_in(&self, span: &[Token]) -> bool {
        self.words.iter().any(|own| words(span).any(|w| self.fits(own, w)))
    }

    fn covers(&self, other: &Named) -> bool {
        other.words.iter().all(|w| self.words.iter().any(|own| same_word(own, w)))
    }
}

// nur Zahl und Einheit, der Name steht in der Zeile davor oder danach
fn bare(bit: &[Token], named: &[Named]) -> bool {
    numbers(bit).next().is_some() && words(bit).all(|w| unit_of(w).is_some() || named.iter().any(|n| n.unit == w))
}

fn lone_amount(bits: &[&[Token]], own: &Named, named: &[Named], below: bool) -> Option<Vec<f32>> {
    let at = bits.iter().position(|bit| own.all_in(bit) && numbers(bit).next().is_none())?;
    let bit = bits.get(if below { at + 1 } else { at.checked_sub(1)? })?;
    bare(bit, named).then(|| numbers(bit).collect())
}

// „je 1 TL Salz, Pfeffer und Öl“ zählt bis zum „und“; ohne eines sind nur die ersten beiden sicher gemeint
fn listed(from: &[Token]) -> Vec<&[Token]> {
    let mut all: Vec<&[Token]> = Vec::new();
    for group in from.split(|t| *t == Token::Break).filter(|group| !group.is_empty()) {
        let skip = usize::from(all.is_empty());
        let open = bits(group).skip(skip).take_while(|bit| numbers(bit).next().is_none()).count() + skip;
        all.extend(bits(group).take(open));
        if open > 1 || matches!(&group[0], Token::Word(w) if w == "und" || w == "sowie") {
            return all;
        }
        if open < bits(group).count() {
            break;
        }
    }
    all.truncate(2);
    all
}

// „je 1 TL Salz und Pfeffer“, „Salz und Pfeffer je 1 TL“
fn each(line: &[Token], own: &Named, named: &[Named]) -> Vec<f32> {
    let counted = |bit: &&[Token]| numbers(bit).next().is_some();
    let mut near = Vec::new();
    for at in 1..line.len() {
        if line[at - 1] != Token::Word("je".into()) || !matches!(line[at], Token::Number(_)) {
            continue;
        }
        let (before, from) = line.split_at(at);
        let before = &before[..at - 1];
        let first = bits(from).next().unwrap_or_default();
        let meant = if bare(first, named) && !before.is_empty() {
            bits(before).rev().take_while(|bit| !counted(bit)).any(|bit| own.all_in(bit))
        } else {
            listed(from).iter().any(|bit| own.all_in(bit))
        };
        if meant {
            near.extend(numbers(first));
        }
    }
    near
}

/// Je Zutat die Zahlen, die im Text bei ihr stehen.
fn numbers_near(text: &str, named: &[Named]) -> Vec<Vec<f32>> {
    let lines: Vec<Vec<Token>> = text.lines().map(tokens).collect();
    let all: Vec<&[Token]> = lines.iter().flat_map(|line| bits(line)).collect();
    let count = |below| named.iter().filter(|own| lone_amount(&all, own, named, below).is_some()).count();
    let below = count(true) > count(false);
    named
        .iter()
        .map(|own| {
            let alone = |span: &[Token]| {
                own.all_in(span)
                    && bits(span).all(|bit| numbers(bit).next().is_none() || own.any_in(bit) || bare(bit, named))
                    && !named.iter().any(|other| !own.covers(other) && other.all_in(span))
            };
            let mut near: Vec<f32> = lines
                .iter()
                .flat_map(|line| {
                    let parts = line.split(|t| *t == Token::Break);
                    std::iter::once(line.as_slice()).chain(parts).chain(bits(line))
                })
                .filter(|span| alone(span))
                .flat_map(numbers)
                .collect();
            near.extend(lines.iter().flat_map(|line| each(line, own, named)));
            if near.is_empty() { lone_amount(&all, own, named, below).unwrap_or_default() } else { near }
        })
        .collect()
}

// „für 4“, „4 Personen“, „Portionen: 4“, aber nicht „4 Eier“ oder „für 4 Minuten“
fn serves(text: &str, count: f32) -> bool {
    text.lines().map(|line| tokens(&squeeze(line))).any(|line| {
        line.split(|t| *t == Token::Break).any(|part| {
            part.iter().enumerate().any(|(i, t)| {
                let before = words(&part[..i]).last();
                let mut after = words(&part[i + 1..]).take(2).peekable();
                let ends = after.peek().is_none();
                matches!(t, Token::Number(n) if (n - count).abs() < 0.01)
                    && (after.any(people) || ends && before.is_some_and(|w| w == "für" || people(w)))
            })
        })
    })
}

fn people(word: &str) -> bool {
    ["pers", "port", "leute"].contains(&word)
        || ["portion", "person", "serving", "people"].iter().any(|p| word.starts_with(p))
}

// eine Zahl, die nirgends im Text steht, geht samt der Einheit dahinter
fn without_invented(typed: &str, known: &[f32]) -> String {
    let typed = squeeze(typed);
    if numbers_in(&typed).iter().all(|n| has(known, *n)) {
        return typed;
    }
    let mut kept = Vec::new();
    let mut gone = false;
    for word in typed.split(' ') {
        let invented = numbers_in(word).iter().any(|n| !has(known, *n));
        if !invented && !(gone && unit_of(word.trim_matches(|c: char| !c.is_alphabetic())).is_some()) {
            kept.push(word);
        }
        gone = invented;
    }
    kept.join(" ")
}

// „1.500“; number() lässt es liegen, weil es auch 1,5 heißen kann
fn thousands(text: &str) -> Option<(f32, &str)> {
    let (whole, rest) = int(text)?;
    let (part, tail) = int(rest.strip_prefix('.')?)?;
    Some((whole * 1000.0 + part, tail))
}

fn amount_text(amount: f32) -> String {
    let sign = FRACTIONS.iter().find(|(_, part)| (amount.fract() - part).abs() < 0.01);
    match sign {
        Some((sign, _)) if amount < 1.0 => sign.to_string(),
        Some((sign, _)) if amount < 10.0 => format!("{}{sign}", amount.trunc()),
        _ => ((amount * 100.0).round() / 100.0).to_string().replace('.', ","),
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct ReadIngredient {
    pub amount: Option<f32>,
    pub unit: Option<String>,
    pub name: String,
}

/// `read` kommt von der KI. Zahlen, die nicht im Text stehen, fallen samt Einheit weg; dazu kommen die Zutaten,
/// deren Menge weggefallen ist oder im Text nicht bei ihnen steht.
pub fn recipe_from_answer(
    text: &str,
    name: &str,
    servings: Option<u32>,
    read: &[ReadIngredient],
    steps: &[String],
) -> Option<(RecipeDraft, Vec<String>)> {
    let known = numbers_in(text);
    let named: Vec<Named> = read.iter().map(Named::of).collect();
    let mut ingredients = Vec::new();
    let mut unsure = Vec::new();
    for (i, near) in read.iter().zip(numbers_near(text, &named)) {
        let typed = i.unit.as_deref().unwrap_or_default();
        let (name, unit) = (without_invented(&i.name, &known), without_invented(typed, &known));
        let amount = i.amount.filter(|n| has(&known, *n));
        let line = match amount {
            Some(n) => format!("{} {unit} {name}", amount_text(n)),
            None if i.amount.is_some() => name.clone(),
            None => format!("{unit} {name}"),
        };
        let line = squeeze(&line);
        if line.is_empty() {
            continue;
        }
        let whole = amount == i.amount && name == squeeze(&i.name) && unit == squeeze(typed);
        let mut told = amount.into_iter().chain(numbers_in(&name)).chain(numbers_in(&unit));
        if (!whole || !told.all(|n| has(&near, n))) && !unsure.contains(&name) {
            unsure.push(name);
        }
        ingredients.push(line);
    }
    let steps: Vec<String> = steps.iter().map(|s| squeeze(s)).filter(|s| !s.is_empty()).collect();
    (!ingredients.is_empty() || !steps.is_empty()).then(|| {
        let draft = RecipeDraft {
            name: squeeze(name),
            servings: servings.filter(|n| (1..=MAX_SERVINGS).contains(n) && serves(text, *n as f32)),
            ingredients,
            steps,
            cut: false,
        };
        (draft, unsure)
    })
}

fn is_a(node: &Value, kind: &str) -> bool {
    let named = |name: &Value| name.as_str().and_then(|n| n.rsplit(['/', '#', ':']).next()) == Some(kind);
    match &node["@type"] {
        Value::Array(names) => names.iter().any(named),
        name => named(name),
    }
}

fn draft_in(node: &Value) -> Option<RecipeDraft> {
    match node {
        Value::Array(nodes) => nodes.iter().find_map(draft_in),
        Value::Object(_) if is_a(node, "Recipe") => draft(node),
        Value::Object(_) => draft_in(&node["@graph"]).or_else(|| draft_in(&node["mainEntity"])),
        _ => None,
    }
}

fn draft(recipe: &Value) -> Option<RecipeDraft> {
    let mut short = false;
    let mut listed = |field: &str| -> Vec<String> {
        let lines = match &recipe[field] {
            Value::Array(all) => all.iter().map(|one| text_lines(one).join(" ")).collect(),
            all => text_lines(all),
        };
        let lines: Vec<String> = lines.into_iter().filter(|l| !l.is_empty()).collect();
        short |= lines.len() > MAX_LINES || lines.iter().any(|l| l.chars().count() > MAX_LINE);
        lines.iter().take(MAX_LINES).map(|l| cut(l, MAX_LINE)).collect()
    };
    let mut ingredients = listed("recipeIngredient");
    if ingredients.is_empty() {
        ingredients = listed("ingredients");
    }
    let steps: Vec<String> =
        cook_steps(&text_lines(&recipe["recipeInstructions"]).join("\n")).into_iter().map(|s| s.text).collect();
    let steps = steps.join("\n");
    short |= steps.chars().count() > MAX_STEPS;
    let steps: Vec<String> = cut(&steps, MAX_STEPS).lines().map(String::from).collect();
    (!ingredients.is_empty() || !steps.is_empty()).then(|| RecipeDraft {
        name: cut(&text_lines(&recipe["name"]).join(" "), MAX_LINE),
        servings: servings(&recipe["recipeYield"]),
        ingredients,
        steps,
        cut: short,
    })
}

fn cut(text: &str, max: usize) -> String {
    text.chars().take(max).collect()
}

fn text_lines(node: &Value) -> Vec<String> {
    match node {
        Value::String(text) => plain(text).lines().map(squeeze).filter(|l| !l.is_empty()).collect(),
        Value::Array(nodes) => nodes.iter().flat_map(text_lines).collect(),
        Value::Object(_) => {
            let own = text_lines(&node["text"]);
            if !own.is_empty() {
                return own;
            }
            let name = text_lines(&node["name"]).join(" ");
            let inner = text_lines(&node["itemListElement"]);
            let mut lines = match name.trim_end_matches(':') {
                "" => vec![],
                _ if is_a(node, "HowToSection") && inner.is_empty() => vec![],
                title if is_a(node, "HowToSection") => vec![format!("{title}:")],
                _ if inner.is_empty() => vec![name],
                _ => vec![],
            };
            lines.extend(inner);
            lines
        }
        _ => vec![],
    }
}

fn servings(node: &Value) -> Option<u32> {
    let count = match node {
        Value::Array(all) => return all.iter().find_map(servings),
        Value::Number(n) => n.as_f64()?,
        Value::String(text) => {
            let text = plain(text).to_lowercase();
            let start = text.find(|c: char| c.is_ascii_digit() || FRACTIONS.iter().any(|(sign, _)| *sign == c))?;
            let (count, rest) = number(&text[start..])?;
            let mut words = rest.split(|c: char| !c.is_alphabetic()).filter(|w| !w.is_empty() && *w != "bis");
            if !words.next().is_none_or(people) {
                return None;
            }
            count.into()
        }
        _ => return None,
    };
    (count.fract() == 0.0 && (1.0..=MAX_SERVINGS.into()).contains(&count)).then_some(count as u32)
}

fn plain(text: &str) -> String {
    // manche Seiten kodieren doppelt, aus ü wird &amp;uuml;
    let text = unescape(&unescape(text));
    let mut out = String::with_capacity(text.len());
    let mut rest = text.as_str();
    while let Some(at) = rest.find('<') {
        out.push_str(&rest[..at]);
        rest = &rest[at..];
        let tag = rest[1..].trim_start_matches('/');
        if !tag.starts_with(|c: char| c.is_ascii_alphabetic() || c == '!') {
            out.push('<');
            rest = &rest[1..];
            continue;
        }
        let Some(end) = rest.find('>') else { break };
        let name = tag.split(|c: char| !c.is_ascii_alphanumeric()).next().unwrap_or_default();
        if ["br", "p", "li", "div"].iter().any(|b| name.eq_ignore_ascii_case(b)) {
            out.push('\n');
        }
        rest = &rest[end + 1..];
    }
    out.push_str(rest);
    visible(&out)
}

pub fn visible(text: &str) -> String {
    text.chars().filter(|c| !invisible(*c)).collect()
}

pub fn cook_steps(text: &str) -> Vec<CookStep> {
    let mut steps = Vec::new();
    let mut count = 0;
    let mut last = 0;
    for line in text.lines() {
        let mut text = line.trim();
        if let Some((n, rest)) = leading_number(text).filter(|(n, _)| *n == 1 || *n == last + 1) {
            last = n;
            text = rest;
        }
        if text.is_empty() {
            continue;
        }
        let number = (!text.ends_with(':')).then(|| {
            count += 1;
            count
        });
        steps.push(CookStep { number, text: text.into() });
    }
    steps
}

// „1. Rühren“, „1) Rühren“, aber nicht „1.5 l“
fn leading_number(step: &str) -> Option<(u32, &str)> {
    let rest = step.trim_start_matches(|c: char| c.is_ascii_digit());
    let n = step[..step.len() - rest.len()].parse().ok()?;
    let text = rest.strip_prefix(".)").or_else(|| rest.strip_prefix(['.', ')']))?;
    (!text.starts_with(|c: char| c.is_ascii_digit())).then(|| (n, text.trim_start()))
}

// auch was die Leserichtung dreht, sonst zeigt ein Name etwas anderes, als dasteht
fn invisible(c: char) -> bool {
    matches!(
        c,
        '\u{ad}' | '\u{61c}' | '\u{200b}' | '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{2064}'
            | '\u{2066}'..='\u{206f}' | '\u{3164}' | '\u{feff}' | '\u{e0000}'..='\u{e007f}'
    ) || c.is_control() && !c.is_whitespace()
}

const ENTITIES: [(&str, char); 26] = [
    ("amp", '&'),
    ("lt", '<'),
    ("gt", '>'),
    ("quot", '"'),
    ("apos", '\''),
    ("nbsp", ' '),
    ("frac12", '½'),
    ("frac13", '⅓'),
    ("frac14", '¼'),
    ("frac23", '⅔'),
    ("frac34", '¾'),
    ("deg", '°'),
    ("euro", '€'),
    ("ndash", '–'),
    ("mdash", '—'),
    ("hellip", '…'),
    ("bull", '•'),
    ("laquo", '«'),
    ("raquo", '»'),
    ("bdquo", '„'),
    ("ldquo", '“'),
    ("rdquo", '”'),
    ("sbquo", '‚'),
    ("lsquo", '‘'),
    ("rsquo", '’'),
    ("shy", '\u{ad}'),
];

// À bis ÿ, in der Reihenfolge von Unicode
const LATIN: [&str; 64] = [
    "Agrave", "Aacute", "Acirc", "Atilde", "Auml", "Aring", "AElig", "Ccedil", "Egrave", "Eacute", "Ecirc", "Euml",
    "Igrave", "Iacute", "Icirc", "Iuml", "ETH", "Ntilde", "Ograve", "Oacute", "Ocirc", "Otilde", "Ouml", "times",
    "Oslash", "Ugrave", "Uacute", "Ucirc", "Uuml", "Yacute", "THORN", "szlig", "agrave", "aacute", "acirc", "atilde",
    "auml", "aring", "aelig", "ccedil", "egrave", "eacute", "ecirc", "euml", "igrave", "iacute", "icirc", "iuml", "eth",
    "ntilde", "ograve", "oacute", "ocirc", "otilde", "ouml", "divide", "oslash", "ugrave", "uacute", "ucirc", "uuml",
    "yacute", "thorn", "yuml",
];

fn entity(name: &str) -> Option<char> {
    match name.strip_prefix('#') {
        Some(code) => char::from_u32(match code.strip_prefix(['x', 'X']) {
            Some(hex) => u32::from_str_radix(hex, 16).ok()?,
            None => code.parse().ok()?,
        }),
        None => ENTITIES
            .iter()
            .find(|(known, _)| *known == name)
            .map(|(_, sign)| *sign)
            .or_else(|| ('À'..='ÿ').zip(LATIN).find(|(_, known)| *known == name).map(|(sign, _)| sign)),
    }
}

fn unescape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find('&') {
        out.push_str(&rest[..at]);
        rest = &rest[at + 1..];
        let end = rest.bytes().take(10).position(|b| b == b';');
        match end.and_then(|end| Some((entity(&rest[..end])?, end))) {
            Some((sign, end)) => {
                out.push(sign);
                rest = &rest[end + 1..];
            }
            None => out.push('&'),
        }
    }
    out.push_str(rest);
    out
}

fn parse_food(line: &str) -> Option<(&str, &str, f32)> {
    let mut cells = line.split('\t');
    Some((cells.next()?, cells.next()?, cells.next()?.parse().ok()?))
}

fn grams100(cell: &str) -> Option<f32> {
    if cell == "TR" { Some(0.0) } else { cell.parse().ok() }
}

fn food_hit(line: &str) -> Option<FoodHit> {
    let (key, name, kcal100) = parse_food(line)?;
    let mut cells = line.split('\t').skip(3);
    let mut next = || cells.next().and_then(grams100);
    let macros100 = Macros { protein: next(), fat: next(), carbs: next() };
    Some(FoodHit { key: key.into(), name: name.into(), kcal100, macros100 })
}

pub fn food_by_key(key: &str) -> Option<FoodHit> {
    food_by_key_in(BLS, key)
}

pub fn food_by_key_in(table: &str, key: &str) -> Option<FoodHit> {
    food_hit(table.lines().find(|line| line.split('\t').next() == Some(key))?)
}

pub fn food_search(text: &str) -> Vec<FoodHit> {
    food_search_in(BLS, EVERYDAY, text)
}

pub fn food_search_in(table: &str, everyday: &str, text: &str) -> Vec<FoodHit> {
    let hits = hits_in(table, everyday, &name_key(text));
    if !hits.is_empty() {
        return hits;
    }
    // „2 Dosen Bohnen“ und „Bohnen aus der Dose“ stehen unter „Bohnen“
    let line = ingredient_line(text);
    hits_in(table, everyday, &name_key(line.name.strip_suffix(TINNED).unwrap_or(&line.name)))
}

fn hits_in(table: &str, everyday: &str, wanted: &str) -> Vec<FoodHit> {
    if wanted.is_empty() {
        return vec![];
    }
    let mut usual: Vec<(bool, &str)> = everyday
        .lines()
        .filter_map(|line| {
            let (word, key) = line.split_once('\t')?;
            let word = name_key(word);
            let begun = word.starts_with(wanted) && wanted.chars().count() >= EVERYDAY_LETTERS;
            (word == wanted || begun).then_some((word != wanted, key))
        })
        .collect();
    usual.sort_by_key(|(begun, _)| *begun);
    let mut hits: Vec<_> = table
        .lines()
        .filter_map(|line| {
            let (key, name, _) = parse_food(line)?;
            if let Some(at) = usual.iter().position(|(_, k)| *k == key) {
                return Some(((0, at, key), line));
            }
            let lower = name.to_lowercase();
            let rank = lower
                .match_indices(wanted)
                .map(|(at, _)| match lower[..at].chars().next_back() {
                    None => 1,
                    Some(before) if !before.is_alphanumeric() => 2,
                    _ => 3,
                })
                .min()?;
            Some(((rank, name.chars().count(), key), line))
        })
        .collect();
    hits.sort_by_key(|(rank, _)| *rank);
    hits.into_iter().take(MAX_HITS).filter_map(|(_, line)| food_hit(line)).collect()
}

pub fn merge_shopping(list: &[ShopRow], needs: &[ShopNeed], dish_servings: u32, servings: f32) -> Vec<ShopChange> {
    if !(servings.is_finite() && servings > 0.0) || dish_servings == 0 {
        return vec![];
    }
    let factor = servings / dish_servings as f32;
    let mut changes: Vec<ShopChange> = Vec::new();
    for need in needs {
        let amount = need.amount.map(|a| a * factor);
        let fits = |grocery_id: &str, has: Option<f32>, unit| {
            grocery_id == need.grocery_id && unit == need.unit && has.is_some() == amount.is_some()
        };
        if let Some(c) = changes.iter_mut().find(|c| fits(&c.grocery_id, c.amount, c.unit)) {
            c.amount = c.amount.zip(amount).map(|(a, b)| a + b);
            continue;
        }
        let row = list.iter().find(|r| !r.done && fits(&r.grocery_id, r.amount, r.unit));
        if row.is_some() && amount.is_none() {
            continue;
        }
        changes.push(ShopChange {
            id: row.map(|r| r.id.clone()),
            grocery_id: need.grocery_id.clone(),
            amount: amount.map(|a| a + row.and_then(|r| r.amount).unwrap_or(0.0)),
            unit: need.unit,
        });
    }
    changes
}

pub fn grams(amount: Option<f32>, unit: Option<Unit>, piece_g: Option<f32>) -> Option<f32> {
    let each = match unit? {
        Unit::G | Unit::Ml => 1.0,
        Unit::Tbsp => 15.0,
        Unit::Tsp => 5.0,
        Unit::Piece => piece_g?,
        Unit::Pinch | Unit::Pack => return None,
    };
    Some(amount? * each)
}

fn sane(x: f32) -> bool {
    x.is_finite() && x >= 0.0
}

fn pot_sum(parts: impl Iterator<Item = (Option<f32>, Option<f32>)>) -> (Option<f32>, Vec<usize>) {
    let known: Vec<Option<f32>> = parts
        .map(|(g, per100)| Some(g.filter(|g| sane(*g))? * (per100.filter(|n| sane(*n))? / 100.0)).filter(|n| sane(*n)))
        .collect();
    let sum = known.iter().flatten().copied().reduce(|a, b| a + b).filter(|n| sane(*n));
    (sum, known.iter().enumerate().filter(|(_, n)| n.is_none()).map(|(at, _)| at).collect())
}

pub fn pot_kcal(parts: &[PotPart]) -> PotKcal {
    let (kcal, missing) = pot_sum(parts.iter().map(|p| (p.grams, p.kcal100)));
    PotKcal { kcal, missing }
}

/// Was 0 kcal hat, hat auch von keinem der drei etwas.
pub fn known_macros(kcal100: Option<f32>, per100: Macros<Option<f32>>) -> Macros<Option<f32>> {
    let none = kcal100.filter(|kcal| *kcal == 0.0);
    Macros::each(|pick| pick(&per100).or(none))
}

pub fn pot_macros(parts: &[MacroPart]) -> Macros<PotGrams> {
    Macros::each(|pick| {
        let (grams, missing) = pot_sum(parts.iter().map(|p| (p.grams, *pick(&p.per100))));
        PotGrams { grams, missing }
    })
}

fn eaten<P>(all: Option<f32>, missing: &[usize], pot: &Pot<P>, share: f32, kind: ShareKind) -> MealKcal {
    let Some(all) = all.filter(|_| sane(share)) else {
        return MealKcal::Unknown;
    };
    let whole = match (kind, pot.weight_g) {
        (ShareKind::Portion, _) => pot.servings,
        (ShareKind::Fraction, _) if share > 1.0 => return MealKcal::Unknown,
        (ShareKind::Fraction, _) => 1.0,
        (ShareKind::Grams, Some(weight)) if weight > 0 => weight as f32,
        (ShareKind::Grams, _) => return MealKcal::NeedsWeight,
    };
    let part = all * (share / whole);
    if !(sane(whole) && sane(part)) {
        return MealKcal::Unknown;
    }
    MealKcal::Range(KcalRange { min: part, max: part, at_least: !missing.is_empty() })
}

pub fn meal_kcal(pot: &Pot, share: f32, kind: ShareKind) -> MealKcal {
    let PotKcal { kcal, missing } = pot_kcal(&pot.parts);
    eaten(kcal, &missing, pot, share, kind)
}

pub fn meal_macros(pot: &Pot<MacroPart>, share: f32, kind: ShareKind) -> Macros<MealGrams> {
    let sums = pot_macros(&pot.parts);
    Macros::each(|pick| {
        let PotGrams { grams, missing } = pick(&sums);
        eaten(*grams, missing, pot, share, kind)
    })
}

fn spread(low: u32, high: u32) -> (f64, f64) {
    let (low, high) = (f64::from(low.min(high)), f64::from(low.max(high)));
    let middle = (low + high) / 2.0;
    (low.min(middle * (1.0 - PHOTO_SPREAD)), high.max(middle * (1.0 + PHOTO_SPREAD)))
}

pub fn photo_range(low: u32, high: u32) -> KcalRange {
    let (min, max) = spread(low, high);
    KcalRange { min: (((min + 0.001) / 10.0).floor() * 10.0) as f32, max: tens_up(max) as f32, at_least: false }
}

pub fn photo_grams(low: u32, high: u32) -> GramRange {
    let (min, max) = spread(low, high);
    GramRange { min: (min + 0.001).floor() as f32, max: (max - 0.001).ceil() as f32, at_least: false }
}

fn tens(kcal: f64) -> u32 {
    (((kcal + 0.001) / 10.0).round() * 10.0) as u32
}

fn whole(grams: f64) -> u32 {
    (grams + 0.001).round() as u32
}

fn whole_down(grams: f64) -> u32 {
    (grams + 0.001).floor() as u32
}

// aus einer Spanne wird eine Zahl, lieber etwas zu hoch als zu niedrig
fn likely(range: &KcalRange) -> f64 {
    let (min, max) = (f64::from(range.min), f64::from(range.max));
    min + (max - min) * 0.75
}

fn day_range(meals: &[Option<KcalRange>], round: fn(f64) -> u32) -> (u32, u32, u32) {
    let known = || meals.iter().flatten().filter(|k| sane(k.min) && sane(k.max));
    let sum = round(known().map(likely).sum());
    (sum, sum, (meals.len() - known().filter(|k| !k.at_least).count()) as u32)
}

pub fn day_sum(meals: &[Option<KcalRange>], goal: Option<u32>) -> DaySum {
    let (min, max, unknown) = day_range(meals, tens);
    DaySum { min, max, unknown, over: goal.filter(|goal| min > *goal).map(|goal| min - goal) }
}

pub fn day_macros(meals: &[Macros<Option<GramRange>>]) -> Macros<DayGrams> {
    Macros::each(|pick| {
        let ranges: Vec<_> = meals.iter().map(|m| *pick(m)).collect();
        let (min, max, unknown) = day_range(&ranges, whole);
        // „mindestens“ wird abgerundet, damit es nicht über der bekannten Summe liegt
        let min = if unknown > 0 { day_range(&ranges, whole_down).0 } else { min };
        DayGrams { min, max, unknown }
    })
}

fn average(known: &[(u32, u32)], round: fn(f64) -> u32) -> Option<DayAverage> {
    if known.len() < 2 {
        return None;
    }
    let mean = |end: fn(&(u32, u32)) -> u32| {
        round(known.iter().map(|d| f64::from(end(d))).sum::<f64>() / known.len() as f64)
    };
    Some(DayAverage { days: known.len() as u32, min: mean(|d| d.0), max: mean(|d| d.1) })
}

/// Nur Tage, an denen alles bekannt ist; ein einzelner ist kein Schnitt.
pub fn day_average(days: &[DaySum]) -> Option<DayAverage> {
    let known: Vec<_> = days.iter().filter(|d| d.unknown == 0 && d.max > 0).map(|d| (d.min, d.max)).collect();
    average(&known, tens)
}

/// Ein Tag, der von allen dreien 0 g hat, zählt nicht, wie einer mit 0 kcal bei den Kalorien.
pub fn macro_average(days: &[Macros<DayGrams>]) -> Macros<Option<DayAverage>> {
    let eaten: Vec<_> =
        days.iter().filter(|d| [&d.protein, &d.fat, &d.carbs].iter().any(|g| g.max > 0 || g.unknown > 0)).collect();
    Macros::each(|pick| {
        let known: Vec<_> =
            eaten.iter().map(|d| pick(d)).filter(|g| g.unknown == 0).map(|g| (g.min, g.max)).collect();
        average(&known, whole)
    })
}

fn tens_up(kcal: f64) -> u32 {
    (((kcal - 0.001) / 10.0).ceil() * 10.0) as u32
}

fn rest_kcal(input: &NeedInput) -> Option<f64> {
    let kg = f64::from(input.weight_kg.filter(|kg| kg.is_finite() && *kg > 0.0)?);
    let cm = f64::from(input.height_cm.filter(|cm| *cm > 0)?);
    let base = match input.formula? {
        Formula::M => 5.0,
        Formula::F => -161.0,
    };
    Some(10.0 * kg + 6.25 * cm - 5.0 * f64::from(input.age?) + base).filter(|rest| *rest > 0.0)
}

fn is_thin(input: &NeedInput) -> bool {
    let bmi = input.weight_kg.zip(input.height_cm).map(|(kg, cm)| f64::from(kg) / (f64::from(cm) / 100.0).powi(2));
    bmi.is_some_and(|bmi| bmi < THIN_BMI)
}

pub fn need(input: &NeedInput) -> Need {
    let Some(rest) = rest_kcal(input) else {
        return Need { rest: None, daily: None, floor: FLOOR_KCAL, goal: None };
    };
    let activity = input.activity.filter(|a| a.is_finite() && *a >= 1.0).map(f64::from);
    let least = if is_thin(input) { rest * activity.unwrap_or(LEAST_ACTIVITY) } else { rest };
    // weniger als der Körper in Ruhe braucht, darf kein Ziel sein
    let floor = tens_up(least).max(FLOOR_KCAL);
    let daily = activity.map(|a| tens_up(rest * a));
    Need { rest: Some(tens_up(rest)), daily, floor, goal: daily.map(|kcal| kcal.max(floor)) }
}

/// Unter einem BMI von 18,5 gibt es „Abnehmen“ nicht.
pub fn may_lose(input: &NeedInput) -> bool {
    !is_thin(input)
}

pub fn aim_goal(input: &NeedInput, aim: Aim) -> Option<AimGoal> {
    let Need { daily, floor, .. } = need(input);
    let kcal = match aim {
        Aim::Keep => daily?,
        Aim::Lose if !may_lose(input) => return None,
        Aim::Lose => daily?.saturating_sub(AIM_KCAL),
        Aim::Gain => daily?.saturating_add(AIM_KCAL),
    };
    Some(AimGoal { kcal: kcal.max(floor), floored: kcal < floor })
}

/// Wofür ein gespeichertes Ziel gewählt war. Mit dem Gewicht wandert der Bedarf, deshalb gilt das nächstliegende.
pub fn aim_of(goal: Option<u32>, input: &NeedInput) -> Aim {
    let off = |aim| Some(aim_goal(input, aim)?.kcal.abs_diff(goal?));
    let near = [Aim::Keep, Aim::Lose, Aim::Gain].into_iter().filter_map(|aim| Some((off(aim)?, aim)));
    near.filter(|(off, _)| *off <= AIM_KCAL / 2).min_by_key(|(off, _)| *off).map_or(Aim::Keep, |(_, aim)| aim)
}

pub fn ean(digits: &str) -> Ean {
    let code = match digits.len() {
        12 => format!("0{digits}"),
        8 | 13 => digits.into(),
        _ => return Ean::Invalid,
    };
    if !code.bytes().all(|b| b.is_ascii_digit()) {
        return Ean::Invalid;
    }
    let sum: u32 = code.bytes().rev().zip([1, 3].into_iter().cycle()).map(|(b, w)| u32::from(b - b'0') * w).sum();
    if !sum.is_multiple_of(10) {
        Ean::Invalid
    } else if code.len() == 13 && (code.starts_with("02") || code.starts_with('2')) {
        Ean::Store
    } else {
        Ean::Product(code)
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;
    use std::fs;
    use std::path::Path;
    use std::time::{Duration, Instant};

    use serde::Deserialize;
    use serde_json::json;

    use super::*;
    use crate::motivation::tests::day;
    use crate::stash::ready_food;
    use crate::stash::tests::{StashRow, ready_json, stash};
    use crate::stats::tests::close;

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        call: String,
        args: Value,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct SuggestArgs {
        today: String,
        effort: String,
        dishes: Vec<(String, String)>,
        meals: Vec<(String, Option<String>, Option<u8>)>,
        plan: Vec<(String, String)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct RowArgs {
        now: String,
        drive: Option<u8>,
        #[serde(default)]
        quiet: bool,
        dishes: Vec<(String, String)>,
        meals: Vec<(String, Option<String>, Option<u8>)>,
        #[serde(default)]
        plan: Vec<(String, String)>,
        #[serde(default)]
        pots: Vec<(String, String)>,
        #[serde(default)]
        dismissed: bool,
        #[serde(default)]
        others_visible: bool,
        #[serde(default)]
        stash: Vec<StashRow>,
        /// dish, cooked, fridge_days
        #[serde(default)]
        ready: Vec<(String, Option<String>, u8)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct StatsArgs {
        from: String,
        today: String,
        /// id, name, deleted
        dishes: Vec<(String, String, bool)>,
        /// day, name, dish_id, liked
        meals: Vec<(String, String, Option<String>, Option<u8>)>,
    }

    /// id, raw, amount, unit, name, grocery_id, grams
    type Row = (Option<String>, String, Option<f32>, Option<String>, String, Option<String>, Option<f32>);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct MatchArgs {
        old: Vec<Row>,
        text: String,
    }

    /// id, grocery_id, amount, unit, done
    type ListRow = (String, String, Option<f32>, Option<String>, bool);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ShopArgs {
        list: Vec<ListRow>,
        needs: Vec<(String, Option<f32>, Option<String>)>,
        dish_servings: u32,
        servings: f32,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PotArgs {
        parts: Vec<(Option<f32>, Option<f32>)>,
        servings: f32,
        weight_g: Option<u32>,
        share: f32,
        kind: String,
    }

    /// Eiweiß, Fett, Kohlenhydrate je 100 g
    type MacroRow = (Option<f32>, [Option<f32>; 3]);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct MacroPotArgs {
        parts: Vec<MacroRow>,
        servings: f32,
        weight_g: Option<u32>,
        share: f32,
        kind: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct MacroMeal {
        protein: Option<(f32, f32, bool)>,
        fat: Option<(f32, f32, bool)>,
        carbs: Option<(f32, f32, bool)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct NeedArgs {
        weight_kg: Option<f32>,
        height_cm: Option<u32>,
        age: Option<u32>,
        formula: Option<String>,
        activity: Option<f32>,
    }

    fn need_input(a: NeedArgs) -> NeedInput {
        let formula = a.formula.map(|f| if f == "m" { Formula::M } else { Formula::F });
        NeedInput { weight_kg: a.weight_kg, height_cm: a.height_cm, age: a.age, formula, activity: a.activity }
    }

    fn effort(name: &str) -> Effort {
        match name {
            "none" => Effort::None,
            "quick" => Effort::Quick,
            "cook" => Effort::Cook,
            _ => panic!("kein Aufwand: {name}"),
        }
    }

    const UNIT_NAMES: [(&str, Unit); 7] = [
        ("g", Unit::G),
        ("ml", Unit::Ml),
        ("piece", Unit::Piece),
        ("tbsp", Unit::Tbsp),
        ("tsp", Unit::Tsp),
        ("pinch", Unit::Pinch),
        ("pack", Unit::Pack),
    ];

    fn unit(name: &Option<String>) -> Option<Unit> {
        let name = name.as_ref()?;
        Some(UNIT_NAMES.iter().find(|(n, _)| n == name).unwrap_or_else(|| panic!("keine Einheit: {name}")).1)
    }

    fn unit_name(unit: Option<Unit>) -> Option<&'static str> {
        UNIT_NAMES.iter().find(|(_, u)| Some(*u) == unit).map(|(name, _)| *name)
    }

    fn dishes(rows: &[(String, String)]) -> Vec<DishFact> {
        rows.iter().map(|(id, e)| DishFact { id: id.clone(), effort: effort(e) }).collect()
    }

    fn meals(rows: &[(String, Option<String>, Option<u8>)]) -> Vec<MealFact> {
        rows.iter()
            .map(|(d, dish_id, liked)| MealFact { day: day(d), dish_id: dish_id.clone(), liked: *liked })
            .collect()
    }

    fn dish_days(rows: &[(String, String)]) -> Vec<DishDay> {
        rows.iter().map(|(d, dish_id)| DishDay { day: day(d), dish_id: dish_id.clone() }).collect()
    }

    fn parts(rows: &[(Option<f32>, Option<f32>)]) -> Vec<PotPart> {
        rows.iter().map(|(grams, kcal100)| PotPart { grams: *grams, kcal100: *kcal100 }).collect()
    }

    fn suggestion(s: &Suggestion) -> Value {
        json!([s.dish_id, s.last_day.map(|d| d.to_string())])
    }

    fn page(file: &str) -> String {
        fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/food/pages").join(file)).unwrap()
    }

    fn take<T: serde::de::DeserializeOwned>(args: Value) -> T {
        serde_json::from_value(args).unwrap()
    }

    fn share_kind(name: &str) -> ShareKind {
        match name {
            "portion" => ShareKind::Portion,
            "fraction" => ShareKind::Fraction,
            "grams" => ShareKind::Grams,
            other => panic!("kein Anteil: {other}"),
        }
    }

    fn meal(args: Value) -> MealKcal {
        let a: PotArgs = take(args);
        let pot = Pot { parts: parts(&a.parts), servings: a.servings, weight_g: a.weight_g };
        meal_kcal(&pot, a.share, share_kind(&a.kind))
    }

    fn macro_parts(rows: &[MacroRow]) -> Vec<MacroPart> {
        rows.iter()
            .map(|&(grams, [protein, fat, carbs])| MacroPart { grams, per100: Macros { protein, fat, carbs } })
            .collect()
    }

    fn macro_meal(args: Value) -> Macros<MealGrams> {
        let a: MacroPotArgs = take(args);
        let pot = Pot { parts: macro_parts(&a.parts), servings: a.servings, weight_g: a.weight_g };
        meal_macros(&pot, a.share, share_kind(&a.kind))
    }

    fn macros_json<T>(m: &Macros<T>, show: impl Fn(&T) -> Value) -> Value {
        json!({ "protein": show(&m.protein), "fat": show(&m.fat), "carbs": show(&m.carbs) })
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "suggest" => {
                let a: SuggestArgs = take(args);
                let (dishes, meals, plan) = (dishes(&a.dishes), meals(&a.meals), dish_days(&a.plan));
                suggest(&dishes, &meals, &plan, day(&a.today), effort(&a.effort)).iter().map(suggestion).collect()
            }
            "food_row" => {
                let a: RowArgs = take(args);
                let input = FoodRowInput {
                    now: a.now.parse().unwrap(),
                    tz: BERLIN,
                    day_start: clock(4 * 60),
                    drive: a.drive,
                    quiet: a.quiet,
                    dishes: dishes(&a.dishes),
                    meals: meals(&a.meals),
                    plan: dish_days(&a.plan),
                    pots: dish_days(&a.pots),
                    dismissed: a.dismissed,
                    others_visible: a.others_visible,
                    stash: ready_food(&stash(&a.stash)),
                    ready: a
                        .ready
                        .iter()
                        .map(|(id, cooked, fridge_days)| ReadyDish {
                            dish_id: id.clone(),
                            cooked: cooked.as_deref().map(day),
                            fridge_days: *fridge_days,
                        })
                        .collect(),
                };
                match food_row(&input) {
                    None => Value::Null,
                    Some(FoodRow::Planned(id)) => json!({ "planned": id }),
                    Some(FoodRow::Warm(id)) => json!({ "warm": id }),
                    Some(FoodRow::Idea(s)) => json!({ "idea": suggestion(&s) }),
                    Some(FoodRow::Stash(ready)) => json!({ "stash": ready_json(&ready) }),
                }
            }
            "dish_stats" => {
                let a: StatsArgs = take(args);
                let dishes: Vec<KnownDish> =
                    a.dishes.into_iter().map(|(id, name, deleted)| KnownDish { id, name, deleted }).collect();
                let meals: Vec<Eaten> = a
                    .meals
                    .into_iter()
                    .map(|(d, name, dish_id, liked)| Eaten { day: day(&d), name, dish_id, liked })
                    .collect();
                let stats = dish_stats(&meals, &dishes, day(&a.from), day(&a.today));
                let often: Vec<Value> = stats
                    .often
                    .iter()
                    .map(|c| json!([c.name, c.dish_id, c.times, c.last_day.to_string(), c.ratings, c.liked, c.share]))
                    .collect();
                let favorites: Vec<&String> = stats.favorites.iter().map(|c| &c.name).collect();
                json!({ "often": often, "favorites": favorites })
            }
            "ingredient_line" => take::<Vec<String>>(args["lines"].clone())
                .iter()
                .map(|line| {
                    let l = ingredient_line(line);
                    json!([l.amount, unit_name(l.unit), l.name])
                })
                .collect(),
            "match_ingredients" => {
                let a: MatchArgs = take(args);
                let old: Vec<Ingredient> = a
                    .old
                    .into_iter()
                    .map(|(id, raw, amount, u, name, grocery_id, grams)| Ingredient {
                        id,
                        raw,
                        name,
                        amount,
                        unit: unit(&u),
                        grocery_id,
                        grams,
                    })
                    .collect();
                match_ingredients(&old, &a.text)
                    .iter()
                    .map(|i| json!([i.id, i.raw, i.amount, unit_name(i.unit), i.name, i.grocery_id, i.grams]))
                    .collect()
            }
            "recipe_from_html" => recipe_from_html(&page(args["page"].as_str().unwrap())).map_or(
                Value::Null,
                |d| json!({ "name": d.name, "servings": d.servings, "ingredients": d.ingredients, "steps": d.steps }),
            ),
            "food_search" => {
                let rows: Vec<(String, String, f32)> = take(args["table"].clone());
                let table: String = rows.iter().map(|(key, name, kcal)| format!("{key}\t{name}\t{kcal}\n")).collect();
                let everyday: String = args.get("everyday").map_or(String::new(), |usual| {
                    let usual: Vec<(String, String)> = take(usual.clone());
                    usual.iter().map(|(word, key)| format!("{word}\t{key}\n")).collect()
                });
                food_search_in(&table, &everyday, args["text"].as_str().unwrap())
                    .iter()
                    .map(|h| json!([h.key, h.name, h.kcal100]))
                    .collect()
            }
            "merge_shopping" => {
                let a: ShopArgs = take(args);
                let list: Vec<ShopRow> = a
                    .list
                    .into_iter()
                    .map(|(id, grocery_id, amount, u, done)| ShopRow { id, grocery_id, amount, unit: unit(&u), done })
                    .collect();
                let needs: Vec<ShopNeed> = a
                    .needs
                    .into_iter()
                    .map(|(grocery_id, amount, u)| ShopNeed { grocery_id, amount, unit: unit(&u) })
                    .collect();
                merge_shopping(&list, &needs, a.dish_servings, a.servings)
                    .iter()
                    .map(|c| json!([c.id, c.grocery_id, c.amount, unit_name(c.unit)]))
                    .collect()
            }
            "grams" => take::<Vec<(Option<f32>, Option<String>, Option<f32>)>>(args["amounts"].clone())
                .iter()
                .map(|(amount, u, piece_g)| json!(grams(*amount, unit(u), *piece_g)))
                .collect(),
            "pot_kcal" => {
                let pot = pot_kcal(&parts(&take::<Vec<_>>(args["parts"].clone())));
                json!({ "kcal": pot.kcal, "missing": pot.missing })
            }
            "meal_kcal" => match meal(args) {
                MealKcal::Range(k) => json!({ "min": k.min, "max": k.max, "at_least": k.at_least }),
                MealKcal::NeedsWeight => json!("needs_weight"),
                MealKcal::Unknown => json!("unknown"),
            },
            "day_sum" => {
                let mut meals: Vec<Option<KcalRange>> = take::<Vec<Option<(f32, f32, bool)>>>(args["meals"].clone())
                    .into_iter()
                    .map(|k| k.map(|(min, max, at_least)| KcalRange { min, max, at_least }))
                    .collect();
                if let Some(pots) = args.get("pots") {
                    meals.extend(take::<Vec<Value>>(pots.clone()).into_iter().map(|pot| match meal(pot) {
                        MealKcal::Range(k) => Some(k),
                        MealKcal::NeedsWeight | MealKcal::Unknown => None,
                    }));
                }
                let sum = day_sum(&meals, take(args["goal"].clone()));
                json!({ "min": sum.min, "max": sum.max, "unknown": sum.unknown, "over": sum.over })
            }
            "pot_macros" => {
                let pot = pot_macros(&macro_parts(&take::<Vec<_>>(args["parts"].clone())));
                macros_json(&pot, |p| json!([p.grams, p.missing]))
            }
            "known_macros" => {
                let [protein, fat, carbs] = take(args["per100"].clone());
                macros_json(&known_macros(take(args["kcal100"].clone()), Macros { protein, fat, carbs }), |g| json!(g))
            }
            "meal_macros" => macros_json(&macro_meal(args), |m| match m {
                MealGrams::Range(g) => json!([g.min, g.max, g.at_least]),
                MealGrams::NeedsWeight => json!("needs_weight"),
                MealGrams::Unknown => json!("unknown"),
            }),
            "day_macros" => {
                let range = |g: Option<(f32, f32, bool)>| {
                    let (min, max, at_least) = g?;
                    Some(GramRange { min, max, at_least })
                };
                let known = |m| match m {
                    MealGrams::Range(g) => Some(g),
                    MealGrams::NeedsWeight | MealGrams::Unknown => None,
                };
                let mut meals: Vec<Macros<Option<GramRange>>> = take::<Vec<MacroMeal>>(args["meals"].clone())
                    .into_iter()
                    .map(|m| Macros { protein: range(m.protein), fat: range(m.fat), carbs: range(m.carbs) })
                    .collect();
                if let Some(pots) = args.get("pots") {
                    meals.extend(take::<Vec<Value>>(pots.clone()).into_iter().map(|pot| {
                        let m = macro_meal(pot);
                        Macros { protein: known(m.protein), fat: known(m.fat), carbs: known(m.carbs) }
                    }));
                }
                macros_json(&day_macros(&meals), |g| json!([g.min, g.max, g.unknown]))
            }
            "photo_grams" => take::<Vec<(u32, u32)>>(args["seen"].clone())
                .iter()
                .map(|(low, high)| {
                    let g = photo_grams(*low, *high);
                    json!([g.min, g.max, g.at_least])
                })
                .collect(),
            "macro_average" => {
                let gram = |(min, max, unknown)| DayGrams { min, max, unknown };
                let days: Vec<_> = take::<Vec<[(u32, u32, u32); 3]>>(args["days"].clone())
                    .into_iter()
                    .map(|[p, f, c]| Macros { protein: gram(p), fat: gram(f), carbs: gram(c) })
                    .collect();
                macros_json(&macro_average(&days), |a| json!(a.map(|a| (a.days, a.min, a.max))))
            }
            "food_macros" => {
                let table: String = take::<Vec<Vec<Value>>>(args["table"].clone())
                    .iter()
                    .map(|row| {
                        let cells: Vec<String> =
                            row.iter().map(|cell| cell.as_str().map_or(cell.to_string(), String::from)).collect();
                        cells.join("\t") + "\n"
                    })
                    .collect();
                let show = |h: &FoodHit| {
                    json!([h.key, h.kcal100, [h.macros100.protein, h.macros100.fat, h.macros100.carbs]])
                };
                match args.get("keys") {
                    Some(keys) => take::<Vec<String>>(keys.clone())
                        .iter()
                        .map(|key| food_by_key_in(&table, key).as_ref().map_or(Value::Null, show))
                        .collect(),
                    None => food_search_in(&table, "", args["text"].as_str().unwrap()).iter().map(show).collect(),
                }
            }
            "aims" => {
                let body = need_input(take(args));
                let goals = [Aim::Keep, Aim::Lose, Aim::Gain].map(|aim| aim_goal(&body, aim));
                json!(goals.map(|g| g.map(|g| (g.kcal, g.floored))))
            }
            "aim_of" => {
                let body = need_input(take(args["body"].clone()));
                let goals: Vec<Option<u32>> = take(args["goals"].clone());
                let names = goals.into_iter().map(|goal| match aim_of(goal, &body) {
                    Aim::Keep => "keep",
                    Aim::Lose => "lose",
                    Aim::Gain => "gain",
                });
                json!(names.collect::<Vec<_>>())
            }
            "day_average" => {
                let days: Vec<(u32, u32, u32)> = take(args["days"].clone());
                let sums: Vec<_> =
                    days.into_iter().map(|(min, max, unknown)| DaySum { min, max, unknown, over: None }).collect();
                json!(day_average(&sums).map(|a| (a.days, a.min, a.max)))
            }
            "need" => {
                let n = need(&need_input(take(args)));
                json!({ "rest": n.rest, "daily": n.daily, "floor": n.floor, "goal": n.goal })
            }
            "ean" => take::<Vec<String>>(args["codes"].clone())
                .iter()
                .map(|code| match ean(code) {
                    Ean::Product(code) => json!(code),
                    Ean::Store => json!("store"),
                    Ean::Invalid => json!("invalid"),
                })
                .collect(),
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/food");
        let mut paths: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|ext| ext == "json"))
            .collect();
        paths.sort();
        assert_eq!(paths.len(), 217);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(&case.call, case.args);
            if !close(&got, &case.expect) {
                fails.push(format!("{name} ({}): ist {got}, erwartet {}", case.fall, case.expect));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    fn ld(json: &str) -> String {
        format!("<script type=\"application/ld+json\">{json}</script>")
    }

    #[test]
    fn kaputte_seiten_ergeben_kein_rezept() {
        for html in [
            "",
            "<",
            "<script",
            "<script>",
            "<script type=\"application/ld+json\">",
            "</script><script type=application/ld+json></script>",
            "<script type=application/ld+json>}{</script>",
            "<script type=application/ld+json>[</script>",
            "<script type=application/ld+json>{\"@type\":\"Recipe\"}</script>",
            "<script type=application/ld+json>{\"@type\":7,\"@graph\":{\"@graph\":null}}</script>",
            "<script type=application/ld+json>{\"@type\":\"Recipe\",\"recipeIngredient\":[1,null,{},[\" \"]]}</script>",
            "ÄÖ<ſcript type=application/ld+json>{\"@type\":\"Recipe\",\"recipeIngredient\":\"1 Ei\"}</script>",
        ] {
            assert_eq!(recipe_from_html(html), None, "{html}");
        }
    }

    #[test]
    fn lesbar_trotz_kleiner_fehler() {
        let egg = r#"{"@type":"Recipe","recipeIngredient":["1 Ei"]}"#;
        for json in [
            format!("\u{feff}{egg}"),
            format!("\u{feff} [{egg}]"),
            format!("{egg};"),
            format!("[{egg}] ;\n"),
            format!("<!-- {egg} -->"),
            r#"{"@type":"Recipe","recipeIngredient":null,"ingredients":["1 Ei"]}"#.into(),
            r#"{"@type":"Recipe","recipeIngredient":[],"ingredients":"1 Ei"}"#.into(),
            r#"{"@type":"Recipe","recipeIngredient":["<br>"],"ingredients":"1 Ei"}"#.into(),
        ] {
            assert_eq!(recipe_from_html(&ld(&json)).map(|d| d.ingredients), Some(vec!["1 Ei".into()]), "{json}");
        }
    }

    #[test]
    fn grosse_und_tiefe_eingaben_bleiben_schnell() {
        const N: usize = 400_000;
        let soup = |text: &str| ld(&format!("{{\"@type\":\"Recipe\",\"recipeIngredient\":[\"1 Ei\",\"{text}\"]}}"));
        let begin = Instant::now();
        for html in [
            "<script".repeat(N),
            "<script>".repeat(N),
            "<script></script>".repeat(N / 4),
            ld("{}").repeat(N / 8),
            ld(&"[".repeat(N)),
            ld(&format!("{}{}", "[".repeat(N), "]".repeat(N))),
            ld(&format!("{}{}", "{\"@graph\":".repeat(N / 4), "}".repeat(N / 4))),
            ld(&format!("[{}0]", "0,".repeat(N))),
        ] {
            assert_eq!(recipe_from_html(&html), None);
        }
        let angles = "<".repeat(3 * N) + ">";
        assert_eq!(plain(&angles), angles);
        for text in ["<a", "</", "&", "&#", "<br>", "ä", "< "] {
            let draft = recipe_from_html(&soup(&text.repeat(N))).unwrap();
            assert_eq!(draft.ingredients[0], "1 Ei");
            assert!(draft.ingredients.iter().all(|l| l.chars().count() <= MAX_LINE), "{text}");
        }
        assert_eq!(recipe_from_html(&(soup("Salz") + &" ".repeat(3 * MAX_PAGE))), None);
        for line in ["1", "½", "1,", "1/", "2-", "9 ", "ä", " "] {
            assert_eq!(ingredient_line(&line.repeat(N)).amount, None, "{line}");
        }
        assert!(begin.elapsed() < Duration::from_secs(20), "{:?}", begin.elapsed());
    }

    #[test]
    fn zeichen_aus_html() {
        for (html, text) in [
            ("&frac13; &frac23; &euro; &sbquo;a&lsquo; &laquo;b&raquo; &bull;", "⅓ ⅔ € ‚a‘ «b» •"),
            ("Ma&icirc;tre &Agrave;&aring;&AElig;&oslash;&yuml;&thorn;&ETH;", "Maître ÀåÆøÿþÐ"),
            ("K&auml;se &times; 2 &divide; 3, gro&szlig;", "Käse × 2 ÷ 3, groß"),
            ("R&amp;uuml;hren &amp;amp; &amp;#189; &amp;lt;b&amp;gt;fertig&amp;lt;/b&amp;gt;", "Rühren & ½ fertig"),
            ("&foo; &amp;foo; & &", "&foo; &foo; & &"),
            ("a < b > c </ d <3 </p>e<br/>f<!-- g -->h<a", "a < b > c </ d <3 \ne\nfh<a"),
        ] {
            assert_eq!(plain(html), text, "{html}");
        }
    }

    #[test]
    fn unsichtbares_faellt_weg() {
        for hidden in [
            '\u{61c}', '\u{2060}', '\u{2064}', '\u{206a}', '\u{206f}', '\u{3164}', '\u{e0000}', '\u{e007f}', '\u{202e}',
            '\0',
        ] {
            assert_eq!(visible(&format!("Sal{hidden}z\n1\tEi")), "Salz\n1\tEi", "{hidden:?}");
            assert_eq!(plain(&format!("Sal{hidden}z")), "Salz", "{hidden:?}");
        }
        assert_eq!(visible("👩\u{200d}🍳 ½ Öl"), "👩\u{200d}🍳 ½ Öl");
    }

    #[test]
    fn schritte_zaehlen_nur_einmal() {
        for (text, wanted) in [
            ("1. Erst das.\n2. Dann das.", vec!["1 Erst das.", "2 Dann das."]),
            ("1) Erst das.\n\n 2.) Dann das.\n3.Zuletzt.", vec!["1 Erst das.", "2 Dann das.", "3 Zuletzt."]),
            ("1.\nErst das.\n2.\nDann das.", vec!["1 Erst das.", "2 Dann das."]),
            (
                "Für den Teig:\n1. Mehl sieben.\n2. Kneten.\nFür die Soße:\n1. Rühren.",
                vec!["- Für den Teig:", "1 Mehl sieben.", "2 Kneten.", "- Für die Soße:", "3 Rühren."],
            ),
            // hier gehört die Zahl zum Satz
            ("Rühren.\n2. Teigplatte auflegen.\n4. Lage Käse.", vec!["1 Rühren.", "2 2. Teigplatte auflegen.", "3 4. Lage Käse."]),
            ("1.5 l Wasser kochen.\n1 Ei trennen.\n10 Minuten warten.", vec![
                "1 1.5 l Wasser kochen.",
                "2 1 Ei trennen.",
                "3 10 Minuten warten.",
            ]),
            (" \n", vec![]),
        ] {
            let got: Vec<String> = cook_steps(text)
                .into_iter()
                .map(|s| format!("{} {}", s.number.map_or("-".into(), |n| n.to_string()), s.text))
                .collect();
            assert_eq!(got, wanted, "{text}");
        }
        let draft = recipe_from_html(&ld(
            r#"{"@type":"Recipe","recipeInstructions":[
                {"@type":"HowToSection","name":"Teig","itemListElement":[{"@type":"HowToStep","text":"1. Kneten."}]},
                {"@type":"HowToSection","name":"Notizen","itemListElement":[]},
                {"@type":"HowToSection","name":"Tipps"},
                {"@type":"HowToStep","name":"2. Backen."}]}"#,
        ));
        assert_eq!(draft.unwrap().steps, ["Teig:", "Kneten.", "Backen."]);
    }

    #[test]
    fn gekuerztes_wird_gemeldet() {
        let cut = |field: &str, value: Value| {
            let mut json = json!({"@type": "Recipe", "recipeIngredient": ["1 Ei"]});
            json[field] = value;
            recipe_from_html(&ld(&json.to_string())).unwrap().cut
        };
        assert!(!cut("recipeIngredient", json!(vec!["Salz"; MAX_LINES])));
        assert!(cut("recipeIngredient", json!(vec!["Salz"; MAX_LINES + 1])));
        assert!(!cut("recipeIngredient", json!(["m".repeat(MAX_LINE)])));
        assert!(cut("recipeIngredient", json!(["m".repeat(MAX_LINE + 1)])));
        assert!(!cut("recipeInstructions", json!("ä".repeat(MAX_STEPS))));
        assert!(cut("recipeInstructions", json!("ä".repeat(MAX_STEPS + 1))));
    }

    #[test]
    fn hoechste_verschachtelung_die_serde_json_liest() {
        let nested = |depth: usize| {
            ld(&format!(
                "{{\"@type\":\"Recipe\",\"recipeInstructions\":{}\"Rühren.\"{}}}",
                "[".repeat(depth),
                "]".repeat(depth)
            ))
        };
        assert_eq!(recipe_from_html(&nested(126)).unwrap().steps, ["Rühren."]);
        assert_eq!(recipe_from_html(&nested(127)), None);
    }

    #[test]
    fn entwurf_bleibt_in_seinen_grenzen() {
        let steps = vec!["ä".repeat(999); 50];
        let json = json!({
            "@type": "Recipe", "name": "n".repeat(MAX_LINE + 1),
            "recipeIngredient": vec!["m".repeat(MAX_LINE + 1); MAX_LINES + 1], "recipeInstructions": steps,
        });
        let draft = recipe_from_html(&ld(&json.to_string())).unwrap();
        assert_eq!((draft.name.len(), draft.ingredients.len()), (MAX_LINE, MAX_LINES));
        assert!(draft.ingredients.iter().all(|l| l.len() == MAX_LINE));
        assert_eq!(draft.steps.len(), 20);
        assert_eq!(draft.steps.join("\n").chars().count(), MAX_STEPS - 1);
    }

    #[test]
    fn portionen_nur_wenn_es_portionen_sind() {
        for (node, want) in [
            (json!(4), Some(4)),
            (json!(4.0), Some(4)),
            (json!(2.5), None),
            (json!(0), None),
            (json!(-2), None),
            (json!(1e30), None),
            (json!("4"), Some(4)),
            (json!("für 4 Personen"), Some(4)),
            (json!("4 - 6 Portion(en)"), Some(4)),
            (json!("4 bis 6 Portionen"), Some(4)),
            (json!("Serves 100"), Some(100)),
            (json!("101"), None),
            (json!("4 Pers."), Some(4)),
            (json!("4 Port."), Some(4)),
            (json!("2,5 Portionen"), None),
            (json!("2.5 servings"), None),
            (json!("1/2 Portion"), None),
            (json!("½ - 1 Portion"), None),
            (json!("2 ½ Portionen"), None),
            (json!("1 Blech"), None),
            (json!("99999999999999999999"), None),
            (json!("viele"), None),
            (json!(["1 Blech", "8 Portionen"]), Some(8)),
            (json!({ "value": 4 }), None),
            (json!(null), None),
        ] {
            assert_eq!(servings(&node), want, "{node}");
        }
    }

    #[test]
    fn html_reste_im_text() {
        for (text, want) in [
            ("M&uuml;sli &amp; Milch", "Müsli & Milch"),
            ("&#189; Gurke &#x26; Dill", "½ Gurke & Dill"),
            ("unter < 5 Minuten", "unter < 5 Minuten"),
            ("&lt;b&gt;Mehl&lt;/b&gt;", "Mehl"),
            ("Zwie&shy;beln\u{200b}", "Zwiebeln"),
            ("Salz &unbekannt; &#xD800; & &", "Salz &unbekannt; &#xD800; & &"),
            ("Öl <a href=\"", "Öl <a href=\""),
            ("<b>Zeit</b> <c Minuten &amp; mehr", "Zeit <c Minuten & mehr"),
            ("&", "&"),
            ("<", "<"),
            ("Tee<!-- egal -->", "Tee"),
        ] {
            assert_eq!(plain(text), want, "{text}");
        }
    }

    #[test]
    fn zeichensatz_aus_kopfzeile_meta_oder_utf8() {
        let latin = b"M\xfcsli \x80";
        assert_eq!(page_text(latin, Some("text/html; charset=ISO-8859-1")), "Müsli €");
        assert_eq!(page_text(latin, Some("text/html;charset=\"windows-1252\"")), "Müsli €");
        let meta = [b"<META http-equiv=x content='text/html; charset=latin1'>".as_slice(), latin].concat();
        assert!(page_text(&meta, Some("text/html")).ends_with("Müsli €"));
        assert!(page_text(&meta, Some("text/html; charset=utf-8")).ends_with("M\u{fffd}sli \u{fffd}"));
        assert_eq!(page_text("Müsli".as_bytes(), None), "Müsli");
        assert_eq!(page_text(latin, Some("charset")), "M\u{fffd}sli \u{fffd}");
        assert_eq!(page_text(b"", Some("charset=")), "");
        assert!(page_text(&meta, Some("text/html; charset=")).ends_with("Müsli €"));
        for label in ["iso-8859-15", "latin-1", "iso8859-1", "Latin1", "CP1252"] {
            assert_eq!(page_text(b"M\xfcsli", Some(&format!("text/html; charset={label}"))), "Müsli", "{label}");
        }
        // „charset“ außerhalb von <meta> zählt nicht
        assert!(page_text(b"<script charset=latin1></script>\xfc", None).ends_with('\u{fffd}'));
        assert_eq!(page_text(&vec![b'a'; MAX_PAGE + 1], None).len(), MAX_PAGE);
    }

    #[test]
    fn namen_vergleichen() {
        assert_eq!(name_key("  Hackfleisch \u{a0} GEMISCHT "), "hackfleisch gemischt");
        assert_eq!(name_key("Hack\u{0}fleisch\u{7}\tgemischt\u{1b}"), "hack fleisch gemischt");
        assert_eq!(name_key(" "), "");
        assert_eq!(name_key("Dr.Oetker"), name_key("Dr. Oetker"));
        assert_eq!(name_key("Milch 1.5 %"), "milch 1.5 %");
    }

    #[test]
    fn vorschlag_bis_zu_einer_tagesgrenze_am_abend() {
        let row = |now: &str| {
            food_row(&FoodRowInput {
                now: now.parse().unwrap(),
                tz: BERLIN,
                day_start: clock(22 * 60),
                drive: None,
                quiet: false,
                dishes: vec![DishFact { id: "brot".into(), effort: Effort::None }],
                meals: vec![],
                plan: vec![],
                pots: vec![],
                dismissed: false,
                others_visible: false,
                stash: None,
                ready: vec![],
            })
        };
        assert_eq!(row("2026-12-22T23:00:00+01:00"), None);
        assert_eq!(row("2026-12-22T10:59:00+01:00"), None);
        assert!(row("2026-12-22T11:00:00+01:00").is_some());
        assert!(row("2026-12-22T21:59:00+01:00").is_some());
    }

    #[test]
    fn am_laengsten_her_zuerst_unbeliebtes_zuletzt() {
        let dishes = dishes(&[
            ("brot".into(), "none".into()),
            ("chili".into(), "cook".into()),
            ("muesli".into(), "none".into()),
            ("salat".into(), "none".into()),
            ("toast".into(), "none".into()),
        ]);
        let meals = meals(&[
            ("2026-12-21".into(), Some("brot".into()), None),
            ("2026-12-20".into(), Some("muesli".into()), None),
            ("2026-12-01".into(), Some("salat".into()), Some(1)),
            ("2026-12-02".into(), Some("salat".into()), Some(1)),
        ]);
        let order = |max_effort| -> Vec<String> {
            longest_ago(&dishes, &meals, day("2026-12-22"), max_effort).into_iter().map(|s| s.dish_id).collect()
        };
        assert_eq!(order(Effort::None), ["toast", "muesli", "brot", "salat"]);
        assert_eq!(order(Effort::Cook), ["chili", "toast", "muesli", "brot", "salat"]);
    }

    const ODD: [f32; 6] = [f32::NAN, f32::INFINITY, f32::NEG_INFINITY, f32::MIN, -1.0, -0.001];

    #[test]
    fn unsinnige_zutaten_zaehlen_als_fehlend() {
        let good = PotPart { grams: Some(500.0), kcal100: Some(200.0) };
        for odd in ODD {
            for bad in [PotPart { grams: Some(odd), ..good }, PotPart { kcal100: Some(odd), ..good }] {
                assert_eq!(pot_kcal(&[bad, good]), PotKcal { kcal: Some(1000.0), missing: vec![0] }, "{odd}");
                assert_eq!(pot_kcal(&[bad]), PotKcal { kcal: None, missing: vec![0] }, "{odd}");
            }
        }
        let huge = PotPart { grams: Some(f32::MAX), kcal100: Some(f32::MAX) };
        assert_eq!(pot_kcal(&[good, huge]), PotKcal { kcal: Some(1000.0), missing: vec![1] });
    }

    #[test]
    fn unsinnige_anteile_ergeben_unbekannt() {
        let pot = |servings, weight_g| Pot {
            parts: vec![PotPart { grams: Some(500.0), kcal100: Some(200.0) }],
            servings,
            weight_g,
        };
        for servings in ODD.into_iter().chain([0.0, -0.0]) {
            assert_eq!(meal_kcal(&pot(servings, None), 1.0, ShareKind::Portion), MealKcal::Unknown, "{servings}");
            let half = KcalRange { min: 500.0, max: 500.0, at_least: false };
            assert_eq!(meal_kcal(&pot(servings, None), 0.5, ShareKind::Fraction), MealKcal::Range(half), "{servings}");
        }
        for share in ODD {
            for kind in [ShareKind::Portion, ShareKind::Fraction, ShareKind::Grams] {
                assert_eq!(meal_kcal(&pot(2.0, Some(1000)), share, kind), MealKcal::Unknown, "{share} {kind:?}");
            }
        }
        assert_eq!(meal_kcal(&pot(2.0, None), f32::MAX, ShareKind::Fraction), MealKcal::Unknown);
    }

    #[test]
    fn unsinnige_mahlzeiten_zaehlen_als_unbekannt() {
        let good = Some(KcalRange { min: 300.0, max: 500.0, at_least: false });
        for odd in ODD {
            for bad in [
                KcalRange { min: odd, max: 500.0, at_least: false },
                KcalRange { min: 300.0, max: odd, at_least: false },
            ] {
                let sum = day_sum(&[good, Some(bad)], Some(200));
                assert_eq!(sum, DaySum { min: 450, max: 450, unknown: 1, over: Some(250) }, "{odd}");
            }
        }
    }

    #[test]
    fn unsinnige_gramm_zaehlen_nur_beim_eigenen_wert() {
        let meat = Macros { protein: Some(20.0), fat: Some(10.0), carbs: Some(0.0) };
        let range = |g| Some(GramRange { min: g, max: g, at_least: false });
        for odd in ODD {
            let pot = pot_macros(&[MacroPart { grams: Some(200.0), per100: Macros { fat: Some(odd), ..meat } }]);
            assert_eq!(pot.protein, PotGrams { grams: Some(40.0), missing: vec![] }, "{odd}");
            assert_eq!(pot.fat, PotGrams { grams: None, missing: vec![0] }, "{odd}");
            assert_eq!(pot.carbs, PotGrams { grams: Some(0.0), missing: vec![] }, "{odd}");

            let sum = day_macros(&[Macros { protein: range(40.0), fat: range(odd), carbs: range(0.0) }]);
            assert_eq!(sum.protein, DayGrams { min: 40, max: 40, unknown: 0 }, "{odd}");
            assert_eq!(sum.fat, DayGrams { min: 0, max: 0, unknown: 1 }, "{odd}");
            assert_eq!(sum.carbs, DayGrams { min: 0, max: 0, unknown: 0 }, "{odd}");
        }
    }

    #[test]
    fn unsinnige_koerperdaten_schaetzen_nichts() {
        let ok = NeedInput {
            weight_kg: Some(80.0),
            height_cm: Some(180),
            age: Some(30),
            formula: Some(Formula::M),
            activity: Some(1.6),
        };
        let nothing = Need { rest: None, daily: None, floor: FLOOR_KCAL, goal: None };
        for odd in ODD.into_iter().chain([0.0]) {
            assert_eq!(need(&NeedInput { weight_kg: Some(odd), ..ok }), nothing, "{odd}");
            let rest_only = Need { rest: Some(1780), daily: None, floor: 1780, goal: None };
            assert_eq!(need(&NeedInput { activity: Some(odd), ..ok }), rest_only, "{odd}");
        }
        assert_eq!(need(&NeedInput { activity: Some(0.99), ..ok }).daily, None);
        assert_eq!(need(&NeedInput { activity: Some(1.0), ..ok }).daily, Some(1780));
        assert_eq!(need(&NeedInput { height_cm: Some(0), ..ok }), nothing);
        assert_eq!(need(&NeedInput { formula: None, ..ok }), nothing);
        assert_eq!(need(&NeedInput { age: Some(u32::MAX), ..ok }), nothing);
    }

    #[test]
    fn schaetzung_vom_foto_geht_mindestens_10_prozent_auseinander() {
        for ((low, high), (min, max)) in [
            ((500, 900), (500.0, 900.0)),
            ((600, 600), (540.0, 660.0)),
            ((300, 900), (300.0, 900.0)),
            ((455, 1234), (450.0, 1240.0)),
            ((900, 500), (500.0, 900.0)),
            ((0, 0), (0.0, 0.0)),
            ((0, 10_000), (0.0, 10_000.0)),
        ] {
            assert_eq!(photo_range(low, high), KcalRange { min, max, at_least: false }, "{low} bis {high}");
        }
    }

    #[test]
    fn unsinnige_portionen_kommen_nicht_auf_die_liste() {
        let flour = ShopNeed { grocery_id: "mehl".into(), amount: Some(250.0), unit: Some(Unit::G) };
        for servings in ODD.into_iter().chain([0.0]) {
            assert_eq!(merge_shopping(&[], std::slice::from_ref(&flour), 2, servings), [], "{servings}");
        }
    }

    #[test]
    fn alltagswoerter_passen_zur_tabelle() {
        let keys: HashSet<&str> = BLS.lines().map(|line| line.split('\t').next().unwrap()).collect();
        let mut seen = HashSet::new();
        for line in EVERYDAY.lines() {
            let (word, key) = line.split_once('\t').unwrap_or_else(|| panic!("kein Tab: {line}"));
            assert!(!word.is_empty() && squeeze(word) == word, "{line}");
            assert!(keys.contains(key), "{line}");
            assert!(seen.insert((name_key(word), key)), "doppelt: {line}");
        }
        let words: HashSet<&String> = seen.iter().map(|(word, _)| word).collect();
        assert!(words.len() >= 80, "{}", words.len());
        assert_eq!(BLS.lines().filter(|line| parse_food(line).is_none()).count(), 0);
    }

    #[test]
    fn jede_zeile_der_tabelle_hat_ihre_naehrwerte() {
        let mut traces = [0; 3];
        let mut missing = [0; 3];
        for line in BLS.lines() {
            let cells: Vec<&str> = line.split('\t').collect();
            assert_eq!(cells.len(), 6, "{line}");
            for (at, cell) in cells[3..].iter().enumerate() {
                match *cell {
                    "TR" => traces[at] += 1,
                    "-" => missing[at] += 1,
                    grams => assert!((0.0..=100.0).contains(&grams.parse::<f32>().unwrap()), "{line}"),
                }
            }
        }
        assert_eq!((traces, missing), ([23, 25, 0], [0, 3, 0]));

        let bread = food_by_key("B101000").unwrap();
        assert_eq!((bread.name.as_str(), bread.kcal100), ("Vollkornbrot", 210.0));
        assert_eq!(bread.macros100, Macros { protein: Some(7.16), fat: Some(1.01), carbs: Some(38.0) });
        assert_eq!(food_by_key("gibt es nicht"), None);
        assert!(food_search("Vollkornbrot").contains(&bread));
    }

    #[test]
    fn alltagswoerter_finden_das_uebliche() {
        for (text, first) in [
            ("Nudeln", &["Eierteigwaren gekocht", "Eierteigwaren roh"][..]),
            ("nud", &["Eierteigwaren gekocht", "Eierteigwaren roh"]),
            ("Reis", &["Reis poliert, gekocht", "Reis poliert, roh"]),
            (
                "Milch",
                &["Milch fettarm, frisch, 1,5 % Fett, pasteurisiert", "Vollmilch frisch, 3,5 % Fett, pasteurisiert"],
            ),
            ("Ei", &["Hühnerei roh", "Hühnerei gekocht", "Spiegelei gebraten", "Rührei gebraten"]),
            ("Käse", &["Gouda 48 % Fett i. Tr.", "Edamer mind. 40 % Fett i. Tr."]),
            ("Brot", &["Weizenmischbrot", "Roggenmischbrot", "Vollkornbrot"]),
            ("Butter", &["Süßrahmbutter", "Butter mild gesäuert"]),
            ("Haferflocken", &["Hafer Flocken", "Hafer Flocken, gekocht"]),
        ] {
            let hits: Vec<String> = food_search(text).into_iter().map(|h| h.name).collect();
            assert!(
                hits.len() <= MAX_HITS && hits.starts_with(&first.iter().map(|n| n.to_string()).collect::<Vec<_>>()),
                "{text}: {hits:?}"
            );
        }
    }

    #[test]
    fn ein_jahr_vorschlaege_ist_schnell() {
        let today = day("2026-12-22");
        let dishes: Vec<_> = (0..300).map(|n| DishFact { id: n.to_string(), effort: Effort::Cook }).collect();
        let meals: Vec<_> = (0..4000)
            .map(|n| MealFact {
                day: today - TimeDelta::days(n / 4),
                dish_id: Some((n % 300).to_string()),
                liked: Some((n % 3) as u8 + 1),
            })
            .collect();
        let begin = Instant::now();
        assert!(!suggest(&dishes, &meals, &[], today, Effort::Cook).is_empty());
        assert!(begin.elapsed() < Duration::from_secs(2), "{:?}", begin.elapsed());
    }

    fn read(amount: Option<f32>, unit: Option<&str>, name: &str) -> ReadIngredient {
        ReadIngredient { amount, unit: unit.map(String::from), name: name.into() }
    }

    #[test]
    fn mengen_nur_wenn_sie_im_text_stehen() {
        let text = "Linsensuppe für vier\n1/2 Bund Petersilie\n250 g Linsen\n1,5 l Wasser\n1.500 g Kartoffeln\nzwei \
                    Zwiebeln\n1 ½ TL Kümmel\nPrise Salz\n2-3 Möhren";
        let lines = |all: &[ReadIngredient]| recipe_from_answer(text, "Linsensuppe", Some(4), all, &[]).unwrap().0.ingredients;
        assert_eq!(
            lines(&[
                read(Some(0.5), Some("Bund"), "Petersilie"),
                read(Some(250.0), Some("g"), "Linsen"),
                read(Some(1.5), Some("l"), "Wasser"),
                read(Some(1500.0), Some("g"), "Kartoffeln"),
                read(Some(2.0), None, "Zwiebeln"),
                read(Some(1.5), Some("TL"), "Kümmel"),
                read(None, Some("Prise"), "Salz"),
                read(None, None, "2-3 Möhren"),
            ]),
            [
                "½ Bund Petersilie",
                "250 g Linsen",
                "1½ l Wasser",
                "1500 g Kartoffeln",
                "2 Zwiebeln",
                "1½ TL Kümmel",
                "Prise Salz",
                "2-3 Möhren"
            ]
        );
        assert_eq!(
            lines(&[read(Some(100.0), Some("g"), "Speck"), read(Some(25.0), Some("g"), "Butter")]),
            ["Speck", "Butter"]
        );
        // die Portionen am Zeilenende gehören nicht zum Bruch in der nächsten Zeile
        let (four, unsure) =
            recipe_from_answer("Für 4\n1/2 Bund Dill", "", Some(4), &[read(Some(4.5), None, "Dill")], &[]).unwrap();
        assert_eq!((four.servings, four.ingredients), (Some(4), vec!["Dill".into()]));
        assert_eq!(unsure, ["Dill"]);
    }

    fn unsure(text: &str, all: &[ReadIngredient]) -> Vec<String> {
        recipe_from_answer(text, "", None, all, &[]).unwrap().1
    }

    #[test]
    fn eine_menge_gehoert_zu_ihrer_zutat() {
        let g = |n: f32, name: &str| read(Some(n), Some("g"), name);
        let right = [g(200.0, "Mehl"), g(100.0, "Zucker")];
        let swapped = [g(100.0, "Mehl"), g(200.0, "Zucker")];
        for text in [
            "200 g Mehl, 100 g Zucker",
            "200 g Mehl und 100 g Zucker",
            "200 g Mehl\n100 g Zucker\nMehl und Zucker mischen.",
            "Mehl 200 g, Zucker 100 g",
            "Mehl, 200 g, Zucker, 100 g",
            "Zutaten\n200 g\nMehl\n100 g\nZucker\nAlles mischen.",
            "Mehl\n200 g\nZucker\n100 g\nAlles mischen.",
        ] {
            assert_eq!(unsure(text, &right), Vec::<String>::new(), "{text}");
            assert_eq!(unsure(text, &swapped), ["Mehl", "Zucker"], "{text}");
        }
        // hat die KI den Zucker vergessen, belegt seine Menge kein Mehl
        assert_eq!(unsure("200 g Mehl, 100 g Zucker", &[g(100.0, "Mehl")]), ["Mehl"]);
        assert_eq!(unsure("250 g Linsen\nLinsen 30-40 Minuten bei 180 °C", &[g(30.0, "Linsen")]), ["Linsen"]);
        assert_eq!(unsure("200 ml Buttermilch\n50 g Butter", &[g(200.0, "Butter")]), ["Butter"]);
    }

    #[test]
    fn uebliche_schreibweisen_gelten_als_belegt() {
        let text = "1 Zwiebel, gehackt\n2 Knoblauchzehen\n1 Dose (400 g) Tomaten\n3 Eier\nTomaten, 5 Stück\n1 Dose Erbsen \
                    und Möhren\n100 g brauner Zucker\n50 g Zucker\n500 g Mehl Type 405\nein halber Bund Dill";
        let all = [
            read(Some(1.0), None, "Zwiebeln, gewürfelt"),
            read(Some(2.0), Some("Zehen"), "Knoblauch"),
            read(Some(1.0), Some("Dose (400 g)"), "Tomaten"),
            read(Some(3.0), None, "Ei"),
            read(Some(1.0), Some("Dose"), "Erbsen und Möhren"),
            read(Some(100.0), Some("g"), "Brauner Zucker"),
            read(Some(50.0), Some("g"), "Zucker"),
            read(Some(500.0), Some("g"), "Mehl Type 405"),
            read(Some(0.5), Some("Bund"), "Dill"),
        ];
        assert_eq!(unsure(text, &all), Vec::<String>::new());
    }

    #[test]
    fn kein_hinweis_ohne_grund() {
        let g = |n: f32, name: &str| read(Some(n), Some("g"), name);
        let tsp = |name: &str| read(Some(1.0), Some("TL"), name);
        for (text, all) in [
            ("3 Eier (Größe M)", vec![read(Some(3.0), None, "Eier (Größe M)")]),
            ("200 g Mehl\t100 g Zucker", vec![g(200.0, "Mehl"), g(100.0, "Zucker")]),
            ("200 g Mehl   100 g Zucker", vec![g(200.0, "Mehl"), g(100.0, "Zucker")]),
            ("Mehl  200 g\tZucker  100 g", vec![g(200.0, "Mehl"), g(100.0, "Zucker")]),
            ("je 1 TL Salz und Pfeffer", vec![tsp("Salz"), tsp("Pfeffer")]),
            ("Je 1 TL Salz, Pfeffer und Kümmel, 20 g Butter", vec![
                tsp("Salz"),
                tsp("Pfeffer"),
                tsp("Kümmel"),
                g(20.0, "Butter"),
            ]),
            ("je 1 TL Salz, Pfeffer, und Kümmel", vec![tsp("Salz"), tsp("Pfeffer"), tsp("Kümmel")]),
            ("je 1 TL Salz und Pfeffer und Kümmel", vec![tsp("Salz"), tsp("Pfeffer"), tsp("Kümmel")]),
            ("20 g Butter, Salz und Pfeffer je 1 TL", vec![g(20.0, "Butter"), tsp("Salz"), tsp("Pfeffer")]),
            ("4 Wuerstchen\nsuesse Sahne 200 g", vec![read(Some(4.0), None, "Würstchen"), g(200.0, "Süße Sahne")]),
            ("4 Würstchen\nfuenf Moehren", vec![read(Some(4.0), None, "Wuerstchen"), read(Some(5.0), None, "Möhren")]),
            ("2 Stueck Kaese\n1 Essloeffel Oel", vec![
                read(Some(2.0), Some("Stück"), "Käse"),
                read(Some(1.0), Some("Esslöffel"), "Öl"),
            ]),
            ("1 Nuss\n2 Äpfel", vec![read(Some(1.0), None, "Nüsse"), read(Some(2.0), None, "Apfel")]),
        ] {
            assert_eq!(unsure(text, &all), Vec::<String>::new(), "{text}");
        }
        assert_eq!(unsure("200 g Mehl\t100 g Zucker", &[g(100.0, "Mehl"), g(200.0, "Zucker")]), ["Mehl", "Zucker"]);
        assert_eq!(unsure("20 g Butter, je 1 TL Salz und Pfeffer", &[g(1.0, "Butter"), tsp("Salz")]), ["Butter"]);
        assert_eq!(unsure("Salz je 1 TL, Kümmel", &[tsp("Salz"), tsp("Kümmel")]), ["Kümmel"]);
        let three = [tsp("Salz"), tsp("Pfeffer"), tsp("Öl")];
        assert_eq!(unsure("je 1 TL Salz, Pfeffer, Öl", &three), ["Öl"]);
        assert_eq!(unsure("je 1 TL Salz und Pfeffer, Öl", &three), ["Öl"]);
        assert_eq!(unsure("je 1 TL Salz, Pfeffer, Öl und 200 g Mehl", &three), ["Öl"]);
        assert_eq!(unsure("je 1 TL Salz, Pfeffer, 200 g Mehl und Öl", &three), ["Öl"]);
        let open = [tsp("Salz"), tsp("Pfeffer"), read(None, None, "Öl")];
        assert_eq!(unsure("je 1 TL Salz, Pfeffer, Öl", &open), Vec::<String>::new());
        assert_eq!(unsure("1 TL Salz je Liter, Pfeffer", &[tsp("Salz"), tsp("Pfeffer")]), ["Pfeffer"]);
        let four = [read(None, None, "Eier")];
        let (draft, _) = recipe_from_answer("Portionen:\t4", "", Some(4), &four, &[]).unwrap();
        assert_eq!(draft.servings, Some(4));
    }

    #[test]
    fn erfundene_zahlen_in_name_und_einheit() {
        let all = [read(None, None, "300 g Mehl"), read(Some(1.0), Some("Dose (800 g)"), "Tomaten"), read(None, None, "Salz")];
        let (draft, unsure) = recipe_from_answer("Mehl\n1 Dose Tomaten\nSalz", "", None, &all, &[]).unwrap();
        assert_eq!(draft.ingredients, ["Mehl", "1 Dose Tomaten", "Salz"]);
        assert_eq!(unsure, ["Mehl", "Tomaten"]);
    }

    #[test]
    fn portionen_nur_wo_der_text_sie_so_nennt() {
        let four = |text: &str| {
            recipe_from_answer(text, "", Some(4), &[read(None, None, "Eier")], &[]).unwrap().0.servings.is_some()
        };
        for text in ["Suppe für 4", "Für vier Personen", "4 große Portionen", "Portionen: 4", "für 3-4 Leute", "(für 4)"] {
            assert!(four(text), "{text}");
        }
        for text in ["4 Eier", "Für 4 Minuten kochen", "4 Eier pro Person", "pro Person 4 Eier", "Für 6, dazu 4 Eier"] {
            assert!(!four(text), "{text}");
        }
    }

    #[test]
    fn was_die_ki_schreibt_liest_das_feld_genauso() {
        for (n, unit) in [(0.5, Unit::Tbsp), (1.5, Unit::Tbsp), (1.0 / 3.0, Unit::Tbsp), (12.25, Unit::Tbsp)] {
            let line = ingredient_line(&format!("{} EL Öl", amount_text(n)));
            assert!((line.amount.unwrap() - n).abs() < 0.01, "{n}: {line:?}");
            assert_eq!(line.unit, Some(unit));
        }
    }

    #[test]
    fn portionen_und_leeres_aus_der_antwort() {
        let steps = ["Alles  kochen.".to_string(), " ".into()];
        let (draft, _) = recipe_from_answer("Suppe. Alles kochen.", " Suppe ", Some(4), &[], &steps).unwrap();
        assert_eq!((draft.name.as_str(), draft.servings, draft.steps), ("Suppe", None, vec!["Alles kochen.".into()]));
        assert_eq!(recipe_from_answer("Hallo", "", None, &[], &[]), None);
    }
}
