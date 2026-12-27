use domain::{food, kcal, leftovers};

use crate::api::motivation::at;
use crate::api::stash::{StashReady, ready_in};
use crate::api::tag::zone_and_start;
use crate::api::tasks::parse_day;

#[derive(Clone, Copy)]
pub enum Effort {
    None,
    Quick,
    Cook,
}

// `Unit` allein hält der Generator für `()`
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum FoodUnit {
    G,
    Ml,
    Piece,
    Tbsp,
    Tsp,
    Pinch,
    Pack,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum ShareKind {
    Portion,
    Fraction,
    Grams,
}

/// Die Gleichung für den Ruheumsatz kennt nur diese zwei.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Formula {
    M,
    F,
}

pub struct DishFact {
    pub id: String,
    pub effort: Effort,
}

/// `liked` 1 bis 3, ohne Bewertung `None`.
pub struct MealFact {
    pub day: String,
    pub dish_id: Option<String>,
    pub liked: Option<u8>,
}

/// `liked` 1 bis 3, ohne Bewertung `None`.
pub struct Eaten {
    pub day: String,
    pub name: String,
    pub dish_id: Option<String>,
    pub liked: Option<u8>,
}

pub struct KnownDish {
    pub id: String,
    pub name: String,
    pub deleted: bool,
}

/// `dish_id` nur, wenn es das Gericht noch gibt; `liked` 1 bis 3 ab zwei Bewertungen.
pub struct DishCount {
    pub name: String,
    pub dish_id: Option<String>,
    pub times: u32,
    pub last_day: String,
    pub ratings: u32,
    pub liked: Option<u8>,
    pub share: f32,
}

pub struct DishStats {
    pub often: Vec<DishCount>,
    pub favorites: Vec<DishCount>,
}

pub struct DishDay {
    pub day: String,
    pub dish_id: String,
}

/// Nur aus `suggest_home`: `there` Zutaten sind zuhause, `missing` nicht. Salz, Öl und Ähnliches zählen nicht mit.
pub struct DishIdea {
    pub dish_id: String,
    pub last_day: Option<String>,
    pub there: u32,
    pub missing: Vec<String>,
}

pub struct DishPart {
    pub dish_id: String,
    pub name: String,
    pub unit: Option<FoodUnit>,
    pub grocery_id: Option<String>,
}

pub struct NamedFood {
    pub grocery_id: String,
    pub name: String,
}

/// Zum Aufwärmen da: ein Topf vom Tag `cooked`, ohne `cooked` aus dem Gefrierfach.
pub struct ReadyDish {
    pub dish_id: String,
    pub cooked: Option<String>,
    pub fridge_days: u8,
}

/// `drive` von heute, sonst von gestern; `quiet` ist `Standing.quiet_today`.
pub struct FoodRowInput {
    pub now_ms: i64,
    pub time_zone: String,
    pub day_start_min: u32,
    pub drive: Option<u8>,
    pub quiet: bool,
    pub dishes: Vec<DishFact>,
    pub meals: Vec<MealFact>,
    pub plan: Vec<DishDay>,
    pub pots: Vec<DishDay>,
    pub dismissed: bool,
    pub others_visible: bool,
    pub stash: Option<StashReady>,
    pub ready: Vec<ReadyDish>,
}

/// `planned`: steht für heute im Plan, sonst ist es ein Vorschlag. `warm`: ist schon gekocht. Mit `stash_id` kommt es aus dem Vorrat, dann fehlt `dish_id`.
pub struct FoodRow {
    pub planned: bool,
    pub warm: bool,
    pub dish_id: Option<String>,
    pub last_day: Option<String>,
    pub stash_id: Option<String>,
}

pub struct IngredientLine {
    pub amount: Option<f32>,
    pub unit: Option<FoodUnit>,
    pub name: String,
}

pub struct Ingredient {
    pub id: Option<String>,
    pub raw: String,
    pub name: String,
    pub amount: Option<f32>,
    pub unit: Option<FoodUnit>,
    pub grocery_id: Option<String>,
    pub grams: Option<f32>,
}

pub struct ShopRow {
    pub id: String,
    pub grocery_id: String,
    pub amount: Option<f32>,
    pub unit: Option<FoodUnit>,
    pub done: bool,
}

pub struct ShopNeed {
    pub grocery_id: String,
    pub amount: Option<f32>,
    pub unit: Option<FoodUnit>,
}

/// Ohne `id` ist es eine neue Zeile, sonst bekommt die alte diese Menge.
pub struct ShopChange {
    pub id: Option<String>,
    pub grocery_id: String,
    pub amount: Option<f32>,
    pub unit: Option<FoodUnit>,
}

pub struct RecipeDraft {
    pub name: String,
    pub servings: Option<u32>,
    pub ingredients: Vec<String>,
    pub steps: Vec<String>,
    pub cut: bool,
}

pub struct CookStep {
    pub number: Option<u32>,
    pub text: String,
}

/// Eiweiß, Fett und Kohlenhydrate in Gramm je 100 g; leer heißt unbekannt, nicht 0.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Macros {
    pub protein: Option<f64>,
    pub fat: Option<f64>,
    pub carbs: Option<f64>,
}

pub struct FoodHit {
    pub key: String,
    pub name: String,
    pub kcal100: f32,
    pub macros100: Macros,
}

pub struct PotPart {
    pub grams: Option<f32>,
    pub kcal100: Option<f32>,
    pub macros100: Macros,
}

