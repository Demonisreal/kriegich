use std::cmp::Reverse;
use std::collections::HashMap;

use chrono::NaiveDate;

use crate::food::{DishDay, DishFact, Effort, MealFact, Suggestion, Unit, ingredient_line, name_key, past, suggest, taste};

/// Eine Zutat, wie sie im Gericht steht.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Need {
    pub dish_id: String,
    pub name: String,
    pub unit: Option<Unit>,
    pub grocery_id: Option<String>,
}

/// Ein Lebensmittel, wie es in der App heißt.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Food {
    pub grocery_id: String,
    pub name: String,
}

/// `there` und `missing` zählen ohne Grundzutaten.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HomeIdea {
    pub idea: Suggestion,
    pub there: u32,
    pub missing: Vec<String>,
}

// auch als Ende: „Olivenöl“, „Meersalz“, „Grillgewürz“
const STAPLE_ENDS: [&str; 7] = ["öl", "salz", "pfeffer", "zucker", "essig", "gewürz", "gewürze"];
const STAPLES: [&str; 16] = [
    "wasser",
    "leitungswasser",
    "salzwasser",
    "paprikapulver",
    "currypulver",
    "curry",
    "chilipulver",
    "chiliflocken",
    "knoblauchpulver",
    "zwiebelpulver",
    "muskat",
    "muskatnuss",
    "zimt",
    "kümmel",
    "kreuzkümmel",
    "kurkuma",
];
// nur getrocknet, frisch oder gefroren kauft man sie fürs Gericht
const HERBS: [&str; 6] = ["kräuter", "oregano", "thymian", "rosmarin", "majoran", "lorbeerblätter"];
const FRESH: [&str; 5] = ["frisch", "tk", "tiefgekühlt", "gefroren", "bund"];
// ab hier sagt der Name nur noch, wie oder wofür: „Thunfisch in Öl“, „Öl zum Braten“
const ASIDE: [&str; 10] = ["in", "im", "mit", "ohne", "aus", "nach", "zum", "zur", "für", "vom"];

/// Gewürze, Öl, Essig, Zucker und Wasser hat man da oder kauft sie nicht für ein Gericht.
pub fn is_staple(name: &str) -> bool {
    let key = name_key(name);
    let fresh = key.split([' ', ',', '(']).any(|w| FRESH.iter().any(|f| w.starts_with(f)));
    let main = key.split([',', '(']).next().unwrap_or_default();
    main.replace(['&', '/', '+'], " und ").replace(" oder ", " und ").split(" und ").all(|part| {
        let word = part.split(' ').take_while(|w| !ASIDE.contains(w)).filter(|w| !w.is_empty()).last();
        word.is_some_and(|w| {
            STAPLES.contains(&w) || HERBS.contains(&w) && !fresh || STAPLE_ENDS.iter().any(|end| w.ends_with(end))
        })
    })
}

// „Zwiebeln, gewürfelt“ sind Zwiebeln, das Komma in „Milch 3,5 %“ bleibt
fn plain(key: &str) -> &str {
    let addition = |at: &usize| !key[at + 1..].starts_with(|c: char| c.is_ascii_digit());
    let end = key.match_indices(',').map(|(at, _)| at).find(addition).unwrap_or(key.len());
    key[..end].trim_end()
}

// „Zwiebel“ und „Zwiebeln“, „Ei“ und „Eier“; „er“ nur nach „ei“, sonst wäre „Butt“ auch „Butter“
pub(crate) fn same_word(a: &str, b: &str) -> bool {
    let (short, long) = if a.len() <= b.len() { (a, b) } else { (b, a) };
    match long.strip_prefix(short) {
        Some("" | "n" | "en" | "e") => true,
        Some("er") => short.ends_with("ei"),
        _ => false,
    }
}

