use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};
use std::ops::RangeInclusive;

use chrono::NaiveDate;

use crate::food::{DishDay, DishFact, Effort, MealFact, name_key, suggest};
use crate::leftovers::{Food, Need, Shelf, is_staple, same_food, same_word};
use crate::load::Load;
use crate::never::{DishText, has, is_fish, never_dish, never_food, words};
use crate::shop::Aisle;

const MINCE_DAYS: i64 = 0;
const RAW_DAYS: i64 = 2;
const FIRST_DAYS: RangeInclusive<i64> = 3..=14;
const MAX_FIRST: usize = 3;
const MAX_MISSING: usize = 2;
const MAX_SEND: usize = 40;
const LEAST_BEGUN: usize = 5;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RawMeat {
    Mince,
    Other,
}

const READY: [&str; 5] = ["dose", "konserve", "veg", "soja", "tofu"];
const CANNED: [&str; 4] = ["dose", "dosen", "konserve", "konserven"];
const SMOKED: [&str; 2] = ["geraeuchert", "raeucher"];
const MADE_WITH: [&str; 15] = [
    "bruehe", "fond", "suppe", "sosse", "sauce", "gewuerz", "pulver", "salz", "nudeln", "broetchen", "ei", "eier",
    "wurst", "wuerste", "wuerstchen",
];
const STAYS_RAW: [&str; 4] = ["bratw", "mett", "rohwurst", "skrei"];
const MEAT_LOAF: [&str; 2] = ["leberkaes", "fleischkaes"];
const MINCE: [&str; 14] = [
    "hackfl", "hacksteak", "faschiert", "tatar", "tartar", "cevapcici", "koefte", "bifteki", "bulette",
    "fleischbaell", "braet", "patty", "patties", "burger",
];
const MEAT: [&str; 33] = [
    "pute", "haehnchen", "huehn", "huhn", "chicken", "gefluegel", "truthahn", "schwein", "schnitzel", "steak",
    "gulasch", "geschnetzel", "roulade", "leber", "braten", "rippchen", "gyros", "filet", "kotelett", "kassler",
    "kasseler", "cordon", "kaninchen", "bratw", "mettw", "beef", "entrecote", "entrecôte", "tafelspitz", "frikadelle",
    "beinscheibe", "salsiccia", "poularde",
];
const MEAT_STARTS: [&str; 12] = [
    "enten", "gans", "gaens", "kalb", "lamm", "rinder", "rinds", "hirsch", "rehruecken", "rehkeule", "hasen", "lende",
];
const MEAT_WORDS: [&str; 4] = ["rind", "reh", "hase", "ente"];
const NO_MEAT: [&str; 8] =
    ["kleber", "compute", "huehnerauge", "lebertran", "leberwert", "talg", "schmalz", "gemueseschnitzel"];
const CRAYFISH: [&str; 3] = ["krebse", "krebsen", "krebsfleisch"];
const CURED: [&str; 5] = ["schinken", "speck", "bacon", "salami", "sucuk"];

fn starts(word: &str, list: &[&str]) -> bool {
    list.iter().any(|start| word.starts_with(start))
}

fn ends(word: &str, list: &[&str]) -> bool {
    list.iter().any(|end| word.ends_with(end))
}

fn is_cooked(word: &str) -> bool {
    let before = word.strip_suffix("gegart").or(word.strip_suffix("gekocht"));
    before.is_some_and(|before| !["un", "halb"].contains(&before))
}

fn is_mince(word: &str) -> bool {
    word.starts_with("hack")
        || word.ends_with("hack")
        || word.ends_with("gehacktes")
        || has(word, &MINCE)
        || word.contains("mett") && !word.contains("mettw")
}

fn is_meat(word: &str) -> bool {
    let illness = word.contains("krebs") && !word.contains("flusskrebs") && !ends(word, &CRAYFISH);
    !illness
        && !has(word, &NO_MEAT)
        && (has(word, &MEAT)
            || has(word, &MEAT_LOAF)
            || is_fish(word)
            || starts(word, &MEAT_STARTS)
            || MEAT_WORDS.contains(&word)
            || word.ends_with("ribs")
            || word.ends_with("fleisch") && !word.ends_with("fruchtfleisch"))
}

pub fn raw_meat(name: &str, aisle: Aisle) -> Option<RawMeat> {
    let mut words = words(name);
    let unbaked = words.iter().any(|w| has(w, &["selber", "braet"]) || w.starts_with("roh"));
    if let Some(aside) = words.iter().position(|w| ["zum", "zur", "fuer"].contains(&w.as_str())) {
        words.truncate(aside);
    }
    let made = |w: &str| ends(w, &MADE_WITH) && !has(w, &STAYS_RAW) || has(w, &MEAT_LOAF) && !unbaked;
    let ready = |part: &[String]| part.iter().any(|w| !made(w) && (starts(w, &READY) || is_cooked(w)));
    let smoked = |part: &[String]| part.iter().any(|w| starts(w, &SMOKED));
    let canned = |dish: &[String]| dish.iter().any(|w| CANNED.contains(&w.as_str()));

    let first = words.split(|w| w == "mit").next()?;
    let main = first.split(|w| w == "in" || w == "im").next()?;
    if main.iter().any(|w| w.starts_with("veg")) {
        return None;
    }
    let mut found: Vec<RawMeat> = words
        .split(|w| w == "mit")
        .filter(|dish| !canned(dish))
        .flat_map(|dish| dish.split(|w| w == "in" || w == "im"))
        .filter(|part| !ready(part))
        .flat_map(|part| {
            let smoked = smoked(part);
            part.iter().filter(|w| !made(w)).filter_map(move |w| match smoked {
                true => is_fish(w).then_some(RawMeat::Other),
                false if is_mince(w) => Some(RawMeat::Mince),
                false => is_meat(w).then_some(RawMeat::Other),
            })
        })
        .collect();
    let finished = canned(first) || ready(main) || smoked(main) || main.iter().any(|w| made(w) || has(w, &CURED));
    if aisle == Aisle::Meat && !finished {
        found.push(RawMeat::Other);
    }
    if found.contains(&RawMeat::Mince) { Some(RawMeat::Mince) } else { found.pop() }
}

