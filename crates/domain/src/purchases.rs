use std::collections::BTreeMap;

use chrono::{NaiveDate, TimeDelta};

use crate::food::Unit;

pub const MAX_PACKS: u32 = 100;

const FOOD_DAYS: i64 = 30;
const ENOUGH_BUYS: usize = 4;
const ENOUGH_DAYS: i64 = 28;
const LAST_SPANS: usize = 6;
const REFUSALS: usize = 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GroceryKind {
    Food,
    Household,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Purchase {
    pub day: NaiveDate,
    pub packs: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MarkKind {
    Empty,
    Enough,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Mark {
    pub day: NaiveDate,
    pub kind: MarkKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outlook {
    Learning { have: u32, need: u32 },
    Uneven,
    Lasts { days: u32, empty_day: NaiveDate, low: bool },
}

fn last_buy(purchases: &[Purchase]) -> Option<NaiveDate> {
    purchases.iter().map(|p| p.day).max()
}

fn by_day(marks: &[Mark]) -> BTreeMap<NaiveDate, MarkKind> {
    marks.iter().map(|m| (m.day, m.kind)).collect()
}

fn later(day: NaiveDate, days: i64) -> NaiveDate {
    day.checked_add_signed(TimeDelta::days(days)).unwrap_or(NaiveDate::MAX)
}

pub fn at_home(purchases: &[Purchase], marks: &[Mark], kind: GroceryKind, today: NaiveDate) -> bool {
    let Some(last) = last_buy(purchases) else { return false };
    let emptied = by_day(marks).iter().any(|(day, mark)| *day > last && *mark == MarkKind::Empty);
    !emptied && (kind == GroceryKind::Household || (today - last).num_days() < FOOD_DAYS)
}

#[derive(Clone, Copy)]
struct Span {
    days: i64,
    packs: i64,
}

fn uneven(sorted: &[Span]) -> bool {
    let (short, long) = (sorted[0], sorted[sorted.len() - 1]);
    long.days * short.packs > 3 * short.days * long.packs
}

// ein einzelner Ausreißer fällt weg, und zwar der, ohne den der Rest am engsten liegt
fn steady(spans: &[Span]) -> Option<Vec<Span>> {
    let mut sorted = spans.to_vec();
    sorted.sort_by(|a, b| (a.days * b.packs).cmp(&(b.days * a.packs)));
    if !uneven(&sorted) {
        return Some(sorted);
    }
    let each = |s: &Span| s.days as f64 / s.packs as f64;
    let spread = |rest: &[Span]| each(&rest[rest.len() - 1]) / each(&rest[0]);
    [&sorted[..sorted.len() - 1], &sorted[1..]]
        .into_iter()
        .filter(|rest| !uneven(rest))
        .min_by(|a, b| spread(a).total_cmp(&spread(b)))
        .map(<[Span]>::to_vec)
}

fn median(spans: &[Span]) -> Span {
    let (a, b) = (spans[(spans.len() - 1) / 2], spans[spans.len() / 2]);
    Span { days: a.days * b.packs + b.days * a.packs, packs: 2 * a.packs * b.packs }
}

pub fn runs_out(purchases: &[Purchase], marks: &[Mark], today: NaiveDate) -> Outlook {
    let mut bought: BTreeMap<NaiveDate, i64> = BTreeMap::new();
    for p in purchases {
        let packs = bought.entry(p.day).or_default();
        *packs = (*packs + i64::from(p.packs.max(1))).min(MAX_PACKS.into());
    }
    let marks = by_day(marks);
    let buys: Vec<(NaiveDate, i64)> = bought.into_iter().collect();
    let have = buys.len();
    let covered = buys.first().zip(buys.last()).map_or(0, |(first, last)| (last.0 - first.0).num_days());
    if have < ENOUGH_BUYS || covered < ENOUGH_DAYS {
        return Outlook::Learning { have: have as u32, need: ENOUGH_BUYS.max(have + 1) as u32 };
    }
    let emptied = |from: NaiveDate, to: NaiveDate| {
        marks.iter().find(|(day, kind)| **day > from && **day < to && **kind == MarkKind::Empty).map(|(day, _)| *day)
    };
    let (last, packs) = buys[have - 1];
    let empty = emptied(last, NaiveDate::MAX);
    let mut spans: Vec<Span> = buys
        .windows(2)
        .map(|two| {
            let ((from, packs), (next, _)) = (two[0], two[1]);
            Span { days: (emptied(from, next).unwrap_or(next) - from).num_days(), packs }
        })
        .collect();
    spans.extend(empty.map(|day| Span { days: (day - last).num_days(), packs }));
    let Some(recent) = steady(&spans[spans.len().saturating_sub(LAST_SPANS)..]) else { return Outlook::Uneven };
    let each = median(&recent);
    let run = each.days * packs / each.packs;
    let empty_day = empty.unwrap_or(later(last, run));
    let hint = empty.unwrap_or(later(last, (run - (run * 15 / 100).clamp(2, 7)).max(1)));
    let refused = marks.iter().rfind(|(day, kind)| **day > empty.unwrap_or(last) && **kind == MarkKind::Enough);
    let hint = refused.map_or(hint, |(day, _)| hint.max(later(*day, (each.days / (3 * each.packs)).max(2))));
    let days = (2 * each.days + each.packs) / (2 * each.packs);
    Outlook::Lasts { days: days.max(1) as u32, empty_day, low: today >= hint }
}

pub fn auto_list(outlook: Outlook, purchases: &[Purchase], marks: &[Mark], keep: bool, listed: bool) -> bool {
    let last = last_buy(purchases);
    let refusals =
        by_day(marks).iter().filter(|(day, kind)| Some(**day) > last && **kind == MarkKind::Enough).count();
    matches!(outlook, Outlook::Lasts { low: true, .. }) && keep && !listed && refusals < REFUSALS
}

pub fn packs_of(amount: Option<f32>, unit: Option<Unit>) -> u32 {
    match (amount, unit) {
        (Some(amount), Some(Unit::Pack)) => ((amount - 0.01).ceil() as u32).clamp(1, MAX_PACKS),
        _ => 1,
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;
    use std::time::{Duration, Instant};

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
    struct Args {
        today: String,
        kind: Option<String>,
        /// day, packs
        bought: Vec<(String, u32)>,
        /// day, kind
        #[serde(default)]
        marks: Vec<(String, String)>,
        #[serde(default = "yes")]
        keep: bool,
        #[serde(default)]
        listed: bool,
    }

    fn yes() -> bool {
        true
    }

    fn unit(name: &str) -> Unit {
        match name {
            "g" => Unit::G,
            "piece" => Unit::Piece,
            "pack" => Unit::Pack,
            other => panic!("keine Einheit: {other}"),
        }
    }

    fn bought(rows: &[(String, u32)]) -> Vec<Purchase> {
        rows.iter().map(|(d, packs)| Purchase { day: day(d), packs: *packs }).collect()
    }

    fn marks(rows: &[(String, String)]) -> Vec<Mark> {
        rows.iter()
            .map(|(d, kind)| Mark {
                day: day(d),
                kind: match kind.as_str() {
                    "empty" => MarkKind::Empty,
                    "enough" => MarkKind::Enough,
                    other => panic!("keine Marke: {other}"),
                },
            })
            .collect()
    }

    fn run(call: &str, args: Value) -> Value {
        if call == "packs_of" {
            let rows: Vec<(Option<f32>, Option<String>)> = serde_json::from_value(args["rows"].clone()).unwrap();
            return rows.iter().map(|(amount, u)| packs_of(*amount, u.as_deref().map(unit))).collect();
        }
        let a: Args = serde_json::from_value(args).unwrap();
        let (bought, marks, today) = (bought(&a.bought), marks(&a.marks), day(&a.today));
        let outlook = runs_out(&bought, &marks, today);
        match call {
            "at_home" => {
                let kind = match a.kind.as_deref() {
                    Some("food") => GroceryKind::Food,
                    Some("household") => GroceryKind::Household,
                    other => panic!("keine Art: {other:?}"),
                };
                json!(at_home(&bought, &marks, kind, today))
            }
            "runs_out" => match outlook {
                Outlook::Learning { have, need } => json!({ "learning": [have, need] }),
                Outlook::Uneven => json!("uneven"),
                Outlook::Lasts { days, empty_day, low } => json!({ "lasts": [days, empty_day.to_string(), low] }),
            },
            "auto_list" => json!(auto_list(outlook, &bought, &marks, a.keep, a.listed)),
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/purchases");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 56);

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

    fn coffee() -> Vec<Purchase> {
        ["2026-10-01", "2026-10-22", "2026-11-10", "2026-12-02"].map(|d| Purchase { day: day(d), packs: 1 }).to_vec()
    }

    fn low_from(purchases: &[Purchase], marks: &[Mark]) -> NaiveDate {
        let last = purchases.iter().map(|p| p.day).max().unwrap();
        last.iter_days().find(|d| matches!(runs_out(purchases, marks, *d), Outlook::Lasts { low: true, .. })).unwrap()
    }

    #[test]
    fn hinweis_beginnt_genau_an_einem_tag() {
        let mut purchases = coffee();
        assert_eq!(low_from(&purchases, &[]), day("2026-12-20"));
        purchases[3].packs = 3;
        // 63 Tage, höchstens sieben davor
        assert_eq!(low_from(&purchases, &[]), day("2027-01-27"));
        let enough = Mark { day: day("2027-01-31"), kind: MarkKind::Enough };
        assert_eq!(low_from(&purchases, &[enough]), day("2027-02-07"));
        assert_eq!(runs_out(&purchases, &[enough], day("2027-02-06")), Outlook::Lasts {
            days: 21,
            empty_day: day("2027-02-03"),
            low: false
        });
    }

    #[test]
    fn tagesgrenze_und_zeitumstellung() {
        let berlin = chrono_tz::Europe::Berlin;
        // Winterzeit am 25.10., Sommerzeit am 28.03., je kurz vor und ab 04:00 Ortszeit
        let ticks = |hours: [&str; 5]| -> Vec<Purchase> {
            hours.map(|at| Purchase { day: local_day(at.parse().unwrap(), berlin, clock(4 * 60)), packs: 1 }).to_vec()
        };
        let autumn = ticks([
            "2026-09-27T10:00:00Z",
            "2026-10-11T10:00:00Z",
            "2026-10-25T02:59:59Z",
            "2026-10-25T03:00:00Z",
            "2026-11-08T03:30:00Z",
        ]);
        assert_eq!(autumn[2].day, day("2026-10-24"));
        assert_eq!(autumn[3].day, day("2026-10-25"));
        assert_eq!(autumn[4].day, day("2026-11-08"));
        let spring = ticks([
            "2027-02-28T10:00:00Z",
            "2027-03-14T10:00:00Z",
            "2027-03-28T02:00:00Z",
            "2027-04-11T02:30:00Z",
            "2027-04-25T10:00:00Z",
        ]);
        assert_eq!(runs_out(&spring, &[], day("2027-04-25")), Outlook::Lasts {
            days: 14,
            empty_day: day("2027-05-09"),
            low: false
        });
    }

    #[test]
    fn unsinnige_mengen_und_tage() {
        for (amount, packs) in [
            (f32::NAN, 1),
            (f32::NEG_INFINITY, 1),
            (f32::INFINITY, MAX_PACKS),
            (1e9, MAX_PACKS),
            // viermal ein Drittel mal drei liegt in f32 knapp über vier
            (4.000_001, 4),
        ] {
            assert_eq!(packs_of(Some(amount), Some(Unit::Pack)), packs, "{amount}");
        }
        let far = [NaiveDate::MIN, day("2026-12-01"), day("2026-12-02"), NaiveDate::MAX];
        for packs in [0, 1, u32::MAX] {
            let purchases = far.map(|day| Purchase { day, packs });
            for today in far {
                runs_out(&purchases, &[], today);
                runs_out(&purchases, &far.map(|day| Mark { day, kind: MarkKind::Enough }), today);
                at_home(&purchases, &far.map(|day| Mark { day, kind: MarkKind::Empty }), GroceryKind::Food, today);
            }
        }
        // drei gleich lange Abstände bis fast ans Ende der Zeit
        let step = (NaiveDate::MAX - NaiveDate::MIN).num_days() / 3;
        let even = [0, 1, 2, 3].map(|n| Purchase { day: NaiveDate::MIN + TimeDelta::days(n * step), packs: 100 });
        assert!(matches!(runs_out(&even, &[], NaiveDate::MAX), Outlook::Lasts { empty_day: NaiveDate::MAX, .. }));
    }

    #[test]
    fn reihenfolge_ist_egal_und_viel_ist_schnell() {
        let start = day("2016-01-01");
        let mut purchases: Vec<Purchase> =
            (0..20_000).map(|n| Purchase { day: start + TimeDelta::days(n % 500 * 7), packs: 1 }).collect();
        let today = day("2025-08-01");
        let begin = Instant::now();
        let outlook = runs_out(&purchases, &[], today);
        purchases.reverse();
        assert_eq!(runs_out(&purchases, &[], today), outlook);
        assert!(matches!(outlook, Outlook::Lasts { .. }));
        assert!(begin.elapsed() < Duration::from_secs(2), "{:?}", begin.elapsed());
    }
}