pub(crate) fn same_food(a: &str, b: &str) -> bool {
    let (a, b): (Vec<&str>, Vec<&str>) = (plain(a).split(' ').collect(), plain(b).split(' ').collect());
    a.len() == b.len() && a.iter().zip(&b).all(|(a, b)| same_word(a, b))
}

struct Shelved<'a> {
    id: &'a str,
    key: String,
    // „Dosen Tomaten“ von früher heißen heute „Tomaten aus der Dose“
    old: Option<(String, Option<Unit>)>,
}

pub(crate) struct Shelf<'a>(Vec<Shelved<'a>>);

impl<'a> Shelf<'a> {
    pub(crate) fn of(foods: &'a [Food]) -> Self {
        let shelved = |f: &'a Food| {
            let line = ingredient_line(&format!("1 {}", f.name));
            let packed = matches!(line.unit, Some(Unit::Pack | Unit::Piece));
            let old = packed.then(|| (name_key(&line.name), line.unit));
            Shelved { id: &f.grocery_id, key: name_key(&f.name), old }
        };
        Shelf(foods.iter().map(shelved).collect())
    }

    /// Das verknüpfte Lebensmittel zuerst, dann das mit genau dem Namen.
    pub(crate) fn find(&self, name: &str, unit: Option<Unit>, linked: Option<&str>) -> Vec<&'a str> {
        let key = name_key(name);
        let was = |old: &(String, Option<Unit>)| {
            same_food(&old.0, &key) && (old.1 == unit || key.contains("aus der dose"))
        };
        let mut found: Vec<(u8, &str)> = Vec::new();
        for f in &self.0 {
            if linked == Some(f.id) {
                found.push((0, f.id));
            } else if f.key == key {
                found.push((1, f.id));
            } else if same_food(&f.key, &key) {
                found.push((2, f.id));
            } else if f.old.as_ref().is_some_and(was) {
                found.push((3, f.id));
            }
        }
        found.sort_by_key(|(rank, _)| *rank);
        found.into_iter().map(|(_, id)| id).collect()
    }
}

