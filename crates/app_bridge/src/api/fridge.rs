use domain::{fridge, fridge_ai, leftovers, never};

use crate::api::food::{DishDay, DishFact, DishPart, Effort, MealFact};
use crate::api::food::{dish_days, dish_facts, effort, meal_facts, needs_in};
use crate::api::shop::{Aisle, to_aisle};
use crate::api::tasks::parse_day;
use crate::api::week::{Load, to_load};

/// `own` ist falsch bei Vorlagen und Ideen.
pub struct DishText {
    pub dish_id: String,
    pub name: String,
    pub ingredients: Vec<String>,
    pub own: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum RawMeat {
    Mince,
    Other,
}

/// `Ask` steht unter „Noch da?“, `AskFrozen` fragt „Noch gefroren?“.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Here {
    Yes,
    Ask,
    AskFrozen,
}

/// `id` ist die der Sache oder `vorrat:` mit der ID der Zeile. `frozen` heißt: liegt im Gefrierfach.
pub struct HomeFood {
    pub id: String,
    pub grocery_id: Option<String>,
    pub name: String,
    pub aisle: Aisle,
    pub household: bool,
    pub bought: Option<String>,
    pub frozen: bool,
}

pub struct FridgeStart {
    pub id: String,
    pub here: Here,
    pub first: bool,
    pub frozen: bool,
}

/// `also` ist der Oberbegriff („Gouda“, „Käse“), `raw` kommt aus `raw_meat`.
pub struct FridgeFood {
    pub grocery_id: String,
    pub name: String,
    pub also: Option<String>,
    pub first: bool,
    pub frozen: bool,
    pub raw: Option<RawMeat>,
}

pub struct FridgeAsk {
    pub today: String,
    pub quiet: bool,
    pub load: Load,
    pub max_effort: Effort,
    pub here: Vec<FridgeFood>,
    pub never: Vec<String>,
}

pub struct RawPart {
    pub name: String,
    pub raw: RawMeat,
}

/// `first`, `missing`, `thaw` und `raw` nennen die Zutat, wie sie im Gericht steht.
pub struct FridgeDish {
    pub dish_id: String,
    pub last_day: Option<String>,
    pub there: u32,
    pub first: Vec<String>,
    pub missing: Vec<String>,
    pub thaw: Vec<String>,
    pub raw: Vec<RawPart>,
}

/// `seen` heißt vom Foto. `facts`: Es gibt Nährwerte dazu.
pub struct SendName {
    pub name: String,
    pub aisle: Option<Aisle>,
    pub household: bool,
    pub seen: bool,
    pub facts: bool,
}

/// `kept` steht im Blatt unter „Das bleibt hier“.
pub struct FoodOnly {
    pub send: Vec<String>,
    pub kept: Vec<String>,
}

/// Ein Fund auf dem Foto, wie der Server ihn schickt.
pub struct PhotoFood {
    pub name: String,
    pub also: Option<String>,
    pub sure: bool,
}

pub struct FridgeIdea {
    pub name: String,
    pub effort: Effort,
    pub uses: Vec<String>,
    pub missing: Vec<String>,
    pub ingredients: Vec<String>,
    pub steps: Vec<String>,
}

fn dish_texts(dishes: Vec<DishText>) -> Vec<never::DishText> {
    dishes
        .into_iter()
        .map(|d| never::DishText {
            dish_id: d.dish_id,
            name: d.name,
            ingredients: d.ingredients,
            own: d.own,
        })
        .collect()
}

fn raw_in(raw: RawMeat) -> fridge::RawMeat {
    match raw {
        RawMeat::Mince => fridge::RawMeat::Mince,
        RawMeat::Other => fridge::RawMeat::Other,
    }
}

fn raw_out(raw: fridge::RawMeat) -> RawMeat {
    match raw {
        fridge::RawMeat::Mince => RawMeat::Mince,
        fridge::RawMeat::Other => RawMeat::Other,
    }
}

