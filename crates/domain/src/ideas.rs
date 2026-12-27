use std::cmp::Reverse;

use chrono::NaiveDate;

const DONE_DAYS: i64 = 3;
const SEEN_DAYS: i64 = 365;
const LONGEST_WAIT: i64 = 60;
const NEVER_DONE: i64 = 45;
const GLAD: u8 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IdeaKind {
    Watch,
    Play,
    Place,
    People,
    Hobby,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum With {
    Alone,
    Company,
    Any,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Idea {
    pub id: String,
    pub kind: IdeaKind,
    pub energy: u8,
    pub span: u8,
    pub cost: u8,
    pub dry: bool,
    pub company: bool,
    pub again: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IdeaDone {
    pub idea_id: String,
    pub day: NaiveDate,
    pub liked: Option<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ask {
    pub energy: u8,
    pub span: u8,
    pub cost: u8,
    pub with: With,
    pub rain: Option<bool>,
}

pub fn energy(today: Option<u8>, yesterday: Option<u8>) -> u8 {
    match today.or(yesterday) {
        Some(..=2) => 1,
        None | Some(3) => 2,
        Some(_) => 3,
    }
}

fn suits(idea: &Idea, ask: &Ask) -> bool {
    let company = match ask.with {
        With::Alone => !idea.company,
        With::Company => idea.company,
        With::Any => true,
    };
    let affordable = idea.energy <= ask.energy && idea.span <= ask.span && idea.cost <= ask.cost;
    affordable && company && !(idea.dry && ask.rain == Some(true))
}

fn points(idea: &Idea, log: &[IdeaDone], today: NaiveDate) -> Option<i64> {
    let mut past: Vec<(NaiveDate, Option<u8>)> =
        log.iter().filter(|d| d.idea_id == idea.id).map(|d| (d.day, d.liked)).collect();
    past.sort_unstable_by_key(|d| Reverse(*d));
    let Some((last_day, _)) = past.first() else {
        return Some(NEVER_DONE);
    };
    let wait = (today - *last_day).num_days();
    let rated: Vec<u8> = past.iter().filter_map(|(_, liked)| *liked).take(3).collect();
    let seen = idea.kind == IdeaKind::Watch && !idea.again;
    if wait <= DONE_DAYS || seen && (wait < SEEN_DAYS || rated.first() != Some(&GLAD)) {
        return None;
    }
    let (ratings, liked) = (rated.len() as i64, rated.iter().map(|l| i64::from(*l)).sum::<i64>());
    let tenths = match 2 * liked {
        _ if ratings < 2 => 10,
        twice if twice >= 5 * ratings => 13,
        twice if twice < 3 * ratings => 4,
        _ => 10,
    };
    Some((wait.min(LONGEST_WAIT) * tenths + 5) / 10)
}

pub fn pick(ideas: &[Idea], log: &[IdeaDone], ask: &Ask, today: NaiveDate) -> Vec<String> {
    let mut ranked: Vec<(Reverse<i64>, &String)> = ideas
        .iter()
        .filter(|i| suits(i, ask))
        .filter_map(|i| Some((Reverse(points(i, log, today)?), &i.id)))
        .collect();
    ranked.sort_unstable();
    ranked.into_iter().map(|(_, id)| id.clone()).collect()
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
        Pick(PickArgs),
        Energy(DriveArgs),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PickArgs {
        today: String,
        #[serde(default)]
        ask: CaseAsk,
        ideas: Vec<CaseIdea>,
        #[serde(default)]
        log: Vec<CaseDone>,
    }

    #[derive(Deserialize)]
    #[serde(default, deny_unknown_fields)]
    struct CaseAsk {
        energy: u8,
        span: u8,
        cost: u8,
        with: String,
        rain: Option<bool>,
    }

    #[derive(Deserialize)]
    #[serde(default, deny_unknown_fields)]
    struct CaseIdea {
        id: String,
        kind: String,
        energy: u8,
        span: u8,
        cost: u8,
        dry: bool,
        company: bool,
        again: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseDone {
        idea: String,
        day: String,
        liked: Option<u8>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct DriveArgs {
        today: Option<u8>,
        yesterday: Option<u8>,
    }

    impl Default for CaseAsk {
        fn default() -> Self {
            CaseAsk { energy: 3, span: 2, cost: 2, with: "any".into(), rain: None }
        }
    }

    impl Default for CaseIdea {
        fn default() -> Self {
            CaseIdea {
                id: String::new(),
                kind: "hobby".into(),
                energy: 1,
                span: 0,
                cost: 0,
                dry: false,
                company: false,
                again: true,
            }
        }
    }

    impl CaseIdea {
        fn to_idea(&self) -> Idea {
            Idea {
                id: self.id.clone(),
                kind: match self.kind.as_str() {
                    "watch" => IdeaKind::Watch,
                    "play" => IdeaKind::Play,
                    "place" => IdeaKind::Place,
                    "people" => IdeaKind::People,
                    "hobby" => IdeaKind::Hobby,
                    other => panic!("keine Art: {other}"),
                },
                energy: self.energy,
                span: self.span,
                cost: self.cost,
                dry: self.dry,
                company: self.company,
                again: self.again,
            }
        }
    }

    impl CaseAsk {
        fn to_ask(&self) -> Ask {
            Ask {
                energy: self.energy,
                span: self.span,
                cost: self.cost,
                with: match self.with.as_str() {
                    "alone" => With::Alone,
                    "company" => With::Company,
                    "any" => With::Any,
                    other => panic!("mit wem: {other}"),
                },
                rain: self.rain,
            }
        }
    }

    fn done(idea_id: &str, on: &str, liked: Option<u8>) -> IdeaDone {
        IdeaDone { idea_id: idea_id.into(), day: day(on), liked }
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Pick(a) => {
                let ideas: Vec<Idea> = a.ideas.iter().map(CaseIdea::to_idea).collect();
                let log: Vec<IdeaDone> = a.log.iter().map(|d| done(&d.idea, &d.day, d.liked)).collect();
                json!(pick(&ideas, &log, &a.ask.to_ask(), day(&a.today)))
            }
            Call::Energy(a) => energy(a.today, a.yesterday).into(),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/ideas");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 40);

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

    fn hobby(id: &str) -> Idea {
        CaseIdea { id: id.into(), ..CaseIdea::default() }.to_idea()
    }

    #[test]
    fn reihenfolge_der_eingabe_ist_egal() {
        let mut ideas = ["c", "a", "d", "b"].map(hobby);
        let mut log = [
            done("a", "2026-11-02", Some(3)),
            done("a", "2026-11-02", Some(1)),
            done("a", "2026-10-01", Some(3)),
            done("a", "2026-09-01", Some(3)),
            done("b", "2026-11-02", None),
        ];
        let ask = CaseAsk::default().to_ask();
        let first = pick(&ideas, &log, &ask, day("2026-12-22"));
        assert_eq!(first, ["a", "b", "c", "d"]);
        ideas.reverse();
        log.reverse();
        assert_eq!(pick(&ideas, &log, &ask, day("2026-12-22")), first);
    }

    #[test]
    fn unsinnige_werte_ohne_absturz() {
        let ask = CaseAsk::default().to_ask();
        let log = [done("a", "2026-12-01", Some(255)), done("a", "2026-12-02", Some(0))];
        for today in [NaiveDate::MIN, day("2026-12-22"), NaiveDate::MAX] {
            pick(&[hobby("a")], &log, &ask, today);
        }
        let wild = Idea { energy: 255, span: 255, cost: 255, ..hobby("a") };
        assert!(pick(&[wild], &[], &ask, day("2026-12-22")).is_empty());
    }
}
