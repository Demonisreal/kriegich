use std::cmp::Reverse;
use std::collections::{BTreeMap, BTreeSet};
use std::ops::RangeInclusive;

use crate::food::CookStep;
use crate::load::Load;

const MAX_HANDS: u16 = 60;
const MAX_WAIT: u16 = 600;
const HEAT: RangeInclusive<u16> = 50..=280;
const USUAL_HEAT: u16 = 200;
const OVEN_SLACK: u16 = 10;
const LATE_MIN: u32 = 3;
const HOT_MIN: u32 = 5;
const RICE_MIN: u32 = 30;
const LONG_BREAK_MIN: u32 = 60;
const TRIES: usize = 40;
const STRETCH_MIN: u32 = 25;
const BREAK_MIN: u32 = 5;
const FILL_MIN: u32 = 10;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CookPlace {
    None,
    Plate,
    Oven(u16),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StepTime {
    pub hands_min: u16,
    pub wait_min: u16,
    pub place: CookPlace,
    pub needs: Vec<u8>,
    pub ahead_min: u16,
    pub rice: bool,
    pub guessed: bool,
    pub missing: bool,
}

pub fn steps_key(step: &str) -> String {
    let plain = step.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase();
    let hash = plain.bytes().fold(0xcbf2_9ce4_8422_2325_u64, |h, b| (h ^ u64::from(b)).wrapping_mul(0x100_0000_01b3));
    format!("{hash:016x}")
}

const HANDS_ON: [&str; 11] = [
    "braten", "rühren", "schneiden", "schälen", "würfeln", "dünsten", "rösten", "kneten", "wenden", "schlagen",
    "formen",
];
const HANDS_OFF: [&str; 14] = [
    "kochen", "köcheln", "backen", "garen", "schmoren", "sieden", "dämpfen", "ziehen", "quellen", "ruhen", "gehen",
    "stehen", "warten", "kühlen",
];
const ON_STOVE: [&str; 9] =
    ["kochen", "köcheln", "braten", "schmoren", "dünsten", "sieden", "dämpfen", "erhitzen", "schmelzen"];
const STOVE: [&str; 5] = ["topf", "pfanne", "herd", "hitze", "stufe"];
const OFF_STOVE: [&str; 4] = ["vom herd", "ohne hitze", "aus dem ofen", "kühlschrank"];

fn ends(word: &str, list: &[&str]) -> bool {
    list.iter().any(|end| word.ends_with(end))
}

fn words(step: &str) -> Vec<String> {
    let mut words: Vec<String> = Vec::new();
    let mut last = ' ';
    let step = step.replace('⁄', "/").replace(" /", "/").replace("/ ", "/");
    let mut chars = step.chars().peekable();
    while let Some(c) = chars.next() {
        let split = matches!(words.last().map(String::as_str), Some("1" | "2" | "3")) && c == '/';
        let inside = matches!(c, ',' | '.' | ':') || split;
        let inside = inside && last.is_ascii_digit() && chars.peek().is_some_and(char::is_ascii_digit);
        let glued = inside || c.is_ascii_digit() && last.is_ascii_digit() || c.is_alphabetic() && last.is_alphabetic();
        let short = c == '.' && words.last().is_some_and(|w| w == "ca");
        if let Some(word) = words.last_mut().filter(|_| glued) {
            word.push(if c == ',' { '.' } else { c });
        } else if !short && (c.is_alphanumeric() || matches!(c, '.' | '!' | '?' | '°' | ',' | '(' | ')' | '×')) {
            words.push(c.into());
        }
        last = if inside { '0' } else { c };
    }
    words
}

const NUMBERS: [(&str, f32); 40] = [
    ("ein", 1.0),
    ("eine", 1.0),
    ("einen", 1.0),
    ("einer", 1.0),
    ("zwei", 2.0),
    ("drei", 3.0),
    ("vier", 4.0),
    ("fünf", 5.0),
    ("sechs", 6.0),
    ("sieben", 7.0),
    ("acht", 8.0),
    ("neun", 9.0),
    ("zehn", 10.0),
    ("elf", 11.0),
    ("zwölf", 12.0),
    ("dreizehn", 13.0),
    ("vierzehn", 14.0),
    ("fünfzehn", 15.0),
    ("sechzehn", 16.0),
    ("siebzehn", 17.0),
    ("achtzehn", 18.0),
    ("zwanzig", 20.0),
    ("dreißig", 30.0),
    ("vierzig", 40.0),
    ("fünfzig", 50.0),
    ("sechzig", 60.0),
    ("siebzig", 70.0),
    ("achtzig", 80.0),
    ("neunzig", 90.0),
    ("halbe", 0.5),
    ("halben", 0.5),
    ("viertel", 0.25),
    ("dreiviertel", 0.75),
    ("½", 0.5),
    ("¼", 0.25),
    ("¾", 0.75),
    ("anderthalb", 1.5),
    ("eineinhalb", 1.5),
    ("zweieinhalb", 2.5),
    ("dreieinhalb", 3.5),
];

fn number(word: &str) -> Option<f32> {
    let named = |word: &str| NUMBERS.iter().find(|(name, _)| *name == word).map(|(_, n)| *n);
    if !word.starts_with(|c: char| c.is_ascii_digit()) {
        let both = || word.split_once("und").and_then(|(ones, tens)| Some(named(ones)? + named(tens)?));
        return named(word).or_else(both);
    }
    let pair = |mark, whole: fn(f32, f32) -> f32| {
        word.split_once(mark).and_then(|(a, b)| Some(whole(a.parse().ok()?, b.parse().ok()?)))
    };
    word.parse().ok().or_else(|| pair(':', |h, min| h + min / 60.0)).or_else(|| pair('/', |a, b| a / b))
}

fn unit(word: &str) -> Option<f32> {
    match word {
        "sek" | "sekunde" | "sekunden" => Some(1.0 / 60.0),
        "min" | "minute" | "minuten" => Some(1.0),
        "viertelstunde" | "viertelstunden" => Some(15.0),
        "dreiviertelstunde" | "dreiviertelstunden" => Some(45.0),
        "h" | "std" | "stunde" | "stunden" => Some(60.0),
        _ => None,
    }
}

struct Span {
    from: usize,
    to: usize,
    min: f32,
    short: bool,
    hands_on: bool,
    prepared: bool,
    first_part: bool,
}

const PART_OF_IT: [&str; 6] = ["nach", "letzten", "ersten", "davon", "dabei", "alle"];
const ABOUT: [&str; 6] = ["etwa", "ca", "circa", "ungefähr", "rund", "knapp"];
const AND_THEN: [&str; 8] = ["dann", "danach", "anschließend", "weitere", "noch", "nochmal", "nochmals", "und"];
const TIMES: [&str; 8] = ["x", "×", "mal", "zweimal", "dreimal", "statt", "plus", "als"];
const RELATIVE: [&str; 7] = ["kürzer", "länger", "weniger", "mehr", "früher", "später", "eher"];
const EACH: [&str; 10] = [
    "pro", "je", "jeweils", "jede", "jeder", "jedes", "jeden", "portionsweise", "nacheinander", "wiederholen",
];
const WHOLE: [&str; 4] = ["insgesamt", "gesamt", "gesamtzeit", "zusammen"];
const OTHER_WAY: [&str; 9] = [
    "oder", "bzw", "umluft", "heißluft", "heißluftfritteuse", "airfryer", "schnellkochtopf", "dampfgarer", "mikrowelle",
];
const MEASURES: [&str; 12] = ["g", "kg", "ml", "cl", "dl", "l", "cm", "mm", "el", "tl", "°", "grad"];
const COOKING: [&str; 26] = [
    "kochen", "köcheln", "backen", "garen", "schmoren", "sieden", "dämpfen", "quellen", "ruhen", "braten", "dünsten",
    "rösten", "grillen", "frittieren", "pochieren", "blanchieren", "gratinieren", "simmern", "reduzieren", "marinieren",
    "einweichen", "auftauen", "abkühlen", "auskühlen", "kaltstellen", "durchziehen",
];
const BRIEF: [&str; 8] =
    ["anbraten", "andünsten", "anrösten", "angrillen", "ankochen", "aufkochen", "gebraten", "gebacken"];
const WARM_UP: [&str; 8] =
    ["heizen", "schwitzen", "hitzen", "wärmen", "schmelzen", "toasten", "karamellisieren", "heiß"];
const BRIEFLY: [&str; 7] =
    ["mitbraten", "mitrösten", "mitdünsten", "mitschwitzen", "aufrösten", "aufbacken", "toasten"];
const QUICK: [&str; 8] =
    ["kneten", "schlagen", "schneiden", "würfeln", "unterrühren", "einrühren", "verrühren", "darübergießen"];
const COOKS: [&str; 17] = [
    "koche", "kocht", "köchle", "köchelt", "backe", "backt", "bäckt", "brate", "brät", "gare", "gart", "schmore",
    "schmort", "dünste", "dünstet", "grille", "grillt",
];
const MACHINES: [&str; 6] = ["mikrowelle", "airfryer", "heißluftfritteuse", "schnellkochtopf", "dampfgarer", "grill"];

fn is_stop(word: &str) -> bool {
    matches!(word, "." | "!" | "?")
}

fn is_brief(words: &[String], at: usize) -> bool {
    let clause = words[..at].iter().rev().take_while(|w| !is_stop(w) && *w != ",");
    ends(&words[at], &BRIEF) || ends(&words[at], &BRIEFLY) && clause.into_iter().any(|w| w == "kurz")
}

fn is_noun(cased: &[String], at: usize) -> bool {
    let first = at == 0 || is_stop(&cased[at - 1]);
    !first && cased[at].starts_with(char::is_uppercase)
}

fn without_unit(words: &[String], cased: &[String], at: usize) -> bool {
    let before = if at > 0 { words[at - 1].as_str() } else { "" };
    let label = ["stufe", "schritt", "typ", "type", "gas", "nach", "alle"].contains(&before);
    if label || number(&words[at]).is_none_or(|n| n <= 1.0) {
        return false;
    }
    let then = AND_THEN.contains(&before) || WHOLE.contains(&before) || before == "erst";
    for (next, word) in words.iter().enumerate().skip(at + 1) {
        let word = word.as_str();
        if is_stop(word) || matches!(word, "," | "(" | ")") {
            return then && next == at + 1;
        }
        if is_noun(cased, next) || unit(word).is_some() || MEASURES.contains(&word) {
            return false;
        }
        if ends(word, &HANDS_ON) || ends(word, &HANDS_OFF) {
            return true;
        }
    }
    then && at + 1 == words.len()
}

fn count_from(words: &[String], unit: usize) -> usize {
    let mut from = unit - 1;
    while from > 0 {
        let before = words[from - 1].as_str();
        let range = from > 1 && matches!(before, "bis" | "oder") && number(&words[from - 2]).is_some();
        from -= match before {
            _ if range => 2,
            "eine" | "einer" => 1,
            _ if ABOUT.contains(&before) || before.starts_with(|c: char| c.is_ascii_digit()) => 1,
            _ => return from,
        };
    }
    from
}

fn spans(words: &[String], cased: &[String]) -> (Vec<Span>, bool) {
    let known = |w: &&String| ends(w, &HANDS_ON) || ends(w, &HANDS_OFF);
    let first_part = |w: &String| {
        ends(w, &WARM_UP) || ends(w, &BRIEF) || ends(w, &HANDS_ON) && !ends(w, &COOKING)
    };
    let mut spans: Vec<Span> = Vec::new();
    let mut parts: Vec<(usize, f32)> = Vec::new();
    let mut unclear = false;
    for (at, word) in words.iter().enumerate() {
        let word = word.as_str();
        let before = if at > 0 { words[at - 1].as_str() } else { "" };
        let (from, min, short) = if let Some(factor) = unit(word) {
            let quarter = word.contains("viertel");
            let Some(count) = number(before).or(quarter.then_some(1.0)) else {
                let now_and_then = before == "paar" && at > 1 && words[at - 2] == "alle";
                unclear |= !now_and_then && !PART_OF_IT.contains(&before);
                continue;
            };
            let from = if number(before).is_some() { count_from(words, at) } else { at };
            let broken = matches!(before, "½" | "¼" | "¾") || before.contains('/');
            let whole = if broken && at > 1 { words[at - 2].parse::<f32>().unwrap_or(0.0) } else { 0.0 };
            (from, ((whole + count) * factor).max(1.0), factor <= 1.0)
        } else if without_unit(words, cased, at) {
            let goes_on = spans.last().is_some_and(|s| s.short && !words[s.to..at].iter().any(|w| is_stop(w)));
            match number(word).filter(|_| goes_on && AND_THEN.contains(&before)) {
                Some(min) => (at, min, true),
                None => {
                    unclear = true;
                    continue;
                }
            }
        } else {
            let days = matches!(word, "tag" | "tage" | "tagen") && number(before).is_some();
            unclear |= days || word == "nacht" || ["minüt", "stünd"].iter().any(|part| word.contains(part));
            continue;
        };
        let to = at + 1;
        let lead = if from > 0 { words[from - 1].as_str() } else { "" };
        let next = words.get(to).map_or("", String::as_str);
        unclear |= RELATIVE.contains(&next) || TIMES.contains(&next);
        if next == "vor" || PART_OF_IT.contains(&lead) {
            let to_go = next == "vor" && words.get(to + 1).is_some_and(|w| matches!(w.as_str(), "ende" | "schluss"));
            parts.extend((lead != "alle" && !to_go).then_some((from, min)));
            continue;
        }
        let joined = lead == "und" && from > 1 && number(&words[from - 2]).is_some();
        let until = lead == "bis" && from > 1 && unit(&words[from - 2]).is_some();
        let again = short && spans.last().is_some_and(|s| s.short && s.to == from);
        unclear |= joined || until || again || number(lead).is_some() || TIMES.contains(&lead);
        let start = words[..from].iter().rposition(|w| is_stop(w)).map_or(0, |stop| stop + 1);
        let end = words[to..].iter().position(|w| is_stop(w)).map_or(words.len(), |stop| to + stop);
        let sentence = &words[start..from];
        let stirring = sentence.windows(2).any(|w| w[0] == "unter" && w[1] == "rühren");
        let verb = words[to..end].iter().find(known).or_else(|| sentence.iter().rev().find(known));
        spans.push(Span {
            from,
            to,
            min,
            short,
            hands_on: stirring || verb.is_some_and(|w| ends(w, &HANDS_ON)),
            prepared: words[..from].iter().any(|w| ends(w, &HANDS_ON)),
            first_part: {
                let any = |w: &&String| known(w) || ends(w, &COOKING) || first_part(w);
                let own = words[to..end].iter().find(any).or_else(|| sentence.iter().rev().find(any));
                own.is_some_and(first_part)
            },
        });
    }
    let counted: f32 = spans.iter().map(|s| s.min).sum();
    let beside = |(at, min): &(usize, f32)| spans.iter().any(|s| s.from > *at) || *min >= counted;
    unclear |= !spans.is_empty() && parts.iter().any(beside);
    unclear |= !every_wait_timed(words, cased, &spans) || !every_end_timed(words, &spans);
    unclear |= !spans.is_empty() && as_long_again(words, spans.len());
    unclear |= !spans.is_empty() && !both_sides(words, &mut spans);
    let (spans, twice) = count_once(words, spans);
    (spans, unclear || twice)
}

fn both_sides(words: &[String], spans: &mut [Span]) -> bool {
    let next = |at: usize| words.get(at + 1).map_or("", String::as_str);
    let side = |at: &usize| {
        let each = matches!(words[*at].as_str(), "pro" | "je" | "jede" | "jeder") && next(*at).starts_with("seite");
        each || words[*at].starts_with("beidseit")
    };
    let sides = (0..words.len()).filter(side).count();
    let each = |at: usize| {
        let word = words[at].as_str();
        let fine = side(&at) || word == "je" && next(at) == "nach";
        EACH.contains(&word) && !fine && !(sides > 0 && matches!(word, "je" | "jeweils"))
    };
    let all = ["beide", "beiden", "alle", "allen"];
    let around = |at: usize| all.contains(&words[at].as_str()) && next(at) == "seiten";
    if (0..words.len()).any(|at| each(at) || around(at)) {
        return false;
    }
    match spans {
        _ if sides == 0 => true,
        [once] if sides == 1 && !words.iter().any(|w| WHOLE.contains(&w.as_str())) => {
            once.min *= 2.0;
            true
        }
        _ => false,
    }
}

fn every_wait_timed(words: &[String], cased: &[String], spans: &[Span]) -> bool {
    let waits = |at: usize| {
        let word = words[at].as_str();
        let next = words.get(at + 1).map_or("", String::as_str);
        let lasting = next == "lassen" && ends(word, &HANDS_OFF) || word == "kalt" && next == "stellen";
        let once = words[..at].iter().any(|w| matches!(w.as_str(), "wenn" | "bis" | "sobald"));
        let spills = word == "kocht" && words[at..].iter().take_while(|w| !is_stop(w)).any(|w| w == "über");
        let finite = COOKS.contains(&word) && !once && !spills;
        let done = word == "gar" && next != "nicht" || word == "kerntemperatur" || finite;
        let never = words[at.saturating_sub(2)..at].iter().any(|w| w == "nicht");
        let cooks = !is_noun(cased, at) && (lasting || ends(word, &COOKING) && !is_brief(words, at));
        (!never && cooks, done)
    };
    if spans.is_empty() && (0..words.len()).any(|at| waits(at).1) {
        return false;
    }
    let by_hand = |word: &str| ends(word, &HANDS_ON) || ends(word, &WARM_UP);
    let verb = |at: &usize| waits(*at).0 || by_hand(&words[*at]) && !(*at > 0 && words[at - 1] == "unter");
    let verbs: Vec<usize> = (0..words.len()).filter(verb).collect();
    let right_after = |at: &usize| {
        let own = spans.iter().find(|s| s.from == at + 1 && !waits(*at).0);
        own.filter(|s| words.get(s.to).is_none_or(|w| is_stop(w) || w == ",")).map(|s| s.from)
    };
    let mut taken: BTreeSet<usize> = verbs.iter().filter_map(right_after).collect();
    verbs.iter().enumerate().filter(|(_, at)| waits(**at).0).all(|(nth, at)| {
        let from = if nth > 0 { verbs[nth - 1] } else { 0 };
        let to = verbs.get(nth + 1).copied().unwrap_or(words.len());
        let own = |range: std::ops::Range<usize>| {
            let free = |from: &usize| range.contains(from) && !taken.contains(from);
            spans.iter().map(|s| s.from).filter(free).collect::<Vec<_>>()
        };
        let ahead = own(from..*at);
        let own = if ahead.is_empty() { own(*at..to) } else { ahead };
        taken.extend(own.iter().copied());
        !own.is_empty()
    })
}

fn every_end_timed(words: &[String], spans: &[Span]) -> bool {
    if spans.iter().any(|s| !s.first_part) {
        return true;
    }
    let word = |at: usize| words.get(at).map_or("", String::as_str);
    let open = |at: usize| {
        let start = words[..at].iter().rposition(|w| is_stop(w)).map_or(0, |stop| stop + 1);
        let end = words[at..].iter().position(|w| is_stop(w)).map_or(words.len(), |stop| at + stop + 1);
        let before = &words[start..at];
        let never = before.iter().rev().take(3).any(|w| w == "nicht");
        if never || is_hint(&words[start..end]) {
            return false;
        }
        let verb = (start..at).rev().find(|b| ends(word(*b), &HANDS_ON) || ends(word(*b), &COOKING));
        let verb = verb.or_else(|| (start..at).rev().find(|b| word(*b) == "darübergießen"));
        let near = |from: usize| words[from..at].iter().filter(|w| *w == ",").count() < 2;
        let done = |w: &String| ends(w, &["weich", "gar", "zart", "durch", "fertig", "bissfest"]);
        let quick = verb.filter(|verb| near(*verb) && !words[at..end].iter().any(done)).is_some_and(|verb| {
            is_brief(words, verb) || ends(word(verb), &QUICK) && !says_rice(&words[start..end])
        });
        let timed = spans.iter().rfind(|s| s.to <= at && s.from >= start);
        let timed = timed.is_some_and(|s| near(s.to));
        let last = if at > start { word(at - 1) } else { "" };
        match word(at) {
            "lassen" => {
                let hot = last == "werden" && before.iter().rev().nth(1).is_some_and(|w| w == "heiß");
                let brief = matches!(last, "schmelzen" | "aufkochen" | "abtropfen" | "zerlaufen");
                let short = before.iter().rev().take_while(|w| *w != ",").any(|w| w == "kurz");
                !hot && !brief && !short && !ends(last, &HANDS_OFF) && !ends(last, &COOKING)
            }
            "wenn" => {
                let wish = matches!(word(at + 1), "du" | "vorhanden" | "nötig" | "möglich" | "gewünscht");
                !quick && !timed && !wish
            }
            "sobald" => !quick && !timed,
            "bis" => {
                let level = ["zu", "zum", "zur", "auf", "mittlerer", "hoher", "starker"].contains(&word(at + 1));
                !quick && !timed && !level && number(word(at + 1)).is_none()
            }
            "nach" | "laut" => {
                let stirred = words[at..end].iter().any(|w| w.ends_with("rühren"));
                !stirred && ["packung", "anleitung", "anweisung"].iter().any(|by| word(at + 1).starts_with(by))
            }
            _ => false,
        }
    };
    !(0..words.len()).any(open)
}

fn as_long_again(words: &[String], times: usize) -> bool {
    let pair = |w: &[String]| {
        let long = matches!(w[1].as_str(), "lang" | "lange");
        long && matches!(w[0].as_str(), "so" | "genauso" | "ebenso" | "gleich" | "nochmal")
    };
    let last = |at: usize| words.get(at + 1).is_none_or(|w| is_stop(w));
    let again = |at: usize| matches!(words[at].as_str(), "nochmal" | "nochmals" | "einmal") && last(at);
    let other = words.iter().any(|w| matches!(w.as_str(), "andere" | "anderen" | "zweite" | "zweiten"));
    let side = words.iter().any(|w| w.starts_with("seite"));
    words.windows(2).any(pair) || (0..words.len()).any(again) || times < 2 && other && side
}

fn count_once(words: &[String], spans: Vec<Span>) -> (Vec<Span>, bool) {
    let other_way = |part: &[String]| part.iter().any(|w| OTHER_WAY.contains(&w.as_str()));
    let brackets = |s: &Span| {
        let open = words[..s.from].iter().rposition(|w| w == "(" || w == ")").filter(|at| words[*at] == "(")?;
        let close = words[s.to..].iter().position(|w| w == ")").map_or(words.len(), |at| s.to + at);
        Some(&words[open..close])
    };
    let (aside, mut spans): (Vec<Span>, Vec<Span>) = spans.into_iter().partition(|s| brackets(s).is_some());
    if spans.is_empty() {
        spans = aside;
    } else if !aside.iter().all(|s| brackets(s).is_some_and(other_way)) {
        return (spans, true);
    }
    let mut unclear = spans.windows(2).any(|pair| other_way(&words[pair[0].to..pair[1].from]));
    let whole = |s: &Span| {
        let near = [s.from.checked_sub(1), Some(s.to)];
        near.iter().flatten().filter_map(|at| words.get(*at)).any(|w| WHOLE.contains(&w.as_str()))
    };
    if let Some(at) = spans.iter().position(whole).filter(|_| spans.len() > 1) {
        let total = spans.remove(at);
        let parts: f32 = spans.iter().map(|s| s.min).sum();
        unclear |= parts > total.min;
        if parts < total.min {
            spans = vec![total];
        }
    }
    (spans, unclear)
}

fn says_rice(words: &[String]) -> bool {
    let other = |w: &String| w.contains("kreis") || w.contains("preis");
    words.iter().any(|w| RICE.iter().any(|rice| w.contains(rice)) && !other(w))
}

fn guess(text: &str, needs: Vec<u8>, heat: &mut Option<u16>) -> StepTime {
    let all = words(text);
    let told = all.split_inclusive(|w| is_stop(w)).filter(|sentence| sentence.last().is_none_or(|w| w != "?"));
    let cased: Vec<String> = told.flatten().cloned().collect();
    let words: Vec<String> = cased.iter().map(|w| w.to_lowercase()).collect();
    let degrees = words.windows(2).filter(|w| matches!(w[1].as_str(), "grad" | "°"));
    let core = words.iter().any(|w| w.starts_with("kern"));
    let named = degrees.filter_map(|w| w[0].parse().ok()).find(|n| HEAT.contains(n) && !(core && *n < 100));
    *heat = named.or(*heat);

    let lower = text.to_lowercase();
    let oven = words.iter().any(|w| w.ends_with("ofen"));
    let baked = words.iter().any(|w| w.ends_with("backen"));
    let place = if named.is_none() && OFF_STOVE.iter().any(|off| lower.contains(off)) {
        CookPlace::None
    } else if named.is_some() || oven || baked && heat.is_some() {
        CookPlace::Oven(heat.unwrap_or(USUAL_HEAT))
    } else if words.iter().any(|w| ends(w, &ON_STOVE) || STOVE.contains(&w.as_str())) {
        CookPlace::Plate
    } else {
        CookPlace::None
    };

    let (spans, unclear) = spans(&words, &cased);
    let by_hand = |s: &&Span| s.hands_on && !matches!(place, CookPlace::Oven(_));
    let hands = spans.iter().filter(by_hand).map(|s| s.min).sum::<f32>().round() as u16;
    let wait = spans.iter().filter(|s| !by_hand(s)).map(|s| s.min).sum::<f32>().round() as u16;
    let preheat = lower.contains("vorheizen") && words.iter().filter(|w| w.ends_with("ofen")).count() < 2;
    let milk = words.iter().any(|w| w == "milch") && (lower.contains("warm machen") || lower.contains("erwärmen"));
    let machine = |at: usize| ends(&words[at], &MACHINES) && !(words[at] == "grill" && !is_noun(&cased, at));
    let machine = !milk && (0..words.len()).any(machine);
    let untimed = matches!(place, CookPlace::Oven(_)) && !preheat || machine;
    let wait = wait.saturating_add(hands.saturating_sub(MAX_HANDS));
    let missing = unclear || wait > MAX_WAIT || untimed && spans.iter().all(|s| s.first_part);
    let (hands_min, wait_min) = match spans.first() {
        Some(_) if hands > 0 => (hands.min(MAX_HANDS), wait.min(MAX_WAIT)),
        Some(first) => (if first.prepared { 5 } else { 1 }, wait.min(MAX_WAIT)),
        None if lower.contains("vorheizen") => (2, 10),
        None => (5, 0),
    };
    StepTime { hands_min, wait_min, place, needs, ahead_min: 0, rice: says_rice(&words), guessed: true, missing }
}

fn before(step: usize) -> Vec<u8> {
    step.checked_sub(1).and_then(|n| u8::try_from(n).ok()).into_iter().collect()
}

pub fn guess_steps(steps: &[CookStep]) -> Vec<StepTime> {
    let mut heat = None;
    let guess_at = |(i, step): (usize, &CookStep)| match step.number {
        Some(_) => guess(&step.text, before(i), &mut heat),
        None => StepTime {
            hands_min: 0,
            wait_min: 0,
            place: CookPlace::None,
            needs: before(i),
            ahead_min: 0,
            rice: false,
            guessed: true,
            missing: false,
        },
    };
    steps.iter().enumerate().map(guess_at).collect()
}

fn is_hint(sentence: &[String]) -> bool {
    let has = |word: &str| sentence.iter().any(|w| w == word);
    let first = sentence[0].as_str();
    let unless = matches!(first, "ist" | "sind" | "wird" | "werden") && has("zu");
    let other = has("geht") && (has("auch") || has("es"));
    let cooks = sentence.iter().any(|w| unit(w).is_some() || ends(w, &COOKING));
    has("?") || !cooks && (unless || other || matches!(first, "fertig" | "tipp" | "hinweis"))
}

fn only_a_hint(text: &str) -> bool {
    let words: Vec<String> = words(text).iter().map(|w| w.to_lowercase()).collect();
    words.split_inclusive(|w| is_stop(w)).all(is_hint)
}

pub fn known_steps(steps: &[CookStep], known: &[(String, StepTime)]) -> Vec<StepTime> {
    let mut now: BTreeMap<usize, usize> = BTreeMap::new();
    for (i, step) in steps.iter().enumerate() {
        let key = steps_key(&step.text);
        if let Some(old) = (0..known.len()).find(|old| known[*old].0 == key && !now.contains_key(old)) {
            now.insert(old, i);
        }
    }
    let mut times = guess_steps(steps);
    let fresh: Vec<u8> =
        (0..steps.len()).filter(|i| !now.values().any(|n| n == i)).filter_map(|i| u8::try_from(i).ok()).collect();
    for (old, i) in &now {
        let time = &known[*old].1;
        let moved = |n: &u8| now.get(&usize::from(*n)).and_then(|n| u8::try_from(*n).ok());
        let needs = time.needs.iter().map(moved).collect::<Option<Vec<_>>>();
        let kept = needs.is_some();
        let mut needs = needs.unwrap_or_else(|| before(*i));
        needs.extend(before(*i).into_iter().filter(|n| fresh.contains(n) && !needs.contains(n)).collect::<Vec<_>>());
        let ahead_min = if kept && needs.len() == time.needs.len() { time.ahead_min } else { 0 };
        let nothing = time.hands_min == 0 && time.wait_min == 0;
        let missing = time.missing || nothing && steps[*i].number.is_some() && !only_a_hint(&steps[*i].text);
        times[*i] = StepTime { needs, ahead_min, rice: times[*i].rice, missing, ..time.clone() };
    }
    times
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BatchDish {
    pub steps: Vec<StepTime>,
    pub rice: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Limits {
    pub plates: u8,
}

impl Default for Limits {
    fn default() -> Self {
        Limits { plates: 4 }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Act {
    Cook { dish: usize, step: usize },
    Break,
    Fill { dish: usize },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PlateOff {
    Now,
    AtBell,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PlanStep {
    pub start_min: u32,
    pub hands_min: u32,
    pub wait_min: u32,
    pub act: Act,
    pub plate_off: Option<PlateOff>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    pub steps: Vec<PlanStep>,
    pub total_min: u32,
    pub hands_min: u32,
    pub apart: bool,
    pub long_break: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Done {
    pub dish: usize,
    pub step: usize,
    pub left_min: u16,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Underway {
    pub done: Vec<Done>,
    pub filled: Vec<usize>,
    pub stretch_min: u16,
    pub quiet_min: u16,
}

struct Task {
    dish: usize,
    step: Option<usize>,
    hands: u32,
    wait: u32,
    place: CookPlace,
    needs: Vec<usize>,
    ahead: u32,
    next: Vec<usize>,
    rest: u32,
    rice: bool,
    rice_from: Vec<usize>,
}

fn in_order(times: &[StepTime]) -> (Vec<usize>, Vec<Vec<usize>>) {
    let needs: Vec<Vec<usize>> = times.iter().map(|t| t.needs.iter().map(|n| usize::from(*n)).collect()).collect();
    let mut order = Vec::new();
    while let Some(i) =
        (0..times.len()).find(|i| !order.contains(i) && needs[*i].iter().all(|need| order.contains(need)))
    {
        order.push(i);
    }
    if order.len() == times.len() {
        return (order, needs);
    }
    let row = 0..times.len();
    (row.clone().collect(), row.map(|i| i.checked_sub(1).into_iter().collect()).collect())
}

fn tasks(dishes: &[BatchDish]) -> Vec<Task> {
    let mut tasks: Vec<Task> = Vec::new();
    let real = |t: &StepTime| t.hands_min > 0 || t.wait_min > 0;
    let to_fill: Vec<usize> = (0..dishes.len()).filter(|dish| dishes[*dish].steps.iter().any(real)).collect();
    for (nth, dish) in to_fill.iter().copied().enumerate() {
        let times = &dishes[dish].steps;
        let (order, before) = in_order(times);
        let first = tasks.len();
        let mut ends: Vec<Vec<usize>> = vec![Vec::new(); times.len()];
        for step in order {
            let mut needs: Vec<usize> = before[step].iter().flat_map(|n| ends[*n].iter().copied()).collect();
            needs.sort_unstable();
            needs.dedup();
            if !real(&times[step]) {
                ends[step] = needs;
                continue;
            }
            ends[step] = vec![tasks.len()];
            let StepTime { hands_min, wait_min, place, ahead_min, rice, .. } = times[step];
            tasks.push(Task {
                dish,
                step: Some(step),
                hands: hands_min.into(),
                wait: wait_min.into(),
                place,
                needs,
                ahead: ahead_min.into(),
                next: Vec::new(),
                rest: 0,
                rice,
                rice_from: Vec::new(),
            });
        }
        let last = tasks.len();
        let open = |at: &usize| !tasks[first..].iter().any(|t| t.ahead == 0 && t.needs.contains(at));
        let needs = (first..last).filter(open).collect();
        let hands = FILL_MIN / to_fill.len() as u32 + u32::from(nth < FILL_MIN as usize % to_fill.len());
        let place = CookPlace::None;
        tasks.push(Task {
            dish,
            step: None,
            hands,
            wait: 0,
            place,
            needs,
            ahead: 0,
            next: Vec::new(),
            rest: 0,
            rice: false,
            rice_from: Vec::new(),
        });
        mark_rice(&mut tasks[first..], first, dishes[dish].rice);
        for at in (first..=last).rev() {
            let later = |next: usize| (tasks[next].rest + tasks[at].wait).saturating_sub(tasks[next].ahead);
            let after = (at + 1..=last).filter(|next| tasks[*next].needs.contains(&at)).map(later).max();
            tasks[at].rest = tasks[at].hands + after.unwrap_or(0).max(tasks[at].wait);
            tasks[at].next =
                (at + 1..=last).filter(|next| tasks[*next].ahead == 0 && tasks[*next].needs.contains(&at)).collect();
        }
    }
    tasks
}

fn mark_rice(own: &mut [Task], first: usize, in_dish: bool) {
    for at in 0..own.len() {
        own[at].rice |= own[at].needs.iter().any(|need| own[need - first].rice);
    }
    let cooked = |task: &Task| task.rice && task.place != CookPlace::None;
    if in_dish && !own.iter().any(cooked) {
        own.iter_mut().for_each(|task| task.rice = true);
    }
    for at in 0..own.len() {
        let from = own[at].needs.iter().flat_map(|need| {
            let before = &own[need - first];
            if cooked(before) { vec![*need] } else { before.rice_from.clone() }
        });
        own[at].rice_from = from.collect::<BTreeSet<_>>().into_iter().collect();
    }
}

fn next_in_pot(tasks: &[Task], at: usize) -> Option<usize> {
    let same = |next: &&usize| match (tasks[at].place, tasks[**next].place) {
        (CookPlace::Oven(_), CookPlace::Oven(_)) => true,
        (here, there) => here == there,
    };
    let next = &tasks[at].next;
    next.iter().find(same).or(next.first()).copied()
}

fn hot_next(tasks: &[Task]) -> Vec<Option<usize>> {
    let mut hot = vec![None; tasks.len()];
    let mut chains: Vec<Vec<usize>> = Vec::new();
    let mut behind: Vec<BTreeSet<usize>> = Vec::new();
    for (at, task) in tasks.iter().enumerate() {
        let pan = task.needs.iter().copied().rev().filter(|_| task.ahead == 0).find(|need| {
            let before = &tasks[*need];
            let hot = before.place == CookPlace::Plate && task.place == CookPlace::Plate && before.wait == 0;
            hot && next_in_pot(tasks, *need) == Some(at)
        });
        let mut chain = Vec::new();
        if let Some(pan) = pan {
            let so_far = [chains[pan].as_slice(), &[pan]].concat();
            let mut others = task.needs.iter().filter(|need| !so_far.contains(need));
            if others.all(|need| so_far.iter().all(|step| !behind[*need].contains(step))) {
                hot[pan] = Some(at);
                chain = so_far;
            }
        }
        chains.push(chain);
        behind.push(task.needs.iter().flat_map(|need| behind[*need].iter().copied().chain([*need])).collect());
    }
    hot
}

struct Kitchen<'a> {
    tasks: &'a [Task],
    hot: Vec<Option<usize>>,
    plates: usize,
    ends: Vec<Option<u32>>,
    held: Vec<usize>,
    hold: &'a [u32],
}

impl Kitchen<'_> {
    fn ready_at(&self, at: usize) -> Option<u32> {
        let ends = self.tasks[at].needs.iter().map(|n| self.ends[*n]);
        let ready = ends.collect::<Option<Vec<_>>>()?.into_iter().max().unwrap_or(0);
        Some(ready.saturating_sub(self.tasks[at].ahead).max(self.hold[at]))
    }

    fn fits(&self, at: usize) -> bool {
        let others = self.held.iter().filter(|h| next_in_pot(self.tasks, **h) != Some(at));
        let mut others = others.map(|h| self.tasks[*h].place);
        match self.tasks[at].place {
            CookPlace::None => true,
            CookPlace::Plate => others.filter(|p| *p == CookPlace::Plate).count() < self.plates,
            CookPlace::Oven(heat) => {
                others.all(|p| !matches!(p, CookPlace::Oven(other) if other.abs_diff(heat) > OVEN_SLACK))
            }
        }
    }

    fn fetches(&self, at: usize) -> bool {
        self.tasks[at].ahead == 0 && self.tasks[at].needs.iter().any(|n| self.tasks[*n].wait > 0)
    }

    fn pans(&self) -> impl Iterator<Item = (u32, usize)> {
        let waiting = |at: usize| {
            let next = self.hot[at].filter(|next| self.ends[*next].is_none())?;
            Some((self.ends[at]? + HOT_MIN, next))
        };
        (0..self.tasks.len()).filter_map(waiting)
    }

    fn chain(&self, at: usize) -> Vec<usize> {
        std::iter::successors(Some(at), |step| self.hot[*step]).collect()
    }

    fn keeps_pans(&self, at: usize, now: u32) -> bool {
        if self.pans().any(|(_, next)| next == at) {
            return true;
        }
        if self.pans().next().is_some() {
            return self.hot[at].is_none() && self.pans().all(|(until, _)| now + self.tasks[at].hands <= until);
        }
        let chain = self.chain(at);
        let mut start = now;
        chain.iter().all(|step| {
            let mut others = self.tasks[*step].needs.iter().filter(|need| !chain.contains(need));
            let there = others.all(|need| {
                self.ends[*need].is_some_and(|end| end <= start + HOT_MIN + self.tasks[*step].ahead)
            });
            start += self.tasks[*step].hands;
            there
        })
    }

    fn on_time(&self, at: usize, now: u32) -> bool {
        let mut end = now;
        let breaks: Vec<u32> = self
            .chain(at)
            .iter()
            .map(|step| {
                end += self.tasks[*step].hands;
                end
            })
            .collect();
        let quick = |step: usize| self.hot[step].is_none() && self.tasks[step].hands <= HOT_MIN;
        let fetched = |(done, bell): (usize, u32)| {
            end <= bell + LATE_MIN
                || self.tasks[done].next.iter().all(|step| quick(*step))
                    && breaks.iter().any(|at| (bell..=bell + LATE_MIN).contains(at))
        };
        let bells = self.ends.iter().enumerate().filter_map(|(done, end)| Some((done, (*end)?)));
        self.pans().any(|(_, next)| next == at) || bells.filter(|(_, bell)| *bell > now).all(fetched)
    }

    fn clear_done(&mut self, now: u32) {
        let in_use = |h: &usize| match next_in_pot(self.tasks, *h) {
            Some(next) => self.ends[next].is_none(),
            None => self.ends[*h] > Some(now),
        };
        self.held = self.held.iter().copied().filter(in_use).collect();
    }

    fn start(&mut self, at: usize, end: u32) {
        self.ends[at] = Some(end);
        if self.tasks[at].place != CookPlace::None {
            self.held.push(at);
        }
    }
}

struct Run {
    steps: Vec<(usize, PlanStep)>,
    ends: Vec<Option<u32>>,
    end: u32,
}

impl Run {
    fn start_of(&self, at: usize) -> Option<u32> {
        self.steps.iter().find(|(task, step)| *task == at && step.act != Act::Break).map(|(_, step)| step.start_min)
    }

    fn late(&self, tasks: &[Task], hot: &[Option<usize>]) -> Vec<Late> {
        let waited = |(at, step): &(usize, PlanStep)| {
            let task = &tasks[*at];
            if step.act == Act::Break || task.ahead > 0 {
                return None;
            }
            let last = task.needs.iter().copied().max_by_key(|need| (self.ends[*need], tasks[*need].wait))?;
            let pot = task.needs.iter().copied().filter(|n| tasks[*n].wait > 0).max_by_key(|n| self.ends[*n])?;
            if task.step.is_none() && tasks[last].wait == 0 {
                return None;
            }
            let min = step.start_min.saturating_sub(self.ends[last]? + LATE_MIN);
            Some(Late { at: *at, pot, min, bell: true })
        };
        let stood = |(at, step): &(usize, PlanStep)| {
            let task = &tasks[*at];
            let moved = step.act != Act::Break && (task.step.is_none() || task.place != CookPlace::None);
            let from = task.rice_from.iter().filter(|_| moved);
            let since = from.filter_map(|pot| Some((*pot, self.ends[*pot]? + RICE_MIN)));
            let late = since.map(|(pot, until)| Late {
                at: *at,
                pot,
                min: step.start_min.saturating_sub(until),
                bell: false,
            });
            late.collect::<Vec<_>>()
        };
        let pan = |(pan, next): (usize, &Option<usize>)| {
            let start = self.start_of((*next)?)?;
            Some(Late { at: (*next)?, pot: pan, min: start.saturating_sub(self.ends[pan]? + HOT_MIN), bell: false })
        };
        let pots = self.steps.iter().filter_map(waited);
        let pans = hot.iter().enumerate().filter_map(pan);
        pots.chain(pans).chain(self.steps.iter().flat_map(stood)).filter(|late| late.min > 0).collect()
    }
}

struct Late {
    at: usize,
    pot: usize,
    min: u32,
    bell: bool,
}

fn cook(tasks: &[Task], dishes: &[BatchDish], limits: Limits, underway: &Underway, hold: &[u32], in_turn: bool) -> Run {
    let mut kitchen = Kitchen {
        tasks,
        hot: hot_next(tasks),
        plates: limits.plates.max(1).into(),
        ends: vec![None; tasks.len()],
        held: Vec::new(),
        hold,
    };
    for (at, task) in tasks.iter().enumerate() {
        let done = underway.done.iter().find(|d| (d.dish, Some(d.step)) == (task.dish, task.step));
        if underway.filled.contains(&task.dish) {
            kitchen.ends[at] = Some(0);
        } else if let Some(done) = done {
            kitchen.start(at, task.wait.min(done.left_min.into()));
        }
    }

    let mut steps: Vec<(usize, PlanStep)> = Vec::new();
    let (mut now, mut stretch, mut idle_since) = (0, u32::from(underway.stretch_min), 0);
    let mut stuck = false;
    while let Some(first) = kitchen.ends.iter().position(Option::is_none) {
        if now - idle_since >= BREAK_MIN {
            stretch = 0;
        }
        kitchen.clear_done(now);

        let open = (0..tasks.len()).filter(|at| kitchen.ends[*at].is_none());
        let open = open.filter(|at| !in_turn || tasks[*at].dish == tasks[first].dish);
        let known: Vec<(usize, u32)> = open.filter_map(|at| Some((at, kitchen.ready_at(at)?))).collect();
        let bells: Vec<u32> = kitchen.ends.iter().flatten().copied().filter(|end| *end > now).collect();
        let events = bells.iter().copied().chain(known.iter().map(|(_, from)| *from).filter(|from| *from > now)).min();
        let can_start = |at: usize| kitchen.fits(at) && (stuck || kitchen.keeps_pans(at, now));
        let ready: Vec<(usize, u32)> =
            known.into_iter().filter(|(at, from)| *from <= now && can_start(*at)).collect();

        let fetch = ready.iter().filter(|(at, _)| tasks[*at].step.is_some() && kitchen.fetches(*at));
        let fetch = fetch.min_by_key(|(at, from)| (*from, Reverse(tasks[*at].rest))).map(|(at, _)| *at);
        let on_time = || ready.iter().map(|(at, _)| *at).filter(|at| kitchen.on_time(*at, now));
        let fill = || on_time().filter(|at| tasks[*at].step.is_none()).min_by_key(|at| !dishes[tasks[*at].dish].rice);
        let must = fetch.or_else(fill);
        let Some(at) = must.or_else(|| on_time().min_by_key(|at| Reverse(tasks[*at].rest))) else {
            match events {
                Some(next) => now = next,
                None => {
                    kitchen.held.clear();
                    stuck = true;
                }
            }
            continue;
        };

        let Task { dish, hands, wait, .. } = tasks[at];
        let enough = STRETCH_MIN.abs_diff(stretch) <= STRETCH_MIN.abs_diff(stretch + hands);
        let calm = kitchen.pans().next().is_none() && bells.iter().all(|bell| *bell >= now + BREAK_MIN);
        let step = |hands_min, wait_min, act| PlanStep { start_min: now, hands_min, wait_min, act, plate_off: None };
        if must.is_none() && enough && calm {
            steps.push((at, step(BREAK_MIN, 0, Act::Break)));
            now += BREAK_MIN;
            stretch = 0;
            idle_since = now;
            continue;
        }
        let act = tasks[at].step.map_or(Act::Fill { dish }, |step| Act::Cook { dish, step });
        steps.push((at, step(hands, wait, act)));
        now += hands;
        stretch += hands;
        idle_since = now;
        kitchen.start(at, now + wait);
        stuck = false;
    }
    let end = kitchen.ends.iter().flatten().fold(now, |end, e| end.max(*e));
    Run { steps, ends: kitchen.ends, end }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NoTime {
    pub dish: usize,
    pub step: usize,
}

fn all_timed(dishes: &[BatchDish], filled: &[usize]) -> Result<(), Vec<NoTime>> {
    let open = dishes.iter().enumerate().filter(|(dish, _)| !filled.contains(dish));
    let gaps: Vec<NoTime> = open
        .flat_map(|(dish, own)| {
            let nothing = |time: &StepTime| time.hands_min == 0 && time.wait_min == 0;
            let empty = own.steps.iter().all(nothing);
            let gap = move |time: &StepTime| {
                time.missing || time.wait_min > MAX_WAIT || nothing(time) && (empty || time.place != CookPlace::None)
            };
            let steps = own.steps.iter().enumerate().filter(move |(_, time)| gap(time));
            steps.map(move |(step, _)| NoTime { dish, step })
        })
        .collect();
    if gaps.is_empty() { Ok(()) } else { Err(gaps) }
}

pub fn plan(dishes: &[BatchDish], limits: Limits) -> Result<Plan, Vec<NoTime>> {
    replan(dishes, limits, &Underway::default())
}

pub fn replan(dishes: &[BatchDish], limits: Limits, underway: &Underway) -> Result<Plan, Vec<NoTime>> {
    all_timed(dishes, &underway.filled)?;
    let tasks = tasks(dishes);
    let hot = hot_next(&tasks);
    let first_of = |mut at: usize| {
        loop {
            let pan = tasks[at].needs.iter().find(|need| hot[**need] == Some(at));
            let pot = tasks[at].needs.iter().find(|need| tasks[at].ahead == 0 && tasks[**need].wait > 0);
            match pan.or(pot) {
                Some(before) => at = *before,
                None => return at,
            }
        }
    };
    let too_late = |run: &Run| run.late(&tasks, &hot).iter().map(|late| late.min).sum::<u32>();

    let mut best = cook(&tasks, dishes, limits, underway, &vec![0; tasks.len()], false);
    let mut apart = false;
    for (in_turn, delay_blocker) in [(false, false), (false, true), (true, false), (true, true)] {
        let mut hold = vec![0; tasks.len()];
        for _ in 0..TRIES {
            if too_late(&best) == 0 || in_turn && dishes.len() < 2 {
                break;
            }
            let run = cook(&tasks, dishes, limits, underway, &hold, in_turn);
            let later = run.late(&tasks, &hot).into_iter().find_map(|late| {
                let bell = run.ends[late.pot];
                let blocker = run.steps.iter().rfind(|(task, step)| *task != late.at && Some(step.start_min) < bell);
                let blocker = blocker.filter(|_| delay_blocker && late.bell);
                let first = first_of(blocker.map_or(late.pot, |(task, _)| *task));
                Some((first, run.start_of(first)? + late.min))
            });
            if (too_late(&run), apart || in_turn, run.end) < (too_late(&best), apart, best.end) {
                best = run;
                apart = in_turn;
            }
            let Some((first, start)) = later else { break };
            hold[first] = start;
        }
    }

    let off = |at: usize| {
        let next = next_in_pot(&tasks, at).filter(|next| tasks[*next].place == CookPlace::Plate);
        let soon = next.and_then(|next| best.start_of(next)) <= best.ends[at].map(|end| end + HOT_MIN);
        tasks[at].place == CookPlace::Plate && !(next.is_some() && soon)
    };
    let after = |at: usize| if tasks[at].wait > 0 { PlateOff::AtBell } else { PlateOff::Now };
    let steps: Vec<PlanStep> = best
        .steps
        .iter()
        .map(|(at, step)| PlanStep { plate_off: (step.act != Act::Break && off(*at)).then_some(after(*at)), ..*step })
        .collect();
    let filled = |dish: &usize| underway.filled.contains(dish);
    let over = |at: usize| {
        let Task { dish, step, .. } = tasks[at];
        filled(&dish) || underway.done.iter().any(|done| (done.dish, Some(done.step)) == (dish, step))
    };
    let due = (0..tasks.len()).filter(|at| !over(*at) && tasks[*at].needs.iter().all(|need| over(*need)));
    let busy = due.map(|at| tasks[at].hands).max().unwrap_or(0);
    let quiet = u32::from(underway.quiet_min) >= LONG_BREAK_MIN + busy;
    let long_break = quiet && underway.done.iter().all(|done| done.left_min == 0 || filled(&done.dish));
    let hands_min = steps.iter().filter(|s| s.act != Act::Break).map(|s| s.hands_min).sum();
    let span = |dish: usize| {
        let own = best.steps.iter().filter(move |(_, s)| matches!(s.act, Act::Cook { dish: d, .. } if d == dish));
        let ends = own.clone().map(|(_, s)| s.start_min + s.hands_min + s.wait_min).max()?;
        Some((own.map(|(_, s)| s.start_min).min()?, ends))
    };
    let mut spans: Vec<(u32, u32)> = (0..dishes.len()).filter_map(span).collect();
    spans.sort_unstable();
    let apart =
        apart || underway.done.is_empty() && spans.len() > 1 && spans.windows(2).all(|pair| pair[0].1 <= pair[1].0);
    Ok(Plan { steps, total_min: best.end, hands_min, apart, long_break })
}

pub fn oven_clash(dishes: &[BatchDish]) -> bool {
    let heats = |times: &[StepTime]| {
        let heat = |t: &StepTime| if let CookPlace::Oven(heat) = t.place { Some(heat) } else { None };
        times.iter().filter_map(heat).collect::<Vec<_>>()
    };
    let far = |a: &[u16], b: &[u16]| a.iter().any(|a| b.iter().any(|b| a.abs_diff(*b) > OVEN_SLACK));
    let heats: Vec<Vec<u16>> = dishes.iter().map(|d| heats(&d.steps)).collect();
    heats.iter().enumerate().any(|(i, a)| heats[i + 1..].iter().any(|b| far(a, b)))
}

pub fn fit(dishes: &[BatchDish], limits: Limits, load: Load) -> Result<Vec<usize>, Vec<NoTime>> {
    all_timed(dishes, &[])?;
    let (most, hands, total) = match load {
        Load::Little => (1, 30, 80),
        Load::Some => (2, 50, 90),
        Load::Much => (3, 70, 120),
    };
    let mut picks: Vec<Vec<usize>> = vec![Vec::new()];
    let mut best = Vec::new();
    for _ in 0..most {
        picks = picks
            .iter()
            .flat_map(|pick| {
                let from = pick.last().map_or(0, |last| last + 1);
                (from..dishes.len()).map(|dish| [pick.as_slice(), &[dish]].concat())
            })
            .collect();
        let fits = |pick: &&Vec<usize>| {
            let chosen: Vec<BatchDish> = pick.iter().map(|dish| dishes[*dish].clone()).collect();
            let plan = plan(&chosen, limits);
            plan.is_ok_and(|plan| plan.hands_min <= hands + FILL_MIN && plan.total_min <= total)
        };
        if let Some(pick) = picks.iter().find(fits) {
            best = pick.clone();
        }
    }
    Ok(best)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeepKind {
    Cooked,
    Fat,
    Rice,
    Raw,
    Fish,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Keep {
    pub fridge_days: u8,
    pub freezer_weeks: Option<u8>,
}

pub fn keep(kinds: &[KeepKind]) -> Keep {
    if kinds.is_empty() {
        return Keep { fridge_days: 1, freezer_weeks: None };
    }
    kinds.iter().fold(Keep { fridge_days: 2, freezer_weeks: Some(12) }, |keep, kind| {
        let (days, weeks) = match kind {
            KeepKind::Cooked => (2, Some(12)),
            KeepKind::Fat => (2, Some(4)),
            KeepKind::Rice | KeepKind::Fish => (1, Some(4)),
            KeepKind::Raw => (1, None),
        };
        Keep { fridge_days: keep.fridge_days.min(days), freezer_weeks: keep.freezer_weeks.min(weeks) }
    })
}

const FAT: [&str; 34] = [
    "hack", "faschiert", "mett", "tatar", "wurst", "würst", "speck", "bacon", "schinken", "bauch", "sucuk", "salami",
    "chorizo", "cabanossi", "sahne", "rahm", "schmand", "creme", "crème", "käse", "mozzarella", "gouda", "parmesan",
    "feta", "emmentaler", "cheddar", "mascarpone", "ricotta", "hollandaise", "béchamel", "bechamel", "kokosmilch",
    "cordon bleu", "gyros",
];
pub(crate) const FISH: [&str; 37] = [
    "fisch", "lachs", "forelle", "kabeljau", "dorsch", "hering", "matjes", "makrele", "zander", "sardelle", "sardine",
    "anchovi", "sprotte", "scholle", "seezunge", "heilbutt", "steinbutt", "barsch", "dorade", "karpfen", "hecht",
    "saibling", "pangasius", "tilapia", "seehecht", "steinbeißer", "garnele", "shrimp", "scampi", "krabbe", "krebs",
    "hummer", "muschel", "calamari", "oktopus", "surimi", "meeresfrüchte",
];
const RICE: [&str; 6] = ["reis", "risotto", "paella", "basmati", "arborio", "sushi"];
const RAW: [&str; 21] = [
    "salat", "rucola", "sprossen", "kresse", "schnittlauch", "petersilie", "basilikum", "koriander", "dill", "minze",
    "frühlingszwiebel", "lauchzwiebel", "rohkost", "avocado", "quark", "joghurt", "sour cream", "tzatziki", "zaziki",
    "mayo", "remoulade",
];
const CHOPPED: [&str; 16] = [
    "tomate", "zwiebel", "knoblauch", "paprika", "möhre", "karotte", "sellerie", "spinat", "chili", "ingwer",
    "petersilie", "kräuter", "basilikum", "schnittlauch", "koriander", "dill",
];

fn without_chopped(line: &str) -> String {
    let words: Vec<&str> = line.split_whitespace().collect();
    let greens = |word: &&str| CHOPPED.iter().any(|green| word.starts_with(green));
    let chopped = |at: usize| {
        let word = words[at];
        matches!(word, "gehackte" | "gehackter" | "gehackten") && words.get(at + 1).is_some_and(greens)
    };
    (0..words.len()).filter(|at| !chopped(*at)).map(|at| words[at]).collect::<Vec<_>>().join(" ")
}

pub fn keep_kinds(name: &str, ingredients: &[String]) -> Vec<KeepKind> {
    let all = ingredients.iter().map(String::as_str).chain([name]);
    let lines: Vec<String> = all.map(|line| without_chopped(&line.to_lowercase()).replace("preiselbeer", "")).collect();
    let has = |list: &[&str]| lines.iter().any(|line| list.iter().any(|word| line.contains(word)));
    let kinds =
        [(KeepKind::Fat, has(&FAT)), (KeepKind::Rice, has(&RICE)), (KeepKind::Raw, has(&RAW)), (KeepKind::Fish, has(&FISH))];
    let found: Vec<KeepKind> = kinds.into_iter().filter(|(_, there)| *there).map(|(kind, _)| kind).collect();
    if found.is_empty() && !ingredients.is_empty() { vec![KeepKind::Cooked] } else { found }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Cooked {
    pub portions: u16,
    pub keep: Keep,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Serving {
    pub day: u8,
    pub dish: usize,
    pub frozen: bool,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Split {
    pub today: u16,
    pub fridge: u16,
    pub freeze: u16,
    pub over: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Share {
    pub servings: Vec<Serving>,
    pub splits: Vec<Split>,
}

pub fn share_out(cooked: &[Cooked], days: u8, per_day: u8) -> Share {
    let mut left: Vec<u16> = cooked.iter().map(|c| c.portions).collect();
    let mut splits = vec![Split::default(); cooked.len()];
    let mut servings: Vec<Serving> = Vec::new();
    for day in 0..days {
        for _ in 0..per_day {
            let there = || (0..cooked.len()).filter(|dish| left[*dish] > 0);
            let again = |dish: usize| servings.iter().any(|s| s.day + 1 == day && s.dish == dish);
            let chilled = there()
                .filter(|dish| cooked[*dish].keep.fridge_days >= day)
                .min_by_key(|dish| {
                    let keep = cooked[*dish].keep;
                    (keep.freezer_weeks.is_some(), again(*dish), keep.fridge_days)
                });
            let thawed = || {
                there()
                    .filter(|dish| cooked[*dish].keep.freezer_weeks.is_some())
                    .min_by_key(|dish| (again(*dish), cooked[*dish].keep.freezer_weeks))
            };
            let Some(dish) = chilled.or_else(thawed) else { continue };
            left[dish] -= 1;
            match (chilled, day) {
                (None, _) => splits[dish].freeze += 1,
                (_, 0) => splits[dish].today += 1,
                _ => splits[dish].fridge += 1,
            }
            servings.push(Serving { day, dish, frozen: chilled.is_none() });
        }
    }
    for (dish, rest) in left.into_iter().enumerate() {
        match cooked[dish].keep.freezer_weeks {
            Some(_) => splits[dish].freeze += rest,
            None => splits[dish].over += rest,
        }
    }
    Share { servings, splits }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::food::cook_steps;
    use crate::load::tests::CaseLoad;

    type TimeRow = Vec<Value>;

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
        Plan { dishes: Vec<Vec<TimeRow>>, plates: Option<u8>, rice: Option<usize> },
        Totals { dishes: Vec<Vec<TimeRow>> },
        Replan {
            dishes: Vec<Vec<TimeRow>>,
            done: Vec<(usize, usize, u16)>,
            filled: Vec<usize>,
            stretch: u16,
            #[serde(default)]
            quiet: u16,
        },
        Fit { dishes: Vec<Vec<TimeRow>>, load: CaseLoad },
        GuessSteps { text: String },
        StepsKey { steps: Vec<String> },
        KnownSteps { known: Vec<(String, TimeRow)>, text: String },
        Keep { name: String, ingredients: Vec<String> },
        ShareOut { cooked: Vec<(u16, u8, Option<u8>)>, days: u8, per_day: u8 },
    }

    fn time(row: TimeRow) -> StepTime {
        let minutes = |at: usize| row.get(at).map_or(0, |m| m.as_u64().unwrap() as u16);
        let place = match &row[2] {
            Value::Null => CookPlace::None,
            Value::String(name) if name == "plate" => CookPlace::Plate,
            other => CookPlace::Oven(other.as_u64().unwrap() as u16),
        };
        let needs = serde_json::from_value(row[3].clone()).unwrap();
        StepTime {
            hands_min: minutes(0),
            wait_min: minutes(1),
            place,
            needs,
            ahead_min: minutes(4),
            rice: row.get(5) == Some(&json!(true)),
            guessed: false,
            missing: row.get(5) == Some(&json!("missing")),
        }
    }

    fn dish(steps: Vec<StepTime>) -> BatchDish {
        BatchDish { steps, rice: false }
    }

    fn dishes(rows: Vec<Vec<TimeRow>>) -> Vec<BatchDish> {
        rows.into_iter().map(|steps| dish(steps.into_iter().map(time).collect())).collect()
    }

    fn times_json(times: &[StepTime]) -> Value {
        let row = |t: &StepTime| {
            let place = match t.place {
                CookPlace::None => Value::Null,
                CookPlace::Plate => "plate".into(),
                CookPlace::Oven(heat) => heat.into(),
            };
            let mut row = json!([t.hands_min, t.wait_min, place, t.needs, t.guessed]);
            let marks = [(t.rice, "rice"), (t.missing, "missing")];
            row.as_array_mut().unwrap().extend(marks.iter().filter(|(on, _)| *on).map(|(_, mark)| json!(mark)));
            row
        };
        times.iter().map(row).collect()
    }

    fn plan_json(plan: &Plan) -> Value {
        let row = |s: &PlanStep| match (s.act, s.plate_off) {
            (Act::Cook { dish, step }, Some(PlateOff::Now)) => {
                json!([s.start_min, [dish, step], s.hands_min, s.wait_min, "off"])
            }
            (Act::Cook { dish, step }, Some(PlateOff::AtBell)) => {
                json!([s.start_min, [dish, step], s.hands_min, s.wait_min, "off_at_bell"])
            }
            (Act::Cook { dish, step }, None) => json!([s.start_min, [dish, step], s.hands_min, s.wait_min]),
            (Act::Break, _) => json!([s.start_min, "break", s.hands_min]),
            (Act::Fill { dish }, _) => json!([s.start_min, "fill", dish, s.hands_min]),
        };
        let mut shown = json!({
            "steps": plan.steps.iter().map(row).collect::<Value>(),
            "total": plan.total_min,
            "hands": plan.hands_min,
            "apart": plan.apart,
        });
        if plan.long_break {
            shown["long_break"] = true.into();
        }
        shown
    }

    fn or_gaps(planned: Result<Value, Vec<NoTime>>) -> Value {
        let gaps = |gaps: Vec<NoTime>| gaps.iter().map(|gap| json!([gap.dish, gap.step])).collect::<Value>();
        planned.unwrap_or_else(|open| json!({"no_time": gaps(open)}))
    }

    fn run(call: Call) -> Value {
        let limits = Limits::default();
        match call {
            Call::Plan { dishes: rows, plates, rice } => {
                let mut all = dishes(rows);
                rice.into_iter().for_each(|at| all[at].rice = true);
                or_gaps(plan(&all, plates.map_or(limits, |plates| Limits { plates })).map(|plan| plan_json(&plan)))
            }
            Call::Totals { dishes: rows } => {
                let all = dishes(rows);
                let timed = |some: &[BatchDish]| plan(some, limits).unwrap();
                let alone: u32 = all.iter().map(|d| timed(std::slice::from_ref(d)).total_min - FILL_MIN).sum();
                let both = timed(&all);
                let clash = oven_clash(&all);
                json!({"alone": alone, "total": both.total_min, "hands": both.hands_min, "clash": clash})
            }
            Call::Replan { dishes: rows, done, filled, stretch, quiet } => {
                let done = done.into_iter().map(|(dish, step, left_min)| Done { dish, step, left_min }).collect();
                let underway = Underway { done, filled, stretch_min: stretch, quiet_min: quiet };
                or_gaps(replan(&dishes(rows), limits, &underway).map(|plan| plan_json(&plan)))
            }
            Call::Fit { dishes: rows, load } => {
                or_gaps(fit(&dishes(rows), limits, load.into()).map(|picks| json!(picks)))
            }
            Call::GuessSteps { text } => times_json(&guess_steps(&cook_steps(&text))),
            Call::StepsKey { steps } => steps.iter().map(|s| steps_key(s)).collect(),
            Call::KnownSteps { known, text } => {
                let known: Vec<_> = known.into_iter().map(|(step, row)| (steps_key(&step), time(row))).collect();
                times_json(&known_steps(&cook_steps(&text), &known))
            }
            Call::Keep { name, ingredients } => {
                let kinds = keep_kinds(&name, &ingredients);
                let Keep { fridge_days, freezer_weeks } = keep(&kinds);
                let kinds: Vec<String> = kinds.iter().map(|k| format!("{k:?}").to_lowercase()).collect();
                json!([kinds, fridge_days, freezer_weeks])
            }
            Call::ShareOut { cooked, days, per_day } => {
                let cooked: Vec<Cooked> = cooked
                    .into_iter()
                    .map(|(portions, fridge_days, freezer_weeks)| Cooked {
                        portions,
                        keep: Keep { fridge_days, freezer_weeks },
                    })
                    .collect();
                let share = share_out(&cooked, days, per_day);
                let servings: Value = share.servings.iter().map(|s| json!([s.day, s.dish, s.frozen])).collect();
                let splits: Value = share.splits.iter().map(|s| json!([s.today, s.fridge, s.freeze, s.over])).collect();
                json!({"servings": servings, "splits": splits})
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/batch");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 93);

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

    fn dice(mut seed: u32) -> impl FnMut(u32) -> u32 {
        move |below| {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (seed >> 16) % below
        }
    }

    fn random_dish(roll: &mut impl FnMut(u32) -> u32) -> BatchDish {
        let steps = (0..=roll(9))
            .map(|i| {
                let needs = (0..i).filter(|_| roll(3) == 0).map(|n| n as u8).collect();
                let place = match roll(4) {
                    0 => CookPlace::None,
                    1 => CookPlace::Oven(160 + 10 * roll(7) as u16),
                    _ => CookPlace::Plate,
                };
                let note = i > 0 && roll(8) == 0;
                let place = if note { CookPlace::None } else { place };
                let hands_min = if note { 0 } else { 1 + roll(15) as u16 };
                let wait_min = if note || roll(2) == 0 { 0 } else { 5 * roll(10) as u16 };
                StepTime {
                    hands_min,
                    wait_min,
                    place,
                    needs,
                    ahead_min: 0,
                    rice: roll(5) == 0,
                    guessed: false,
                    missing: false,
                }
            })
            .collect();
        BatchDish { steps, rice: roll(3) == 0 }
    }

    fn check_plan(all: &[BatchDish], plan: &Plan, plates: usize) {
        let cooked: Vec<(usize, usize, &PlanStep)> = plan
            .steps
            .iter()
            .filter_map(|s| if let Act::Cook { dish, step } = s.act { Some((dish, step, s)) } else { None })
            .collect();
        for pair in plan.steps.windows(2) {
            assert!(pair[0].start_min + pair[0].hands_min <= pair[1].start_min, "zwei Handgriffe zugleich {pair:?}");
        }
        for (dish, times) in all.iter().enumerate() {
            for (step, time) in times.steps.iter().enumerate() {
                let found: Vec<_> = cooked.iter().filter(|(d, s, _)| (*d, *s) == (dish, step)).collect();
                assert_eq!(found.len(), usize::from(time.hands_min > 0), "Gericht {dish}, Schritt {step}");
                let Some((_, _, own)) = found.first() else { continue };
                for need in &time.needs {
                    let before = cooked.iter().find(|(d, s, _)| (*d, *s) == (dish, usize::from(*need)));
                    let ready = before.is_none_or(|(_, _, b)| {
                        let end = b.start_min + b.hands_min + b.wait_min;
                        end <= own.start_min + u32::from(time.ahead_min) && b.start_min + b.hands_min <= own.start_min
                    });
                    assert!(ready, "Gericht {dish}, Schritt {step} vor {need}");
                }
            }
        }
        for minute in 0..plan.total_min {
            let on: Vec<CookPlace> = cooked
                .iter()
                .filter(|(_, _, s)| (s.start_min..s.start_min + s.hands_min + s.wait_min).contains(&minute))
                .map(|(dish, step, _)| all[*dish].steps[*step].place)
                .collect();
            assert!(on.iter().filter(|p| **p == CookPlace::Plate).count() <= plates, "Platten in Minute {minute}");
            let heats: Vec<u16> =
                on.iter().filter_map(|p| if let CookPlace::Oven(heat) = p { Some(*heat) } else { None }).collect();
            let apart = heats.iter().max().zip(heats.iter().min()).map_or(0, |(max, min)| max - min);
            assert!(apart <= OVEN_SLACK, "Hitzen in Minute {minute}: {heats:?}");
        }
    }

    #[test]
    fn zufaellige_gerichte_halten_die_grenzen() {
        for seed in 0..600 {
            let mut roll = dice(seed);
            let all: Vec<BatchDish> = (0..=roll(3)).map(|_| random_dish(&mut roll)).collect();
            let plates = 1 + roll(4) as u8;
            let planned = plan(&all, Limits { plates }).unwrap();
            check_plan(&all, &planned, plates.into());
            assert_eq!(Ok(planned), plan(&all, Limits { plates }));
        }
    }

    #[test]
    fn unsinnige_schritte_davor_enden_trotzdem() {
        for seed in 0..300 {
            let mut roll = dice(seed);
            let mut dish = random_dish(&mut roll);
            for time in &mut dish.steps {
                time.needs = (0..roll(3)).map(|_| roll(12) as u8).collect();
            }
            let hands: u32 = dish.steps.iter().map(|t| u32::from(t.hands_min)).sum();
            let fill = if hands > 0 { FILL_MIN } else { 0 };
            assert_eq!(plan(&[dish], Limits::default()).unwrap().hands_min, hands + fill);
        }
    }

    #[test]
    fn verteilen_verliert_keine_portion() {
        for seed in 0..600 {
            let mut roll = dice(seed);
            let kinds = [KeepKind::Cooked, KeepKind::Fat, KeepKind::Rice, KeepKind::Raw, KeepKind::Fish];
            let cooked: Vec<Cooked> = (0..=roll(3))
                .map(|_| Cooked { portions: roll(9) as u16, keep: keep(&[kinds[roll(5) as usize]]) })
                .collect();
            let (days, per_day) = (1 + roll(7) as u8, 1 + roll(2) as u8);
            let share = share_out(&cooked, days, per_day);
            for (dish, (pot, split)) in cooked.iter().zip(&share.splits).enumerate() {
                assert_eq!(split.today + split.fridge + split.freeze + split.over, pot.portions);
                assert!(split.over == 0 || pot.keep.freezer_weeks.is_none());
                assert!(split.freeze == 0 || pot.keep.freezer_weeks.is_some());
                let own = || share.servings.iter().filter(|s| s.dish == dish);
                assert!(own().all(|s| s.frozen || s.day <= pot.keep.fridge_days));
                assert!(own().filter(|s| s.frozen).count() <= split.freeze.into());
            }
            let fresh_only = cooked.iter().filter(|c| c.keep.freezer_weeks.is_none()).map(|c| c.portions).sum::<u16>();
            let over: u16 = share.splits.iter().map(|s| s.over).sum();
            assert_eq!(over, fresh_only.saturating_sub(u16::from(days.min(2) * per_day)));
        }
    }

    #[derive(Deserialize)]
    struct Starter {
        dishes: Vec<StarterDish>,
    }

    #[derive(Deserialize)]
    struct StarterDish {
        name: String,
        effort: String,
        #[serde(default)]
        steps: Vec<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct TimesFile {
        dishes: Vec<TimedDish>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct TimedDish {
        name: String,
        cook_ahead: Option<bool>,
        steps: Vec<TimedStep>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct TimedStep {
        key: String,
        hands: u16,
        wait: u16,
        place: String,
        grad: Option<u16>,
        needs: Vec<u8>,
        #[serde(default)]
        ahead: u16,
    }

    fn asset<T: serde::de::DeserializeOwned>(name: &str) -> T {
        let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../app/assets/food").join(name);
        serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap()
    }

    fn cook_dishes() -> Vec<StarterDish> {
        let all = asset::<Starter>("de.json").dishes;
        all.into_iter().filter(|d| d.effort == "cook" && !d.steps.is_empty()).collect()
    }

    fn shipped() -> Vec<(String, Vec<(String, StepTime)>)> {
        let timed = |dish: TimedDish| {
            let steps = dish.steps.into_iter().map(|s| {
                let place = match (s.place.as_str(), s.grad) {
                    ("none", None) => CookPlace::None,
                    ("plate", None) => CookPlace::Plate,
                    ("oven", Some(heat)) => CookPlace::Oven(heat),
                    other => panic!("{}: Ort {other:?}", dish.name),
                };
                let time = StepTime {
                    hands_min: s.hands,
                    wait_min: s.wait,
                    place,
                    needs: s.needs,
                    ahead_min: s.ahead,
                    rice: false,
                    guessed: false,
                    missing: false,
                };
                (s.key, time)
            });
            let steps = steps.collect();
            (dish.name, steps)
        };
        asset::<TimesFile>("zeiten.json").dishes.into_iter().map(timed).collect()
    }

    #[test]
    fn zeiten_passen_zu_den_vorlagen() {
        let (cook, shipped) = (cook_dishes(), shipped());
        let names = |n: &mut dyn Iterator<Item = &String>| n.cloned().collect::<Vec<_>>();
        assert_eq!(names(&mut cook.iter().map(|d| &d.name)), names(&mut shipped.iter().map(|(name, _)| name)));

        let mut fails = Vec::new();
        for (starter, (name, known)) in cook.iter().zip(&shipped) {
            let mut check = |ok: bool, what: String| {
                if !ok {
                    fails.push(format!("{name}: {what}"));
                }
            };
            let steps = cook_steps(&starter.steps.join("\n"));
            let keys: Vec<String> = steps.iter().map(|s| steps_key(&s.text)).collect();
            check(keys.iter().eq(known.iter().map(|(key, _)| key)), "Schlüssel passen nicht zu den Schritten".into());

            let times: Vec<StepTime> = known.iter().map(|(_, time)| time.clone()).collect();
            let back: Vec<StepTime> =
                known_steps(&steps, known).into_iter().map(|time| StepTime { rice: false, ..time }).collect();
            check(back == times, "kommt nicht unverändert zurück".into());
            for (i, t) in times.iter().enumerate() {
                let note = (t.hands_min, t.wait_min, t.place) == (0, 0, CookPlace::None);
                check(note || (1..=MAX_HANDS).contains(&t.hands_min), format!("Schritt {i}, {} Hände", t.hands_min));
                check(t.wait_min <= MAX_WAIT, format!("Schritt {i}, {} Warten", t.wait_min));
                check(t.needs.iter().all(|n| usize::from(*n) < i), format!("Schritt {i} braucht {:?}", t.needs));
                if let CookPlace::Oven(heat) = t.place {
                    check(HEAT.contains(&heat), format!("Schritt {i}, {heat} Grad"));
                }
            }
            let alone = [dish(times)];
            check_plan(&alone, &plan(&alone, Limits::default()).unwrap(), 4);
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn halbrohes_kommt_nicht_ins_vorkochen() {
        let timed = asset::<TimesFile>("zeiten.json").dishes;
        let held_back: Vec<&String> = timed.iter().filter(|d| d.cook_ahead == Some(false)).map(|d| &d.name).collect();
        assert!(held_back.is_empty());
        let warns = |d: &&StarterDish| {
            let text = d.steps.join(" ").to_lowercase();
            ["nichts aufheben", "nicht aufheben", "nicht ganz durch"].iter().any(|warning| text.contains(warning))
        };
        assert!(cook_dishes().iter().filter(warns).all(|d| held_back.contains(&&d.name)));
    }

    fn cookable() -> Vec<(String, BatchDish)> {
        let cook = cook_dishes();
        let batch = |(name, known): (String, Vec<(String, StepTime)>)| {
            let starter = cook.iter().find(|d| d.name == name).unwrap();
            let steps = known_steps(&cook_steps(&starter.steps.join("\n")), &known);
            let rice = starter.steps.join(" ").contains("Reis");
            (name, BatchDish { steps, rice })
        };
        shipped().into_iter().map(batch).collect()
    }

    #[test]
    fn mitgelieferte_zeiten_ergeben_die_beispiele() {
        let cookable = cookable();
        let total = |names: &[&str]| {
            let find = |name: &&str| cookable.iter().find(|(n, _)| n == name).unwrap().1.clone();
            let plan = plan(&names.iter().map(find).collect::<Vec<_>>(), Limits::default()).unwrap();
            (plan.total_min, plan.hands_min)
        };
        assert_eq!(total(&["Chili"]), (63, 36));
        assert_eq!(total(&["Chili", "Linsensuppe"]), (86, 59));
    }

    #[test]
    fn geschaetzte_vorlagen_bleiben_in_den_grenzen() {
        let mut asked = 0;
        for starter in cook_dishes() {
            let times = guess_steps(&cook_steps(&starter.steps.join("\n")));
            let within = |t: &StepTime| (1..=MAX_HANDS).contains(&t.hands_min) && t.wait_min <= MAX_WAIT;
            assert!(times.iter().all(|t| t.guessed && within(t)));
            let open = (0..times.len()).filter(|step| times[*step].missing).map(|step| NoTime { dish: 0, step });
            let open: Vec<NoTime> = open.collect();
            asked += open.len();
            let mut alone = [dish(times)];
            if !open.is_empty() {
                assert_eq!(plan(&alone, Limits::default()), Err(open));
                alone[0].steps.iter_mut().for_each(|time| time.missing = false);
            }
            check_plan(&alone, &plan(&alone, Limits::default()).unwrap(), 4);
        }
        assert!(asked <= 40, "{asked} Fragen");
    }

    fn rice_stands(steps: &[StepTime], end: impl Fn(usize) -> Option<u32>, filled: u32) -> Option<u32> {
        let mut pots: Vec<usize> = Vec::new();
        for (step, time) in steps.iter().enumerate() {
            let hot = time.place != CookPlace::None;
            if hot && (time.rice || time.needs.iter().any(|n| pots.contains(&usize::from(*n)))) {
                pots.push(step);
            }
        }
        pots.into_iter().filter_map(end).max().map(|end| filled.saturating_sub(end))
    }

    #[test]
    fn reis_steht_hoechstens_eine_halbe_stunde() {
        let cookable = cookable();
        let rice: Vec<usize> = (0..cookable.len()).filter(|at| cookable[*at].1.rice).collect();
        assert_eq!(rice.len(), 2);
        let mut fails = Vec::new();
        for (nth, first) in rice.iter().enumerate() {
            for a in 0..cookable.len() {
                let b = (a * 7 + nth) % cookable.len();
                let mut picks = vec![*first, a, b];
                picks.dedup();
                let chosen: Vec<BatchDish> = picks.iter().map(|at| cookable[*at].1.clone()).collect();
                for some in [&chosen[..1], &chosen[..chosen.len().min(2)], &chosen] {
                    let planned = plan(some, Limits::default()).unwrap();
                    for (dish, own) in some.iter().enumerate().filter(|(_, d)| d.rice) {
                        let find = |act| planned.steps.iter().find(|s| s.act == act).unwrap();
                        let end = |step| {
                            let pot = find(Act::Cook { dish, step });
                            Some(pot.start_min + pot.hands_min + pot.wait_min)
                        };
                        let stands = rice_stands(&own.steps, end, find(Act::Fill { dish }).start_min);
                        if stands.is_none_or(|min| min > RICE_MIN) {
                            let names: Vec<&String> = picks.iter().map(|at| &cookable[*at].0).collect();
                            fails.push(format!("{names:?}: Gericht {dish}, {stands:?}"));
                        }
                    }
                }
            }
        }
        assert!(fails.is_empty(), "{} Mal\n{}", fails.len(), fails.join("\n"));
    }

    #[test]
    fn neu_planen_laesst_keine_pfanne_stehen() {
        let cookable = cookable();
        let limits = Limits::default();
        let mut fails = Vec::new();
        for (a, one) in cookable.iter().enumerate() {
            for other in &cookable[a + 1..] {
                let both = [one.1.clone(), other.1.clone()];
                let first = plan(&both, limits).unwrap().steps;
                for cut in 1..first.len() {
                    let now = first[cut].start_min;
                    let mut so_far = Underway::default();
                    for step in &first[..cut] {
                        let left_min = (step.start_min + step.hands_min + step.wait_min).saturating_sub(now) as u16;
                        match step.act {
                            Act::Cook { dish, step } => so_far.done.push(Done { dish, step, left_min }),
                            Act::Fill { dish } => so_far.filled.push(dish),
                            Act::Break => {}
                        }
                    }
                    let rest = replan(&both, limits, &so_far).unwrap();
                    let start = |dish: usize, step: usize| {
                        rest.steps.iter().find(|s| s.act == Act::Cook { dish, step }).map(|s| s.start_min)
                    };
                    let rice = |(dish, own): &(usize, &BatchDish)| own.rice && !so_far.filled.contains(dish);
                    for (dish, own) in both.iter().enumerate().filter(rice) {
                        let end = |step: usize| {
                            let old = first[..cut].iter().find(|s| s.act == Act::Cook { dish, step });
                            let new = rest.steps.iter().find(|s| s.act == Act::Cook { dish, step });
                            let at = |s: &PlanStep| s.start_min + s.hands_min + s.wait_min;
                            old.map(at).or(new.map(|s| now + at(s)))
                        };
                        let filled = rest.steps.iter().find(|s| s.act == Act::Fill { dish }).unwrap().start_min + now;
                        if let Some(min) = rice_stands(&own.steps, end, filled).filter(|min| *min > RICE_MIN) {
                            fails.push(format!("{} + {} ab {now}: Reis steht {min} Minuten", one.0, other.0));
                        }
                    }
                    let hot_pan = so_far.done.iter().filter(|d| {
                        let time = &both[d.dish].steps[d.step];
                        time.place == CookPlace::Plate && time.wait_min == 0
                    });
                    for pan in hot_pan.filter(|d| {
                        let own = |s: &&PlanStep| s.act == Act::Cook { dish: d.dish, step: d.step };
                        first.iter().find(own).is_some_and(|s| s.plate_off.is_none())
                    }) {
                        let times = &both[pan.dish].steps;
                        let after = (pan.step + 1..times.len()).filter(|n| {
                            times[*n].place == CookPlace::Plate && times[*n].needs.contains(&(pan.step as u8))
                        });
                        let after: Vec<usize> = after.collect();
                        let done = |n: &usize| so_far.done.iter().any(|d| (d.dish, d.step) == (pan.dish, *n));
                        let went_on = after.iter().any(done);
                        let next = after.iter().filter_map(|n| start(pan.dish, *n)).min();
                        if !went_on && next.is_some_and(|next| next > HOT_MIN) {
                            let names = format!("{} + {}", one.0, other.0);
                            let Done { dish, step, .. } = pan;
                            fails.push(format!("{names} ab {now}: Gericht {dish}, Schritt {step}, {next:?}"));
                        }
                    }
                }
            }
        }
        assert!(fails.is_empty(), "{} Mal\n{}", fails.len(), fails.join("\n"));
    }

    #[test]
    fn keine_vorlage_laesst_pfanne_oder_topf_stehen() {
        let cookable = cookable();
        let mut fails = Vec::new();
        let mut pairs = 0;
        for (a, one) in cookable.iter().enumerate() {
            for (b, other) in cookable.iter().enumerate().filter(|(b, _)| *b != a) {
                pairs += usize::from(a < b);
                let both = [one.1.clone(), other.1.clone()];
                let planned = plan(&both, Limits::default()).unwrap();
                check_plan(&both, &planned, 4);
                for (dish, d) in both.iter().enumerate() {
                    let step_of = |step: usize| planned.steps.iter().find(|s| s.act == Act::Cook { dish, step });
                    let end = |step: usize| step_of(step).map_or(0, |s| s.start_min + s.hands_min + s.wait_min);
                    for (step, time) in d.steps.iter().enumerate() {
                        let Some(own) = step_of(step) else { continue };
                        let mut fail = |what: String| {
                            fails.push(format!("{} + {}: Gericht {dish}, Schritt {step} {what}", one.0, other.0));
                        };
                        let after = (step + 1..d.steps.len()).filter(|n| {
                            d.steps[*n].place == CookPlace::Plate && d.steps[*n].needs.contains(&(step as u8))
                        });
                        let soon = after.filter_map(step_of).any(|next| next.start_min <= end(step) + HOT_MIN);
                        if time.place == CookPlace::Plate && !soon && own.plate_off.is_none() {
                            fail("lässt die Platte an".into());
                        }
                        let rang = |n: &u8| d.steps[usize::from(*n)].wait_min > 0;
                        let ready = time.needs.iter().map(|n| end(usize::from(*n))).max().unwrap_or(0);
                        if time.ahead_min == 0 && time.needs.iter().any(rang) && own.start_min > ready + LATE_MIN {
                            fail(format!("kommt {} Minuten nach dem Klingeln", own.start_min - ready));
                        }
                    }
                }
            }
        }
        assert_eq!(pairs, 15);
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }
}