/// `missing` sind die Stellen in `parts`, an denen Gramm oder Nährwert fehlen.
pub struct PotKcal {
    pub kcal: Option<f32>,
    pub missing: Vec<u32>,
}

pub struct PotFact {
    pub parts: Vec<PotPart>,
    pub servings: f32,
    pub weight_g: Option<u32>,
}

/// Mit `at_least` fehlt etwas, davor steht „mindestens“.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct KcalRange {
    pub min: f32,
    pub max: f32,
    pub at_least: bool,
}

/// In Gramm; leer, wo nichts bekannt ist.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MacroRanges {
    pub protein: Option<KcalRange>,
    pub fat: Option<KcalRange>,
    pub carbs: Option<KcalRange>,
}

/// In ganzen Gramm; ist `unknown` größer als 0, steht „mindestens“ davor.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct GramSum {
    pub min: u32,
    pub max: u32,
    pub unknown: u32,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct MacroSums {
    pub protein: GramSum,
    pub fat: GramSum,
    pub carbs: GramSum,
}

/// Je Wert aus seinen eigenen Tagen, leer unter zweien.
pub struct MacroAverages {
    pub protein: Option<DayAverage>,
    pub fat: Option<DayAverage>,
    pub carbs: Option<DayAverage>,
}

/// Ohne `range` unbekannt; bei `needs_weight` fehlt dafür nur das Gewicht des Topfs.
#[derive(Debug, PartialEq)]
pub struct MealKcal {
    pub range: Option<KcalRange>,
    pub needs_weight: bool,
}

/// Auf 10 kcal gerundet.
pub struct DaySum {
    pub min: u32,
    pub max: u32,
    pub unknown: u32,
    pub over: Option<u32>,
}

pub struct NeedInput {
    pub weight_kg: Option<f32>,
    pub height_cm: Option<u32>,
    pub age: Option<u32>,
    pub formula: Option<Formula>,
    pub activity: Option<f32>,
}

/// `goal` ist nur der Vorschlag, unter `floor` geht kein Ziel.
pub struct Need {
    pub rest: Option<u32>,
    pub daily: Option<u32>,
    pub floor: u32,
    pub goal: Option<u32>,
}

pub enum Aim {
    Keep,
    Lose,
    Gain,
}

/// `floored`: gerechnet wäre es weniger als die Untergrenze.
pub struct AimGoal {
    pub kcal: u32,
    pub floored: bool,
}

/// `days` sind die Tage, die mitzählen.
pub struct DayAverage {
    pub days: u32,
    pub min: u32,
    pub max: u32,
}

/// Ohne `code` nicht zum Nachschlagen: `store` vergibt der Markt selbst, sonst ist die Nummer falsch gelesen.
pub struct Ean {
    pub code: Option<String>,
    pub store: bool,
}

pub(crate) fn effort(e: Effort) -> food::Effort {
    match e {
        Effort::None => food::Effort::None,
        Effort::Quick => food::Effort::Quick,
        Effort::Cook => food::Effort::Cook,
    }
}

pub(crate) fn unit_in(u: FoodUnit) -> food::Unit {
    match u {
        FoodUnit::G => food::Unit::G,
        FoodUnit::Ml => food::Unit::Ml,
        FoodUnit::Piece => food::Unit::Piece,
        FoodUnit::Tbsp => food::Unit::Tbsp,
        FoodUnit::Tsp => food::Unit::Tsp,
        FoodUnit::Pinch => food::Unit::Pinch,
        FoodUnit::Pack => food::Unit::Pack,
    }
}

pub(crate) fn unit_out(u: food::Unit) -> FoodUnit {
    match u {
        food::Unit::G => FoodUnit::G,
        food::Unit::Ml => FoodUnit::Ml,
        food::Unit::Piece => FoodUnit::Piece,
        food::Unit::Tbsp => FoodUnit::Tbsp,
        food::Unit::Tsp => FoodUnit::Tsp,
        food::Unit::Pinch => FoodUnit::Pinch,
        food::Unit::Pack => FoodUnit::Pack,
    }
}

pub(crate) fn dish_facts(dishes: Vec<DishFact>) -> Vec<food::DishFact> {
    dishes.into_iter().map(|d| food::DishFact { id: d.id, effort: effort(d.effort) }).collect()
}

pub(crate) fn meal_facts(meals: Vec<MealFact>) -> Result<Vec<food::MealFact>, String> {
    meals
        .into_iter()
        .map(|m| Ok(food::MealFact { day: parse_day(&m.day)?, dish_id: m.dish_id, liked: m.liked }))
        .collect()
}

pub(crate) fn dish_days(days: Vec<DishDay>) -> Result<Vec<food::DishDay>, String> {
    days.into_iter().map(|d| Ok(food::DishDay { day: parse_day(&d.day)?, dish_id: d.dish_id })).collect()
}

pub(crate) fn needs_in(needs: Vec<DishPart>) -> Vec<leftovers::Need> {
    needs
        .into_iter()
        .map(|n| leftovers::Need {
            dish_id: n.dish_id,
            name: n.name,
            unit: n.unit.map(unit_in),
            grocery_id: n.grocery_id,
        })
        .collect()
}

