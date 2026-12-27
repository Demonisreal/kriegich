use std::cmp::Reverse;
use std::collections::HashMap;

use chrono::NaiveDate;

use crate::food::visible;
use crate::purchases::MAX_PACKS;

pub const MAX_LINES: usize = 200;
pub const MAX_RAW: usize = 80;
pub const MAX_CENTS: i64 = 500_000;

const MAX_WEIGHT_G: i64 = 100_000;
const MAX_SUGGESTIONS: usize = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LineKind {
    Goods,
    Deposit,
    DepositReturn,
    Discount,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScanLine {
    pub raw: String,
    pub kind: LineKind,
    pub qty: Option<i64>,
    pub unit_cents: Option<i64>,
    pub weight_g: Option<i64>,
    pub cents: i64,
    pub for_line: Option<i64>,
    pub guess: Option<String>,
    pub household: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReceiptLine {
    pub raw: String,
    pub kind: LineKind,
    pub packs: u32,
    pub weight_g: Option<u32>,
    pub cents: i64,
    pub for_line: Option<usize>,
    pub guess: Option<String>,
    pub household: bool,
    pub check: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Balance {
    pub sum: i64,
    pub diff: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LearnedName {
    pub shop_key: String,
    pub raw_key: String,
    pub grocery_id: Option<String>,
    pub skip: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Grocery {
    pub id: String,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LineMatch {
    Known(String),
    Skip,
    Suggest(Vec<String>),
    None,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReceiptHead {
    pub shop_key: String,
    pub day: NaiveDate,
    pub time_min: Option<u16>,
    pub number: Option<String>,
    pub total_cents: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedReceipt {
    pub id: String,
    pub head: ReceiptHead,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Seen {
    Same(String),
    Maybe(String),
    New,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BoughtLine {
    pub position: usize,
    pub grocery_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ticked {
    pub id: String,
    pub grocery_id: String,
    pub day: NaiveDate,
    pub linked: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Booking {
    pub position: usize,
    pub purchase_id: Option<String>,
    pub day: NaiveDate,
}

fn key(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in visible(text).to_uppercase().chars() {
        match c {
            'Ä' => out.push_str("AE"),
            'Ö' => out.push_str("OE"),
            'Ü' => out.push_str("UE"),
            'ẞ' => out.push_str("SS"),
            c if c.is_alphanumeric() => out.push(c),
            _ => out.push(' '),
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

pub fn shop_key(shop: &str) -> String {
    key(shop)
}

const TAXES: [&str; 7] = ["A", "B", "C", "1", "2", "AW", "BW"];
const CURRENCY: [&str; 4] = ["€", "EUR", "€/KG", "EUR/KG"];
const COUNTS: [&str; 5] = ["KG", "G", "ST", "STK", "STÜCK"];

fn price(word: &str) -> Option<u64> {
    let word = word.trim_end_matches('€').trim_matches('-');
    let (euros, cents) = word.split_once([',', '.'])?;
    let digits = |part: &str| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit());
    if cents.len() != 2 || !digits(euros) || !digits(cents) {
        return None;
    }
    euros.parse::<u64>().ok()?.checked_mul(100)?.checked_add(cents.parse().ok()?)
}

fn times_at(words: &[&str]) -> Option<usize> {
    let x = words.iter().rposition(|w| ["X", "×", "*"].contains(w))?;
    let from = if x > 0 && COUNTS.contains(&words[x - 1]) { x.checked_sub(2)? } else { x.checked_sub(1)? };
    let (by, rest) = words[x + 1..].split_first()?;
    let number = |w: &str| w.starts_with(|c: char| c.is_ascii_digit()) && !w.contains(char::is_alphabetic);
    let priced = price(words[from]).is_some() || price(by).is_some();
    (priced && number(words[from]) && number(by) && rest.iter().all(|w| CURRENCY.contains(w) || COUNTS.contains(w)))
        .then_some(from)
}

// wo hinter dem Namen der Betrag der Zeile steht, mit oder ohne Steuerzeichen
fn price_from(words: &[&str], cents: i64) -> Option<usize> {
    let at = words.iter().rposition(|w| price(w) == Some(cents.unsigned_abs()))?;
    let tail = &words[at + 1..];
    let tax = tail.strip_prefix(&["€"]).or(tail.strip_prefix(&["EUR"])).unwrap_or(tail);
    (tax.is_empty() || tax.len() == 1 && TAXES.contains(&tax[0])).then_some(at)
}

/// Der Bon-Name zum Anzeigen, ohne Betrag und Steuerzeichen. Gelernt wird weiter unter `raw_key`.
pub fn title(raw: &str, cents: i64) -> String {
    let raw = visible(raw);
    let words: Vec<&str> = raw.split_whitespace().collect();
    let upper: Vec<String> = words.iter().map(|w| w.to_uppercase()).collect();
    let upper: Vec<&str> = upper.iter().map(String::as_str).collect();
    let end = price_from(&upper, cents).filter(|at| *at > 0).unwrap_or(words.len());
    words[..end].join(" ")
}

// am Ende steht „2 x 1,29“
pub(crate) fn counted(raw: &str) -> bool {
    let raw = visible(raw).to_uppercase();
    times_at(&raw.split_whitespace().collect::<Vec<_>>()).is_some()
}

// ohne Betrag und ohne „2 x 0,99“
pub(crate) fn bare(raw: &str, cents: i64) -> String {
    let raw = visible(raw).to_uppercase();
    let mut words: Vec<&str> = raw.split_whitespace().collect();
    if let Some(at) = price_from(&words, cents) {
        words.truncate(at);
    }
    if let Some(from) = times_at(&words) {
        words.truncate(from);
    }
    words.join(" ")
}

pub fn raw_key(raw: &str, cents: i64) -> String {
    key(&bare(raw, cents))
}

fn tidy(text: &str) -> String {
    let words = visible(text).split_whitespace().collect::<Vec<_>>().join(" ");
    words.chars().take(MAX_RAW).collect()
}

fn read(scan: &ScanLine) -> ReceiptLine {
    let mut check = false;
    let mut within = |n: Option<i64>, max: i64| {
        let ok = n.filter(|n| (1..=max).contains(n));
        check |= ok != n;
        ok
    };
    let qty = within(scan.qty, MAX_PACKS.into());
    let each = within(scan.unit_cents.map(i64::saturating_abs), MAX_CENTS);
    let weight_g = within(scan.weight_g, MAX_WEIGHT_G);
    let mut cents = scan.cents;
    if !(-MAX_CENTS..=MAX_CENTS).contains(&cents) {
        (cents, check) = (0, true);
    }
    check |= match (weight_g, qty, each) {
        (Some(g), _, Some(each)) => (g * each - cents.abs() * 1000).abs() > 1000,
        (None, Some(qty), Some(each)) => (qty * each - cents.abs()).abs() > 1,
        // die Menge kann aus „6X1,5L“ stammen
        (None, Some(qty), None) => scan.kind == LineKind::Goods && qty > 1,
        _ => false,
    };
    if matches!(scan.kind, LineKind::Discount | LineKind::DepositReturn) {
        cents = -cents.abs();
    }
    ReceiptLine {
        raw: tidy(&scan.raw),
        kind: scan.kind,
        packs: if weight_g.is_some() { 1 } else { qty.unwrap_or(1) as u32 },
        weight_g: weight_g.map(|g| g as u32),
        cents,
        for_line: None,
        guess: scan.guess.as_deref().map(tidy).filter(|name| !name.is_empty()),
        household: scan.household,
        check,
    }
}

fn void_key(line: &ReceiptLine) -> String {
    let key = raw_key(&line.raw, line.cents);
    key.split(' ').filter(|w| !w.ends_with("STORNO")).collect::<Vec<_>>().join(" ")
}

fn owner_above(lines: &[Option<ReceiptLine>], at: usize) -> Option<usize> {
    let line = lines[at].as_ref()?;
    let above = at.checked_sub(1)?;
    let near = lines[above].as_ref()?;
    let owner = match (near.kind, line.kind) {
        (LineKind::Goods, _) => above,
        (LineKind::Discount, _) | (LineKind::Deposit, LineKind::Deposit) => near.for_line?,
        _ => return None,
    };
    let too_much = line.kind == LineKind::Discount && lines[owner].as_ref().is_some_and(|l| -line.cents > l.cents);
    (!too_much).then_some(owner)
}

pub fn settle(scanned: &[ScanLine]) -> Vec<ReceiptLine> {
    let scanned = &scanned[..scanned.len().min(MAX_LINES)];
    let mut lines: Vec<Option<ReceiptLine>> = Vec::with_capacity(scanned.len());
    for scan in scanned {
        let mut line = read(scan);
        if line.raw.is_empty() && line.cents == 0 {
            lines.push(None);
            continue;
        }
        if line.cents < 0 && !matches!(line.kind, LineKind::Discount | LineKind::DepositReturn) {
            let name = void_key(&line);
            let voids = |l: &Option<ReceiptLine>| {
                l.as_ref().is_some_and(|l| l.cents == -line.cents && !name.is_empty() && void_key(l) == name)
            };
            if let Some(twin) = lines.iter().rposition(voids) {
                lines[twin] = None;
                lines.push(None);
                continue;
            }
            match line.kind {
                LineKind::Deposit => line.kind = LineKind::DepositReturn,
                LineKind::Goods => (line.kind, line.check) = (LineKind::Other, true),
                _ => {}
            }
        }
        lines.push(Some(line));
    }

    for (at, scan) in scanned.iter().enumerate() {
        if !lines[at].as_ref().is_some_and(|l| matches!(l.kind, LineKind::Deposit | LineKind::Discount)) {
            continue;
        }
        let named = scan.for_line.and_then(|n| usize::try_from(n).ok());
        let owner = match named.and_then(|n| Some((n, lines.get(n)?))) {
            Some((n, Some(l))) if l.kind == LineKind::Goods => Some(n),
            Some((_, None)) => None,
            _ => owner_above(&lines, at),
        };
        if let Some(line) = &mut lines[at] {
            line.for_line = owner;
        }
    }

    let mut kept = 0;
    let places: Vec<Option<usize>> = lines
        .iter()
        .map(|l| {
            l.as_ref()?;
            kept += 1;
            Some(kept - 1)
        })
        .collect();
    lines.into_iter().flatten().map(|l| ReceiptLine { for_line: l.for_line.and_then(|n| places[n]), ..l }).collect()
}

pub fn balance(cents: &[i64], total: i64) -> Balance {
    let sum = cents.iter().fold(0, |sum: i64, c| sum.saturating_add(*c));
    Balance { sum, diff: total.saturating_sub(sum) }
}

const SIZES: [&str; 7] = ["G", "KG", "ML", "CL", "L", "ST", "STK"];

fn name_words(key: &str) -> Vec<&str> {
    let mut after_number = false;
    key.split_whitespace()
        .filter(|w| {
            let number = w.starts_with(|c: char| c.is_ascii_digit());
            let size = number || after_number && SIZES.contains(w);
            after_number = number;
            !size
        })
        .collect()
}

pub fn match_line(raw: &str, shop: &str, names: &[LearnedName], groceries: &[Grocery]) -> LineMatch {
    if raw.is_empty() {
        return LineMatch::None;
    }
    let alive = |id: &String| groceries.iter().any(|g| g.id == *id);
    let (here, elsewhere): (Vec<_>, Vec<_>) =
        names.iter().filter(|n| n.raw_key == raw).partition(|n| n.shop_key == shop);
    if here.iter().any(|n| n.skip) {
        return LineMatch::Skip;
    }
    if let Some(id) = here.iter().filter_map(|n| n.grocery_id.as_ref()).find(|id| alive(id)) {
        return LineMatch::Known(id.clone());
    }

    let mut learned: Vec<&String> =
        elsewhere.iter().filter(|n| !n.skip).filter_map(|n| n.grocery_id.as_ref()).filter(|id| alive(id)).collect();
    learned.sort();
    let words = name_words(raw);
    let mut similar: Vec<_> = groceries
        .iter()
        .filter_map(|g| {
            let name = key(&g.name);
            let fits = |same: fn(&str, &str) -> bool| {
                words.iter().filter(|w| name.split(' ').any(|n| same(n, w))).count()
            };
            let begun = fits(|n, w| n.starts_with(w));
            (begun > 0 && 2 * begun >= words.len())
                .then(|| (Reverse(begun), Reverse(fits(|n, w| n == w)), name.chars().count(), &g.id))
        })
        .collect();
    similar.sort();
    let mut ids: Vec<String> = Vec::new();
    for id in learned.into_iter().chain(similar.into_iter().map(|(.., id)| id)) {
        if ids.len() < MAX_SUGGESTIONS && !ids.contains(id) {
            ids.push(id.clone());
        }
    }
    if ids.is_empty() { LineMatch::None } else { LineMatch::Suggest(ids) }
}

fn agree<T: PartialEq>(a: Option<T>, b: Option<T>) -> Option<bool> {
    Some(a? == b?)
}

pub fn same_receipt(new: &ReceiptHead, saved: &[SavedReceipt]) -> Seen {
    let number =
        |head: &ReceiptHead| head.number.as_deref().map(|n| key(n).replace(' ', "")).filter(|n| !n.is_empty());
    let mut near: Vec<_> = saved
        .iter()
        .filter(|s| s.head.shop_key == new.shop_key && s.head.day == new.day)
        .map(|s| {
            let paid = s.head.total_cents == new.total_cents;
            (&s.id, paid, agree(number(&s.head), number(new)), agree(s.head.time_min, new.time_min))
        })
        .collect();
    near.sort();
    let same = |paid: bool, number, time| number == Some(true) || paid && time == Some(true);
    if let Some((id, ..)) = near.iter().find(|(_, paid, number, time)| same(*paid, *number, *time)) {
        return Seen::Same((*id).clone());
    }
    near.iter()
        .find(|(_, paid, number, time)| *paid && number.is_none() && time.is_none())
        .map_or(Seen::New, |(id, ..)| Seen::Maybe((*id).clone()))
}

pub fn app_day(day: NaiveDate, time_min: Option<u16>, day_start_min: u16) -> NaiveDate {
    if time_min.is_some_and(|min| min < day_start_min) { day.pred_opt().unwrap_or(day) } else { day }
}

pub fn link_purchases(lines: &[BoughtLine], ticked: &[Ticked], day: NaiveDate) -> Vec<Booking> {
    let mut open: Vec<_> = ticked
        .iter()
        .filter(|t| !t.linked)
        .map(|t| ((t.day - day).num_days().abs(), t.day, &t.id, &t.grocery_id))
        .filter(|(apart, ..)| *apart <= 1)
        .collect();
    open.sort();
    let mut days: HashMap<&str, NaiveDate> = HashMap::new();
    lines
        .iter()
        .map(|line| {
            let at = open.iter().position(|(.., grocery_id)| **grocery_id == line.grocery_id);
            let tick = at.map(|at| open.remove(at));
            let ticked_day = tick.map(|(_, day, ..)| day);
            let first_day = *days.entry(&line.grocery_id).or_insert(ticked_day.unwrap_or(day));
            Booking {
                position: line.position,
                purchase_id: tick.map(|(_, _, id, _)| id.clone()),
                day: ticked_day.unwrap_or(first_day),
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;
    use std::time::{Duration, Instant};

    use chrono::{DateTime, Timelike, Utc};
    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;
    use crate::{clock, local_day};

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
    struct CaseLine {
        raw: String,
        kind: String,
        qty: Option<i64>,
        unit_cents: Option<i64>,
        weight_g: Option<i64>,
        cents: i64,
        for_line: Option<i64>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct MatchArgs {
        raw: String,
        shop: String,
        /// shop_key, raw_key, grocery_id, skip
        names: Vec<(String, String, Option<String>, bool)>,
        groceries: Vec<(String, String)>,
    }

    /// shop_key, day, time_min, number, total_cents
    type Head = (String, String, Option<u16>, Option<String>, i64);

    /// id, dann wie `Head`
    type Saved = (String, String, String, Option<u16>, Option<String>, i64);

    const KINDS: [(&str, LineKind); 5] = [
        ("goods", LineKind::Goods),
        ("deposit", LineKind::Deposit),
        ("depositReturn", LineKind::DepositReturn),
        ("discount", LineKind::Discount),
        ("other", LineKind::Other),
    ];

    fn kind(name: &str) -> LineKind {
        KINDS.iter().find(|(n, _)| *n == name).unwrap_or_else(|| panic!("keine Zeilenart: {name}")).1
    }

    fn scan(raw: &str, kind: LineKind, cents: i64) -> ScanLine {
        ScanLine {
            raw: raw.into(),
            kind,
            qty: None,
            unit_cents: None,
            weight_g: None,
            cents,
            for_line: None,
            guess: None,
            household: false,
        }
    }

    fn head((shop_key, d, time_min, number, total_cents): Head) -> ReceiptHead {
        ReceiptHead { shop_key, day: day(&d), time_min, number, total_cents }
    }

    fn take<T: serde::de::DeserializeOwned>(args: &Value) -> T {
        serde_json::from_value(args.clone()).unwrap()
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "settle" => {
                let rows: Vec<CaseLine> = take(&args["lines"]);
                let scanned: Vec<ScanLine> = rows
                    .iter()
                    .map(|l| ScanLine {
                        qty: l.qty,
                        unit_cents: l.unit_cents,
                        weight_g: l.weight_g,
                        for_line: l.for_line,
                        ..scan(&l.raw, kind(&l.kind), l.cents)
                    })
                    .collect();
                let lines = settle(&scanned);
                let Balance { sum, diff } =
                    balance(&lines.iter().map(|l| l.cents).collect::<Vec<_>>(), take(&args["total"]));
                let lines: Vec<Value> = lines
                    .iter()
                    .map(|l| {
                        let kind = KINDS.iter().find(|(_, k)| *k == l.kind).unwrap().0;
                        json!([l.raw, kind, l.packs, l.weight_g, l.cents, l.for_line, l.check])
                    })
                    .collect();
                json!({ "sum": sum, "diff": diff, "lines": lines })
            }
            "raw_key" => {
                let rows: Vec<(String, i64)> = take(&args["lines"]);
                rows.iter().map(|(raw, cents)| raw_key(raw, *cents)).collect()
            }
            "shop_key" => take::<Vec<String>>(&args["shops"]).iter().map(|shop| shop_key(shop)).collect(),
            "match_line" => {
                let a: MatchArgs = take(&args);
                let names: Vec<LearnedName> = a
                    .names
                    .into_iter()
                    .map(|(shop_key, raw_key, grocery_id, skip)| LearnedName { shop_key, raw_key, grocery_id, skip })
                    .collect();
                let groceries: Vec<Grocery> = a.groceries.into_iter().map(|(id, name)| Grocery { id, name }).collect();
                match match_line(&a.raw, &a.shop, &names, &groceries) {
                    LineMatch::Known(id) => json!({ "known": id }),
                    LineMatch::Skip => json!("skip"),
                    LineMatch::Suggest(ids) => json!({ "suggest": ids }),
                    LineMatch::None => json!("none"),
                }
            }
            "same_receipt" => {
                let saved: Vec<SavedReceipt> = take::<Vec<Saved>>(&args["known"])
                    .into_iter()
                    .map(|(id, shop, d, time, number, total)| {
                        SavedReceipt { id, head: head((shop, d, time, number, total)) }
                    })
                    .collect();
                match same_receipt(&head(take(&args["new"])), &saved) {
                    Seen::Same(id) => json!({ "same": id }),
                    Seen::Maybe(id) => json!({ "maybe": id }),
                    Seen::New => json!("new"),
                }
            }
            "link_purchases" => {
                let lines: Vec<BoughtLine> = take::<Vec<(usize, String)>>(&args["lines"])
                    .into_iter()
                    .map(|(position, grocery_id)| BoughtLine { position, grocery_id })
                    .collect();
                let ticked: Vec<Ticked> = take::<Vec<(String, String, String, bool)>>(&args["ticked"])
                    .into_iter()
                    .map(|(id, grocery_id, d, linked)| Ticked { id, grocery_id, day: day(&d), linked })
                    .collect();
                link_purchases(&lines, &ticked, day(args["day"].as_str().unwrap()))
                    .iter()
                    .map(|b| json!([b.position, b.purchase_id, b.day.to_string()]))
                    .collect()
            }
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn der_titel_endet_vor_dem_betrag_der_zeile() {
        for (raw, cents, shown) in [
            ("PAP. TASCHENT. 10ER 2,97 1", 297, "PAP. TASCHENT. 10ER"),
            ("Bio Milch 1,5 1,19 € A", 119, "Bio Milch 1,5"),
            ("BUTTER 2.29 bw", 229, "BUTTER"),
            ("LEERGUT -0,25 B", -25, "LEERGUT"),
            ("SCHOKO 1,99 1", 149, "SCHOKO 1,99 1"),
            ("COLA 0,33 0,89 2 DOSEN", 89, "COLA 0,33 0,89 2 DOSEN"),
            ("2,97 1", 297, "2,97 1"),
            ("", 0, ""),
        ] {
            assert_eq!(title(raw, cents), shown, "{raw}");
            assert_eq!(raw_key(shown, cents), raw_key(raw, cents), "{raw}");
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/receipt");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 61);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(&case.call, case.args);
            if got != case.expect {
                fails.push(format!("{name} ({}): ist {got}, erwartet {}", case.fall, case.expect));
            }
        }
        assert!(fails.is_empty(), "{} von {}\n{}", fails.len(), paths.len(), fails.join("\n"));
    }

    #[test]
    fn fremder_text_wird_gekuerzt_und_gesaeubert() {
        let long = ScanLine {
            guess: Some(" \u{202e}Hack\u{0}fleisch \n gemischt ".into()),
            household: true,
            ..scan(&format!("\u{202e}Ä\u{0} \t{}", "ö".repeat(500)), LineKind::Goods, 499)
        };
        let lines = settle(&[long, ScanLine { guess: Some("\u{200b} ".into()), ..scan("", LineKind::Goods, 99) }]);
        assert_eq!(lines[0].raw, format!("Ä {}", "ö".repeat(78)));
        assert_eq!(lines[0].guess.as_deref(), Some("Hackfleisch gemischt"));
        assert!(lines[0].household);
        // ohne Text, aber mit Betrag: die Zeile gehört zur Summe
        assert_eq!((lines[1].raw.as_str(), lines[1].guess.as_deref(), lines[1].cents), ("", None, 99));
        assert_eq!(shop_key("GROẞ und groß"), "GROSS UND GROSS");
    }

    #[test]
    fn sehr_langer_bon() {
        let begin = Instant::now();
        let mut scanned: Vec<ScanLine> =
            (0..5000).map(|n| scan(&format!("ARTIKEL {n}"), LineKind::Goods, 100 + n)).collect();
        let lines = settle(&scanned);
        assert_eq!((lines.len(), lines[199].raw.as_str()), (MAX_LINES, "ARTIKEL 199"));
        for line in &mut scanned[100..200] {
            line.cents = -50;
        }
        assert_eq!(settle(&scanned).iter().filter(|l| l.kind == LineKind::Other).count(), 100);
        let groceries: Vec<Grocery> =
            (0..2000).map(|n| Grocery { id: n.to_string(), name: format!("Artikel Sorte {n}") }).collect();
        for line in &lines {
            let raw = raw_key(&line.raw, line.cents);
            assert!(matches!(match_line(&raw, "REWE", &[], &groceries), LineMatch::Suggest(_)));
        }
        for text in ["x", "x ", "9,99 ", "1 x 0,99 ", "ä", "\u{202e}", "-", "€"] {
            raw_key(&text.repeat(100_000), 999);
        }
        assert!(begin.elapsed() < Duration::from_secs(20), "{:?}", begin.elapsed());
    }

    #[test]
    fn unmoegliche_zahlen_stuerzen_nicht_ab() {
        for odd in [i64::MIN, i64::MIN + 1, -1, 0, i64::MAX] {
            for (_, kind) in KINDS {
                let line = ScanLine {
                    qty: Some(odd),
                    unit_cents: Some(odd),
                    weight_g: Some(odd),
                    for_line: Some(odd),
                    ..scan("X", kind, odd)
                };
                for l in settle(&[line.clone(), line]) {
                    assert!(l.cents.abs() <= MAX_CENTS && (1..=MAX_PACKS).contains(&l.packs), "{l:?}");
                    assert!(l.for_line.is_none_or(|n| n < 2), "{l:?}");
                }
            }
            raw_key("99999999999999999999,99 184467440737095516,15", odd);
            balance(&[odd, odd], odd);
        }
        assert_eq!(app_day(NaiveDate::MIN, Some(0), 240), NaiveDate::MIN);
    }

    #[test]
    fn app_tag_wie_beim_haken() {
        let berlin = chrono_tz::Europe::Berlin;
        // auch in der doppelten Stunde am 25.10. und nach der Lücke am 29.03.
        for at in [
            "2026-10-24T22:30:00Z",
            "2026-10-25T00:30:00Z",
            "2026-10-25T01:30:00Z",
            "2026-10-25T02:59:00Z",
            "2026-10-25T03:00:00Z",
            "2026-03-29T00:59:00Z",
            "2026-03-29T01:00:00Z",
            "2026-03-29T02:00:00Z",
            "2026-12-31T23:30:00Z",
        ] {
            let at: DateTime<Utc> = at.parse().unwrap();
            let printed = at.with_timezone(&berlin).naive_local();
            let min = (printed.hour() * 60 + printed.minute()) as u16;
            assert_eq!(app_day(printed.date(), Some(min), 240), local_day(at, berlin, clock(240)), "{at}");
        }
        assert_eq!(app_day(day("2026-12-21"), None, 240), day("2026-12-21"));
    }
}
