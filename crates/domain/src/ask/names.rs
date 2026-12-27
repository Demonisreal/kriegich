use std::ops::Range;

use super::words::{FILLERS, SPLITS};
use super::{Name, Topic};
use crate::food::visible;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Token {
    pub raw: String,
    pub low: String,
    pub key: String,
    pub dot: bool,
    pub vocab: bool,
    pub noun: bool,
    pub owned: bool,
}

impl Token {
    pub fn filler(&self) -> bool {
        among(FILLERS, &self.key)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum Level {
    Exact,
    Bent,
    Part,
    Typo,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Fit {
    pub used: Vec<usize>,
    pub level: Level,
    pub past: bool,
    pub misread: Option<(String, String)>,
}

pub(super) fn low(word: &str) -> String {
    if word.is_ascii() {
        return word.to_ascii_lowercase();
    }
    visible(word)
        .to_lowercase()
        .replace("a\u{308}", "ä")
        .replace("o\u{308}", "ö")
        .replace("u\u{308}", "ü")
        .replace('ß', "ss")
}

pub(super) fn fold(word: &str) -> String {
    let low = low(word);
    if low.is_ascii() || low.starts_with("hätte") {
        return low;
    }
    low.chars()
        .filter(|c| !combining(*c))
        .map(|c| match c {
            'ä' | 'à' | 'á' | 'â' | 'å' => 'a',
            'é' | 'è' | 'ê' | 'ë' => 'e',
            'í' | 'ì' | 'î' | 'ï' => 'i',
            'ö' | 'ó' | 'ò' | 'ô' => 'o',
            'ü' | 'ú' | 'ù' | 'û' => 'u',
            'ç' => 'c',
            'ñ' => 'n',
            _ => c,
        })
        .collect()
}

fn combining(c: char) -> bool {
    ('\u{300}'..='\u{36f}').contains(&c)
}

pub(super) fn among(list: &str, key: &str) -> bool {
    list.split_whitespace().any(|w| w.eq_ignore_ascii_case(key) || !w.is_ascii() && fold(w) == key)
}

pub(super) fn spans(text: &str) -> Vec<Range<usize>> {
    let mut found: Vec<Range<usize>> = Vec::new();
    let mut start = None;
    for (at, c) in text.char_indices() {
        match (c.is_alphanumeric() || combining(c), start) {
            (true, None) => start = Some(at),
            (false, Some(from)) => {
                found.push(from..at);
                start = None;
            }
            _ => {}
        }
    }
    found.extend(start.map(|from| from..text.len()));
    found
}

pub(super) fn tokens(text: &str) -> Vec<Token> {
    let text = visible(text);
    spans(&text)
        .into_iter()
        .map(|at| Token {
            raw: text[at.clone()].into(),
            low: low(&text[at.clone()]),
            key: fold(&text[at.clone()]),
            dot: text[at.end..].starts_with('.'),
            vocab: false,
            noun: false,
            owned: false,
        })
        .collect()
}

pub(super) fn split(whole: &[Token]) -> Vec<Token> {
    let mut parts = Vec::with_capacity(whole.len());
    for token in whole {
        let Some(cut) = cut(&token.key).filter(|cut| token.low.is_char_boundary(*cut)) else {
            parts.push(token.clone());
            continue;
        };
        let (head, tail) = token.low.split_at(cut);
        parts.push(Token { low: head.into(), key: fold(head), dot: false, vocab: false, ..token.clone() });
        parts.push(Token { low: tail.into(), key: tail.into(), ..token.clone() });
    }
    parts
}

fn cut(key: &str) -> Option<usize> {
    let amount = key.trim_start_matches(|c: char| c.is_ascii_digit());
    if amount.len() < key.len() && UNITS.contains(&amount) {
        return Some(key.len() - amount.len());
    }
    SPLITS.iter().find_map(|tail| key.strip_suffix(tail)).filter(|head| head.len() >= 3).map(str::len)
}

pub(super) const ENDINGS: [&str; 6] = ["e", "n", "en", "er", "s", "es"];
const ADJECTIVE: [&str; 5] = ["em", "en", "er", "es", "e"];

fn longer(short: &Token, long: &Token) -> bool {
    let Some(ending) = long.key.strip_prefix(&short.key) else { return false };
    let umlaut = !long.low.starts_with(&short.low);
    short.key.len() >= if ending == "s" { 4 } else { 3 }
        && ENDINGS.contains(&ending)
        && (!umlaut || matches!(ending, "e" | "er" | "es"))
}

fn stem(low: &str) -> Option<&str> {
    ADJECTIVE.iter().find_map(|ending| low.strip_suffix(ending)).filter(|stem| stem.len() >= 4)
}

pub(super) fn same(a: &Token, b: &Token) -> Option<Level> {
    if a.key == b.key {
        return Some(if a.low == b.low { Level::Exact } else { Level::Bent });
    }
    if a.key.as_bytes().first() != b.key.as_bytes().first() || numbered(&a.key) || numbered(&b.key) {
        return None;
    }
    (adjective(a, b) || longer(a, b) || longer(b, a)).then_some(Level::Bent)
}

fn adjective(a: &Token, b: &Token) -> bool {
    stem(&a.low).is_some_and(|s| stem(&b.low) == Some(s))
}

pub(super) fn numbered(key: &str) -> bool {
    key.bytes().any(|b| b.is_ascii_digit())
}

pub(super) fn compound(piece: &str, whole: &str, front: bool) -> bool {
    if piece.len() + 3 > whole.len() || numbered(piece) {
        return false;
    }
    let rest = whole.strip_suffix(piece).or_else(|| whole.strip_prefix(piece).filter(|_| front));
    rest.is_some_and(|r| r.chars().count() >= 3 && r.contains(vowel)) && piece.chars().count() >= 4
}

fn vowel(c: char) -> bool {
    "aeiouyäöü".contains(c)
}

const STRONG: [(&str, &str); 13] = [
    ("bracht", "bringen"),
    ("gossen", "giessen"),
    ("gangen", "gehen"),
    ("schrieben", "schreiben"),
    ("trunken", "trinken"),
    ("schwommen", "schwimmen"),
    ("sprungen", "springen"),
    ("nommen", "nehmen"),
    ("troffen", "treffen"),
    ("schnitten", "schneiden"),
    ("worfen", "werfen"),
    ("sprochen", "sprechen"),
    ("zogen", "ziehen"),
];

fn participle(said: &str, verb: &str) -> bool {
    let regular = |stem: &str| {
        [stem.strip_suffix("et"), stem.strip_suffix('t')]
            .into_iter()
            .flatten()
            .any(|s| verb.strip_prefix(s).is_some_and(|end| end == "en" || end == "n"))
    };
    let plain = said.ends_with("iert") || ["be", "ver", "er", "ent", "zer"].iter().any(|p| said.starts_with(p));
    plain && regular(said)
        || said.match_indices("ge").any(|(at, _)| {
            let (front, back) = (&said[..at], &said[at + 2..]);
            let strong = STRONG.iter().find(|(past, _)| *past == back);
            format!("{front}{back}") == verb
                || regular(&format!("{front}{back}"))
                || strong.is_some_and(|(_, now)| format!("{front}{now}") == verb)
        })
}

const KEYS: [&str; 3] = ["qwertzuiop", "asdfghjkl", "yxcvbnm"];

fn beside(a: char, b: char) -> bool {
    let place = |c| KEYS.iter().enumerate().find_map(|(row, keys)| Some((row, keys.find(c)?)));
    let (Some((row, col)), Some((other, at))) = (place(a), place(b)) else { return false };
    let near = match row.cmp(&other) {
        std::cmp::Ordering::Equal => col.abs_diff(at) == 1,
        std::cmp::Ordering::Less => row + 1 == other && (at == col || at + 1 == col),
        std::cmp::Ordering::Greater => other + 1 == row && (col == at || col + 1 == at),
    };
    near && !(vowel(a) && vowel(b))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum Slip {
    Doubled,
    Swapped,
    Dropped,
    NextKey,
}

pub(super) fn slip(a: &str, b: &str) -> Option<Slip> {
    if a.as_bytes().first() != b.as_bytes().first() || a.len().abs_diff(b.len()) > 2 {
        return None;
    }
    let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
    let (short, long) = if a.len() <= b.len() { (&a, &b) } else { (&b, &a) };
    let front = short.iter().zip(long).take_while(|(x, y)| x == y).count();
    let back = short[front..].iter().rev().zip(long.iter().rev()).take_while(|(x, y)| x == y).count();
    let (gone, extra) = (&short[front..short.len() - back], &long[front..long.len() - back]);
    match (gone, extra) {
        ([], [c]) if long[front - 1] == *c => Some(Slip::Doubled),
        ([], [_]) if back > 0 => Some(Slip::Dropped),
        ([x], [y]) if back > 0 && beside(*x, *y) => Some(Slip::NextKey),
        ([x, y], [v, w]) if x == w && y == v => Some(Slip::Swapped),
        _ => None,
    }
}

const UNITS: [&str; 5] = ["mg", "ml", "g", "mcg", "µg"];
const JOINTS: &str = "mit ohne in im auf an am aus vom von zu zum zur und nach für bei";

fn minor(key: &str) -> bool {
    UNITS.contains(&key) || key.bytes().all(|b| b.is_ascii_digit())
}

pub(super) struct Own<'a> {
    pub name: &'a Name,
    pub words: Vec<Token>,
}

pub(super) fn own(names: &[Name]) -> Vec<Own<'_>> {
    names.iter().map(|name| Own { name, words: tokens(&name.text) }).collect()
}

pub(super) fn fit(own: &Own, asked: &[Token]) -> Option<Fit> {
    let topic = own.name.topic;
    let cuts = own.words.iter().any(|t| cut(&t.key).is_some());
    let parted = cuts.then(|| fit_words(topic, &split(&own.words), asked)).flatten();
    fit_words(topic, &own.words, asked).into_iter().chain(parted).min_by_key(|f| f.level)
}

fn proper(topic: Topic) -> bool {
    use Topic::*;
    matches!(topic, Meds | Journeys | Shops | Gifts | Money | Checkups | Shots | Labs | Forms | Watched)
}

fn thing(topic: Topic) -> bool {
    matches!(topic, Topic::Meals | Topic::Purchases | Topic::Wardrobe)
}

fn meets(topic: Topic, said: &Token, own: &Token, describes: bool) -> Option<Level> {
    if proper(topic) || numbered(&own.key) {
        return (said.low == own.low).then_some(Level::Exact);
    }
    if said.key == own.key {
        return same(said, own);
    }
    let short = said.key.len().min(own.key.len());
    let plural = short >= 4 && (format!("{}n", own.key) == said.key || format!("{}n", said.key) == own.key);
    let near = short >= 5 || plural && (said.key.ends_with('e') || own.key.ends_with('e'));
    (longer(own, said) && near || longer(said, own) && near || describes && adjective(said, own)).then_some(Level::Bent)
}

fn misspelt(topic: Topic, said: &Token, own: &Token) -> bool {
    let long = said.low.chars().count().min(own.low.chars().count()) >= 5;
    let free = !said.vocab && !said.owned && !numbered(&said.key) && !numbered(&own.key);
    let most = match topic {
        Topic::Gifts => return false,
        _ if proper(topic) => Slip::Swapped,
        _ => Slip::NextKey,
    };
    long && free && slip(&said.low, &own.low).is_some_and(|s| s <= most)
}

fn fit_words(topic: Topic, name: &[Token], asked: &[Token]) -> Option<Fit> {
    let deed = matches!(topic, Topic::Tasks | Topic::Ideas);
    let words = || name.iter().filter(|t| !t.filler());
    let mut main: Vec<&Token> = words().filter(|t| !minor(&t.key)).collect();
    let bare = main.is_empty();
    if bare {
        main = words().collect();
    }
    let last = main.len().checked_sub(1)?;
    let mut fit = Fit { used: vec![], level: Level::Exact, past: false, misread: None };
    let mut missing = Vec::new();
    for (place, own) in main.iter().enumerate() {
        let best = asked
            .iter()
            .enumerate()
            .filter(|(i, _)| !fit.used.contains(i))
            .filter_map(|(i, said)| {
                let past = deed && participle(&said.key, &own.key);
                let level = meets(topic, said, own, place < last).or(past.then_some(Level::Bent))?;
                Some((level, i, past))
            })
            .min();
        let Some((level, i, past)) = best else {
            missing.push(place);
            continue;
        };
        fit.used.push(i);
        fit.level = fit.level.max(level);
        fit.past |= past;
    }
    let free = |used: &[usize]| (0..asked.len()).filter(|i| !used.contains(i)).collect::<Vec<_>>();

    if let [place] = missing[..]
        && let Some(i) = free(&fit.used).into_iter().find(|i| misspelt(topic, &asked[*i], main[place]))
    {
        fit.used.push(i);
        fit.level = Level::Typo;
        fit.misread = Some((asked[i].raw.clone(), main[place].raw.clone()));
    } else if !missing.is_empty() {
        let head = main.iter().position(|t| among(JOINTS, &t.key)).unwrap_or(main.len()).checked_sub(1)?;
        if !thing(topic) {
            return None;
        }
        if missing.contains(&head) {
            let whole = &main[head].low;
            let piece = |i: &usize| {
                let said = &asked[*i];
                let long = said.low.chars().count();
                !said.vocab && long >= 5 && whole.chars().count() >= long + 4 && compound(&said.low, whole, false)
            };
            fit.used.push(free(&fit.used).into_iter().find(piece)?);
        }
        fit.level = Level::Part;
    }
    if !bare {
        let amount: Vec<&str> = words().map(|t| &*t.key).filter(|k| k.bytes().all(|b| b.is_ascii_digit())).collect();
        let at = asked.windows(amount.len().max(1)).position(|w| w.iter().map(|t| &*t.key).eq(amount.iter().copied()));
        fit.used.extend(at.into_iter().flat_map(|at| at..at + amount.len()));
        for unit in words().filter(|t| UNITS.contains(&&*t.key)) {
            fit.used.extend(free(&fit.used).into_iter().find(|i| asked[*i].key == unit.key));
        }
    }
    Some(fit)
}
