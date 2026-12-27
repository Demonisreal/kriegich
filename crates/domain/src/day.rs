use chrono::NaiveDate;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Activity {
    pub id: String,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OneThing {
    pub id: String,
    /// ob „Etwas anderes“ eine andere zeigen kann
    pub more: bool,
}

/// Die Aufgabe für „Nur eine Sache“, `open` in der Reihenfolge der Liste.
pub fn one_thing(open: &[String], skipped: &[String]) -> Option<OneThing> {
    // ist nach dem Abhaken nur Übersprungenes übrig, geht es von vorn los
    let id = open.iter().find(|id| !skipped.contains(id)).or(open.first())?;
    Some(OneThing { id: id.clone(), more: open.len() > 1 })
}

/// Was nach „Etwas anderes“ als übersprungen gilt, ersetzt die alte Liste ganz.
pub fn one_thing_skip(open: &[String], skipped: &[String], current: &str) -> Vec<String> {
    if open.iter().all(|id| id == current || skipped.contains(id)) {
        return vec![current.to_string()];
    }
    skipped.iter().map(String::as_str).filter(|id| *id != current).chain([current]).map(String::from).collect()
}

/// Name der Idee für einen leeren Tag, `own` sind Mikas eigene Aktivitäten ohne gelöschte.
pub fn idea<'a>(own: &'a [Activity], ideas: &'a [String], day: NaiveDate) -> Option<&'a str> {
    let since = (day - NaiveDate::from_ymd_opt(2026, 1, 1).unwrap()).num_days();
    let turn = |count: usize| since.checked_rem_euclid(count as i64).map(|i| i as usize);
    let mut mine: Vec<&Activity> = own.iter().collect();
    mine.sort_by_key(|a| &a.id);
    match turn(mine.len()) {
        Some(i) => Some(&mine[i].name),
        None => ideas.get(turn(ideas.len())?).map(String::as_str),
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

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
        OneThing(OpenArgs),
        OneThingSkip(SkipArgs),
        Idea(IdeaArgs),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct OpenArgs {
        open: Vec<String>,
        skipped: Vec<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct SkipArgs {
        open: Vec<String>,
        skipped: Vec<String>,
        current: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct IdeaArgs {
        own: Vec<(String, String)>,
        ideas: Vec<String>,
        day: String,
    }

    fn run(call: Call) -> Value {
        match call {
            Call::OneThing(a) => one_thing(&a.open, &a.skipped).map(|t| json!({ "id": t.id, "more": t.more })).into(),
            Call::OneThingSkip(a) => {
                let skipped = one_thing_skip(&a.open, &a.skipped, &a.current);
                let shown = one_thing(&a.open, &skipped).map(|t| t.id);
                json!({ "skipped": skipped, "shown": shown })
            }
            Call::Idea(a) => {
                let own: Vec<Activity> = a.own.into_iter().map(|(id, name)| Activity { id, name }).collect();
                idea(&own, &a.ideas, day(&a.day)).into()
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/day");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 22);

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

    #[test]
    fn etwas_anderes_kommt_an_jeder_vorbei() {
        let open = ["A", "B", "C"].map(String::from);
        let mut skipped = Vec::new();
        let mut seen = Vec::new();
        for _ in 0..7 {
            let now = one_thing(&open, &skipped).unwrap().id;
            skipped = one_thing_skip(&open, &skipped, &now);
            seen.push(now);
        }
        // die letzte einer Runde fehlt in der nächsten, so kommt nie zweimal dieselbe
        assert_eq!(seen, ["A", "B", "C", "A", "B", "A", "C"]);
    }
}