/// Bis zu welchem Aufwand, bester Vorschlag zuerst.
#[flutter_rust_bridge::frb(sync)]
pub fn suggest(
    dishes: Vec<DishFact>,
    meals: Vec<MealFact>,
    plan: Vec<DishDay>,
    today: String,
    max_effort: Effort,
) -> Result<Vec<DishIdea>, String> {
    let (meals, plan) = (meal_facts(meals)?, dish_days(plan)?);
    let ideas = food::suggest(&dish_facts(dishes), &meals, &plan, parse_day(&today)?, effort(max_effort));
    Ok(dish_ideas(ideas))
}

/// Wie `suggest`, aber was schon zuhause ist, steht vorn. Ist `home` leer, kommt dieselbe Reihenfolge heraus.
#[flutter_rust_bridge::frb(sync)]
#[allow(clippy::too_many_arguments)]
pub fn suggest_home(
    dishes: Vec<DishFact>,
    meals: Vec<MealFact>,
    plan: Vec<DishDay>,
    today: String,
    max_effort: Effort,
    needs: Vec<DishPart>,
    home: Vec<NamedFood>,
) -> Result<Vec<DishIdea>, String> {
    let (meals, plan) = (meal_facts(meals)?, dish_days(plan)?);
    let (needs, home) = (needs_in(needs), named_foods(home));
    let (today, effort) = (parse_day(&today)?, effort(max_effort));
    let ideas = leftovers::suggest_home(&dish_facts(dishes), &meals, &plan, today, effort, &needs, &home);
    Ok(ideas
        .into_iter()
        .map(|i| DishIdea { there: i.there, missing: i.missing, ..dish_idea(i.idea) })
        .collect())
}

/// Für ruhige Tage, wenn `suggest` leer bleibt.
#[flutter_rust_bridge::frb(sync)]
pub fn longest_ago(
    dishes: Vec<DishFact>,
    meals: Vec<MealFact>,
    today: String,
    max_effort: Effort,
) -> Result<Vec<DishIdea>, String> {
    let ideas = food::longest_ago(&dish_facts(dishes), &meal_facts(meals)?, parse_day(&today)?, effort(max_effort));
    Ok(dish_ideas(ideas))
}

pub(crate) fn named_foods(foods: Vec<NamedFood>) -> Vec<leftovers::Food> {
    foods.into_iter().map(|f| leftovers::Food { grocery_id: f.grocery_id, name: f.name }).collect()
}

fn dish_ideas(ideas: Vec<food::Suggestion>) -> Vec<DishIdea> {
    ideas.into_iter().map(dish_idea).collect()
}

fn dish_idea(s: food::Suggestion) -> DishIdea {
    DishIdea { dish_id: s.dish_id, last_day: s.last_day.map(|d| d.to_string()), there: 0, missing: vec![] }
}

fn dish_count(c: food::DishCount) -> DishCount {
    let food::DishCount { name, dish_id, times, last_day, ratings, liked, share } = c;
    DishCount { name, dish_id, times, last_day: last_day.to_string(), ratings, liked, share }
}

