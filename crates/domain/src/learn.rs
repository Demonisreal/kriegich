use chrono::NaiveDate;

use crate::household::LOW_DRIVE;

const LAST_FEW: usize = 2;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Morsel {
    pub id: String,
    pub position: u32,
    pub read: Option<NaiveDate>,
    pub flagged: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Portion {
    Full,
    Short,
}

fn first(morsels: &[Morsel], read: Option<NaiveDate>) -> Option<String> {
    let kept = morsels.iter().filter(|m| !m.flagged && m.read == read);
    kept.min_by_key(|m| (m.position, &m.id)).map(|m| m.id.clone())
}

pub fn todays(morsels: &[Morsel], drive: Option<u8>, quiet: bool, today: NaiveDate) -> Option<(String, Portion)> {
    if let Some(id) = first(morsels, Some(today)) {
        return Some((id, Portion::Full));
    }
    if quiet {
        return None;
    }
    let portion = if drive.is_some_and(|d| d <= LOW_DRIVE) { Portion::Short } else { Portion::Full };
    first(morsels, None).map(|id| (id, portion))
}

pub fn wants_more(morsels: &[Morsel]) -> bool {
    morsels.iter().filter(|m| !m.flagged && m.read.is_none()).count() <= LAST_FEW
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;

    use super::*;
    use crate::motivation::tests::day;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        today: String,
        drive: Option<u8>,
        quiet: bool,
        /// id, position, read, flagged
        morsels: Vec<(String, u32, Option<String>, bool)>,
        expect: Expect,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Expect {
        todays: Option<(String, String)>,
        wants_more: bool,
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/learn");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 21);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let morsels: Vec<Morsel> = case
                .morsels
                .into_iter()
                .map(|(id, position, read, flagged)| Morsel { id, position, read: read.as_deref().map(day), flagged })
                .collect();
            let want = case.expect.todays.map(|(id, portion)| match portion.as_str() {
                "full" => (id, Portion::Full),
                "short" => (id, Portion::Short),
                _ => panic!("{name}: keine Länge: {portion}"),
            });
            let got = (todays(&morsels, case.drive, case.quiet, day(&case.today)), wants_more(&morsels));
            if got != (want, case.expect.wants_more) {
                fails.push(format!("{name} ({}): ist {got:?}", case.fall));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }
}