fn ask_in(ask: FridgeAsk) -> Result<fridge::FridgeAsk, String> {
    let here = ask
        .here
        .into_iter()
        .map(|f| fridge::FridgeFood {
            food: leftovers::Food { grocery_id: f.grocery_id, name: f.name },
            also: f.also,
            first: f.first,
            frozen: f.frozen,
            raw: f.raw.map(raw_in),
        })
        .collect();
    Ok(fridge::FridgeAsk {
        today: parse_day(&ask.today)?,
        quiet: ask.quiet,
        load: to_load(ask.load),
        max_effort: effort(ask.max_effort),
        here,
        never: ask.never,
    })
}

/// Ein Eintrag in `never` trifft auch das Ende eines Worts, „Fisch“ jeden Fisch.
#[flutter_rust_bridge::frb(sync)]
pub fn never_food(name: String, never: Vec<String>) -> bool {
    never::never_food(&name, &never)
}

/// Die IDs der Gerichte, die vorgeschlagen werden dürfen, in derselben Reihenfolge.
#[flutter_rust_bridge::frb(sync)]
pub fn allowed_dishes(dishes: Vec<DishText>, never: Vec<String>) -> Vec<String> {
    never::allowed_dishes(&dish_texts(dishes), &never)
}

/// Im Zweifel roh.
#[flutter_rust_bridge::frb(sync)]
pub fn raw_meat(name: String, aisle: Aisle) -> Option<RawMeat> {
    fridge::raw_meat(&name, to_aisle(aisle)).map(raw_out)
}