/// Wie `suggest`, nur steht vorn, was schon da ist, dahinter, wovon mindestens die Hälfte da ist.
pub fn suggest_home(
    dishes: &[DishFact],
    meals: &[MealFact],
    plan: &[DishDay],
    today: NaiveDate,
    max_effort: Effort,
    needs: &[Need],
    home: &[Food],
) -> Vec<HomeIdea> {
    let shelf = Shelf::of(home);
    let mut by_dish: HashMap<&str, Vec<&Need>> = HashMap::new();
    for need in needs.iter().filter(|n| !is_staple(&n.name)) {
        by_dish.entry(&need.dish_id).or_default().push(need);
    }
    let mut ideas: Vec<HomeIdea> = suggest(dishes, meals, plan, today, max_effort)
        .into_iter()
        .map(|idea| {
            let needs = by_dish.remove(idea.dish_id.as_str()).unwrap_or_default();
            let (there, gone): (Vec<&Need>, Vec<&Need>) = needs
                .into_iter()
                .partition(|n| !shelf.find(&n.name, n.unit, n.grocery_id.as_deref()).is_empty());
            let mut missing: Vec<String> = Vec::new();
            for need in gone {
                if !missing.contains(&need.name) {
                    missing.push(need.name.clone());
                }
            }
            HomeIdea { idea, there: there.len() as u32, missing }
        })
        .collect();
    ideas.sort_by_key(|i| {
        let past = past(&i.idea.dish_id, meals, today);
        // was zuletzt nicht gut ankam, rückt auch mit vollem Kühlschrank nicht vor
        let liked = past.ratings == 0 || taste(past.liked, past.ratings) > 1;
        Reverse(match (i.there as usize, i.missing.len()) {
            (1.., 0) if liked => 2,
            (there @ 1.., gone) if liked && gone <= there => 1,
            _ => 0,
        })
    });
    ideas
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::motivation::tests::day;

    const TODAY: &str = "2026-12-22";

    fn needs(dish: &str, names: &[&str]) -> Vec<Need> {
        names
            .iter()
            .map(|line| {
                let line = ingredient_line(line);
                Need { dish_id: dish.into(), name: line.name, unit: line.unit, grocery_id: None }
            })
            .collect()
    }

    fn home(names: &[&str]) -> Vec<Food> {
        names.iter().map(|n| Food { grocery_id: format!("id-{n}"), name: (*n).into() }).collect()
    }

    fn ate(on: &str, dish: &str, liked: Option<u8>) -> MealFact {
        MealFact { day: day(on), dish_id: Some(dish.into()), liked }
    }

    fn ideas(dishes: &[&str], meals: &[MealFact], plan: &[DishDay], needs: &[Need], home: &[Food]) -> Vec<HomeIdea> {
        let dishes: Vec<_> = dishes.iter().map(|id| DishFact { id: (*id).into(), effort: Effort::Cook }).collect();
        suggest_home(&dishes, meals, plan, day(TODAY), Effort::Cook, needs, home)
    }

    fn order(ideas: &[HomeIdea]) -> Vec<&str> {
        ideas.iter().map(|i| i.idea.dish_id.as_str()).collect()
    }

    #[test]
    fn was_da_ist_kommt_zuerst() {
        let needs = [
            needs("auflauf", &["250 g Nudeln", "Käse", "Sahne"]),
            needs("hackpfanne", &["400 g Hackfleisch", "Nudeln", "Lauch", "Salz"]),
            needs("curry", &["Reis", "2 Möhren", "1 EL Currypulver", "Öl"]),
        ]
        .concat();
        let got = ideas(&["auflauf", "hackpfanne", "curry"], &[], &[], &needs, &home(&["reis", "Möhren", "Nudeln", "Hackfleisch"]));
        assert_eq!(order(&got), ["curry", "hackpfanne", "auflauf"]);
        assert_eq!((got[0].there, got[0].missing.len()), (2, 0));
        assert_eq!((got[1].there, &got[1].missing[..]), (2, &["Lauch".to_string()][..]));
        assert_eq!((got[2].there, got[2].missing.len()), (1, 2));
    }

    #[test]
    fn ohne_zuhause_oder_zutaten_bleibt_alles_wie_bisher() {
        let ids = ["brot", "chili", "suppe"];
        let dishes: Vec<_> = ids.iter().map(|id| DishFact { id: (*id).into(), effort: Effort::Cook }).collect();
        let meals = [ate("2026-12-01", "suppe", Some(3)), ate("2026-12-10", "brot", None)];
        let before = suggest(&dishes, &meals, &[], day(TODAY), Effort::Cook);
        let all = [needs("brot", &["Brot"]), needs("chili", &["Hackfleisch"])].concat();
        let only_staples = needs("brot", &["Salz", "Öl"]);
        for (needs, home) in [(&all[..], home(&[])), (&[], home(&["Brot"])), (&only_staples, home(&["Salz", "Öl"]))] {
            let got = ideas(&ids, &meals, &[], needs, &home);
            assert!(got.iter().all(|i| i.there == 0));
            assert_eq!(got.into_iter().map(|i| i.idea).collect::<Vec<_>>(), before);
        }
    }

    #[test]
    fn abgelehntes_gegessenes_und_geplantes_kommt_auch_dann_nicht() {
        let ids = ["abgelehnt", "gestern", "geplant", "naja", "neu"];
        let needs: Vec<_> = ids[..4].iter().flat_map(|id| needs(id, &["Reis"])).collect();
        let meals = [
            ate("2026-12-01", "abgelehnt", Some(1)),
            ate("2026-12-08", "abgelehnt", Some(1)),
            ate("2026-12-21", "gestern", Some(3)),
            ate("2026-12-01", "naja", Some(1)),
        ];
        let plan = [DishDay { day: day("2026-12-24"), dish_id: "geplant".into() }];
        let got = ideas(&ids, &meals, &plan, &needs, &home(&["Reis"]));
        assert_eq!(order(&got), ["neu", "naja"]);
        assert_eq!((got[1].there, got[1].missing.len()), (1, 0));
    }

    #[test]
    fn grundzutaten() {
        for name in [
            "Salz", "etwas Salz", "Salz und Pfeffer", "Schwarzer Pfeffer", "Pfeffer, frisch gemahlen", "Olivenöl",
            "Öl zum Braten", "Zucker", "Wasser", "warmes Wasser", "Italienische Kräuter", "Grillgewürz", "Paprikapulver",
            "Salz (grob)", "Salz & Pfeffer", "Salz/Pfeffer", "Öl oder Wasser", "Salz ohne Jod", "Getrocknete Kräuter",
            "Getrockneter Thymian", "Vanillezucker",
        ] {
            assert!(is_staple(name), "{name}");
        }
        for name in [
            "", "Thunfisch in Öl", "Wassermelone", "Zuckererbsen", "Salzstangen", "Paprika", "Reis", "Eier und Salz",
            "Pfefferminztee", "Käse mit Kräuter", "und", "Joghurt ohne Zucker", "Brot ohne Salz", "Milch oder Wasser",
            "Reis & Salz", "Butter/Öl", "frische Kräuter", "Kräuter, frisch", "Kräuter (TK)", "TK-Kräuter", "TK Kräuter",
            "Suppenkräuter", "frischer Thymian", "Zitronenwasser", "Kokoswasser",
        ] {
            assert!(!is_staple(name), "{name}");
        }
    }

    #[test]
    fn einzahl_und_mehrzahl() {
        let there = |line: &str, at_home: &str| ideas(&["x"], &[], &[], &needs("x", &[line]), &home(&[at_home]))[0].there;
        for (line, at_home) in [
            ("1 Zwiebel", "Zwiebeln"), ("2 Zwiebeln, gewürfelt", "Zwiebel"), ("2 Zwiebeln,gewürfelt", "Zwiebeln"),
            ("1 Ei", "Eier"), ("3 Eier", "Ei"), ("1 Möhre", "Möhren"), ("2 rote Zwiebeln", "Rote Zwiebel"), ("1 Brot", "Brote"),
            ("1 Dose Tomaten, gehackt", "Tomaten aus der Dose"),
        ] {
            assert_eq!(there(line, at_home), 1, "{line} / {at_home}");
        }
        for (line, at_home) in [
            ("1 Ei", "Eis"), ("Eis", "Eier"), ("Reis", "Ei"), ("1 Ei", "Reis"), ("1 Birne", "Birnensaft"), ("Butter", "Butt"),
            ("Zwiebeln", "Rote Zwiebeln"), ("Milch 3,5 %", "Milch 3,8 %"), ("1 Dose Tomaten, gehackt", "Tomaten"),
            ("Eiernudeln", "Eier"),
        ] {
            assert_eq!(there(line, at_home), 0, "{line} / {at_home}");
        }
    }

    #[test]
    fn alte_namen_und_verknuepftes() {
        let there = |need: Need, home: &[Food]| ideas(&["x"], &[], &[], &[need], home)[0].there;
        let line = |text: &str| needs("x", &[text]).remove(0);
        assert_eq!(there(line("2 Dosen Tomaten"), &home(&["Dosen Tomaten"])), 1);
        assert_eq!(there(line("1 Glas Gurken"), &home(&["Glas Gurken"])), 1);
        assert_eq!(there(line("3 Gurken"), &home(&["Glas Gurken"])), 0);
        assert_eq!(there(line("3 Tomaten"), &home(&["Dosen Tomaten"])), 0);
        let linked = Need { grocery_id: Some("id-Hackfleisch gemischt".into()), ..line("500 g Hack") };
        assert_eq!(there(linked, &home(&["Hackfleisch gemischt"])), 1);
    }
}
