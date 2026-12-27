use std::iter;

use chrono::{Days, NaiveDate};

use crate::climb::{Book, Pick, Replay, Tally, joined};

const MEDS_COUNT: bool = false;
const MAX_HANDS: u32 = 3;
const OUTDOOR_STEPS: u32 = 1000;
const COUNT_AGAIN: Days = Days::new(6);
const SUGGESTIONS: usize = 3;
const NEXT_OPEN: &str = "next_open";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Part {
    pub id: &'static str,
    pub hands: u32,
}

pub const PARTS: [Part; 6] = [
    Part { id: "lantern", hands: 3 },
    Part { id: "bench", hands: 5 },
    Part { id: "woodpile", hands: 8 },
    Part { id: "stove", hands: 12 },
    Part { id: "shutters", hands: 10 },
    Part { id: "flower_box", hands: 8 },
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Area {
    Tasks,
    Cooking,
    Bath,
    Plants,
    Activity,
    Outdoors,
    Learning,
    Shopping,
    Movie,
    Meds,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stage {
    Started,
    Half,
    Almost,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hut {
    pub done: Vec<(String, NaiveDate)>,
    pub building: Option<String>,
    pub begun: Vec<(String, Stage)>,
    pub next: Vec<String>,
}

fn counted(areas: &[Area], steps: u32, meds: bool) -> u32 {
    let mut seen: Vec<Area> = areas.iter().copied().filter(|a| meds || *a != Area::Meds).collect();
    if steps >= OUTDOOR_STEPS {
        seen.push(Area::Outdoors);
    }
    seen.sort_unstable();
    seen.dedup();
    (seen.len() as u32).min(MAX_HANDS)
}

pub fn hands(areas: &[Area], steps: u32) -> u32 {
    counted(areas, steps, MEDS_COUNT)
}

pub fn span(today: NaiveDate, days: &Tally) -> (NaiveDate, NaiveDate) {
    let opened = days.keys().next().copied().unwrap_or(today).min(today);
    let again = today - COUNT_AGAIN;
    let last = days.range(..=today).next_back().map_or(again, |(day, _)| *day);
    (opened.max(last.min(again)), today)
}

pub fn merge(phone: Book, saved: Book) -> Book {
    let mut book = joined(phone, saved, |book| replay(&PARTS, book));
    if let Some(last) = book.picks.last_mut().filter(|p| p.goal.is_empty()) {
        last.goal = NEXT_OPEN.into();
    }
    book
}

fn open<'a>(parts: &'a [Part], built: &Replay) -> impl Iterator<Item = &'a Part> {
    parts.iter().filter(|p| !built.is_done(p.id))
}

fn replay(parts: &[Part], book: &Book) -> Replay {
    let mut built = Replay::new(book.days.clone());
    let mut current = None;
    let starts =
        iter::once((None, 0, NaiveDate::MIN)).chain(book.picks.iter().map(|p| (Some(p.goal.as_str()), p.at, p.on)));
    let ends = book.picks.iter().map(|p| p.at).chain([built.total()]);
    for ((goal, at, on), end) in starts.zip(ends) {
        built.at = at;
        if goal == Some("") {
            continue;
        }
        current = open(parts, &built).find(|p| Some(p.id) == goal).or_else(|| open(parts, &built).next());
        while let Some(part) = current
            && built.advance(part.id, part.hands, on, end)
        {
            current = open(parts, &built).next();
        }
    }
    built.current = current.map(|p| p.id.into());
    built
}

fn stage(got: u32, need: u32) -> Stage {
    match got * 100 / need {
        ..40 => Stage::Started,
        40..75 => Stage::Half,
        _ => Stage::Almost,
    }
}

pub fn hut(book: &Book) -> Hut {
    let built = replay(&PARTS, book);
    let current = built.current.as_deref();
    let got = |p: &Part| built.begun.get(p.id).copied().filter(|got| *got > 0);
    Hut {
        building: current.map(Into::into),
        begun: PARTS.iter().filter_map(|p| Some((p.id.into(), stage(got(p)?, p.hands)))).collect(),
        next: open(&PARTS, &built).filter(|p| Some(p.id) != current).take(SUGGESTIONS).map(|p| p.id.into()).collect(),
        done: built.done,
    }
}

pub fn choose(book: &Book, part: &str, today: NaiveDate) -> Option<Pick> {
    let built = replay(&PARTS, book);
    (!built.is_done(part)).then(|| Pick { goal: part.into(), at: built.at, on: today })
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::climb::larger;
    use crate::climb::tests::{CaseBook, Dice, book_json, dice, done_json, pick_json, span_json, tally};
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
        Hands { areas: Vec<String>, steps: u32 },
        Span { today: String, days: Vec<(String, u32)> },
        Hut(CaseBook),
        Choose { book: CaseBook, part: String, today: String },
        Merge { phone: CaseBook, saved: CaseBook },
        /// wie `Merge`, erwartet wird die Hütte danach
        Merged { phone: CaseBook, saved: CaseBook },
    }

    fn area(name: &str) -> Area {
        match name {
            "tasks" => Area::Tasks,
            "cooking" => Area::Cooking,
            "bath" => Area::Bath,
            "plants" => Area::Plants,
            "activity" => Area::Activity,
            "outdoors" => Area::Outdoors,
            "learning" => Area::Learning,
            "shopping" => Area::Shopping,
            "movie" => Area::Movie,
            "meds" => Area::Meds,
            other => panic!("unbekannter Bereich: {other}"),
        }
    }

    fn hut_json(book: &Book) -> Value {
        let Hut { done, building, begun, next } = hut(book);
        let begun: Vec<_> = begun
            .iter()
            .map(|(id, stage)| match stage {
                Stage::Started => json!([id, "started"]),
                Stage::Half => json!([id, "half"]),
                Stage::Almost => json!([id, "almost"]),
            })
            .collect();
        json!({ "done": done_json(&done), "building": building, "begun": begun, "next": next })
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Hands { areas, steps } => {
                json!(hands(&areas.iter().map(|a| area(a)).collect::<Vec<_>>(), steps))
            }
            Call::Span { today, days } => span_json(span(day(&today), &tally(&days))),
            Call::Hut(book) => hut_json(&book.book()),
            Call::Choose { book, part, today } => {
                json!(choose(&book.book(), &part, day(&today)).as_ref().map(pick_json))
            }
            Call::Merged { phone, saved } => hut_json(&merge(phone.book(), saved.book())),
            Call::Merge { phone, saved } => book_json(&merge(phone.book(), saved.book())),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/hut");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 32);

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
    fn neue_teile_kommen_nur_hinten_dazu() {
        let shipped =
            [("lantern", 3), ("bench", 5), ("woodpile", 8), ("stove", 12), ("shutters", 10), ("flower_box", 8)];
        assert_eq!(PARTS.map(|p| (p.id, p.hands))[..6], shipped, "sonst baut sich die Hütte rückwirkend um");
        assert_eq!(shipped.iter().map(|(_, hands)| hands).sum::<u32>(), 46);
    }

    #[test]
    fn medikamente_nur_wenn_eingeschaltet() {
        assert_eq!(counted(&[Area::Meds], 0, false), 0);
        assert_eq!(counted(&[Area::Meds], 0, true), 1);
        assert_eq!(counted(&[Area::Tasks, Area::Meds], 0, true), 2);
    }

    #[test]
    fn stufen_an_den_grenzen() {
        let stages = |need: u32| (1..need).map(|got| stage(got, need)).collect::<Vec<_>>();
        assert_eq!(stages(3), [Stage::Started, Stage::Half]);
        assert_eq!(stages(5), [Stage::Started, Stage::Half, Stage::Half, Stage::Almost]);
        let stove = stages(12);
        assert_eq!((stove[3], stove[4], stove[7], stove[8]), (Stage::Started, Stage::Half, Stage::Half, Stage::Almost));
    }

    #[test]
    fn update_bringt_teile_und_wartende_handgriffe_zaehlen() {
        let mut parts = PARTS.to_vec();
        parts.extend([Part { id: "path", hands: 12 }, Part { id: "fence", hands: 14 }]);
        let first = day("2027-01-04");
        let days: Tally = first.iter_days().take(20).map(|d| (d, 3)).collect();
        let picks = vec![Pick { goal: "stove".into(), at: 6, on: day("2027-01-05") }];
        let book = Book { days, picks };
        let old = replay(&PARTS, &book);
        let new = replay(&parts, &book);
        assert_eq!((old.total() - old.at, old.current), (14, None));
        assert_eq!(new.done[..6], old.done);
        assert_eq!((new.done[6].0.as_str(), new.current.as_deref().unwrap(), new.begun["fence"]), ("path", "fence", 2));
    }

    fn reach(book: &Book) -> [u32; 6] {
        let built = replay(&PARTS, book);
        let begun = |p: &Part| built.begun.get(p.id).copied().unwrap_or_default();
        PARTS.map(|p| if built.is_done(p.id) { p.hands } else { begun(&p) })
    }

    fn not_lower(before: [u32; 6], after: [u32; 6]) -> bool {
        before.iter().zip(after).all(|(b, a)| *b <= a)
    }

    fn turn(book: &mut Book, saved: &mut Vec<Book>, today: &mut NaiveDate, dice: &mut Dice) {
        match dice.roll(7) {
            0 => *today = *today + Days::new(dice.roll(4) as u64),
            1..=3 => {
                let (from, to) = span(*today, &book.days);
                let fresh = from.iter_days().take_while(|d| *d <= to).map(|d| (d, dice.roll(4) as u32));
                book.days = larger(&book.days, &fresh.collect());
            }
            4 => book.picks.extend(choose(book, PARTS[dice.roll(6)].id, *today)),
            5 => saved.push(book.clone()),
            _ if saved.is_empty() => {}
            _ => {
                let old = saved[dice.roll(saved.len())].clone();
                let total = |book: &Book| book.days.values().sum::<u32>();
                let further: u32 = reach(book).iter().zip(reach(&old)).map(|(a, b)| *a.max(&b)).sum();
                let larger_side = total(book).max(total(&old));
                *book = merge(book.clone(), old.clone());
                assert!(not_lower(reach(&old), reach(book)));
                assert!(reach(book).iter().sum::<u32>() <= further + total(book) - larger_side);
                assert_eq!(merge(book.clone(), old), *book);
            }
        }
    }

    #[test]
    fn nach_dem_zusammenfuehren_warten_handgriffe_auf_das_update() {
        let side = |on: &str, part: &str, days: usize| Book {
            days: day(on).iter_days().take(days).map(|d| (d, 3)).collect(),
            picks: vec![Pick { goal: part.into(), at: 0, on: day(on) }],
        };
        let mut book = merge(side("2027-01-04", "stove", 15), side("2027-02-01", "flower_box", 2));
        assert_eq!(hut(&book).building, None);
        let mut parts = PARTS.to_vec();
        parts.extend([Part { id: "path", hands: 12 }, Part { id: "fence", hands: 14 }]);
        book.days.insert(day("2027-02-20"), 3);
        let waiting = replay(&PARTS, &book);
        let new = replay(&parts, &book);
        assert_eq!(new.begun["path"], waiting.total() - waiting.at);

        book.picks.push(Pick { goal: "fence".into(), at: new.at, on: day("2027-02-21") });
        assert_eq!(replay(&parts, &book).begun["path"], new.begun["path"]);
    }

    #[test]
    fn kein_teil_verliert_handgriffe() {
        let mut rewritten = 0;
        for seed in 0..400 {
            let mut dice = dice(seed);
            let mut other = Book::default();
            let mut day_there = day("2027-03-20");
            (0..dice.roll(60)).for_each(|_| turn(&mut other, &mut vec![], &mut day_there, &mut dice));

            let (mut book, mut saved, mut today) = (Book::default(), vec![other], day("2027-03-20"));
            let mut before = reach(&book);
            for i in 0..150 {
                turn(&mut book, &mut saved, &mut today, &mut dice);
                let after = reach(&book);
                assert!(not_lower(before, after), "Lauf {seed}, Zug {i}: {before:?} danach {after:?}");
                before = after;
            }
            rewritten += usize::from(book.picks.iter().any(|p| p.goal.is_empty()));
        }
        assert!(rewritten > 50, "nur {rewritten} Listen neu geschrieben");
    }

    #[test]
    fn beim_ersten_oeffnen_zaehlt_nichts_rueckwirkend() {
        let opened = day("2027-01-08");
        assert_eq!(span(opened, &Tally::new()), (opened, opened));
        let days = Tally::from([(opened, 0)]);
        assert_eq!(span(day("2027-01-10"), &days), (opened, day("2027-01-10")));

        let pick = Pick { goal: "stove".into(), at: 0, on: day("2027-01-04") };
        let saved = Book { days: Tally::from([(day("2027-01-04"), 0)]), picks: vec![pick] };
        let fresh = Book { days, picks: vec![] };
        assert_eq!(merge(fresh, saved.clone()).picks, saved.picks);
    }
}
