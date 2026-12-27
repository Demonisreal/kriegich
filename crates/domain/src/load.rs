use chrono::NaiveDate;

use crate::busy::FULL_DAY_MIN;
use crate::household::LOW_DRIVE;

pub(crate) const HALF_DAY_MIN: u32 = 2 * 60;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Load {
    Little,
    Some,
    Much,
}

pub fn load_from(drive: Option<u8>) -> Load {
    match drive {
        Some(..=LOW_DRIVE) => Load::Little,
        None | Some(3) => Load::Some,
        Some(_) => Load::Much,
    }
}

pub fn room(load: Load, busy_min: u32, off: bool) -> u16 {
    if off || busy_min >= FULL_DAY_MIN {
        return 0;
    }
    let minutes = match load {
        Load::Little => 10,
        Load::Some => 20,
        Load::Much => 40,
    };
    if busy_min >= HALF_DAY_MIN { minutes / 2 } else { minutes }
}

pub fn spread(len: usize, n: usize) -> Vec<usize> {
    let n = n.min(len);
    (0..n).map(|i| i * len / n).collect()
}

pub(crate) fn busy_on(busy: &[(NaiveDate, u32)], day: NaiveDate) -> u32 {
    busy.iter().find(|(d, _)| *d == day).map_or(0, |(_, min)| *min)
}

#[cfg(test)]
pub(crate) mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case", deny_unknown_fields)]
    enum Call {
        LoadFrom { drive: Option<u8> },
        Room { load: CaseLoad, busy_min: u32, off: bool },
        Spread { len: usize, n: usize },
    }

    #[derive(Deserialize, Clone, Copy)]
    #[serde(rename_all = "snake_case")]
    pub(crate) enum CaseLoad {
        Little,
        Some,
        Much,
    }

    impl From<CaseLoad> for Load {
        fn from(load: CaseLoad) -> Load {
            match load {
                CaseLoad::Little => Load::Little,
                CaseLoad::Some => Load::Some,
                CaseLoad::Much => Load::Much,
            }
        }
    }

    fn run(call: Call) -> Value {
        match call {
            Call::LoadFrom { drive } => format!("{:?}", load_from(drive)).to_lowercase().into(),
            Call::Room { load, busy_min, off } => room(load.into(), busy_min, off).into(),
            Call::Spread { len, n } => json!(spread(len, n)),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/load");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 26);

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
    fn plaetze_steigen_und_bleiben_in_der_woche() {
        for (len, n) in (0..=7).flat_map(|len| (0..=9).map(move |n| (len, n))) {
            let days = spread(len, n);
            assert_eq!(days.len(), n.min(len));
            assert!(days.windows(2).all(|d| d[0] < d[1]) && days.iter().all(|d| *d < len), "{n} auf {len}: {days:?}");
        }
    }
}
