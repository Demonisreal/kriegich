use chrono::{Days, NaiveDate};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Part {
    Shower,
    Teeth,
    Skin,
    Hair,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Length {
    Long,
    Short,
    TwoMin,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BathStep {
    pub id: String,
    pub part: Part,
    pub secs: u32,
    pub long: bool,
    pub short: bool,
    pub two: bool,
    pub position: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Care {
    Ask(NaiveDate),
    Unknown,
    Later(NaiveDate),
    Due,
    Booked(NaiveDate),
}

fn chosen<'a>(steps: &'a [BathStep], length: Length, parts: &[Part]) -> Vec<&'a BathStep> {
    let mut left: Vec<_> = steps
        .iter()
        .filter(|s| match length {
            Length::Long => s.long,
            Length::Short => s.short,
            Length::TwoMin => s.two,
        })
        .filter(|s| parts.contains(&s.part))
        .collect();
    left.sort_by_key(|s| s.position);
    left
}

pub fn round(steps: &[BathStep], length: Length, parts: &[Part]) -> Vec<String> {
    chosen(steps, length, parts).into_iter().map(|s| s.id.clone()).collect()
}

pub fn minutes(steps: &[BathStep], length: Length, parts: &[Part]) -> u32 {
    let left = chosen(steps, length, parts);
    if left.is_empty() {
        return 0;
    }
    let secs: u32 = left.iter().map(|s| s.secs).sum();
    ((secs + 30) / 60).max(1)
}

pub fn care(
    last: Option<NaiveDate>,
    every_weeks: u8,
    past: Option<NaiveDate>,
    asked: Option<NaiveDate>,
    booked: Option<NaiveDate>,
    today: NaiveDate,
) -> Care {
    if let Some(visit) = past.filter(|_| past > last && past > asked) {
        return Care::Ask(visit);
    }
    if let Some(on) = booked {
        return Care::Booked(on);
    }
    let Some(last) = last else { return Care::Unknown };
    let again = last + Days::new(7 * u64::from(every_weeks));
    if today < again { Care::Later(again) } else { Care::Due }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::{Path, PathBuf};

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
        Round(StepArgs),
        Minutes(StepArgs),
        Care(CareArgs),
    }

    /// ohne `steps` gilt die Tabelle ab Werk
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct StepArgs {
        steps: Option<Vec<CaseStep>>,
        length: String,
        parts: Vec<String>,
    }

    /// (id, Teil, Sekunden, Fassungen)
    #[derive(Deserialize)]
    struct CaseStep(String, String, u32, Vec<String>);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CareArgs {
        last: Option<String>,
        weeks: u8,
        past: Option<String>,
        asked: Option<String>,
        booked: Option<String>,
        today: String,
    }

    fn part(name: &str) -> Part {
        match name {
            "shower" => Part::Shower,
            "teeth" => Part::Teeth,
            "skin" => Part::Skin,
            "hair" => Part::Hair,
            other => panic!("unbekannter Teil: {other}"),
        }
    }

    fn length(name: &str) -> Length {
        match name {
            "long" => Length::Long,
            "short" => Length::Short,
            "two" => Length::TwoMin,
            other => panic!("unbekannte Fassung: {other}"),
        }
    }

    fn dir() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/bath")
    }

    fn to_steps(rows: Vec<CaseStep>) -> Vec<BathStep> {
        let numbered = rows.into_iter().zip(0..);
        numbered
            .map(|(CaseStep(id, of, secs, lengths), position)| {
                let has = |name: &str| lengths.iter().any(|l| l == name);
                let (long, short, two) = (has("long"), has("short"), has("two"));
                BathStep { id, part: part(&of), secs, long, short, two, position }
            })
            .collect()
    }

    fn factory() -> Vec<BathStep> {
        to_steps(serde_json::from_str(&fs::read_to_string(dir().join("ab_werk.json")).unwrap()).unwrap())
    }

    impl StepArgs {
        fn call<T>(self, rule: fn(&[BathStep], Length, &[Part]) -> T) -> T {
            let parts: Vec<Part> = self.parts.iter().map(|p| part(p)).collect();
            rule(&self.steps.map_or_else(factory, to_steps), length(&self.length), &parts)
        }
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Round(a) => json!(a.call(round)),
            Call::Minutes(a) => json!(a.call(minutes)),
            Call::Care(a) => {
                let on = |d: &Option<String>| d.as_deref().map(day);
                match care(on(&a.last), a.weeks, on(&a.past), on(&a.asked), on(&a.booked), day(&a.today)) {
                    Care::Ask(visit) => json!({ "ask": visit.to_string() }),
                    Care::Unknown => json!("unknown"),
                    Care::Later(from) => json!({ "later": from.to_string() }),
                    Care::Due => json!("due"),
                    Care::Booked(on) => json!({ "booked": on.to_string() }),
                }
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let mut paths: Vec<_> = fs::read_dir(dir()).unwrap().map(|e| e.unwrap().path()).collect();
        paths.retain(|p| !p.ends_with("ab_werk.json"));
        paths.sort();
        assert_eq!(paths.len(), 27);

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
        assert!(fails.is_empty(), "{} von {}\n{}", fails.len(), paths.len(), fails.join("\n"));
    }

    #[test]
    fn position_schlaegt_reihenfolge_der_liste() {
        let mut steps = factory();
        let all = [Part::Hair, Part::Skin, Part::Teeth, Part::Shower];
        let sorted = round(&steps, Length::Long, &all);
        assert_eq!(sorted.len(), 12);
        steps.reverse();
        assert_eq!(round(&steps, Length::Long, &all), sorted);
    }
}
