use chrono::NaiveDate;

use crate::household::LOW_DRIVE;

/// Minuten je Schritt, Cent je Kauf.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Idea {
    pub id: String,
    pub minutes: Vec<u16>,
    pub buys: Vec<u32>,
    pub drill: bool,
    pub paint: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Limits {
    pub cents: u32,
    pub no_drill: bool,
    pub no_paint: bool,
}

/// `next` ist `further` für „Andere Idee“, leer, wenn es keine andere gibt.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pick {
    pub id: String,
    pub next: Option<u32>,
}

fn cost(idea: &Idea) -> u32 {
    idea.buys.iter().sum()
}

fn length(idea: &Idea) -> u32 {
    idea.minutes.iter().map(|min| u32::from(*min)).sum()
}

pub fn fits(idea: &Idea, limits: &Limits) -> bool {
    cost(idea) <= limits.cents && !(limits.no_drill && idea.drill) && !(limits.no_paint && idea.paint)
}

/// Bis zu einer Stunde genau, darüber auf halbe Stunden.
pub fn about_minutes(steps: &[u16]) -> u32 {
    let total = steps.iter().map(|min| u32::from(*min)).sum();
    if total <= 60 { total } else { (total + 15) / 30 * 30 }
}

/// Ganze Euro, erst summiert und dann gerundet.
pub fn about_euros(buys: &[u32]) -> u32 {
    let nearest = |cents: u32, euros: u32| (cents + euros * 50) / (euros * 100) * euros;
    match buys.iter().sum() {
        0 => 0,
        cents @ ..1_000 => nearest(cents, 1).max(1),
        cents @ ..10_000 => nearest(cents, 5),
        cents => nearest(cents, 10),
    }
}

/// Erst alles ohne Kauf nach Dauer, dann der Rest nach Preis.
pub fn order(ideas: &mut [Idea]) {
    ideas.sort_by_key(|idea| match cost(idea) {
        0 => (0, length(idea)),
        cents => (cents, length(idea)),
    });
}

/// `quiet` heißt Ruhetag, Pause oder „Heute geht nichts“.
pub fn hard_day(drive: Option<u8>, quiet: bool) -> bool {
    quiet || drive.is_some_and(|d| d <= LOW_DRIVE)
}

/// Die eine Idee für einen Raum. `further` ist die Stelle in der Reihe, `taken` ist schon angelegt.
pub fn pick(
    ideas: &[Idea],
    limits: &Limits,
    today: NaiveDate,
    hard: bool,
    taken: &[String],
    further: u32,
) -> Option<Pick> {
    let mut fitting: Vec<Idea> = ideas.iter().filter(|idea| fits(idea, limits)).cloned().collect();
    if fitting.is_empty() {
        return None;
    }
    order(&mut fitting);
    if !hard {
        let turn = (today - NaiveDate::from_ymd_opt(2026, 1, 1).unwrap()).num_days().rem_euclid(fitting.len() as i64);
        fitting.rotate_left(turn as usize);
    }
    // erst drehen, dann streichen, sonst spränge nach „Machen“ auch die nächste weiter
    fitting.retain(|idea| !taken.contains(&idea.id));
    let len = fitting.len().max(1);
    let at = further as usize % len;
    let next = (len > 1).then_some(((at + 1) % len) as u32);
    fitting.into_iter().nth(at).map(|idea| Pick { id: idea.id, next })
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
        call: String,
        args: Args,
        expect: Value,
    }

    #[derive(Deserialize, Default)]
    #[serde(deny_unknown_fields, default)]
    struct Args {
        ideas: Vec<Row>,
        limits: LimitsRow,
        minutes: Vec<u16>,
        buys: Vec<u32>,
        drive: Option<u8>,
        quiet: bool,
        today: String,
        hard: bool,
        taken: Vec<String>,
        further: u32,
    }

    #[derive(Deserialize, Default)]
    #[serde(deny_unknown_fields, default)]
    struct Row {
        id: String,
        minutes: Vec<u16>,
        buys: Vec<u32>,
        drill: bool,
        paint: bool,
    }

    #[derive(Deserialize, Default)]
    #[serde(deny_unknown_fields, default)]
    struct LimitsRow {
        cents: u32,
        no_drill: bool,
        no_paint: bool,
    }

    fn run(call: &str, args: Args) -> Value {
        let mut ideas: Vec<Idea> = args
            .ideas
            .into_iter()
            .map(|row| Idea { id: row.id, minutes: row.minutes, buys: row.buys, drill: row.drill, paint: row.paint })
            .collect();
        let LimitsRow { cents, no_drill, no_paint } = args.limits;
        let limits = Limits { cents, no_drill, no_paint };
        let ids = |ideas: &[Idea]| ideas.iter().map(|idea| idea.id.clone()).collect::<Vec<_>>();
        match call {
            "fits" => {
                ideas.retain(|idea| fits(idea, &limits));
                json!(ids(&ideas))
            }
            "order" => {
                order(&mut ideas);
                json!(ids(&ideas))
            }
            "about_minutes" => json!(about_minutes(&args.minutes)),
            "about_euros" => json!(about_euros(&args.buys)),
            "hard_day" => json!(hard_day(args.drive, args.quiet)),
            "pick" => pick(&ideas, &limits, day(&args.today), args.hard, &args.taken, args.further)
                .map_or(Value::Null, |p| json!({ "id": p.id, "next": p.next })),
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/makeover");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 36);

        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, args, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_eq!(run(&call, args), expect, "{name} ({fall})");
        }
    }
}
