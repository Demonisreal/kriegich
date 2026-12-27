use std::ops::RangeInclusive;

use chrono::NaiveDate;

const FREEZE_DAYS: RangeInclusive<i64> = 2..=3;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StashKind {
    Food,
    Thing,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Place {
    Freezer,
    Pantry,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StashItem {
    pub id: String,
    pub kind: StashKind,
    pub place: Place,
    pub left: u16,
    pub since: NaiveDate,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ready {
    pub id: String,
    pub place: Place,
}

pub fn ready_food(items: &[StashItem]) -> Option<Ready> {
    items
        .iter()
        .filter(|s| s.kind == StashKind::Food && s.place != Place::Other && s.left > 0)
        .min_by_key(|s| (s.since, &s.id))
        .map(|s| Ready { id: s.id.clone(), place: s.place })
}

pub fn freeze_hint(cooked: NaiveDate, left: f32, planned: u32, today: NaiveDate) -> bool {
    left - planned as f32 >= 1.0 && FREEZE_DAYS.contains(&(today - cooked).num_days())
}

#[cfg(test)]
pub(crate) mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

    /// id, kind, place, left, since
    pub(crate) type StashRow = (String, String, String, u16, String);

    const PLACES: [(&str, Place); 3] =
        [("freezer", Place::Freezer), ("pantry", Place::Pantry), ("other", Place::Other)];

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
        ReadyFood { items: Vec<StashRow> },
        FreezeHint {
            cooked: String,
            left: f32,
            #[serde(default)]
            planned: u32,
            days: Vec<String>,
        },
    }

    pub(crate) fn stash(rows: &[StashRow]) -> Vec<StashItem> {
        rows.iter()
            .map(|(id, kind, place, left, since)| StashItem {
                id: id.clone(),
                kind: match kind.as_str() {
                    "food" => StashKind::Food,
                    "thing" => StashKind::Thing,
                    other => panic!("unbekannte Art {other}"),
                },
                place: PLACES.iter().find(|(name, _)| name == place).unwrap_or_else(|| panic!("kein Ort: {place}")).1,
                left: *left,
                since: day(since),
            })
            .collect()
    }

    pub(crate) fn ready_json(ready: &Ready) -> Value {
        let place = PLACES.iter().find(|(_, p)| *p == ready.place).unwrap().0;
        json!([ready.id, place])
    }

    fn run(call: Call) -> Value {
        match call {
            Call::ReadyFood { items } => ready_food(&stash(&items)).as_ref().map(ready_json).into(),
            Call::FreezeHint { cooked, left, planned, days } => {
                days.iter().map(|today| freeze_hint(day(&cooked), left, planned, day(today))).collect()
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/stash");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 20);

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
}