/// `hidden` sind eigene Mittel und alle bekannten Wirkstoffe und Marken.
#[flutter_rust_bridge::frb(sync)]
pub fn fridge_start(
    home: Vec<HomeFood>,
    never: Vec<String>,
    hidden: Vec<String>,
    today: String,
) -> Result<Vec<FridgeStart>, String> {
    let home = home
        .into_iter()
        .map(|f| {
            Ok(fridge::HomeFood {
                id: f.id,
                grocery_id: f.grocery_id,
                name: f.name,
                aisle: to_aisle(f.aisle),
                household: f.household,
                bought: f.bought.as_deref().map(parse_day).transpose()?,
                frozen: f.frozen,
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    Ok(fridge::fridge_start(&home, &never, &hidden, parse_day(&today)?)
        .into_iter()
        .map(|s| {
            let here = match s.here {
                fridge::Here::Yes => Here::Yes,
                fridge::Here::Ask => Here::Ask,
                fridge::Here::AskFrozen => Here::AskFrozen,
            };
            FridgeStart { id: s.id, here, first: s.first, frozen: s.frozen }
        })
        .collect())
}

/// Alles, was passt, das Beste zuerst. Vorlagen haben `vorlage:` und den `name_key` als ID.
#[flutter_rust_bridge::frb(sync)]
pub fn fridge_dishes(
    ask: FridgeAsk,
    texts: Vec<DishText>,
    dishes: Vec<DishFact>,
    meals: Vec<MealFact>,
    plan: Vec<DishDay>,
    needs: Vec<DishPart>,
) -> Result<Vec<FridgeDish>, String> {
    let ask = ask_in(ask)?;
    let (meals, plan) = (meal_facts(meals)?, dish_days(plan)?);
    let fitting =
        fridge::fridge_dishes(&ask, &dish_texts(texts), &dish_facts(dishes), &meals, &plan, &needs_in(needs));
    Ok(fitting
        .into_iter()
        .map(|d| FridgeDish {
            dish_id: d.dish_id,
            last_day: d.last_day.map(|day| day.to_string()),
            there: d.there,
            first: d.first,
            missing: d.missing,
            thaw: d.thaw,
            raw: d.raw.into_iter().map(|(name, raw)| RawPart { name, raw: raw_out(raw) }).collect(),
        })
        .collect())
}

/// `known` sind alle Zutaten, die die App mitbringt. Was nicht sicher Essen ist, steht in `kept`.
#[flutter_rust_bridge::frb(sync)]
pub fn food_only(names: Vec<SendName>, known: Vec<String>, hidden: Vec<String>) -> FoodOnly {
    let names: Vec<_> = names
        .into_iter()
        .map(|n| fridge::SendName {
            name: n.name,
            aisle: n.aisle.map(to_aisle),
            household: n.household,
            seen: n.seen,
            facts: n.facts,
        })
        .collect();
    let fridge::FoodOnly { send, kept } = fridge::food_only(&names, &known, &hidden);
    FoodOnly { send, kept }
}

/// Doppeltes zusammengelegt, ohne Gemiedenes und Mittel, höchstens 40.
#[flutter_rust_bridge::frb(sync)]
pub fn fridge_names(read: Vec<PhotoFood>, never: Vec<String>, hidden: Vec<String>) -> Vec<PhotoFood> {
    let read: Vec<_> =
        read.into_iter().map(|f| fridge_ai::SeenFood { name: f.name, also: f.also, sure: f.sure }).collect();
    fridge_ai::fridge_names(&read, &never, &hidden)
        .into_iter()
        .map(|f| PhotoFood { name: f.name, also: f.also, sure: f.sure })
        .collect()
}

/// Zählt selbst nach, was fehlt, und meidet, was in `ask.never` steht.
#[flutter_rust_bridge::frb(sync)]
pub fn idea_fits(idea: FridgeIdea, ask: FridgeAsk) -> Result<bool, String> {
    let idea = fridge_ai::FridgeIdea {
        name: idea.name,
        effort: effort(idea.effort),
        uses: idea.uses,
        missing: idea.missing,
        ingredients: idea.ingredients,
        steps: idea.steps,
    };
    Ok(fridge_ai::idea_fits(&idea, &ask_in(ask)?))
}

#[cfg(test)]
mod tests {
    use super::*;

    const TODAY: &str = "2026-12-26";

    fn home(id: &str, name: &str, aisle: Aisle, bought: &str, frozen: bool) -> HomeFood {
        let grocery_id = Some(id.trim_start_matches("vorrat:").into());
        let bought = Some(bought.into());
        HomeFood { id: id.into(), grocery_id, name: name.into(), aisle, household: false, bought, frozen }
    }

    #[test]
    fn eingefroren_und_neu_gekauft_sind_zwei() {
        let foods = || {
            vec![
                home("hack", "Hackfleisch", Aisle::Meat, "2026-12-20", false),
                home("vorrat:hack", "Hackfleisch", Aisle::Meat, "2026-12-01", true),
                home("quark", "Quark", Aisle::Chilled, "2026-12-20", false),
                home("lachs", "Lachs", Aisle::Frozen, "2026-12-01", false),
                home("tropfen", "Baldrian Beispiel", Aisle::Other, "2026-12-20", false),
            ]
        };
        let start = fridge_start(foods(), vec![], vec!["Baldrian".into()], TODAY.into()).unwrap();
        let seen: Vec<_> = start.iter().map(|s| (s.id.as_str(), s.here, s.first, s.frozen)).collect();
        assert_eq!(
            seen,
            [
                ("hack", Here::Ask, false, false),
                ("vorrat:hack", Here::Yes, false, true),
                ("quark", Here::Yes, true, false),
                ("lachs", Here::AskFrozen, false, true),
            ]
        );
        assert!(fridge_start(foods(), vec![], vec![], "heute".into()).is_err());
    }

    fn text(name: &str, ingredients: &[&str], own: bool) -> DishText {
        DishText {
            dish_id: name.into(),
            name: name.into(),
            ingredients: ingredients.iter().map(|i| i.to_string()).collect(),
            own,
        }
    }

    #[test]
    fn hack_wird_zum_gericht_mit_rohem() {
        let need = |name: &str| DishPart { dish_id: "Hackpfanne".into(), name: name.into(), unit: None, grocery_id: None };
        let food = |name: &str, first| FridgeFood {
            grocery_id: name.into(),
            name: name.into(),
            also: None,
            first,
            frozen: false,
            raw: raw_meat(name.into(), Aisle::Other),
        };
        let found = |never: Vec<String>| {
            let ask = FridgeAsk {
                today: TODAY.into(),
                quiet: false,
                load: Load::Much,
                max_effort: Effort::Cook,
                here: vec![food("Hackfleisch", false), food("Tomaten", true)],
                never,
            };
            let texts = vec![text("Hackpfanne", &["Hackfleisch", "Tomaten", "Nudeln"], true)];
            let dishes = vec![DishFact { id: "Hackpfanne".into(), effort: Effort::Cook }];
            let meals = vec![MealFact { day: "2026-12-01".into(), dish_id: Some("Hackpfanne".into()), liked: None }];
            let needs = vec![need("Hackfleisch"), need("Tomaten"), need("Nudeln")];
            fridge_dishes(ask, texts, dishes, meals, vec![], needs).unwrap()
        };
        let [dish] = &found(vec![])[..] else { panic!() };
        assert_eq!((dish.there, dish.last_day.as_deref()), (2, Some("2026-12-01")));
        assert_eq!((&dish.first[..], &dish.missing[..]), (&["Tomaten".to_string()][..], &["Nudeln".to_string()][..]));
        assert_eq!((dish.raw[0].name.as_str(), dish.raw[0].raw), ("Hackfleisch", RawMeat::Mince));
        assert!(found(vec!["Tomaten".into()]).is_empty());
    }

    #[test]
    fn gerichte_mit_gemiedenem_fallen_weg() {
        let dishes = |own| vec![text("Risotto", &["Rosenkohl"], own), text("Suppe", &["Linsen"], own)];
        assert_eq!(allowed_dishes(dishes(true), vec![]), ["Risotto", "Suppe"]);
        assert_eq!(allowed_dishes(dishes(false), vec![]), ["Risotto", "Suppe"]);
        for own in [true, false] {
            assert_eq!(allowed_dishes(dishes(own), vec!["Rosenkohl".into()]), ["Suppe"]);
        }
        assert!(never_food("Grüne Oliven".into(), vec!["Oliven".into()]) && never_food("Lachs".into(), vec!["Fisch".into()]));
        assert_eq!(raw_meat("Hafermilch".into(), Aisle::Chilled), None);
    }

    #[test]
    fn nur_essen_geht_raus() {
        let name = |name: &str, aisle, seen| SendName { name: name.into(), aisle, household: false, seen, facts: false };
        let names = vec![
            name("Lauch", Some(Aisle::Produce), false),
            name("Wundertüte", None, true),
            name("Shampoo", Some(Aisle::Drugstore), false),
            name("Abendkapseln", Some(Aisle::Chilled), false),
        ];
        let sorted = food_only(names, vec![], vec!["Abendkapseln".into()]);
        assert_eq!((&sorted.send[..], &sorted.kept[..]), (
            &["Lauch".to_string()][..],
            &["Wundertüte".to_string(), "Shampoo".into(), "Abendkapseln".into()][..],
        ));
    }

    #[test]
    fn funde_vom_foto_ohne_gemiedenes() {
        let found = |name: &str, sure| PhotoFood { name: name.into(), also: None, sure };
        let read = vec![found("Quark", false), found("quark ", true), found("Rosenkohl", true), found("Ibuprofen", true)];
        let kept = fridge_names(read, vec!["Rosenkohl".into()], vec!["Ibuprofen".into()]);
        let kept: Vec<_> = kept.iter().map(|f| (f.name.as_str(), f.sure)).collect();
        assert_eq!(kept, [("Quark", true)]);
    }

    #[test]
    fn idee_nur_aus_dem_was_da_ist() {
        let fits = |ingredients: &[&str], effort, day: &str| {
            let quark = FridgeFood {
                grocery_id: "quark".into(),
                name: "Quark".into(),
                also: None,
                first: true,
                frozen: false,
                raw: None,
            };
            let ask = FridgeAsk {
                today: day.into(),
                quiet: false,
                load: Load::Much,
                max_effort: Effort::Quick,
                here: vec![quark],
                never: vec!["Rosenkohl".into()],
            };
            let idea = FridgeIdea {
                name: "Quarkbrot".into(),
                effort,
                uses: vec!["Quark".into()],
                missing: vec![],
                ingredients: ingredients.iter().map(|i| i.to_string()).collect(),
                steps: vec!["Aufs Brot streichen.".into()],
            };
            idea_fits(idea, ask)
        };
        assert_eq!(fits(&["200 g Quark", "Brot"], Effort::Quick, TODAY), Ok(true));
        assert_eq!(fits(&["200 g Quark", "Brot"], Effort::Cook, TODAY), Ok(false));
        assert_eq!(fits(&["200 g Quark", "Rosenkohl"], Effort::Quick, TODAY), Ok(false));
        assert_eq!(fits(&["Quark", "Brot", "Lauch", "Nudeln"], Effort::Quick, TODAY), Ok(false));
        assert!(fits(&["Quark"], Effort::Quick, "morgen").is_err());
    }
}