const MED_PARTS: [&str; 9] =
    ["tablette", "insulin", "zaepfchen", "husten", "erkaeltung", "vitamin", "magnesium", "kapsel", "pflaster"];
const MED_ENDS: [&str; 3] = ["salbe", "salben", "tropfen"];
const MED_WORDS: [&str; 2] = ["spritze", "rezept"];
const MED_NAMES: [&str; 33] = [
    "ozempic", "wegovy", "semaglutid", "mounjaro", "tirzepatid", "trulicity", "dulaglutid", "victoza", "saxenda",
    "liraglutid", "lantus", "toujeo", "levemir", "tresiba", "novorapid", "fiasp", "humalog", "liprolog", "apidra",
    "actrapid", "humira", "adalimumab", "enbrel", "clexane", "heparin", "novalgin", "metamizol", "penicillin",
    "amoxicillin", "antibiotik", "ibuprofen", "paracetamol", "aspirin",
];
const MED_KINDS: [&str; 3] = ["medikament", "arznei", "nasenspray"];
const DRINKS: [&str; 4] = ["multivitaminsaft", "multivitaminnektar", "kaffeekapsel", "espressokapsel"];
const POST: [&str; 2] = ["brief", "rechnung"];
const CARE: [&str; 35] = [
    "sonnenmilch", "reinigungsmilch", "koerperbutter", "koerpermilch", "muttermilch", "sheabutter", "badesalz",
    "kontaktlinse", "dusch", "body", "scheuer", "spuel", "reiniger", "seife", "shampoo", "zahnpasta", "zahncreme",
    "zahnbuerste", "zahnseide", "waschmittel", "klopapier", "toilettenpapier", "backpapier", "alufolie",
    "frischhaltefolie", "muellbeutel", "kuechenrolle", "schwaemme", "tuecher", "grillkohle", "anzuender",
    "gesichtscreme", "rasier", "haarwachs", "wattestaebchen",
];
const CARE_WORDS: [&str; 2] = ["deo", "wc"];
const SURE_RAW: [&str; 46] = [
    "hack", "hackfleisch", "rinderhack", "rinderhackfleisch", "schweinehack", "schweinehackfleisch", "gehacktes",
    "mett", "haehnchen", "haehnchenbrust", "haehnchenbrustfilet", "haehnchenfilet", "haehnchenschenkel",
    "haehnchenkeulen", "suppenhuhn", "pute", "putenbrust", "putenschnitzel", "ente", "entenbrust", "schnitzel",
    "schweineschnitzel", "schweinefilet", "schweinebraten", "kotelett", "koteletts", "gulasch", "rindergulasch",
    "rouladen", "rinderrouladen", "rinderfilet", "steak", "steaks", "kasseler", "kassler", "lammkeule", "bratwurst",
    "lachs", "lachsfilet", "forelle", "kabeljau", "seelachs", "zander", "skrei", "garnelen", "fischfilet",
];
const COMMON: [&str; 326] = [
    "milch", "vollmilch", "buttermilch", "kokosmilch", "hafermilch", "sojamilch", "mandelmilch", "kondensmilch",
    "butter", "margarine", "sahne", "schlagsahne", "saure sahne", "creme fraiche", "crème fraîche", "schmand",
    "joghurt", "naturjoghurt", "fruchtjoghurt", "skyr", "quark", "kraeuterquark", "kefir", "ayran", "pudding", "ei",
    "eier", "eigelb", "kaese", "frischkaese", "huettenkaese", "schmelzkaese", "reibekaese", "streukaese",
    "butterkaese", "bergkaese", "schafskaese", "ziegenkaese", "hirtenkaese", "raclettekaese", "weichkaese", "gouda",
    "edamer", "emmentaler", "tilsiter", "cheddar", "brie", "camembert", "parmesan", "pecorino", "grana padano",
    "feta", "mozzarella", "burrata", "ricotta", "mascarpone", "gorgonzola", "halloumi", "wurst", "aufschnitt",
    "salami", "schinken", "kochschinken", "rohschinken", "speck", "schinkenwuerfel", "speckwuerfel", "lyoner",
    "mortadella", "fleischwurst", "jagdwurst", "leberwurst", "teewurst", "mettwurst", "bierschinken", "chorizo",
    "cabanossi", "wuerstchen", "putenwurst", "putenschinken", "brot", "vollkornbrot", "weissbrot", "roggenbrot",
    "mischbrot", "graubrot", "toastbrot", "fladenbrot", "knaeckebrot", "baguette", "ciabatta", "broetchen",
    "aufbackbroetchen", "laugenstangen", "brezeln", "croissants", "wraps", "tortillas", "zwieback", "pizzateig",
    "blaetterteig", "hefeteig", "muerbeteig", "reis", "basmatireis", "jasminreis", "milchreis", "risottoreis",
    "naturreis", "nudeln", "vollkornnudeln", "spaghetti", "makkaroni", "penne", "fusilli", "farfalle", "rigatoni",
    "tagliatelle", "linguine", "bandnudeln", "spiralnudeln", "suppennudeln", "reisnudeln", "glasnudeln",
    "eiernudeln", "lasagneplatten", "tortellini", "ravioli", "maultaschen", "gnocchi", "spaetzle", "schupfnudeln",
    "couscous", "bulgur", "quinoa", "hirse", "polenta", "griess", "graupen", "haferflocken", "muesli", "cornflakes",
    "mehl", "weizenmehl", "dinkelmehl", "roggenmehl", "speisestaerke", "semmelbroesel", "paniermehl", "trockenhefe",
    "zucker", "puderzucker", "rohrzucker", "vanillezucker", "salz", "meersalz", "honig", "ahornsirup", "marmelade",
    "konfituere", "nutella", "erdnussbutter", "schokolade", "kuvertuere", "kakao", "kekse", "apfelmus",
    "kartoffeln", "suesskartoffeln", "pellkartoffeln", "bratkartoffeln", "kartoffelpueree", "pommes", "kroketten",
    "knoedel", "zwiebeln", "schalotten", "fruehlingszwiebeln", "knoblauch", "moehren", "karotten", "kohlrabi",
    "sellerie", "knollensellerie", "staudensellerie", "pastinaken", "radieschen", "rettich", "rote bete", "lauch",
    "porree", "brokkoli", "blumenkohl", "rosenkohl", "gruenkohl", "weisskohl", "rotkohl", "spitzkohl", "wirsing",
    "chinakohl", "sauerkraut", "pak choi", "spinat", "rahmspinat", "blattspinat", "mangold", "salat", "kopfsalat",
    "eisbergsalat", "feldsalat", "rucola", "chicoree", "tomaten", "kirschtomaten", "cocktailtomaten", "paprika",
    "peperoni", "chilischoten", "gurke", "salatgurke", "gewuerzgurken", "zucchini", "aubergine", "kuerbis",
    "hokkaido", "mais", "zuckermais", "erbsen", "bohnen", "prinzessbohnen", "kidneybohnen", "kichererbsen",
    "rote linsen", "zuckerschoten", "spargel", "avocado", "avocados", "suppengruen", "tiefkuehlgemuese",
    "buttergemuese", "oliven", "apfel", "aepfel", "bananen", "orangen", "mandarinen", "clementinen", "grapefruit",
    "zitronen", "limetten", "trauben", "weintrauben", "erdbeeren", "himbeeren", "brombeeren", "heidelbeeren",
    "blaubeeren", "johannisbeeren", "stachelbeeren", "kirschen", "pflaumen", "zwetschgen", "pfirsiche",
    "nektarinen", "aprikosen", "kiwi", "kiwis", "mango", "mangos", "ananas", "melone", "wassermelone",
    "honigmelone", "feigen", "datteln", "rosinen", "rhabarber", "walnuesse", "haselnuesse", "erdnuesse",
    "cashewkerne", "pinienkerne", "sonnenblumenkerne", "sesam", "kokosraspel", "tofu", "raeuchertofu", "hummus",
    "pesto", "senf", "ketchup", "mayonnaise", "remoulade", "tzatziki", "sojasosse", "tomatensosse", "tomatenmark",
    "kapern", "meerrettich", "gemuesebruehe", "huehnerbruehe", "rinderbruehe", "pfeffer", "paprikapulver",
    "currypulver", "muskatnuss", "kreuzkuemmel", "oregano", "basilikum", "petersilie", "schnittlauch", "dill",
    "koriander", "majoran", "estragon", "zimt", "vanilleschoten", "thunfisch", "raeucherlachs", "fischstaebchen",
    "matjes", "chicken nuggets", "tiefkuehlpizza", "apfelsaft", "orangensaft", "mineralwasser",
];
const BEFORE: [&str; 8] = ["frisch", "bio", "tiefgekuehlt", "gekocht", "rot", "gruen", "klein", "gross"];
const BEFORE_ENDS: [&str; 6] = ["", "e", "er", "es", "en", "em"];
const LEAST_PLURAL: usize = 5;