/// `dishes` samt gelöschten, `from` und `today` zählen mit.
#[flutter_rust_bridge::frb(sync)]
pub fn dish_stats(meals: Vec<Eaten>, dishes: Vec<KnownDish>, from: String, today: String) -> Result<DishStats, String> {
    let meals = meals
        .into_iter()
        .map(|m| Ok(food::Eaten { day: parse_day(&m.day)?, name: m.name, dish_id: m.dish_id, liked: m.liked }))
        .collect::<Result<Vec<_>, String>>()?;
    let dishes: Vec<_> =
        dishes.into_iter().map(|d| food::KnownDish { id: d.id, name: d.name, deleted: d.deleted }).collect();
    let stats = food::dish_stats(&meals, &dishes, parse_day(&from)?, parse_day(&today)?);
    Ok(DishStats {
        often: stats.often.into_iter().map(dish_count).collect(),
        favorites: stats.favorites.into_iter().map(dish_count).collect(),
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn food_row(input: FoodRowInput) -> Result<Option<FoodRow>, String> {
    let (tz, day_start) = zone_and_start(&input.time_zone, input.day_start_min)?;
    let row = food::food_row(&food::FoodRowInput {
        now: at(input.now_ms)?,
        tz,
        day_start,
        drive: input.drive,
        quiet: input.quiet,
        dishes: dish_facts(input.dishes),
        meals: meal_facts(input.meals)?,
        plan: dish_days(input.plan)?,
        pots: dish_days(input.pots)?,
        dismissed: input.dismissed,
        others_visible: input.others_visible,
        stash: input.stash.map(ready_in),
        ready: input
            .ready
            .into_iter()
            .map(|r| {
                let cooked = r.cooked.as_deref().map(parse_day).transpose()?;
                Ok(food::ReadyDish { dish_id: r.dish_id, cooked, fridge_days: r.fridge_days })
            })
            .collect::<Result<_, String>>()?,
    });
    Ok(row.and_then(|r| match r {
        food::FoodRow::Planned(dish_id) => {
            Some(FoodRow { planned: true, warm: false, dish_id: Some(dish_id), last_day: None, stash_id: None })
        }
        food::FoodRow::Warm(dish_id) => {
            Some(FoodRow { planned: true, warm: true, dish_id: Some(dish_id), last_day: None, stash_id: None })
        }
        food::FoodRow::Idea(s) => Some(FoodRow {
            planned: false,
            warm: false,
            dish_id: Some(s.dish_id),
            last_day: s.last_day.map(|d| d.to_string()),
            stash_id: None,
        }),
        food::FoodRow::Stash(ready) => {
            Some(FoodRow { planned: false, warm: false, dish_id: None, last_day: None, stash_id: Some(ready.id) })
        }
    }))
}

#[flutter_rust_bridge::frb(sync)]
pub fn ingredient_line(line: String) -> IngredientLine {
    let food::IngredientLine { amount, unit, name } = food::ingredient_line(&line);
    IngredientLine { amount, unit: unit.map(unit_out), name }
}

/// Eine Zutat je Zeile von `text`; unveränderte behalten ihren Eintrag aus `old`.
#[flutter_rust_bridge::frb(sync)]
pub fn match_ingredients(old: Vec<Ingredient>, text: String) -> Vec<Ingredient> {
    let old: Vec<_> = old
        .into_iter()
        .map(|i| food::Ingredient {
            id: i.id,
            raw: i.raw,
            name: i.name,
            amount: i.amount,
            unit: i.unit.map(unit_in),
            grocery_id: i.grocery_id,
            grams: i.grams,
        })
        .collect();
    food::match_ingredients(&old, &text)
        .into_iter()
        .map(|i| Ingredient {
            id: i.id,
            raw: i.raw,
            name: i.name,
            amount: i.amount,
            unit: i.unit.map(unit_out),
            grocery_id: i.grocery_id,
            grams: i.grams,
        })
        .collect()
}

/// `needs` gelten für `dish_servings` Portionen und werden auf `servings` umgerechnet.
#[flutter_rust_bridge::frb(sync)]
pub fn merge_shopping(list: Vec<ShopRow>, needs: Vec<ShopNeed>, dish_servings: u32, servings: f32) -> Vec<ShopChange> {
    let list: Vec<_> = list
        .into_iter()
        .map(|r| food::ShopRow {
            id: r.id,
            grocery_id: r.grocery_id,
            amount: r.amount,
            unit: r.unit.map(unit_in),
            done: r.done,
        })
        .collect();
    let needs: Vec<_> = needs
        .into_iter()
        .map(|n| food::ShopNeed { grocery_id: n.grocery_id, amount: n.amount, unit: n.unit.map(unit_in) })
        .collect();
    food::merge_shopping(&list, &needs, dish_servings, servings)
        .into_iter()
        .map(|c| ShopChange { id: c.id, grocery_id: c.grocery_id, amount: c.amount, unit: c.unit.map(unit_out) })
        .collect()
}

/// Gleiche Namen ergeben denselben Schlüssel, egal wie groß oder mit wie vielen Leerzeichen getippt.
#[flutter_rust_bridge::frb(sync)]
pub fn name_key(name: String) -> String {
    food::name_key(&name)
}

/// Bis 3 MB, darum nicht `sync`; `content_type` ist die Kopfzeile der Antwort.
pub fn recipe_from_page(page: Vec<u8>, content_type: Option<String>) -> Option<RecipeDraft> {
    let food::RecipeDraft { name, servings, ingredients, steps, cut } =
        food::recipe_from_html(&food::page_text(&page, content_type.as_deref()))?;
    Some(RecipeDraft { name, servings, ingredients, steps, cut })
}

/// Von der KI aus einem Text gelesen.
pub struct ReadIngredient {
    pub amount: Option<f32>,
    pub unit: Option<String>,
    pub name: String,
}

/// Zahlen, die nicht in `text` stehen, fehlen im Entwurf; dazu die Zutaten, deren Menge Mika vergleichen soll.
#[flutter_rust_bridge::frb(sync)]
pub fn recipe_from_answer(
    text: String,
    name: String,
    servings: Option<u32>,
    ingredients: Vec<ReadIngredient>,
    steps: Vec<String>,
) -> Option<(RecipeDraft, Vec<String>)> {
    let read: Vec<_> = ingredients
        .into_iter()
        .map(|i| food::ReadIngredient { amount: i.amount, unit: i.unit, name: i.name })
        .collect();
    let (food::RecipeDraft { name, servings, ingredients, steps, cut }, unsure) =
        food::recipe_from_answer(&text, &name, servings, &read, &steps)?;
    Some((RecipeDraft { name, servings, ingredients, steps, cut }, unsure))
}

#[flutter_rust_bridge::frb(sync)]
pub fn visible_text(text: String) -> String {
    food::visible(&text)
}

#[flutter_rust_bridge::frb(sync)]
pub fn cook_steps(steps: String) -> Vec<CookStep> {
    food::cook_steps(&steps).into_iter().map(|s| CookStep { number: s.number, text: s.text }).collect()
}

fn pot_parts(parts: Vec<PotPart>) -> Vec<food::PotPart> {
    parts.into_iter().map(|p| food::PotPart { grams: p.grams, kcal100: p.kcal100 }).collect()
}

fn need_input(body: NeedInput) -> food::NeedInput {
    let NeedInput { weight_kg, height_cm, age, formula, activity } = body;
    let formula = formula.map(|f| match f {
        Formula::M => food::Formula::M,
        Formula::F => food::Formula::F,
    });
    food::NeedInput { weight_kg, height_cm, age, formula, activity }
}

#[flutter_rust_bridge::frb(sync)]
pub fn food_search(text: String) -> Vec<FoodHit> {
    food::food_search(&text)
        .into_iter()
        .map(food_hit)
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn food_by_key(key: String) -> Option<FoodHit> {
    food::food_by_key(&key).map(food_hit)
}

fn food_hit(h: food::FoodHit) -> FoodHit {
    let food::Macros { protein, fat, carbs } = h.macros100;
    // aus 7,16 würde sonst 7,1599998
    let exact = |g: Option<f32>| g.map(|g| (f64::from(g) * 1000.0).round() / 1000.0);
    let macros100 = Macros { protein: exact(protein), fat: exact(fat), carbs: exact(carbs) };
    FoodHit { key: h.key, name: h.name, kcal100: h.kcal100, macros100 }
}

#[flutter_rust_bridge::frb(sync)]
pub fn grams(amount: Option<f32>, unit: Option<FoodUnit>, piece_g: Option<f32>) -> Option<f32> {
    food::grams(amount, unit.map(unit_in), piece_g)
}

#[flutter_rust_bridge::frb(sync)]
pub fn pot_kcal(parts: Vec<PotPart>) -> PotKcal {
    let food::PotKcal { kcal, missing } = food::pot_kcal(&pot_parts(parts));
    PotKcal { kcal, missing: missing.into_iter().map(|at| at as u32).collect() }
}

fn share_kind(kind: ShareKind) -> food::ShareKind {
    match kind {
        ShareKind::Portion => food::ShareKind::Portion,
        ShareKind::Fraction => food::ShareKind::Fraction,
        ShareKind::Grams => food::ShareKind::Grams,
    }
}

fn range_in(KcalRange { min, max, at_least }: KcalRange) -> food::KcalRange {
    food::KcalRange { min, max, at_least }
}

fn range_out(food::KcalRange { min, max, at_least }: food::KcalRange) -> KcalRange {
    KcalRange { min, max, at_least }
}

#[flutter_rust_bridge::frb(sync)]
pub fn meal_kcal(pot: PotFact, share: f32, kind: ShareKind) -> MealKcal {
    let PotFact { parts, servings, weight_g } = pot;
    match food::meal_kcal(&food::Pot { parts: pot_parts(parts), servings, weight_g }, share, share_kind(kind)) {
        food::MealKcal::Range(range) => MealKcal { range: Some(range_out(range)), needs_weight: false },
        food::MealKcal::NeedsWeight => MealKcal { range: None, needs_weight: true },
        food::MealKcal::Unknown => MealKcal { range: None, needs_weight: false },
    }
}

/// Fehlt das Gewicht des Topfs, ist es hier nur unbekannt; das sagt schon `meal_kcal`.
#[flutter_rust_bridge::frb(sync)]
pub fn meal_macros(pot: PotFact, share: f32, kind: ShareKind) -> MacroRanges {
    let PotFact { parts, servings, weight_g } = pot;
    let parts = parts
        .into_iter()
        .map(|p| {
            let Macros { protein, fat, carbs } = p.macros100;
            let [protein, fat, carbs] = [protein, fat, carbs].map(|g| g.map(|g| g as f32));
            let per100 = food::known_macros(p.kcal100, food::Macros { protein, fat, carbs });
            food::MacroPart { grams: p.grams, per100 }
        })
        .collect();
    let known = |meal| match meal {
        food::MealGrams::Range(range) => Some(range_out(range)),
        food::MealGrams::NeedsWeight | food::MealGrams::Unknown => None,
    };
    let food::Macros { protein, fat, carbs } =
        food::meal_macros(&food::Pot { parts, servings, weight_g }, share, share_kind(kind));
    MacroRanges { protein: known(protein), fat: known(fat), carbs: known(carbs) }
}

#[flutter_rust_bridge::frb(sync)]
pub fn day_macros(meals: Vec<MacroRanges>) -> MacroSums {
    let meals: Vec<_> = meals
        .into_iter()
        .map(|m| food::Macros {
            protein: m.protein.map(range_in),
            fat: m.fat.map(range_in),
            carbs: m.carbs.map(range_in),
        })
        .collect();
    let sum = |food::DayGrams { min, max, unknown }| GramSum { min, max, unknown };
    let food::Macros { protein, fat, carbs } = food::day_macros(&meals);
    MacroSums { protein: sum(protein), fat: sum(fat), carbs: sum(carbs) }
}

#[flutter_rust_bridge::frb(sync)]
pub fn macro_average(days: Vec<MacroSums>) -> MacroAverages {
    let gram = |GramSum { min, max, unknown }| food::DayGrams { min, max, unknown };
    let days: Vec<_> = days
        .into_iter()
        .map(|d| food::Macros { protein: gram(d.protein), fat: gram(d.fat), carbs: gram(d.carbs) })
        .collect();
    let mean = |a: Option<food::DayAverage>| a.map(|a| DayAverage { days: a.days, min: a.min, max: a.max });
    let food::Macros { protein, fat, carbs } = food::macro_average(&days);
    MacroAverages { protein: mean(protein), fat: mean(fat), carbs: mean(carbs) }
}

/// Wie `photo_range`, in ganzen Gramm.
#[flutter_rust_bridge::frb(sync)]
pub fn photo_grams(low: u32, high: u32) -> KcalRange {
    range_out(food::photo_grams(low, high))
}

/// Was die KI aus einem Foto schätzt, auf mindestens ±10 % auseinandergezogen und auf 10 kcal gerundet.
#[flutter_rust_bridge::frb(sync)]
pub fn photo_range(low: u32, high: u32) -> KcalRange {
    range_out(food::photo_range(low, high))
}

/// `meals` leer, wo nichts bekannt ist; `goal` ist das aus `own_goal`.
#[flutter_rust_bridge::frb(sync)]
pub fn day_sum(meals: Vec<Option<KcalRange>>, goal: Option<u32>) -> DaySum {
    let meals: Vec<_> = meals.into_iter().map(|m| m.map(range_in)).collect();
    let food::DaySum { min, max, unknown, over } = food::day_sum(&meals, goal);
    DaySum { min, max, unknown, over }
}

#[flutter_rust_bridge::frb(sync)]
pub fn need(body: NeedInput) -> Need {
    let food::Need { rest, daily, floor, goal } = food::need(&need_input(body));
    Need { rest, daily, floor, goal }
}

#[flutter_rust_bridge::frb(sync)]
pub fn may_lose(body: NeedInput) -> bool {
    food::may_lose(&need_input(body))
}

/// Leer ohne Bedarf, und „Abnehmen“ auch, wo `may_lose` es ausschließt.
#[flutter_rust_bridge::frb(sync)]
pub fn aim_goal(body: NeedInput, aim: Aim) -> Option<AimGoal> {
    let aim = match aim {
        Aim::Keep => food::Aim::Keep,
        Aim::Lose => food::Aim::Lose,
        Aim::Gain => food::Aim::Gain,
    };
    food::aim_goal(&need_input(body), aim).map(|g| AimGoal { kcal: g.kcal, floored: g.floored })
}

#[flutter_rust_bridge::frb(sync)]
pub fn aim_of(goal: Option<u32>, body: NeedInput) -> Aim {
    match food::aim_of(goal, &need_input(body)) {
        food::Aim::Keep => Aim::Keep,
        food::Aim::Lose => Aim::Lose,
        food::Aim::Gain => Aim::Gain,
    }
}

/// Nur aus Tagen, an denen alles bekannt ist, und erst ab zweien.
#[flutter_rust_bridge::frb(sync)]
pub fn day_average(days: Vec<DaySum>) -> Option<DayAverage> {
    let days: Vec<_> = days
        .into_iter()
        .map(|DaySum { min, max, unknown, over }| food::DaySum { min, max, unknown, over })
        .collect();
    food::day_average(&days).map(|a| DayAverage { days: a.days, min: a.min, max: a.max })
}

/// Dieses Ziel wird gezeigt und verglichen, nie das gespeicherte.
#[flutter_rust_bridge::frb(sync)]
pub fn own_goal(wanted: u32, body: NeedInput) -> u32 {
    kcal::own_goal(wanted, &need_input(body))
}

#[flutter_rust_bridge::frb(sync)]
pub fn ean(digits: String) -> Ean {
    match food::ean(&digits) {
        food::Ean::Product(code) => Ean { code: Some(code), store: false },
        food::Ean::Store => Ean { code: None, store: true },
        food::Ean::Invalid => Ean { code: None, store: false },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row_input(quiet: bool, plan: Vec<DishDay>) -> FoodRowInput {
        let fact = |id: &str, effort| DishFact { id: id.into(), effort };
        FoodRowInput {
            // 22.12.2026, 12:00 in Berlin
            now_ms: 1_797_937_200_000,
            time_zone: "Europe/Berlin".into(),
            day_start_min: 240,
            drive: None,
            quiet,
            dishes: vec![fact("brot", Effort::None), fact("chili", Effort::Cook)],
            meals: vec![MealFact { day: "2026-12-20".into(), dish_id: Some("brot".into()), liked: Some(3) }],
            plan,
            pots: vec![],
            dismissed: false,
            others_visible: false,
            stash: None,
            ready: vec![],
        }
    }

    #[test]
    fn zeile_fuer_heute_mit_tagen_als_text() {
        let idea = food_row(row_input(false, vec![])).unwrap().unwrap();
        assert_eq!((idea.planned, idea.dish_id.as_deref(), idea.last_day), (false, Some("chili"), None));
        let calm = food_row(row_input(true, vec![])).unwrap().unwrap();
        assert_eq!((calm.dish_id.as_deref(), calm.last_day.as_deref()), (Some("brot"), Some("2026-12-20")));
        let today = vec![DishDay { day: "2026-12-22".into(), dish_id: "brot".into() }];
        assert!(food_row(row_input(false, today)).unwrap().unwrap().planned);
        let broken = vec![DishDay { day: "heute".into(), dish_id: "brot".into() }];
        assert_eq!(food_row(row_input(false, broken)).err().unwrap(), "kein Datum: heute");
    }

    #[test]
    fn geplantes_vom_vortag_nur_warm_machen() {
        let plan = || vec![DishDay { day: "2026-12-22".into(), dish_id: "chili".into() }];
        for quiet in [true, false] {
            let pot = ReadyDish { dish_id: "chili".into(), cooked: Some("2026-12-21".into()), fridge_days: 1 };
            let row = food_row(FoodRowInput { ready: vec![pot], ..row_input(quiet, plan()) }).unwrap().unwrap();
            assert_eq!((row.planned, row.warm, row.dish_id.as_deref()), (true, true, Some("chili")));
        }
        assert!(!food_row(row_input(false, plan())).unwrap().unwrap().warm);
        let broken = ReadyDish { dish_id: "chili".into(), cooked: Some("neulich".into()), fridge_days: 1 };
        assert!(food_row(FoodRowInput { ready: vec![broken], ..row_input(false, plan()) }).is_err());
    }

    #[test]
    fn vorschlaege_nach_aufwand() {
        let dishes = || row_input(false, vec![]).dishes;
        let ids = |max| -> Vec<String> {
            let ideas = suggest(dishes(), vec![], vec![], "2026-12-22".into(), max).unwrap();
            ideas.into_iter().map(|i| i.dish_id).collect()
        };
        assert_eq!(ids(Effort::None), ["brot"]);
        assert_eq!(ids(Effort::Cook), ["brot", "chili"]);
    }

    #[test]
    fn zuhause_rueckt_vor_und_sagt_was_fehlt() {
        let need = |dish: &str, name: &str| DishPart {
            dish_id: dish.into(),
            name: name.into(),
            unit: None,
            grocery_id: None,
        };
        let ideas = |home: &[&str]| {
            let dish = |id: &str| DishFact { id: id.into(), effort: Effort::Cook };
            let needs = vec![need("suppe", "Möhren"), need("suppe", "Lauch"), need("suppe", "Salz")];
            let home = home.iter().map(|n| NamedFood { grocery_id: (*n).into(), name: (*n).into() }).collect();
            let dishes = vec![dish("chili"), dish("suppe")];
            let got = suggest_home(dishes, vec![], vec![], "2026-12-22".into(), Effort::Cook, needs, home).unwrap();
            got.into_iter().map(|i| (i.dish_id, i.there, i.missing)).collect::<Vec<_>>()
        };
        assert_eq!(ideas(&["Möhren"])[0], ("suppe".into(), 1, vec!["Lauch".into()]));
        assert_eq!(ideas(&[])[0], ("chili".into(), 0, vec![]));
    }

    #[test]
    fn haeufige_gerichte_mit_tagen_als_text() {
        let ate =
            |day: &str| Eaten { day: day.into(), name: "Brot".into(), dish_id: Some("brot".into()), liked: Some(3) };
        let known = || vec![KnownDish { id: "brot".into(), name: "Brot".into(), deleted: false }];
        let count = |meals| dish_stats(meals, known(), "2026-12-01".into(), "2026-12-22".into());
        let stats = count(vec![ate("2026-12-20"), ate("2026-12-21")]).unwrap();
        let bread = &stats.often[0];
        assert_eq!((bread.name.as_str(), bread.dish_id.as_deref(), bread.times), ("Brot", Some("brot"), 2));
        assert_eq!((bread.last_day.as_str(), bread.ratings, bread.liked), ("2026-12-21", 2, Some(3)));
        assert_eq!(stats.favorites.len(), 1);
        assert_eq!(count(vec![ate("gestern")]).err().unwrap(), "kein Datum: gestern");
    }

    #[test]
    fn zutaten_behalten_ihren_eintrag() {
        let mut first = match_ingredients(vec![], "200 g Linsen\nSalz".into());
        first[0].id = Some("a".into());
        first[0].grocery_id = Some("linsen".into());
        let after = match_ingredients(first, "Salz\n250 g Linsen".into());
        assert_eq!((after[1].id.as_deref(), after[1].grocery_id.as_deref()), (Some("a"), Some("linsen")));
        assert_eq!((after[1].amount, after[1].unit), (Some(250.0), Some(FoodUnit::G)));
    }

    #[test]
    fn einkauf_wird_zusammengezaehlt() {
        let oats = |done| ShopRow {
            id: "z".into(),
            grocery_id: "hafer".into(),
            amount: Some(100.0),
            unit: Some(FoodUnit::G),
            done,
        };
        let need = || vec![ShopNeed { grocery_id: "hafer".into(), amount: Some(50.0), unit: Some(FoodUnit::G) }];
        let more = merge_shopping(vec![oats(false)], need(), 1, 2.0);
        assert_eq!((more[0].id.as_deref(), more[0].amount), (Some("z"), Some(200.0)));
        let fresh = merge_shopping(vec![oats(true)], need(), 1, 2.0);
        assert_eq!((fresh[0].id.as_deref(), fresh[0].amount), (None, Some(100.0)));
    }

    #[test]
    fn zeichensatz_aus_der_kopfzeile() {
        let page = b"<script type=application/ld+json>{\"@type\":\"Recipe\",\"ingredients\":[\"1 \xd6l\"]}</script>";
        let draft = recipe_from_page(page.to_vec(), Some("text/html; charset=ISO-8859-1".into())).unwrap();
        assert_eq!((draft.ingredients, draft.servings), (vec!["1 Öl".to_string()], None));
        assert!(recipe_from_page(b"<p>nichts</p>".to_vec(), None).is_none());
    }

    #[test]
    fn gramm_bleiben_nur_bei_gleicher_menge() {
        let mut first = match_ingredients(vec![], "2 Eier\nSalz".into());
        first[0].grams = Some(110.0);
        let same = match_ingredients(first, "Salz\n2  Eier".into());
        assert_eq!(same[1].grams, Some(110.0));
        assert_eq!(match_ingredients(same, "3 Eier".into())[0].grams, None);
    }

    #[test]
    fn kalorien_vom_treffer_bis_zum_tag() {
        let flour = &food_search("Mehl".into())[0];
        assert!(!flour.key.is_empty() && flour.kcal100 > 300.0);
        assert_eq!(grams(Some(2.0), Some(FoodUnit::Tbsp), None), Some(30.0));
        assert_eq!(grams(Some(2.0), Some(FoodUnit::Piece), Some(60.0)), Some(120.0));

        let parts = || {
            let macros100 = Macros { protein: Some(20.0), fat: None, carbs: Some(0.0) };
            let part = |grams, kcal100| PotPart { grams, kcal100, macros100 };
            vec![part(Some(400.0), Some(230.0)), part(None, Some(300.0)), part(Some(5.0), None)]
        };
        let pot = pot_kcal(parts());
        assert_eq!((pot.kcal, pot.missing), (Some(920.0), vec![1, 2]));

        let eat = |weight_g, share, kind| meal_kcal(PotFact { parts: parts(), servings: 2.0, weight_g }, share, kind);
        let half = MealKcal { range: Some(KcalRange { min: 460.0, max: 460.0, at_least: true }), needs_weight: false };
        assert_eq!(eat(None, 1.0, ShareKind::Portion), half);
        assert_eq!(eat(None, 0.5, ShareKind::Fraction), half);
        assert_eq!(eat(Some(800), 400.0, ShareKind::Grams), half);
        assert_eq!(eat(None, 400.0, ShareKind::Grams), MealKcal { range: None, needs_weight: true });
        assert_eq!(eat(None, 1.5, ShareKind::Fraction), MealKcal { range: None, needs_weight: false });

        let sum = day_sum(vec![half.range, None, Some(KcalRange { min: 1745.0, max: 1900.0, at_least: false })], Some(2200));
        assert_eq!((sum.min, sum.max, sum.unknown, sum.over), (2320, 2320, 2, Some(120)));
    }

    #[test]
    fn gramm_vom_treffer_bis_zum_schnitt() {
        let bread = food_by_key("B101000".into()).unwrap();
        assert_eq!(bread.macros100, Macros { protein: Some(7.16), fat: Some(1.01), carbs: Some(38.0) });
        assert_eq!(food_search("Vollkornbrot".into())[0].macros100, bread.macros100);
        assert!(food_by_key("nichts".into()).is_none());

        let pot = |weight_g| {
            let egg = Macros { protein: Some(12.0), fat: None, carbs: Some(1.0) };
            let part = |macros100| PotPart { grams: Some(100.0), kcal100: Some(200.0), macros100 };
            PotFact { parts: vec![part(bread.macros100), part(egg)], servings: 2.0, weight_g }
        };
        let range = |g, at_least| Some(KcalRange { min: g, max: g, at_least });
        let one = meal_macros(pot(None), 1.0, ShareKind::Portion);
        assert_eq!(one, MacroRanges { protein: range(9.58, false), fat: range(0.505, true), carbs: range(19.5, false) });
        let none = MacroRanges { protein: None, fat: None, carbs: None };
        assert_eq!(meal_macros(pot(None), 100.0, ShareKind::Grams), none);

        let day = day_macros(vec![one, MacroRanges { fat: None, ..one }, MacroRanges { carbs: range(1.0, false), ..none }]);
        let sum = |g, unknown| GramSum { min: g, max: g, unknown };
        assert_eq!(day, MacroSums { protein: sum(19, 1), fat: GramSum { min: 0, max: 1, unknown: 3 }, carbs: sum(40, 0) });

        let mean = macro_average(vec![day, MacroSums { carbs: sum(20, 0), ..day }]);
        assert!(mean.protein.is_none() && mean.fat.is_none());
        assert_eq!(mean.carbs.map(|c| (c.days, c.min, c.max)), Some((2, 30, 30)));
        assert_eq!(photo_grams(20, 20), KcalRange { min: 18.0, max: 22.0, at_least: false });
    }

    #[test]
    fn ziel_nie_unter_dem_ruheumsatz() {
        let body = |formula| NeedInput {
            weight_kg: Some(80.0),
            height_cm: Some(180),
            age: Some(30),
            formula: Some(formula),
            activity: Some(1.4),
        };
        let man = need(body(Formula::M));
        assert_eq!((man.rest, man.daily, man.floor, man.goal), (Some(1780), Some(2500), 1780, Some(2500)));
        assert_eq!(need(body(Formula::F)).rest, Some(1620));
        assert_eq!((own_goal(1000, body(Formula::M)), own_goal(2201, body(Formula::M))), (1780, 2210));
    }

    #[test]
    fn vorhaben_und_schnitt_kommen_durch() {
        let body = |weight| NeedInput {
            weight_kg: Some(weight),
            height_cm: Some(180),
            age: Some(30),
            formula: Some(Formula::M),
            activity: Some(1.4),
        };
        let lose = aim_goal(body(80.0), Aim::Lose).unwrap();
        assert_eq!((lose.kcal, lose.floored), (2200, false));
        assert_eq!(aim_goal(body(80.0), Aim::Gain).map(|g| g.kcal), Some(2800));
        assert!(may_lose(body(80.0)) && !may_lose(body(59.9)) && aim_goal(body(59.9), Aim::Lose).is_none());
        assert!(matches!(aim_of(Some(2200), body(80.0)), Aim::Lose));
        assert!(matches!(aim_of(Some(2210), body(80.0)), Aim::Lose));

        let day = |min, max, unknown| DaySum { min, max, unknown, over: None };
        let mean = day_average(vec![day(1200, 1500, 0), day(2000, 2000, 0), day(400, 400, 1)]).unwrap();
        assert_eq!((mean.days, mean.min, mean.max), (2, 1600, 1750));
    }

    #[test]
    fn nummern_vom_markt_und_verlesene() {
        let read = |digits: &str| {
            let Ean { code, store } = ean(digits.into());
            (code, store)
        };
        assert_eq!(read("4006381333931"), (Some("4006381333931".into()), false));
        assert_eq!(read("036000291452"), (Some("0036000291452".into()), false));
        assert_eq!(read("2000000000008"), (None, true));
        assert_eq!(read("4006381333930"), (None, false));
    }
}
