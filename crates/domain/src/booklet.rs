use std::collections::HashSet;

use chrono::{Datelike, Months, NaiveDate};

const MOST: usize = 12;
const READY_DAYS: u32 = 7;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Part {
    Photos,
    Cooked,
    Out,
    Done,
    Outside,
    Watched,
    Learned,
}

const PARTS: [(Part, &str); 7] = [
    (Part::Photos, "photos"),
    (Part::Cooked, "cooked"),
    (Part::Out, "out"),
    (Part::Done, "done"),
    (Part::Outside, "outside"),
    (Part::Watched, "watched"),
    (Part::Learned, "learned"),
];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Find {
    pub part: Part,
    pub day: NaiveDate,
    pub id: String,
    pub title: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub id: String,
    pub title: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Page {
    pub part: Part,
    pub entries: Vec<Entry>,
}

fn title_key(title: &str) -> String {
    title.trim().to_lowercase()
}

fn never_shown(find: &Find) -> bool {
    let title = title_key(&find.title);
    find.part == Part::Done
        && (title == "arzttermin machen" || title.starts_with("fragen für ") && title.ends_with(" aufschreiben"))
}

fn page(part: Part, name: &str, finds: &[&Find], skipped: &[String]) -> Page {
    let each = matches!(part, Part::Photos | Part::Outside);
    let key = |find: &Find| if each { find.id.clone() } else { title_key(&find.title) };
    let own = || finds.iter().filter(|f| f.part == part);
    let mut known: HashSet<String> =
        own().filter(|f| skipped.contains(&format!("{name}:{}", f.id))).map(|f| key(f)).collect();
    let mut entries: Vec<Entry> =
        own().filter(|f| known.insert(key(f))).map(|f| Entry { id: f.id.clone(), title: f.title.clone() }).collect();
    if !each && entries.len() > MOST {
        entries = (0..MOST).map(|i| entries[i * entries.len() / MOST].clone()).collect();
    }
    Page { part, entries }
}

pub fn booklet(finds: &[Find], skipped: &[String], month: NaiveDate) -> Vec<Page> {
    let in_month = |day: NaiveDate| (day.year(), day.month()) == (month.year(), month.month());
    let mut kept: Vec<&Find> = finds.iter().filter(|f| in_month(f.day) && !never_shown(f)).collect();
    kept.sort_by_key(|f| (f.day, &f.id));
    let pages = PARTS.iter().map(|(part, name)| page(*part, name, &kept, skipped));
    pages.filter(|p| !p.entries.is_empty()).collect()
}

pub fn due(today: NaiveDate, previous: &[Page]) -> Option<NaiveDate> {
    if today.day() > READY_DAYS || previous.is_empty() {
        return None;
    }
    today.with_day(1)?.checked_sub_months(Months::new(1))
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use chrono::{TimeZone, Utc};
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
    struct BookletArgs {
        month: String,
        /// part, day, id, title
        finds: Vec<(String, String, String, String)>,
        #[serde(default)]
        skipped: Vec<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct DueArgs {
        today: String,
        /// part, dann je Eintrag id und title
        previous: Vec<(String, Vec<(String, String)>)>,
    }

    fn part(name: &str) -> Part {
        PARTS.iter().find(|(_, n)| *n == name).unwrap_or_else(|| panic!("kein Teil: {name}")).0
    }

    fn shown(page: &Page) -> Value {
        let (_, name) = PARTS.iter().find(|(p, _)| *p == page.part).unwrap();
        json!([name, page.entries.iter().map(|e| json!([e.id, e.title])).collect::<Vec<_>>()])
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "booklet" => {
                let a: BookletArgs = serde_json::from_value(args).unwrap();
                let finds: Vec<Find> = a
                    .finds
                    .into_iter()
                    .map(|(name, d, id, title)| Find { part: part(&name), day: day(&d), id, title })
                    .collect();
                booklet(&finds, &a.skipped, day(&a.month)).iter().map(shown).collect()
            }
            "due" => {
                let a: DueArgs = serde_json::from_value(args).unwrap();
                let previous: Vec<Page> = a
                    .previous
                    .into_iter()
                    .map(|(name, entries)| Page {
                        part: part(&name),
                        entries: entries.into_iter().map(|(id, title)| Entry { id, title }).collect(),
                    })
                    .collect();
                json!(due(day(&a.today), &previous).map(|d| d.to_string()))
            }
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/booklet");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 32);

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
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn haken_nach_mitternacht_zaehlt_zum_alten_monat() {
        // 01.12. um 02:00 in Berlin ist 01:00 UTC und noch der App-Tag 30.11.
        let at = Utc.with_ymd_and_hms(2026, 12, 1, 1, 0, 0).unwrap();
        let app_day = local_day(at, chrono_tz::Europe::Berlin, clock(4 * 60));
        let haken = Find { part: Part::Done, day: app_day, id: "c1".into(), title: "Wäsche".into() };
        assert_eq!(booklet(std::slice::from_ref(&haken), &[], day("2026-11-01")).len(), 1);
        assert_eq!(booklet(&[haken], &[], day("2026-12-01")), []);
    }
}
