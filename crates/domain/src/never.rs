use crate::batch::FISH;
use crate::leftovers::same_word;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DishText {
    pub dish_id: String,
    pub name: String,
    pub ingredients: Vec<String>,
    pub own: bool,
}

const APART: [(&str, &str); 4] =
    [("lauch", "knoblauch"), ("lauch", "schnittlauch"), ("lauch", "barlauch"), ("nuss", "muskatnuss")];
const LEAST_END: usize = 4;
const LEAST_WITHIN: usize = 5;
const AND: [&str; 3] = ["und", "oder", "sowie"];
const FILLER: [&str; 14] = [
    "alle", "alles", "aller", "jede", "jeder", "jedes", "art", "arten", "sorte", "sorten", "allgemein", "kein", "keine",
    "keinen",
];
const EGG: [&str; 4] = ["ei", "eier", "huehnerei", "huehnereier"];
const WITH_EGG: [&str; 7] = ["eigelb", "eiweiss", "eidotter", "eischnee", "ruehrei", "spiegelei", "huehnerei"];
const NOT_WITHIN: [(&str, &str); 2] = [("hase", "haselnuss"), ("butter", "butternut")];

pub(crate) fn fold(text: &str) -> String {
    let text = text.to_lowercase().replace("a\u{308}", "ae").replace("o\u{308}", "oe").replace("u\u{308}", "ue");
    text.replace('ä', "ae").replace('ö', "oe").replace('ü', "ue").replace('ß', "ss")
}

pub(crate) fn words(text: &str) -> Vec<String> {
    fold(text).split(|c: char| !c.is_alphabetic()).filter(|w| !w.is_empty()).map(String::from).collect()
}

pub(crate) fn has(word: &str, list: &[&str]) -> bool {
    list.iter().any(|part| word.contains(part))
}

pub(crate) fn is_fish(word: &str) -> bool {
    word.ends_with("aal")
        || word == "wels"
        || has(word, &["rollmops", "tuna", "skrei", "seeteufel", "gambas"])
        || FISH.iter().any(|fish| word.contains(&fold(fish)))
}

fn blunt(word: &str) -> String {
    word.replace("ae", "a").replace("oe", "o").replace("ue", "u")
}

fn stem(word: &str) -> &str {
    let long = |rest: &&str| rest.chars().count() >= LEAST_END;
    ["en", "e", "n"].iter().find_map(|end| word.strip_suffix(end).filter(long)).unwrap_or(word)
}

fn is_kind_of(word: &str, avoided: &str) -> bool {
    if same_word(word, avoided) {
        return true;
    }
    let (word, avoided) = (blunt(word), blunt(avoided));
    let (word_stem, avoided_stem) = (stem(&word), stem(&avoided));
    let ends = |word: &str, end: &str| end.chars().count() >= LEAST_END && word.ends_with(end);
    let apart = APART.iter().any(|(end, other)| *end == avoided_stem && word_stem.ends_with(other));
    !apart && (ends(&word, &avoided) || ends(word_stem, avoided_stem))
}

fn entries(never: &[String]) -> Vec<Vec<String>> {
    let parts = never.iter().flat_map(|entry| entry.split([',', ';', '/', '+', '&', '(', ')', '\n']));
    let mut entries = Vec::new();
    for part in parts {
        for named in words(part).split(|w| AND.contains(&w.as_str())) {
            let named = named.iter().filter(|w| !FILLER.contains(&w.as_str())).skip_while(|w| *w == "mit");
            entries.push(named.cloned().collect::<Vec<_>>());
        }
    }
    entries.retain(|named| !named.is_empty());
    entries
}

fn matches(line: &[String], never: &[String], same: fn(&str, &str) -> bool) -> bool {
    entries(never).iter().any(|avoided| {
        let any_fish = avoided.len() == 1 && same_word(&avoided[0], "fisch");
        any_fish && line.iter().any(|w| is_fish(w))
            || line.windows(avoided.len()).any(|part| part.iter().zip(avoided).all(|(w, a)| same(w, a)))
    })
}

fn is_made_of(word: &str, avoided: &str) -> bool {
    if is_kind_of(word, avoided) {
        return true;
    }
    if EGG.contains(&avoided) {
        return word.starts_with("eier") || has(word, &WITH_EGG);
    }
    let (word, avoided) = (blunt(word), blunt(avoided));
    let part = stem(&avoided);
    let long = part.chars().count();
    let other = word.starts_with("olivenol")
        || APART.iter().chain(&NOT_WITHIN).any(|(short, other)| *short == part && word.contains(other));
    !other && (long >= LEAST_END && word.starts_with(part) || long >= LEAST_WITHIN && word.contains(part))
}

pub fn never_in_idea(line: &str, never: &[String]) -> bool {
    matches(&words(line), never, is_made_of)
}

pub fn never_food(name: &str, never: &[String]) -> bool {
    matches(&words(name), never, is_kind_of)
}

pub fn never_dish(dish: &DishText, never: &[String]) -> bool {
    dish.ingredients.iter().any(|line| never_food(line, never)) || never_in_idea(&dish.name, never)
}

pub fn allowed_dishes(dishes: &[DishText], never: &[String]) -> Vec<String> {
    dishes.iter().filter(|dish| !never_dish(dish, never)).map(|dish| dish.dish_id.clone()).collect()
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case", deny_unknown_fields)]
    enum Call {
        // was davon gemieden wird
        NeverFood { names: Vec<String>, never: Vec<String> },
        NeverDish {
            dish: Dish,
            #[serde(default)]
            never: Vec<String>,
        },
        AllowedDishes { dishes: Vec<Dish>, never: Vec<String> },
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Dish {
        name: String,
        own: bool,
        #[serde(default)]
        ingredients: Vec<String>,
    }

    impl From<Dish> for DishText {
        fn from(dish: Dish) -> DishText {
            let Dish { name, own, ingredients } = dish;
            DishText { dish_id: name.clone(), name, ingredients, own }
        }
    }

    fn run(call: Call) -> Value {
        match call {
            Call::NeverFood { names, never } => {
                json!(names.iter().filter(|name| never_food(name, &never)).collect::<Vec<_>>())
            }
            Call::NeverDish { dish, never } => never_dish(&dish.into(), &never).into(),
            Call::AllowedDishes { dishes, never } => {
                json!(allowed_dishes(&dishes.into_iter().map(DishText::from).collect::<Vec<_>>(), &never))
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/never");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 17);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn listen_stehen_gefaltet_da() {
        let lists: [&[&str]; 5] =
            [&FILLER, &EGG, &WITH_EGG, &APART.map(|(_, whole)| whole), &NOT_WITHIN.map(|(_, whole)| whole)];
        for word in lists.concat() {
            assert_eq!(fold(word), word);
        }
    }
}
