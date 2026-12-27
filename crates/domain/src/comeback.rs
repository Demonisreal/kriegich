use chrono::{NaiveDate, TimeDelta};

const EMPTY_DAYS: TimeDelta = TimeDelta::days(7);

/// Ob „Heute“ nach einer Pause einen leichten Anfang anbietet. `answered` ist der App-Tag der letzten Antwort darauf.
pub fn comeback(today: NaiveDate, traces: &[NaiveDate], answered: Option<NaiveDate>) -> bool {
    if answered.is_some_and(|d| d >= today) {
        return false;
    }
    let last = traces.iter().copied().chain(answered).filter(|d| *d < today).max();
    last.is_some_and(|d| today - d > EMPTY_DAYS)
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
        traces: Vec<String>,
        answered: Option<String>,
        expect: bool,
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/comeback");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 18);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let traces: Vec<NaiveDate> = case.traces.iter().map(|d| day(d)).collect();
            let got = comeback(day(&case.today), &traces, case.answered.as_deref().map(day));
            if got != case.expect {
                fails.push(format!("{name} ({}): ist {got}", case.fall));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }
}
