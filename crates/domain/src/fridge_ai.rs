use std::slice::from_ref;

use crate::food::{Effort, ingredient_line, name_key, squeeze};
use crate::fridge::{FridgeAsk, is_private, split_meds};
use crate::leftovers::{Food, Shelf, is_staple, same_food};
use crate::never::{fold, has, never_food, never_in_idea};

const MAX_SEEN: usize = 40;
const MAX_MISSING: usize = 2;
const POSTCODE: usize = 5;
const PHONE: usize = 7;
const STREETS: [&str; 5] = ["weg", "allee", "platz", "gasse", "markt"];

const PROMISES: [&str; 13] = [
    "haltbar", "noch gut", "abgelaufen", "ablaufdat", "kalorien", "kcal", "abnehm", "diaet", "fettarm", "bekoemmlich",
    "gesund", "immun", "blutdruck",
];
const TIMES: [&str; 8] = ["tag", "tage", "tagen", "woche", "wochen", "monat", "monate", "monaten"];
const NUMBERS: [&str; 18] = [
    "ein", "eine", "einem", "einen", "einer", "zwei", "drei", "vier", "fuenf", "sechs", "sieben", "acht", "neun", "zehn",
    "paar", "mehrere", "einige", "wenige",
];
const EATEN_RAW: [&str; 10] = [
    "tatar", "carpaccio", "ceviche", "sashimi", "tiramisu", "mettbroetchen", "mettigel", "blutig", "noch rosa",
    "innen rosa",
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SeenFood {
    pub name: String,
    pub also: Option<String>,
    pub sure: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FridgeIdea {
    pub name: String,
    pub effort: Effort,
    pub uses: Vec<String>,
    pub missing: Vec<String>,
    pub ingredients: Vec<String>,
    pub steps: Vec<String>,
}

fn tokens(text: &str) -> Vec<String> {
    fold(text).split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).map(String::from).collect()
}

fn is_address(text: &str) -> bool {
    let spaced = text.split(|c: char| !c.is_ascii_digit() && !" -/()".contains(c));
    let digits = |part: &str| part.bytes().filter(u8::is_ascii_digit).count();
    let words = tokens(text);
    let house = |number: &str| number.len() < POSTCODE && number.starts_with(|c: char| c.is_ascii_digit());
    text.contains('@')
        || text.split(|c: char| !c.is_ascii_digit()).any(|number| number.len() >= POSTCODE)
        || spaced.map(digits).any(|count| count >= PHONE)
        || words.iter().any(|w| w.ends_with("strasse") || w.ends_with("str"))
        || words.windows(2).any(|pair| STREETS.iter().any(|end| pair[0].ends_with(end)) && house(&pair[1]))
}

pub fn is_private_name(name: &str, hidden: &[String]) -> bool {
    is_private(name, &split_meds(hidden)) || is_address(name)
}

fn promises(text: &str) -> bool {
    let text = fold(text);
    has(&text, &PROMISES)
        || text.split(['.', '!', '?', ';', ':']).map(tokens).any(|sentence| {
            let is = |words: &[&str]| sentence.iter().any(|w| words.contains(&w.as_str()));
            let begins = |start: &str| sentence.iter().any(|w| w.starts_with(start));
            let count = |w: &str| NUMBERS.contains(&w) || w.bytes().all(|b| b.is_ascii_digit());
            let glued = |w: &String| {
                let time = w.trim_start_matches(|c: char| c.is_ascii_digit());
                time.len() < w.len() && TIMES.contains(&time)
            };
            is(&["ablauf"])
                || is(&["haelt", "halten", "haltet"]) && (is(&["sich", "lange", "laenger"]) || begins("kuehl"))
                || begins("frisch") && begins("bleib")
                || sentence.iter().any(glued)
                || sentence.windows(2).any(|pair| count(&pair[0]) && TIMES.contains(&pair[1].as_str()))
        })
}

pub fn idea_allowed(named: &[String], steps: &[String], foods: &[String], never: &[String]) -> bool {
    let foods: Vec<String> = foods.iter().filter(|food| promises(food)).map(|food| fold(food)).collect();
    named.iter().chain(steps).all(|line| {
        let bare = foods.iter().fold(fold(line), |bare, food| bare.replace(food, ""));
        !never_in_idea(line, never) && !is_address(line) && !promises(&bare) && !has(&bare, &EATEN_RAW)
    })
}

pub fn fridge_names(read: &[SeenFood], never: &[String], hidden: &[String]) -> Vec<SeenFood> {
    let meds = split_meds(hidden);
    let mut foods: Vec<SeenFood> = Vec::new();
    for food in read {
        let name = squeeze(&food.name);
        let also = food.also.as_deref().map(squeeze);
        let both = format!("{name} {}", also.as_deref().unwrap_or_default());
        if never_food(&both, never) || is_private(&both, &meds) || is_address(&both) {
            continue;
        }
        match foods.iter_mut().find(|f| name_key(&f.name) == name_key(&name)) {
            Some(twice) => {
                twice.sure |= food.sure;
                twice.also = twice.also.take().or(also);
            }
            None => foods.push(SeenFood { name, also, sure: food.sure }),
        }
    }
    foods.truncate(MAX_SEEN);
    foods
}

pub fn idea_fits(idea: &FridgeIdea, ask: &FridgeAsk) -> bool {
    let named = [from_ref(&idea.name), &idea.ingredients[..], &idea.uses, &idea.missing].concat();
    let here: Vec<String> = ask.here.iter().map(|f| f.food.name.clone()).collect();
    if idea.effort > ask.max_effort || !idea_allowed(&named, &idea.steps, &here, &ask.never) {
        return false;
    }

    let mut foods: Vec<Food> = ask.here.iter().map(|f| f.food.clone()).collect();
    foods.extend(ask.here.iter().filter_map(|f| Some(Food { name: f.also.clone()?, ..f.food.clone() })));
    let shelf = Shelf::of(&foods);
    let mut there = false;
    let mut missing: Vec<String> = Vec::new();
    for line in idea.ingredients.iter().chain(&idea.missing).map(|line| ingredient_line(line)) {
        let key = name_key(&line.name);
        if is_staple(&line.name) {
            continue;
        }
        if !shelf.find(&line.name, line.unit, None).is_empty() {
            there = true;
        } else if !missing.iter().any(|m| same_food(m, &key)) {
            missing.push(key);
        }
    }
    there && missing.len() <= MAX_MISSING && idea.uses.iter().all(|name| !shelf.find(name, None, None).is_empty())
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::fridge::FridgeFood;
    use crate::load::Load;
    use crate::motivation::tests::day;

    // `server` steht nur da, wo der Server anders entscheidet, weil ihm etwas fehlt
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
        server: Option<Value>,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case", deny_unknown_fields)]
    enum Call {
        FridgeNames {
            read: Vec<SeenRow>,
            #[serde(default)]
            never: Vec<String>,
            #[serde(default)]
            hidden: Vec<String>,
        },
        IdeaFits {
            here: Vec<HereRow>,
            #[serde(default)]
            never: Vec<String>,
            max_effort: String,
            idea: IdeaRow,
        },
        // was davon eine Idee sonst guter Art ausschließt
        IdeaParts {
            #[serde(default)]
            never: Vec<String>,
            ingredients: Vec<String>,
            steps: Vec<String>,
        },
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct SeenRow {
        name: String,
        also: Option<String>,
        sure: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct HereRow {
        name: String,
        also: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct IdeaRow {
        name: String,
        effort: String,
        uses: Vec<String>,
        missing: Vec<String>,
        ingredients: Vec<String>,
        steps: Vec<String>,
    }

    fn effort(name: &str) -> Effort {
        match name {
            "none" => Effort::None,
            "quick" => Effort::Quick,
            "cook" => Effort::Cook,
            other => panic!("kein Aufwand: {other}"),
        }
    }

    fn here(row: HereRow) -> FridgeFood {
        let food = Food { grocery_id: row.name.clone(), name: row.name };
        FridgeFood { food, also: row.also, first: false, frozen: false, raw: None }
    }

    fn seen_json(food: &SeenFood) -> Value {
        let mut row = json!({"name": food.name, "sure": food.sure});
        if let Some(also) = &food.also {
            row["also"] = json!(also);
        }
        row
    }

    fn run(call: Call) -> Value {
        match call {
            Call::FridgeNames { read, never, hidden } => {
                let read: Vec<_> = read.into_iter().map(|SeenRow { name, also, sure }| SeenFood { name, also, sure }).collect();
                fridge_names(&read, &never, &hidden).iter().map(seen_json).collect()
            }
            Call::IdeaFits { here: rows, never, max_effort, idea } => {
                let ask = FridgeAsk {
                    today: day("2026-12-26"),
                    quiet: false,
                    load: Load::Some,
                    max_effort: effort(&max_effort),
                    here: rows.into_iter().map(here).collect(),
                    never,
                };
                let IdeaRow { name, effort: work, uses, missing, ingredients, steps } = idea;
                idea_fits(&FridgeIdea { name, effort: effort(&work), uses, missing, ingredients, steps }, &ask).into()
            }
            Call::IdeaParts { never, mut ingredients, mut steps } => {
                assert!(fits_with(&never, None, None));
                ingredients.retain(|line| !fits_with(&never, Some(line), None));
                steps.retain(|line| !fits_with(&never, None, Some(line)));
                json!({"ingredients": ingredients, "steps": steps})
            }
        }
    }

    fn fits_with(never: &[String], ingredient: Option<&String>, step: Option<&String>) -> bool {
        let ask = FridgeAsk {
            today: day("2026-12-26"),
            quiet: false,
            load: Load::Some,
            max_effort: Effort::Cook,
            here: vec![here(HereRow { name: "Kartoffeln".into(), also: None })],
            never: never.to_vec(),
        };
        let idea = FridgeIdea {
            name: "Kartoffelpfanne".into(),
            effort: Effort::Cook,
            uses: vec!["Kartoffeln".into()],
            missing: vec![],
            ingredients: ["300 g Kartoffeln".to_string()].iter().chain(ingredient).cloned().collect(),
            steps: ["Alles weich kochen.".to_string()].iter().chain(step).cloned().collect(),
        };
        idea_fits(&idea, &ask)
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/fridge_ai");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 35);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect, server } =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_ne!(server.as_ref(), Some(&expect), "{name}: der Server entscheidet hier gleich");
            let got = run(call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn listen_stehen_gefaltet_da() {
        let lists: [&[&str]; 5] = [&STREETS, &PROMISES, &TIMES, &NUMBERS, &EATEN_RAW];
        for word in lists.concat() {
            assert_eq!(fold(word), word);
        }
    }

    #[test]
    fn hoechstens_vierzig_namen() {
        let read: Vec<_> = (0..60).map(|i| SeenFood { name: format!("Käse {i}"), also: None, sure: true }).collect();
        assert_eq!(fridge_names(&read, &[], &[]), read[..MAX_SEEN]);
        assert_eq!(fridge_names(&[], &[], &[]), []);
    }
}
