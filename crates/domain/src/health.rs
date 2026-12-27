use std::cmp::Reverse;

use chrono::{Days, Months, NaiveDate};

const AHEAD: Days = Days::new(28);
const BEFORE: Days = Days::new(90);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Checkup {
    pub id: String,
    pub last: Option<NaiveDate>,
    pub months: Option<u16>,
    pub next: Option<NaiveDate>,
    pub quiet_until: Option<NaiveDate>,
}

pub fn due_on(c: &Checkup) -> Option<NaiveDate> {
    c.next.or_else(|| Some(c.last? + Months::new(c.months?.into())))
}

pub fn next_checkup(all: &[Checkup], today: NaiveDate) -> Option<String> {
    all.iter()
        .filter(|c| c.quiet_until.is_none_or(|until| until <= today))
        .filter_map(|c| Some((due_on(c)?, &c.id)))
        .filter(|(due, _)| *due <= today + AHEAD)
        .min()
        .map(|(_, id)| id.clone())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Sign {
    Below,
    Above,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Reading {
    Number { sign: Option<Sign>, value: f64 },
    /// `1.200`: 1200 oder 1,2
    Unclear(f64, f64),
    Text,
}

fn digits(text: &str) -> bool {
    !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit())
}

fn grouped(text: &str) -> bool {
    let mut groups = text.split('.');
    let first = groups.next().unwrap_or_default();
    digits(first) && first.len() <= 3 && first != "0" && groups.all(|g| digits(g) && g.len() == 3)
}

pub fn reading(raw: &str) -> Reading {
    let raw = raw.trim();
    let (sign, amount) = match (raw.strip_prefix('<'), raw.strip_prefix('>')) {
        (Some(rest), _) => (Some(Sign::Below), rest.trim_start()),
        (_, Some(rest)) => (Some(Sign::Above), rest.trim_start()),
        _ => (None, raw),
    };
    let (whole, part) = match amount.split_once(',') {
        Some((whole, part)) if digits(part) && (digits(whole) || grouped(whole)) => (whole.replace('.', ""), part),
        Some(_) => return Reading::Text,
        None => match amount.split_once('.') {
            Some((whole, part)) if digits(whole) && digits(part) => {
                if part.len() == 3 && whole != "0" {
                    return match (format!("{whole}{part}").parse(), amount.parse()) {
                        (Ok(joined), Ok(parted)) => Reading::Unclear(joined, parted),
                        _ => Reading::Text,
                    };
                }
                (whole.to_owned(), part)
            }
            _ if digits(amount) || grouped(amount) => (amount.replace('.', ""), "0"),
            _ => return Reading::Text,
        },
    };
    format!("{whole}.{part}").parse().map_or(Reading::Text, |value| Reading::Number { sign, value })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Mark {
    Value(String),
    MedChange(String),
}

/// Neueste zuerst, am selben Tag der Wert vor der Änderung.
pub fn timeline(values: &[(NaiveDate, String)], changes: &[(NaiveDate, String)]) -> Vec<(NaiveDate, Mark)> {
    let days = || values.iter().map(|(day, _)| *day);
    let (Some(first), Some(last)) = (days().min(), days().max()) else {
        return Vec::new();
    };
    let since = first.checked_sub_days(BEFORE).unwrap_or(first);
    let beside = changes.iter().filter(|(day, _)| (since..=last).contains(day));
    let mut marks: Vec<_> = values.iter().map(|(day, text)| (*day, Mark::Value(text.clone()))).collect();
    marks.extend(beside.map(|(day, text)| (*day, Mark::MedChange(text.clone()))));
    marks.sort_by_key(|(day, _)| Reverse(*day));
    marks
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

    /// id, last, months, next, quiet_until
    type CheckupRow = (String, Option<String>, Option<u16>, Option<String>, Option<String>);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        DueOn { checkup: CheckupRow },
        NextCheckup { all: Vec<CheckupRow>, days: Vec<String> },
        Reading { raws: Vec<String> },
        Timeline { values: Vec<(String, String)>, changes: Vec<(String, String)> },
    }

    fn checkup((id, last, months, next, quiet_until): &CheckupRow) -> Checkup {
        let on = |text: &Option<String>| text.as_deref().map(day);
        Checkup { id: id.clone(), last: on(last), months: *months, next: on(next), quiet_until: on(quiet_until) }
    }

    fn read(raw: &str) -> Value {
        match reading(raw) {
            Reading::Number { sign: None, value } => json!(value),
            Reading::Number { sign: Some(Sign::Below), value } => json!(["below", value]),
            Reading::Number { sign: Some(Sign::Above), value } => json!(["above", value]),
            Reading::Unclear(whole, parted) => json!({ "unclear": [whole, parted] }),
            Reading::Text => json!("text"),
        }
    }

    fn run(call: Call) -> Value {
        match call {
            Call::DueOn { checkup: row } => due_on(&checkup(&row)).map(|d| d.to_string()).into(),
            Call::NextCheckup { all, days } => {
                let all: Vec<Checkup> = all.iter().map(checkup).collect();
                days.iter().map(|today| next_checkup(&all, day(today))).collect()
            }
            Call::Reading { raws } => raws.iter().map(|raw| read(raw)).collect(),
            Call::Timeline { values, changes } => {
                let dated = |rows: Vec<(String, String)>| -> Vec<_> {
                    rows.into_iter().map(|(on, text)| (day(&on), text)).collect()
                };
                timeline(&dated(values), &dated(changes))
                    .into_iter()
                    .map(|(on, mark)| match mark {
                        Mark::Value(text) => json!([on.to_string(), "value", text]),
                        Mark::MedChange(text) => json!([on.to_string(), "change", text]),
                    })
                    .collect()
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/health");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 44);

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

    /// Absicht: Was ein Wert bedeutet, sagt die Praxis, nie die App.
    #[test]
    fn kein_vergleich_mit_dem_bereich() {
        let rules = include_str!("health.rs").split("#[cfg(test)]").next().unwrap().to_lowercase();
        for word in ["ref_low", "ref_high", "bereich", "range", "normal", "limit"] {
            assert!(!rules.contains(word), "{word}");
        }
        let known: Vec<_> = rules.split("pub fn ").skip(1).map(|f| f.split('(').next().unwrap()).collect();
        assert_eq!(known, ["due_on", "next_checkup", "reading", "timeline"]);
    }
}
