use std::cmp::Reverse;

const TV_GENRES: &str = include_str!("../data/tv_genres.tsv");
const TICKS_PER_MIN: i64 = 600_000_000;
const LONG_EVENING: u16 = 120;
const SPARE_MIN: u32 = 5;
const PER_TURN: usize = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    Resume,
    NextUp,
    Unseen,
    Seen,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MoodPick {
    Any,
    Light,
    Funny,
    Tense,
    Familiar,
    New,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Offer {
    pub id: String,
    pub source: Source,
    pub left: u16,
    pub genres: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Wish {
    pub minutes: Option<u16>,
    pub mood: MoodPick,
}

pub fn minutes_left(runtime_ticks: Option<i64>, position_ticks: i64) -> Option<u16> {
    let left = runtime_ticks? - position_ticks;
    u16::try_from((left + TICKS_PER_MIN - 1) / TICKS_PER_MIN).ok().filter(|min| *min > 0)
}

fn listed(group: &str, genres: &[String]) -> bool {
    TV_GENRES
        .lines()
        .filter_map(|line| line.split_once('\t'))
        .any(|(g, name)| g == group && genres.iter().any(|own| own.to_lowercase() == name.to_lowercase()))
}

pub(crate) fn suits(offer: &Offer, mood: MoodPick) -> bool {
    match mood {
        MoodPick::Familiar => offer.source != Source::Unseen,
        MoodPick::New => offer.source == Source::Unseen,
        _ if offer.source == Source::Seen => false,
        MoodPick::Any => true,
        MoodPick::Light => listed("light", &offer.genres) && !listed("not_light", &offer.genres),
        MoodPick::Funny => listed("funny", &offer.genres),
        MoodPick::Tense => listed("tense", &offer.genres),
    }
}

fn in_time(left: u16, minutes: Option<u16>) -> bool {
    minutes.map(u32::from).is_none_or(|min| u32::from(left) <= min + SPARE_MIN.max(min / 10))
}

fn points(offer: &Offer, minutes: Option<u16>) -> u32 {
    let base = match offer.source {
        Source::Resume => 100,
        Source::NextUp => 80,
        Source::Unseen => 50,
        Source::Seen => 40,
    };
    let evening = u32::from(minutes.unwrap_or(LONG_EVENING)).max(1);
    base + (40 * evening.min(offer.left.into()) + evening) / (2 * evening)
}

pub fn tonight(offers: &[Offer], wish: &Wish, turn: u32) -> Vec<String> {
    let mut fitting: Vec<(Reverse<u32>, &str)> = offers
        .iter()
        .filter(|o| in_time(o.left, wish.minutes) && suits(o, wish.mood))
        .map(|o| (Reverse(points(o, wish.minutes)), o.id.as_str()))
        .collect();
    fitting.sort_unstable();
    let turns = fitting.len().div_ceil(PER_TURN).max(1);
    let shown = fitting.into_iter().skip(turn as usize % turns * PER_TURN).take(PER_TURN);
    shown.map(|(_, id)| id.into()).collect()
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;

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
    struct TonightArgs {
        /// id, source, left, genres
        offers: Vec<(String, String, u16, Vec<String>)>,
        minutes: Option<u16>,
        mood: String,
        turn: u32,
    }

    fn source(name: &str) -> Source {
        match name {
            "resume" => Source::Resume,
            "next_up" => Source::NextUp,
            "unseen" => Source::Unseen,
            "seen" => Source::Seen,
            _ => panic!("keine Art: {name}"),
        }
    }

    fn mood(name: &str) -> MoodPick {
        match name {
            "any" => MoodPick::Any,
            "light" => MoodPick::Light,
            "funny" => MoodPick::Funny,
            "tense" => MoodPick::Tense,
            "familiar" => MoodPick::Familiar,
            "new" => MoodPick::New,
            _ => panic!("keine Laune: {name}"),
        }
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "tonight" => {
                let a: TonightArgs = serde_json::from_value(args).unwrap();
                let offers: Vec<Offer> = a
                    .offers
                    .into_iter()
                    .map(|(id, from, left, genres)| Offer { id, source: source(&from), left, genres })
                    .collect();
                json!(tonight(&offers, &Wish { minutes: a.minutes, mood: mood(&a.mood) }, a.turn))
            }
            "minutes_left" => serde_json::from_value::<Vec<(Option<i64>, i64)>>(args["ticks"].clone())
                .unwrap()
                .into_iter()
                .map(|(runtime, position)| json!(minutes_left(runtime, position)))
                .collect(),
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/evening");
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
    fn jedes_genre_der_tabelle_passt_zu_seiner_laune() {
        let rows: Vec<(&str, &str)> = TV_GENRES.lines().map(|line| line.split_once('\t').unwrap()).collect();
        assert_eq!(rows.iter().collect::<HashSet<_>>().len(), rows.len());
        let count = |group| rows.iter().filter(|(g, _)| *g == group).count();
        assert_eq!(["light", "funny", "tense", "not_light"].map(count), [12, 2, 14, 5]);
        assert_eq!(rows.len(), 33);

        let picks = |mood, genres: &[&str]| {
            let genres = genres.iter().map(|g| g.to_uppercase()).collect();
            let film = Offer { id: "film".into(), source: Source::Unseen, left: 90, genres };
            !tonight(&[film], &Wish { minutes: None, mood }, 0).is_empty()
        };
        for (group, genre) in rows {
            match group {
                "light" => assert!(picks(MoodPick::Light, &[genre]), "{genre}"),
                "funny" => assert!(picks(MoodPick::Funny, &[genre]), "{genre}"),
                "tense" => assert!(picks(MoodPick::Tense, &[genre]), "{genre}"),
                _ => assert!(!picks(MoodPick::Light, &["Komödie", genre]), "{genre}"),
            }
        }
    }
}