fn says_mg(name: &str) -> bool {
    let name = name.to_lowercase();
    let mut before = "";
    name.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).any(|w| {
        let number = |text: &str| !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit());
        let found = w.strip_suffix("mg").is_some_and(|n| number(if n.is_empty() { before } else { n }));
        before = w;
        found
    })
}

fn long_words(text: &str) -> Vec<String> {
    words(text).into_iter().filter(|w| w.len() > 1).collect()
}

pub(crate) fn split_meds(hidden: &[String]) -> Vec<Vec<String>> {
    hidden.iter().map(|med| long_words(med)).filter(|med| !med.is_empty()).collect()
}

pub(crate) fn is_private(name: &str, meds: &[Vec<String>]) -> bool {
    let words = long_words(name);
    let is = |word: &str, med: &str| word == med || med.chars().count() >= LEAST_BEGUN && word.starts_with(med);
    let named = |med: &Vec<String>| words.windows(med.len()).any(|part| part.iter().zip(med).all(|(w, m)| is(w, m)));
    let drink = has(&words.concat(), &DRINKS);
    says_mg(name)
        || words.iter().any(|w| {
            let whole = MED_WORDS.contains(&w.as_str()) || CARE_WORDS.contains(&w.as_str());
            let med = has(w, &MED_PARTS) && !(drink && has(w, &["vitamin", "kapsel"]));
            let post = has(w, &POST) && !w.contains("briefchen");
            whole || med || post || has(w, &MED_NAMES) || has(w, &MED_KINDS) || ends(w, &MED_ENDS) || has(w, &CARE)
        })
        || meds.iter().any(named)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Here {
    Yes,
    Ask,
    AskFrozen,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HomeFood {
    pub id: String,
    pub grocery_id: Option<String>,
    pub name: String,
    pub aisle: Aisle,
    pub household: bool,
    pub bought: Option<NaiveDate>,
    pub frozen: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FridgeStart {
    pub id: String,
    pub here: Here,
    pub first: bool,
    pub frozen: bool,
}

fn is_drugstore(aisle: Aisle) -> bool {
    matches!(aisle, Aisle::Drugstore | Aisle::Household)
}

pub fn fridge_start(home: &[HomeFood], never: &[String], hidden: &[String], today: NaiveDate) -> Vec<FridgeStart> {
    let stashed = |food: &HomeFood| {
        food.grocery_id.as_ref() == Some(&food.id)
            && home.iter().any(|s| s.grocery_id == food.grocery_id && s.id != food.id && s.bought >= food.bought)
    };
    let meds = split_meds(hidden);
    let mut start = Vec::new();
    let mut waiting: Vec<(NaiveDate, &str, usize)> = Vec::new();
    for food in home {
        if food.household
            || is_drugstore(food.aisle)
            || never_food(&food.name, never)
            || is_private(&food.name, &meds)
            || stashed(food)
        {
            continue;
        }
        let days = food.bought.map(|day| (today - day).num_days());
        let packed_frozen = food.aisle == Aisle::Frozen;
        let raw = raw_meat(&food.name, food.aisle);
        let fresh = days.is_some_and(|days| days <= if raw == Some(RawMeat::Mince) { MINCE_DAYS } else { RAW_DAYS });
        let here = match raw {
            Some(_) if !food.frozen && !fresh => if packed_frozen { Here::AskFrozen } else { Here::Ask },
            _ => Here::Yes,
        };
        let keeps_short = matches!(food.aisle, Aisle::Produce | Aisle::Bread | Aisle::Chilled);
        if let Some(day) = food.bought
            && days.is_some_and(|days| FIRST_DAYS.contains(&days))
            && keeps_short
            && !food.frozen
            && raw.is_none()
        {
            waiting.push((day, &food.name, start.len()));
        }
        let frozen = food.frozen || raw.is_some() && packed_frozen;
        start.push(FridgeStart { id: food.id.clone(), here, first: false, frozen });
    }
    waiting.sort();
    for (.., at) in waiting.into_iter().take(MAX_FIRST) {
        start[at].first = true;
    }
    start
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FridgeFood {
    pub food: Food,
    pub also: Option<String>,
    pub first: bool,
    pub frozen: bool,
    pub raw: Option<RawMeat>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FridgeAsk {
    pub today: NaiveDate,
    pub quiet: bool,
    pub load: Load,
    pub max_effort: Effort,
    pub here: Vec<FridgeFood>,
    pub never: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FridgeDish {
    pub dish_id: String,
    pub last_day: Option<NaiveDate>,
    pub there: u32,
    pub first: Vec<String>,
    pub missing: Vec<String>,
    pub thaw: Vec<String>,
    pub raw: Vec<(String, RawMeat)>,
}

pub fn fridge_dishes(
    ask: &FridgeAsk,
    texts: &[DishText],
    dishes: &[DishFact],
    meals: &[MealFact],
    plan: &[DishDay],
    needs: &[Need],
) -> Vec<FridgeDish> {
    let own_names: HashSet<String> = texts.iter().filter(|t| t.own).map(|t| name_key(&t.name)).collect();
    let own: HashMap<&str, bool> = texts
        .iter()
        .filter(|t| t.own || !own_names.contains(&name_key(&t.name)))
        .filter(|t| !never_dish(t, &ask.never))
        .map(|t| (t.dish_id.as_str(), t.own))
        .collect();
    let dishes: Vec<DishFact> = dishes.iter().filter(|d| own.contains_key(d.id.as_str())).cloned().collect();

    let mut foods: Vec<Food> = ask.here.iter().map(|f| f.food.clone()).collect();
    foods.extend(ask.here.iter().filter_map(|f| Some(Food { name: f.also.clone()?, ..f.food.clone() })));
    let shelf = Shelf::of(&foods);
    let mut by_dish: HashMap<&str, Vec<&Need>> = HashMap::new();
    for need in needs.iter().filter(|n| !is_staple(&n.name)) {
        let listed = by_dish.entry(&need.dish_id).or_default();
        if !listed.iter().any(|n| name_key(&n.name) == name_key(&need.name)) {
            listed.push(need);
        }
    }

    let mut fitting: Vec<FridgeDish> = suggest(&dishes, meals, plan, ask.today, ask.max_effort)
        .into_iter()
        .map(|idea| {
            let mut dish = FridgeDish {
                last_day: idea.last_day,
                there: 0,
                first: Vec::new(),
                missing: Vec::new(),
                thaw: Vec::new(),
                raw: Vec::new(),
                dish_id: idea.dish_id,
            };
            for need in by_dish.remove(dish.dish_id.as_str()).unwrap_or_default() {
                let ids = shelf.find(&need.name, need.unit, need.grocery_id.as_deref());
                let found: Vec<&FridgeFood> =
                    ask.here.iter().filter(|f| ids.contains(&f.food.grocery_id.as_str())).collect();
                if found.is_empty() {
                    dish.missing.push(need.name.clone());
                    continue;
                }
                dish.there += 1;
                if found.iter().any(|f| f.first) {
                    dish.first.push(need.name.clone());
                }
                if found.iter().all(|f| f.frozen) {
                    dish.thaw.push(need.name.clone());
                }
                if let Some(raw) = found.iter().filter(|f| !f.frozen).find_map(|f| f.raw) {
                    dish.raw.push((need.name.clone(), raw));
                }
            }
            dish
        })
        .filter(|dish| {
            let most = if ask.quiet { 0 } else { MAX_MISSING.min(dish.there as usize) };
            dish.there > 0 && dish.missing.len() <= most
        })
        .collect();
    fitting.sort_by_key(|dish| {
        (
            ask.load == Load::Little && !dish.missing.is_empty(),
            Reverse(dish.first.len()),
            dish.missing.len(),
            Reverse(dish.there),
            !own[dish.dish_id.as_str()],
        )
    });
    if ask.quiet {
        fitting.truncate(1);
    }
    fitting
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SendName {
    pub name: String,
    pub aisle: Option<Aisle>,
    pub household: bool,
    pub seen: bool,
    pub facts: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FoodOnly {
    pub send: Vec<String>,
    pub kept: Vec<String>,
}

fn is_before(word: &str) -> bool {
    BEFORE.iter().any(|before| word.strip_prefix(before).is_some_and(|end| BEFORE_ENDS.contains(&end)))
}

fn is_common(words: &[String]) -> bool {
    let same = |word: &str, food: &str| word == food || food.chars().count() >= LEAST_PLURAL && same_word(word, food);
    COMMON.iter().any(|food| {
        let food: Vec<&str> = food.split(' ').collect();
        food.len() == words.len() && words.iter().zip(food).all(|(word, food)| same(word, food))
    })
}

pub fn food_only(names: &[SendName], known: &[String], hidden: &[String]) -> FoodOnly {
    let known: Vec<String> = known.iter().map(|k| name_key(k)).collect();
    let meds = split_meds(hidden);
    let private = |n: &SendName| n.household || n.aisle.is_some_and(is_drugstore) || is_private(&n.name, &meds);
    let sure = |n: &SendName| {
        let key = name_key(&n.name);
        let words = words(&n.name);
        let before = words.iter().take_while(|w| is_before(w)).count();
        let bare = &words[before..];
        n.facts
            || n.aisle.is_some_and(|aisle| aisle != Aisle::Other)
            || !key.contains(',') && known.iter().any(|k| same_food(k, &key))
            || !bare.is_empty() && bare.iter().all(|w| SURE_RAW.contains(&w.as_str()))
            || !n.name.contains(char::is_numeric) && (0..=before).any(|at| is_common(&words[at..]))
    };
    let mut asked: Vec<(String, Vec<&SendName>)> = Vec::new();
    for name in names {
        let key = name_key(&name.name);
        match asked.iter_mut().find(|(k, _)| *k == key) {
            Some((_, same)) => same.push(name),
            None => asked.push((key, vec![name])),
        }
    }
    let (send, kept): (Vec<_>, Vec<_>) = asked
        .into_iter()
        .map(|(_, same)| same)
        .partition(|same| !same.iter().any(|n| private(n)) && same.iter().any(|n| sure(n)));
    let first = |same: Vec<&SendName>| same[0].name.clone();
    FoodOnly { send: send.into_iter().take(MAX_SEND).map(first).collect(), kept: kept.into_iter().map(first).collect() }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde::de::DeserializeOwned;
    use serde_json::{Value, json};

    use super::*;
    use crate::food::ingredient_line;
    use crate::load::tests::CaseLoad;
    use crate::motivation::tests::day;
    use crate::never::fold;
    use crate::shop::tests::aisles;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case<C> {
        fall: String,
        #[serde(flatten)]
        call: C,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case", deny_unknown_fields)]
    enum Call {
        RawMeat { names: Vec<(String, String)> },
        FridgeStart {
            today: String,
            home: Vec<HomeRow>,
            #[serde(default)]
            never: Vec<String>,
            #[serde(default)]
            hidden: Vec<String>,
        },
        FridgeDishes {
            today: String,
            #[serde(default)]
            quiet: bool,
            load: CaseLoad,
            max_effort: String,
            here: Vec<HereRow>,
            #[serde(default)]
            never: Vec<String>,
            dishes: Vec<DishRow>,
            #[serde(default)]
            meals: Vec<(String, String)>,
            #[serde(default)]
            plan: Vec<(String, String)>,
        },
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case", deny_unknown_fields)]
    enum SendCall {
        FoodOnly {
            names: Vec<SendRow>,
            known: Vec<String>,
            #[serde(default)]
            hidden: Vec<String>,
        },
    }

    // ohne `id` ein Kauf, die Sache heißt dann wie ihre ID
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct HomeRow {
        name: String,
        aisle: String,
        bought: Option<String>,
        id: Option<String>,
        #[serde(default)]
        household: bool,
        #[serde(default)]
        frozen: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct HereRow {
        name: String,
        also: Option<String>,
        id: Option<String>,
        #[serde(default)]
        first: bool,
        #[serde(default)]
        frozen: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct DishRow {
        id: String,
        name: String,
        effort: String,
        #[serde(default)]
        own: bool,
        ingredients: Vec<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct SendRow {
        name: String,
        aisle: Option<String>,
        #[serde(default)]
        household: bool,
        #[serde(default)]
        seen: bool,
        #[serde(default)]
        facts: bool,
    }

    fn aisle(name: &str) -> Aisle {
        aisles(&[name.into()])[0]
    }

    fn effort(name: &str) -> Effort {
        match name {
            "none" => Effort::None,
            "quick" => Effort::Quick,
            "cook" => Effort::Cook,
            other => panic!("kein Aufwand: {other}"),
        }
    }

    fn raw_json(raw: RawMeat) -> &'static str {
        match raw {
            RawMeat::Mince => "mince",
            RawMeat::Other => "other",
        }
    }

    fn home(row: HomeRow) -> HomeFood {
        HomeFood {
            id: row.id.unwrap_or_else(|| row.name.clone()),
            grocery_id: Some(row.name.clone()),
            aisle: aisle(&row.aisle),
            name: row.name,
            household: row.household,
            bought: row.bought.map(|on| day(&on)),
            frozen: row.frozen,
        }
    }

    fn here(row: HereRow) -> FridgeFood {
        FridgeFood {
            raw: raw_meat(&row.name, Aisle::Other),
            food: Food { grocery_id: row.id.unwrap_or_else(|| row.name.clone()), name: row.name },
            also: row.also,
            first: row.first,
            frozen: row.frozen,
        }
    }

    type Kitchen = (Vec<DishText>, Vec<DishFact>, Vec<Need>);

    fn kitchen(rows: Vec<DishRow>) -> Kitchen {
        let (mut texts, mut dishes, mut needs) = Kitchen::default();
        for row in rows {
            needs.extend(row.ingredients.iter().map(|line| {
                let line = ingredient_line(line);
                Need { dish_id: row.id.clone(), name: line.name, unit: line.unit, grocery_id: None }
            }));
            dishes.push(DishFact { id: row.id.clone(), effort: effort(&row.effort) });
            let DishRow { id: dish_id, name, own, ingredients, .. } = row;
            texts.push(DishText { dish_id, name, ingredients, own });
        }
        (texts, dishes, needs)
    }

    fn start_json(start: &[FridgeStart]) -> Value {
        let here = |here| match here {
            Here::Yes => "yes",
            Here::Ask => "ask",
            Here::AskFrozen => "ask_frozen",
        };
        let row = |s: &FridgeStart| json!({"id": s.id, "here": here(s.here), "first": s.first, "frozen": s.frozen});
        start.iter().map(row).collect()
    }

    fn dish_json(dish: &FridgeDish) -> Value {
        let raw: Vec<_> = dish.raw.iter().map(|(name, raw)| json!([name, raw_json(*raw)])).collect();
        json!({
            "dish": dish.dish_id,
            "last": dish.last_day.map(|day| day.to_string()),
            "there": dish.there,
            "first": dish.first,
            "missing": dish.missing,
            "thaw": dish.thaw,
            "raw": raw,
        })
    }

    fn run(call: Call) -> Value {
        match call {
            Call::RawMeat { names } => {
                names.iter().map(|(name, at)| json!(raw_meat(name, aisle(at)).map(raw_json))).collect()
            }
            Call::FridgeStart { today, home: rows, never, hidden } => {
                let rows: Vec<_> = rows.into_iter().map(home).collect();
                start_json(&fridge_start(&rows, &never, &hidden, day(&today)))
            }
            Call::FridgeDishes { today, quiet, load, max_effort, here: rows, never, dishes, meals, plan } => {
                let ask = FridgeAsk {
                    today: day(&today),
                    quiet,
                    load: load.into(),
                    max_effort: effort(&max_effort),
                    here: rows.into_iter().map(here).collect(),
                    never,
                };
                let ate = |(on, dish): (String, String)| MealFact { day: day(&on), dish_id: Some(dish), liked: None };
                let meals: Vec<_> = meals.into_iter().map(ate).collect();
                let planned = |(on, dish_id): (String, String)| DishDay { day: day(&on), dish_id };
                let plan: Vec<_> = plan.into_iter().map(planned).collect();
                let (texts, dishes, needs) = kitchen(dishes);
                fridge_dishes(&ask, &texts, &dishes, &meals, &plan, &needs).iter().map(dish_json).collect()
            }
        }
    }

    fn send_name(row: SendRow) -> SendName {
        let SendRow { name, aisle: at, household, seen, facts } = row;
        SendName { name, aisle: at.map(|at| aisle(&at)), household, seen, facts }
    }

    fn check<C: DeserializeOwned>(dir: &str, count: usize, run: fn(C) -> Value) {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures").join(dir);
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), count);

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
    fn alle_fixtures() {
        check("fridge", 81, run);
    }

    #[test]
    fn listen_stehen_gefaltet_da() {
        let lists: [&[&str]; 25] = [
            &READY, &CANNED, &SMOKED, &MADE_WITH, &STAYS_RAW, &MEAT_LOAF, &MINCE, &MEAT, &MEAT_STARTS, &MEAT_WORDS,
            &NO_MEAT, &CRAYFISH, &CURED, &MED_PARTS, &MED_ENDS, &MED_WORDS, &CARE, &CARE_WORDS, &SURE_RAW,
            &COMMON, &BEFORE, &MED_NAMES, &MED_KINDS, &DRINKS, &POST,
        ];
        for word in lists.concat() {
            assert_eq!(fold(word), word);
        }
    }

    #[test]
    fn nur_lebensmittel() {
        check("food_only", 27, |SendCall::FoodOnly { names, known, hidden }| {
            let names: Vec<_> = names.into_iter().map(send_name).collect();
            let FoodOnly { send, kept } = food_only(&names, &known, &hidden);
            json!({"send": send, "kept": kept})
        });
    }

    #[test]
    fn sicher_rohes_ist_roh() {
        for word in SURE_RAW {
            assert!(raw_meat(word, Aisle::Other).is_some(), "{word}");
        }
    }

    fn asset(file: &str) -> Value {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../app/assets").join(file);
        serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap()
    }

    fn known_meds() -> Vec<String> {
        #[derive(Deserialize)]
        struct Med {
            name: String,
            #[serde(default)]
            auch: Vec<String>,
        }
        let meds: Vec<Med> = serde_json::from_value(asset("meds/de.json")).unwrap();
        meds.into_iter().flat_map(|m| [vec![m.name], m.auch].concat()).collect()
    }

    #[test]
    fn gaengiges_ist_weder_haushalt_noch_mittel() {
        let meds = known_meds();
        assert!(meds.len() > 73);
        let all = asset("food/de.json");
        let mut household: Vec<String> = serde_json::from_value(all["household"].clone()).unwrap();
        for aisle in ["household", "drugstore"] {
            household.extend(serde_json::from_value::<Vec<String>>(all["aisles"][aisle].clone()).unwrap());
        }
        for food in COMMON {
            assert!(!is_private(food, &split_meds(&meds)), "{food}");
            let row = |name: String| SendName { name, aisle: None, household: false, seen: false, facts: false };
            let rows = [row(food.into()), row(format!("Frische {food}"))];
            assert_eq!(food_only(&rows, &[], &meds).send.len(), 2, "{food}");
        }
        for name in household.iter().chain(&meds) {
            assert!(!is_common(&words(name)), "{name}");
        }
    }

    // mit den echten Lebensmitteln und Mitteln der App
    #[test]
    fn namen_aus_der_pruefung_bleiben_hier() {
        let all = asset("food/de.json");
        let mut known: Vec<String> = serde_json::from_value(all["food"].clone()).unwrap();
        for (aisle, names) in all["aisles"].as_object().unwrap() {
            if !["drugstore", "household"].contains(&aisle.as_str()) {
                known.extend(serde_json::from_value::<Vec<String>>(names.clone()).unwrap());
            }
        }
        known.extend(starters().into_iter().flat_map(|d| d.ingredients).map(|line| ingredient_line(&line).name));
        let names = [
            "Enterobene", "Entecavir", "Hühneraugenpflaster", "Lebertran", "Hirschtalgcreme", "Krebsvorsorge",
            "Brustkrebs", "Leberwerte", "Sekundenkleber", "Prothesenkleber", "Computer", "Bittersalz", "Glaubersalz",
            "Emser Salz", "Nasenspülsalz", "Spülmaschinensalz", "Blutzucker-Teststreifen", "Muttermilch",
            "Scheuermilch", "Bodymilch", "Sheabutter", "Abführschokolade", "Duschgel Milch und Honig",
            "Handseife Honig", "WC-Reiniger Zitrone", "Aspirin", "Nasenspray", "Shampoo", "Zahnpasta",
            "Ibuprofen 400 mg", "Ibuprofensaft", "Hustensaft", "Sonnenmilch", "Leber-Galle-Tee", "Zeug von Oma",
        ];
        for name in names {
            let row = |name: String| SendName { name, aisle: None, household: false, seen: true, facts: false };
            let rows = [row(name.into()), row(format!("Bio {name}"))];
            assert_eq!(food_only(&rows, &known, &known_meds()).send, Vec::<String>::new());
        }
    }

    #[test]
    fn haushalt_aus_der_vorlage_bleibt_hier() {
        let all = asset("food/de.json");
        for list in [&all["household"], &all["aisles"]["household"], &all["aisles"]["drugstore"]] {
            let names: Vec<String> = serde_json::from_value(list.clone()).unwrap();
            assert!(!names.is_empty());
            for name in names {
                let name = format!("{name} Honig");
                let row = SendName { name, aisle: None, household: false, seen: true, facts: true };
                assert_eq!(food_only(&[row], &[], &[]).send, Vec::<String>::new());
            }
        }
    }

    // alle Gerichte aus den Vorlagen, dazu ein eigenes mit Oliven
    fn starters() -> Vec<DishRow> {
        let all = asset("food/de.json");
        let mut rows: Vec<DishRow> = all["dishes"]
            .as_array()
            .unwrap()
            .iter()
            .map(|d| DishRow {
                id: d["name"].as_str().unwrap().into(),
                name: d["name"].as_str().unwrap().into(),
                effort: d["effort"].as_str().unwrap().into(),
                own: d["own"].as_bool().unwrap_or(false),
                ingredients: serde_json::from_value(d["ingredients"].clone()).unwrap(),
            })
            .collect();
        rows.push(DishRow {
            id: "gesperrt".into(),
            name: "Nudeln mit Oliven".into(),
            effort: "cook".into(),
            own: true,
            ingredients: vec!["Nudeln".into(), "Oliven".into()],
        });
        rows
    }

    fn named(name: &str) -> FridgeFood {
        here(HereRow { name: name.into(), also: None, id: None, first: name.contains('e'), frozen: false })
    }

    #[test]
    fn nie_fehlt_mehr_als_zwei_und_nie_kommt_gemiedenes() {
        let (texts, dishes, needs) = kitchen(starters());
        let mut shown = 0;
        for (quiet, step) in [false, true].into_iter().flat_map(|quiet| (1..=9).map(move |step| (quiet, step))) {
            for never in [vec!["Oliven".to_string()], vec!["Oliven".into(), "Käse".into()], vec!["Oliven".into(), "Fisch".into(), "Ei".into()]] {
                let ask = FridgeAsk {
                    today: day("2026-12-26"),
                    quiet,
                    load: Load::Some,
                    max_effort: Effort::Cook,
                    here: needs.iter().step_by(step).map(|n| named(&n.name)).collect(),
                    never,
                };
                let got = fridge_dishes(&ask, &texts, &dishes, &[], &[], &needs);
                shown += got.len();
                assert!(!quiet || got.len() <= 1 && got.iter().all(|d| d.missing.is_empty()));
                for dish in got {
                    let text = texts.iter().find(|t| t.dish_id == dish.dish_id).unwrap();
                    assert!(!never_dish(text, &ask.never) && dish.dish_id != "gesperrt", "{dish:?}");
                    assert!(dish.there > 0 && dish.missing.len() <= 2.min(dish.there as usize), "{dish:?}");
                }
            }
        }
        assert!(shown > 200, "{shown}");
    }

    #[test]
    fn ohne_etwas_und_nur_mit_grundzutaten_kommt_nichts() {
        let (texts, dishes, needs) = kitchen(starters());
        for names in [&[][..], &["Salz", "Öl", "Pfeffer", "Wasser"]] {
            let ask = FridgeAsk {
                today: day("2026-12-26"),
                quiet: false,
                load: Load::Much,
                max_effort: Effort::Cook,
                here: names.iter().map(|name| named(name)).collect(),
                never: vec![],
            };
            assert_eq!(fridge_dishes(&ask, &texts, &dishes, &[], &[], &needs), []);
        }
        assert_eq!(fridge_start(&[], &[], &[], day("2026-12-26")), []);
    }

    #[test]
    fn rohes_ist_nie_vorgewaehlt() {
        let today = day("2026-12-26");
        let names = ["Quark", "Lachs", "Hackfleisch", "Putenbrust", "Gurke", "Schnitzel", "Räucherforelle", "Ragout"];
        let at = [Aisle::Chilled, Aisle::Meat, Aisle::Produce, Aisle::Frozen, Aisle::Other];
        let home: Vec<HomeFood> = (0..200)
            .map(|i| HomeFood {
                id: i.to_string(),
                grocery_id: None,
                name: names[i % names.len()].into(),
                aisle: at[i / names.len() % at.len()],
                household: false,
                bought: (i % 17 > 0).then(|| today - chrono::Days::new(i as u64 % 17)),
                frozen: i % 11 == 0,
            })
            .collect();
        for some in home.chunks(5).chain([&home[..]]) {
            let start = fridge_start(some, &[], &[], today);
            assert_eq!(start.len(), some.len());
            assert!(start.iter().filter(|s| s.first).count() <= MAX_FIRST);
            for (food, s) in some.iter().zip(&start) {
                assert!(!s.first || raw_meat(&food.name, food.aisle).is_none() && !s.frozen, "{food:?}");
            }
        }
    }

    #[test]
    fn kein_name_bleibt_hier_und_geht_raus() {
        let known: Vec<String> = ["Brot", "Quark", "Käse"].map(String::from).to_vec();
        let words = ["Brot", "brot", "Zeug", "Insulin", "Käsebrot", "Hack", "Tropfen", "Quark"];
        let names: Vec<SendName> = (0..200)
            .map(|i| SendName {
                name: format!("{}{}", words[i % 8], if i % 3 == 0 { "" } else { &" extra"[..i % 7] }),
                aisle: (i % 5 == 0).then_some(Aisle::Drugstore),
                household: i % 13 == 0,
                seen: i % 4 == 0,
                facts: false,
            })
            .chain((0..60).map(|i| SendName {
                name: format!("Brot {}", "x".repeat(i + 1)),
                aisle: None,
                household: false,
                seen: false,
                facts: true,
            }))
            .collect();
        let FoodOnly { send, kept } = food_only(&names, &known, &["Hack".into()]);
        assert_eq!(send.len(), MAX_SEND);
        assert!(!kept.is_empty() && send.iter().all(|name| !kept.iter().any(|k| name_key(k) == name_key(name))));
        assert!(send.iter().all(|name| !is_private(name, &split_meds(&["Hack".into()]))));
    }
}
