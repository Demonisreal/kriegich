use std::cmp::Reverse;
use std::collections::HashMap;
use std::ops::Range;

use chrono::NaiveDate;

use super::Topic;
use super::names::{Token, compound, low, same, spans, tokens};

const MAX_HITS: usize = 30;
const PER_TOPIC: usize = 5;
const MAX_CHARS: usize = 40;
const SHARP_S: usize = 2;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Row {
    pub topic: Topic,
    pub day: Option<NaiveDate>,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hit {
    pub row: usize,
    pub utf16: Range<usize>,
}

pub fn patterns(word: &str) -> Vec<String> {
    let word: String = low(word).chars().take(MAX_CHARS).collect();
    let bare = ["en", "er", "es", "e", "n", "s"]
        .iter()
        .find_map(|ending| word.strip_suffix(ending))
        .filter(|stem| stem.chars().count() >= 3)
        .unwrap_or(&word);
    let open = |part: &str| -> String {
        part.chars().map(|c| if c.is_ascii_alphanumeric() && !"aou".contains(c) { c } else { '_' }).collect()
    };
    let mut parts = bare.split("ss").map(open);
    let mut found = vec![parts.next().unwrap_or_default()];
    for (at, part) in parts.enumerate() {
        let spellings: &[&str] = if at < SHARP_S { &["ss", "ß"] } else { &["%"] };
        found = found.iter().flat_map(|front| spellings.iter().map(move |s| format!("{front}{s}"))).collect();
        found.iter_mut().for_each(|front| front.push_str(&part));
    }
    found.into_iter().map(|p| format!("%{p}%")).collect()
}

fn find(text: &str, words: &[Token]) -> Option<Range<usize>> {
    let at = spans(text).into_iter().find(|at| {
        let own = &tokens(&text[at.clone()])[..];
        own.iter().any(|t| words.iter().any(|w| same(w, t).is_some() || compound(&w.low, &t.low, true)))
    })?;
    let units = |end: usize| text[..end].encode_utf16().count();
    Some(units(at.start)..units(at.end))
}

pub fn hits(rows: &[Row], words: &[String]) -> Vec<Hit> {
    let words: Vec<Token> = words.iter().flat_map(|w| tokens(w)).collect();
    let mut order: Vec<usize> = (0..rows.len()).collect();
    order.sort_by_key(|i| Reverse(rows[*i].day));
    let mut topics: Vec<Topic> = Vec::new();
    let mut found: HashMap<Topic, Vec<Hit>> = HashMap::new();
    for row in order {
        let topic = rows[row].topic;
        if found.get(&topic).is_some_and(|own| own.len() == PER_TOPIC) {
            continue;
        }
        let Some(utf16) = find(&rows[row].text, &words) else { continue };
        if !topics.contains(&topic) {
            topics.push(topic);
        }
        found.entry(topic).or_default().push(Hit { row, utf16 });
    }
    topics.iter().filter_map(|t| found.remove(t)).flatten().take(MAX_HITS).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::motivation::tests::day;

    fn row(topic: Topic, on: &str, text: &str) -> Row {
        Row { topic, day: Some(day(on)), text: text.into() }
    }

    fn words(list: &[&str]) -> Vec<String> {
        list.iter().map(|w| (*w).into()).collect()
    }

    #[test]
    fn muster_mit_umlaut_und_scharfem_s() {
        assert_eq!(patterns("Öl"), ["%_l%"]);
        assert_eq!(patterns("Nudeln"), ["%n_del%"]);
        assert_eq!(patterns("Straße"), ["%str_ss%", "%str_ß%"]);
        assert_eq!(patterns("Wasserstrasse"), ["%w_sserstr_ss%", "%w_sserstr_ß%", "%w_ßerstr_ss%", "%w_ßerstr_ß%"]);
        assert_eq!(patterns("50%_"), ["%50__%"]);
        assert_eq!(patterns(&"ss".repeat(100)).len(), 4);
        assert!(patterns(&"ß".repeat(100)).iter().all(|p| p.chars().count() <= 82));
    }

    #[test]
    fn findet_die_stelle_in_utf16() {
        let find = |text: &str, word: &str| hits(&[row(Topic::Meals, "2026-12-08", text)], &words(&[word])).pop();
        let at = |text, word| find(text, word).map(|h| h.utf16);
        assert_eq!(at("🍕 mit Öl", "öl"), Some(7..9));
        assert_eq!(at("Olivenöl", "Öl"), None);
        assert_eq!(at("Äpfel geschält", "Apfel"), Some(0..5));
        assert_eq!(at("neuer Friseurtermin", "Friseur"), Some(6..19));
        assert_eq!(at("Nudel-Auflauf", "Nudeln"), Some(0..5));
        assert_eq!(at("Kreis", "Reis"), None);
        assert_eq!(at("Große Straße", "strasse"), Some(6..12));
    }

    #[test]
    fn hoechstens_fuenf_je_bereich_und_dreissig() {
        let topics =
            [Topic::Meals, Topic::Purchases, Topic::Stash, Topic::Shopping, Topic::Tasks, Topic::Plants, Topic::Ideas];
        let rows: Vec<Row> = topics
            .iter()
            .enumerate()
            .flat_map(|(n, t)| (1..=9).map(move |d| row(*t, &format!("2026-{:02}-{d:02}", 12 - n), "Reis")))
            .collect();
        let found = hits(&rows, &words(&["Reis"]));
        assert_eq!(found.len(), 30);
        assert_eq!(found[..6].iter().map(|h| h.row).collect::<Vec<_>>(), [8, 7, 6, 5, 4, 17]);
        assert!(found.iter().all(|h| rows[h.row].topic != Topic::Ideas));
    }
}
