use chrono::{Days, NaiveDate};

pub const SHORT_MIN: u16 = 10;
pub const LOW_DRIVE: u8 = 2;

/// Eine Haushaltssache, `every` ist der Rhythmus in Tagen ab dem letzten Abhaken.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Chore {
    pub id: String,
    pub every: u16,
    pub minutes: Option<u16>,
    pub start: NaiveDate,
    pub done: Vec<NaiveDate>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pick {
    pub id: String,
    /// passt nach dieser noch eine, die nicht übersprungen ist?
    pub more: bool,
}

fn fits(chore: &Chore, today: NaiveDate, short: bool) -> bool {
    let from = chore.done.iter().max().map_or(chore.start, |last| *last + Days::new(chore.every.into()));
    from <= today && (!short || chore.minutes.is_some_and(|min| min <= SHORT_MIN))
}

/// Die eine Sache für „Heute“. `drive` ist der Antrieb von 1 bis 5, `off` heißt Ruhetag, Pause oder „Heute geht nichts“.
pub fn pick(chores: &[Chore], today: NaiveDate, drive: Option<u8>, off: bool, skipped: &[String]) -> Option<Pick> {
    if off || chores.iter().any(|c| c.done.contains(&today)) {
        return None;
    }
    let short = drive.is_some_and(|d| d <= LOW_DRIVE);
    let mut fitting: Vec<&str> = chores.iter().filter(|c| fits(c, today, short)).map(|c| c.id.as_str()).collect();
    if fitting.is_empty() {
        return None;
    }
    fitting.sort_unstable();
    // täglich eins weiter statt nach Wartezeit, sonst stünde die unangenehmste Sache jeden Tag da
    let turn = (today - NaiveDate::from_ymd_opt(2026, 1, 1).unwrap()).num_days().rem_euclid(fitting.len() as i64);
    fitting.rotate_left(turn as usize);
    let mut left = fitting.into_iter().filter(|id| !skipped.iter().any(|s| s == id));
    let id = left.next()?.to_string();
    Some(Pick { id, more: left.next().is_some() })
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
        input: CaseInput,
        expect: Option<CasePick>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseInput {
        today: String,
        drive: Option<u8>,
        #[serde(default)]
        off: bool,
        #[serde(default)]
        skipped: Vec<String>,
        chores: Vec<CaseChore>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseChore {
        id: String,
        every: u16,
        minutes: Option<u16>,
        start: String,
        done: Vec<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CasePick {
        id: String,
        more: bool,
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/household");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 14);

        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, input, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let chores: Vec<Chore> = input
                .chores
                .iter()
                .map(|c| Chore {
                    id: c.id.clone(),
                    every: c.every,
                    minutes: c.minutes,
                    start: day(&c.start),
                    done: c.done.iter().map(|d| day(d)).collect(),
                })
                .collect();
            let got = pick(&chores, day(&input.today), input.drive, input.off, &input.skipped);
            assert_eq!(got, expect.map(|p| Pick { id: p.id, more: p.more }), "{name} ({fall})");
        }
    }

    #[test]
    fn wechselt_taeglich_und_laesst_keine_aus() {
        let chores: Vec<Chore> = ["a", "b", "c"]
            .map(|id| Chore { id: id.into(), every: 7, minutes: None, start: day("2026-12-01"), done: vec![] })
            .to_vec();
        // auch über den Jahreswechsel
        let ids: Vec<String> = day("2026-12-30")
            .iter_days()
            .take(6)
            .map(|d| pick(&chores, d, None, false, &[]).unwrap().id)
            .collect();
        assert_eq!(ids, ["a", "b", "c", "a", "b", "c"]);
    }
}
