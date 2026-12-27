use std::collections::{BTreeMap, BTreeSet};

use chrono::{DateTime, Days, NaiveDate, Utc};
use chrono_tz::Tz;

use crate::walk_map::Line;
use crate::walks::{flat, length};

const TIERS: [(u32, u32); 3] = [(2_000, 8), (6_000, 4), (20_000, 1)];
const STEPS_PER_METER: u32 = 200;
const MIN_METERS: u32 = 10;

const STEP_LENGTH: f64 = 0.7;
const READ_AGAIN: Days = Days::new(29);
const LONG_STRETCH: u32 = 800;

pub type Tally = BTreeMap<NaiveDate, u32>;

#[derive(Debug, Clone, PartialEq)]
pub struct Hike {
    pub started: DateTime<Utc>,
    // wo der Weg gemerkt wurde, sonst rückten nach einer Reise alle Wege auf andere Tage
    pub tz: Tz,
    pub runs: Vec<Line>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Peak {
    pub id: String,
    pub heights: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pick {
    pub goal: String,
    pub at: u32,
    pub on: NaiveDate,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Book {
    pub days: Tally,
    pub picks: Vec<Pick>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Standing {
    pub peak: String,
    pub height: u32,
    pub top: bool,
    pub waits: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Climb {
    pub now: Option<Standing>,
    pub begun: Vec<(String, u32)>,
    pub summits: Vec<(String, NaiveDate)>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Stop {
    pub height: u32,
    pub halfway: bool,
    pub reached: bool,
}

impl Peak {
    fn valley(&self) -> u32 {
        self.heights[0]
    }

    fn ascent(&self) -> u32 {
        self.heights[self.heights.len() - 1] - self.valley()
    }
}

pub fn meters(steps: u32) -> u32 {
    if steps == 0 {
        return 0;
    }
    let mut from = 0;
    let mut weighed = 0;
    for (to, weight) in TIERS {
        weighed += (steps.min(to) - steps.min(from)) * weight;
        from = to;
    }
    (weighed / STEPS_PER_METER).max(MIN_METERS)
}

pub fn span(today: NaiveDate, last_read: Option<NaiveDate>, first_pick: NaiveDate) -> Option<(NaiveDate, NaiveDate)> {
    let again = today - READ_AGAIN;
    let from = last_read.map_or(again, |day| day.min(again)).max(first_pick);
    (from <= today).then_some((from, today))
}

pub fn day_steps(counted: &Tally, hikes: &[Hike], (from, to): (NaiveDate, NaiveDate)) -> Tally {
    let mut walked: BTreeMap<NaiveDate, f64> = BTreeMap::new();
    for hike in hikes {
        let way: f64 = hike.runs.iter().filter(|run| !run.is_empty()).map(|run| length(&flat(run, run[0].0))).sum();
        *walked.entry(hike.started.with_timezone(&hike.tz).date_naive()).or_default() += way;
    }
    let walked = walked.into_iter().map(|(day, way)| (day, (way / STEP_LENGTH).round() as u32)).collect();
    let mut steps = larger(counted, &walked);
    steps.retain(|day, n| (from..=to).contains(day) && *n > 0);
    steps
}

pub fn larger(a: &Tally, b: &Tally) -> Tally {
    let mut both = a.clone();
    for (day, n) in b {
        let kept = both.entry(*day).or_default();
        *kept = (*kept).max(*n);
    }
    both
}

pub(crate) fn joined(phone: Book, saved: Book, replay: impl Fn(&Book) -> Replay) -> Book {
    let [on_phone, in_saved] = [&phone, &saved].map(&replay);
    let untouched = phone.picks.is_empty() && on_phone.total() == 0;
    let first = phone.picks.first().into_iter().chain(saved.picks.first()).map(|p| p.on).min();
    let days = larger(&phone.days, &saved.days);
    let (picks, other) = if untouched || in_saved.total() > on_phone.total() {
        (saved.picks, on_phone)
    } else {
        (phone.picks, in_saved)
    };
    let book = Book { days, picks };
    let now = replay(&book);
    match first {
        Some(first) if other.needs.keys().any(|goal| other.reach(goal) > now.reach(goal)) => {
            Book { picks: united(&now, &other, first), ..book }
        }
        _ => book,
    }
}

fn united(now: &Replay, other: &Replay, first: NaiveDate) -> Vec<Pick> {
    let further = |goal: &str| if other.reach(goal) > now.reach(goal) { other } else { now };
    let goals: BTreeSet<&String> = now.needs.keys().chain(other.needs.keys()).collect();
    let mut done: Vec<&(String, NaiveDate)> =
        goals.iter().flat_map(|goal| further(goal).done.iter().filter(move |(id, _)| id == *goal)).collect();
    done.sort_by_key(|(_, on)| *on);

    let current = now.current.as_ref();
    let climbing = current.filter(|goal| further(goal).begun.contains_key(*goal));
    let last = current.filter(|_| climbing.is_none()).and_then(|goal| done.iter().rposition(|(id, _)| id == goal));
    let last = last.map(|i| done.remove(i));

    let mark = |at: u32| Pick { goal: String::new(), at, on: first };
    let stretch = |goal: &str, way: u32, on: NaiveDate| [Pick { goal: goal.into(), at: 0, on }, mark(way)];
    let full = |(goal, on): &(String, NaiveDate)| stretch(goal, further(goal).needs[goal], *on);
    let begun = goals.iter().filter_map(|goal| Some((goal, *further(goal).begun.get(*goal)?)));

    let mut picks = vec![mark(0)];
    picks.extend(done.into_iter().flat_map(full));
    picks.extend(begun.filter(|(_, got)| *got > 0).flat_map(|(goal, got)| stretch(goal, got, first)));
    picks.extend(last.into_iter().flat_map(full));
    picks.push(climbing.map_or(mark(now.at), |goal| Pick { goal: goal.clone(), at: now.at, on: first }));
    picks
}

pub fn merge(peaks: &[Peak], phone: Book, saved: Book) -> Book {
    let first = [&phone, &saved].into_iter().filter_map(|book| book.picks.first()).map(|p| p.on).min();
    let stored: BTreeSet<NaiveDate> = phone.days.keys().chain(saved.days.keys()).copied().collect();
    let [phone, saved] = [phone, saved].map(|book| {
        let (mut book, _) = since_first(&book);
        book.days.retain(|day, _| Some(*day) >= first);
        if let (Some(pick), Some(first)) = (book.picks.first_mut(), first) {
            pick.on = first;
        }
        book
    });
    let mut book = joined(phone, saved, |book| replay(peaks, book));
    for day in stored {
        book.days.entry(day).or_default();
    }
    book
}

fn since_first(book: &Book) -> (Book, u32) {
    let Some(first) = book.picks.first().map(|p| p.on) else { return (book.clone(), 0) };
    let mut early = book.days.clone();
    let days = early.split_off(&first);
    let early: u32 = early.into_values().map(meters).sum();
    let mut picks = book.picks.clone();
    for (i, pick) in picks.iter_mut().enumerate() {
        let ends_stretch =
            pick.goal.is_empty() && i > 0 && book.picks[i - 1].at == 0 && !book.picks[i - 1].goal.is_empty();
        if !ends_stretch {
            pick.at = pick.at.saturating_sub(early);
        }
    }
    (Book { days, picks }, early)
}

#[derive(Debug, Clone, Default)]
pub(crate) struct Replay {
    gained: Tally,
    pub(crate) at: u32,
    pub(crate) begun: BTreeMap<String, u32>,
    pub(crate) done: Vec<(String, NaiveDate)>,
    pub(crate) current: Option<String>,
    needs: BTreeMap<String, u32>,
}

impl Replay {
    pub(crate) fn new(gained: Tally) -> Self {
        Self { gained, ..Self::default() }
    }

    pub(crate) fn total(&self) -> u32 {
        self.gained.values().sum()
    }

    pub(crate) fn is_done(&self, goal: &str) -> bool {
        self.done.iter().any(|(id, _)| id == goal)
    }

    fn reach(&self, goal: &str) -> (usize, u32) {
        let times = self.done.iter().filter(|(id, _)| id == goal).count();
        (times, self.begun.get(goal).copied().unwrap_or_default())
    }

    pub(crate) fn advance(&mut self, goal: &str, need: u32, on: NaiveDate, to: u32) -> bool {
        self.needs.insert(goal.into(), need);
        let got = self.begun.entry(goal.into()).or_default();
        let part = (need - *got).min(to.saturating_sub(self.at));
        *got += part;
        self.at += part;
        let full = *got == need;
        if full {
            self.begun.remove(goal);
            self.done.push((goal.into(), self.day_of(self.at).map_or(on, |day| day.max(on))));
        }
        full
    }

    fn day_of(&self, at: u32) -> Option<NaiveDate> {
        let mut sum = 0;
        let reached = self.gained.iter().find(|(_, n)| {
            sum += **n;
            sum >= at
        });
        reached.map(|(day, _)| *day)
    }
}

fn replay(peaks: &[Peak], book: &Book) -> Replay {
    let (book, _) = since_first(book);
    let mut way = Replay::new(book.days.iter().map(|(day, steps)| (*day, meters(*steps))).collect());
    let ends = book.picks.iter().skip(1).map(|p| p.at).chain([way.total()]);
    for (pick, end) in book.picks.iter().zip(ends) {
        way.at = pick.at;
        if !pick.goal.is_empty() {
            let need = peaks.iter().find(|p| p.id == pick.goal).map_or(u32::MAX, Peak::ascent);
            way.advance(&pick.goal, need, pick.on, end);
            way.current = Some(pick.goal.clone());
        }
    }
    way
}

pub fn climb(peaks: &[Peak], book: &Book) -> Climb {
    let way = replay(peaks, book);
    let waits = way.total() > way.at;
    let begun: Vec<(String, u32)> =
        peaks.iter().filter_map(|p| Some((p.id.clone(), p.valley() + way.begun.get(&p.id)?))).collect();
    let current = peaks.iter().find(|p| way.current.as_ref() == Some(&p.id));
    let now = current.map(|peak| match way.begun.get(&peak.id) {
        Some(got) => Standing { peak: peak.id.clone(), height: peak.valley() + got, top: false, waits: false },
        None => Standing { peak: peak.id.clone(), height: peak.valley() + peak.ascent(), top: true, waits },
    });
    Climb { now, begun, summits: way.done }
}

pub fn choose(peaks: &[Peak], book: &Book, peak: &str, today: NaiveDate) -> Option<Pick> {
    let (book, early) = since_first(book);
    let way = replay(peaks, &book);
    let open = way.begun.contains_key(peak) || !way.is_done(peak);
    let open = open || peaks.iter().all(|p| way.is_done(&p.id));
    open.then(|| Pick { goal: peak.into(), at: way.at + early, on: today })
}

pub fn stops(heights: &[u32], height: u32) -> Vec<Stop> {
    let stop = |at: u32, halfway: bool| Stop { height: at, halfway, reached: at <= height };
    let mut way = vec![stop(heights[0], false)];
    for pair in heights.windows(2) {
        let (low, high) = (pair[0], pair[1]);
        if high - low > LONG_STRETCH {
            way.push(stop(low.midpoint(high), true));
        }
        way.push(stop(high, false));
    }
    way
}

#[cfg(test)]
pub(crate) mod tests {
    use std::fs;
    use std::path::{Path, PathBuf};

    use chrono::TimeDelta;
    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    /// Beginn in UTC, Meter, Zeitzone; ohne sie Berlin
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum CaseWalk {
        Berlin(String, f64),
        Zoned(String, f64, String),
    }

    impl CaseWalk {
        fn hike(&self) -> Hike {
            let (at, way, tz) = match self {
                CaseWalk::Berlin(at, way) => (at, way, BERLIN),
                CaseWalk::Zoned(at, way, zone) => (at, way, zone.parse().unwrap()),
            };
            Hike { started: at.parse().unwrap(), tz, runs: vec![north(*way)] }
        }
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        Meters(Vec<u32>),
        Span { today: String, last_read: Option<String>, first_pick: String },
        DaySteps { from: String, to: String, counted: Vec<(String, u32)>, walks: Vec<CaseWalk> },
        Stops { heights: Vec<u32>, height: u32 },
        Climb(CaseBook),
        Choose { book: CaseBook, peak: String, today: String },
        Merge { phone: CaseBook, saved: CaseBook },
        /// wie `Merge`, erwartet werden die Berge danach
        Merged { phone: CaseBook, saved: CaseBook },
        /// was nacheinander aus Health Connect kommt, erwartet wird die Höhe nach jedem Lesen
        Readings { peak: String, first_pick: String, today: String, counted: Vec<Vec<(String, u32)>> },
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    pub(crate) struct CaseBook {
        days: Vec<(String, u32)>,
        /// Ziel, ab wann, gewählt am
        picks: Vec<(String, u32, String)>,
    }

    impl CaseBook {
        pub(crate) fn book(self) -> Book {
            let picks = self.picks.into_iter().map(|(goal, at, on)| Pick { goal, at, on: day(&on) }).collect();
            Book { days: tally(&self.days), picks }
        }
    }

    pub(crate) fn tally(rows: &[(String, u32)]) -> Tally {
        rows.iter().map(|(on, n)| (day(on), *n)).collect()
    }

    fn rows(days: &Tally) -> Vec<(String, u32)> {
        days.iter().map(|(on, n)| (on.to_string(), *n)).collect()
    }

    pub(crate) fn span_json((from, to): (NaiveDate, NaiveDate)) -> Value {
        json!([from.to_string(), to.to_string()])
    }

    pub(crate) fn done_json(done: &[(String, NaiveDate)]) -> Value {
        json!(done.iter().map(|(id, on)| (id, on.to_string())).collect::<Vec<_>>())
    }

    pub(crate) fn pick_json(pick: &Pick) -> Value {
        json!([pick.goal, pick.at, pick.on.to_string()])
    }

    pub(crate) fn book_json(book: &Book) -> Value {
        let picks: Vec<_> = book.picks.iter().map(pick_json).collect();
        json!({ "days": rows(&book.days), "picks": picks })
    }

    fn dir() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/climb")
    }

    fn peaks() -> Vec<Peak> {
        let rows: Vec<(String, Vec<u32>)> =
            serde_json::from_str(&fs::read_to_string(dir().join("berge.json")).unwrap()).unwrap();
        rows.into_iter().map(|(id, heights)| Peak { id, heights }).collect()
    }

    fn north(way: f64) -> Line {
        vec![(50.0, 8.0), (50.0 + way / 111_195.0, 8.0)]
    }

    fn climb_json(book: &Book) -> Value {
        let Climb { now, begun, summits } = climb(&peaks(), book);
        let now = now.map(|s| json!([s.peak, s.height, s.top, s.waits]));
        json!({ "now": now, "begun": begun, "summits": done_json(&summits) })
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Meters(steps) => json!(steps.into_iter().map(meters).collect::<Vec<_>>()),
            Call::Span { today, last_read, first_pick } => {
                json!(span(day(&today), last_read.as_deref().map(day), day(&first_pick)).map(span_json))
            }
            Call::DaySteps { from, to, counted, walks } => {
                let hikes: Vec<_> = walks.iter().map(CaseWalk::hike).collect();
                let steps = day_steps(&tally(&counted), &hikes, (day(&from), day(&to)));
                json!(rows(&steps))
            }
            Call::Stops { heights, height } => {
                let way = stops(&heights, height);
                json!(way.iter().map(|s| json!([s.height, s.halfway, s.reached])).collect::<Vec<_>>())
            }
            Call::Climb(book) => climb_json(&book.book()),
            Call::Merged { phone, saved } => climb_json(&merge(&peaks(), phone.book(), saved.book())),
            Call::Choose { book, peak, today } => {
                json!(choose(&peaks(), &book.book(), &peak, day(&today)).as_ref().map(pick_json))
            }
            Call::Merge { phone, saved } => book_json(&merge(&peaks(), phone.book(), saved.book())),
            Call::Readings { peak, first_pick, today, counted } => {
                let on = day(&first_pick);
                let window = span(day(&today), None, on).unwrap();
                let mut book = Book { days: Tally::new(), picks: vec![Pick { goal: peak, at: 0, on }] };
                let heights = counted.iter().map(|rows| {
                    book.days = larger(&book.days, &day_steps(&tally(rows), &[], window));
                    climb(&peaks(), &book).now.unwrap().height
                });
                json!(heights.collect::<Vec<_>>())
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let mut paths: Vec<_> = fs::read_dir(dir()).unwrap().map(|e| e.unwrap().path()).collect();
        paths.retain(|p| !p.ends_with("berge.json"));
        paths.sort();
        assert_eq!(paths.len(), 55);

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
    fn tage_bis_oben() {
        let peaks = peaks();
        let ascent = |peaks: &[Peak]| peaks.iter().map(Peak::ascent).sum::<u32>();
        let ways = [ascent(&peaks[..1]), ascent(&peaks[..12]), ascent(&peaks)];
        assert_eq!((peaks.len(), ways), (44, [524, 11_075, 95_836]));

        let days = |steps: u32| ways.map(|way| way.div_ceil(meters(steps)));
        assert_eq!(days(200)[0], 53);
        assert_eq!(days(1000)[..2], [14, 277]);
        assert_eq!(days(2000), [7, 139, 1198]);
        assert_eq!(days(4000), [5, 93, 799]);
        assert_eq!(days(6000), [4, 70, 599]);
        assert_eq!(days(10_000), [3, 62, 533]);
        assert_eq!(days(20_000), [3, 49, 417]);
    }

    #[test]
    fn staffel_bleibt_nach_dem_ausliefern_wie_sie_ist() {
        let shipped = ([(2_000, 8), (6_000, 4), (20_000, 1)], 200, 10);
        assert_eq!((TIERS, STEPS_PER_METER, MIN_METERS), shipped, "gespeicherte Wahlen stehen in Metern");
    }

    #[test]
    fn mehr_schritte_nie_weniger_meter_und_nie_doppelt() {
        for steps in 1..21_000 {
            assert!(meters(steps) <= meters(steps + 1), "{steps}");
            assert!(steps < 250 || meters(2 * steps) <= 2 * meters(steps) + 1, "{steps}");
        }
    }

    #[test]
    fn vierzig_bilder_unterwegs() {
        let ways: Vec<_> = peaks().iter().map(|p| stops(&p.heights, p.heights[0])).collect();
        let halfway = |ways: &[Vec<Stop>]| ways.iter().flatten().filter(|s| s.halfway).count();
        assert_eq!((ways.concat().len(), halfway(&ways)), (212, 59));
        assert_eq!(ways[..12].concat().len(), 37);
        assert!(ways.iter().all(|way| way.is_sorted_by_key(|s| s.height)));
    }

    #[test]
    fn noch_einmal_erst_wenn_alle_geschafft_sind() {
        let peaks = &peaks()[..2];
        let walked = |days: usize| day("2027-01-04").iter_days().take(days).map(|d| (d, 20_000)).collect::<Tally>();
        let today = day("2027-01-04");
        let mut book = Book { days: walked(3), picks: vec![] };
        for goal in ["brocken", "fichtelberg"] {
            book.picks.extend(choose(peaks, &book, goal, today));
            assert_eq!(choose(peaks, &book, "brocken", today), None, "{goal}");
        }
        book.days = walked(5);
        let again = choose(peaks, &book, "brocken", today).unwrap();
        assert_eq!(again.at, 825);
        book.picks.push(again);
        let Climb { now, begun, summits } = climb(peaks, &book);
        assert_eq!((now.unwrap().height, begun.len(), summits.len()), (617 + 325, 1, 2));
    }

    pub(crate) struct Dice(u64);

    impl Dice {
        pub(crate) fn roll(&mut self, sides: usize) -> usize {
            self.0 ^= self.0 << 13;
            self.0 ^= self.0 >> 7;
            self.0 ^= self.0 << 17;
            (self.0 >> 20) as usize % sides
        }
    }

    pub(crate) fn dice(seed: u64) -> Dice {
        Dice(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1)
    }

    fn reach(peaks: &[Peak], book: &Book) -> Vec<(usize, u32)> {
        let way = replay(peaks, book);
        let reach: Vec<_> = peaks.iter().map(|p| way.reach(&p.id)).collect();
        let used: u32 = peaks.iter().zip(&reach).map(|(p, (times, got))| *times as u32 * p.ascent() + got).sum();
        let whole = book.picks.iter().all(|p| !p.goal.is_empty());
        assert!(used == way.at || !whole && used > way.at, "{used} von {}", way.at);
        reach
    }

    fn not_lower(before: &[(usize, u32)], after: &[(usize, u32)]) -> bool {
        before.iter().zip(after).all(|(b, a)| b <= a)
    }

    // Uhr und Wege einer erfundenen Person, daneben das, was die App davon gespeichert hat
    struct Life {
        now: DateTime<Utc>,
        last_read: Option<NaiveDate>,
        truth: Tally,
        hikes: Vec<Hike>,
        book: Book,
        saved: Vec<Book>,
    }

    impl Life {
        fn today(&self) -> NaiveDate {
            self.now.with_timezone(&BERLIN).date_naive()
        }

        fn read(&mut self, dice: &mut Dice) {
            let Some(first) = self.book.picks.first().map(|p| p.on) else { return };
            let Some((from, to)) = span(self.today(), self.last_read, first) else { return };
            let mut counted = Tally::new();
            for (day, steps) in self.truth.range(from..=to) {
                match dice.roll(4) {
                    0 => {}
                    1 => drop(counted.insert(*day, *steps / 3)),
                    _ => drop(counted.insert(*day, *steps)),
                }
            }
            let fresh = day_steps(&counted, &self.hikes, (from, to));
            self.book.days = larger(&self.book.days, &fresh);
            self.last_read = Some(to);
        }

        fn turn(&mut self, peaks: &[Peak], dice: &mut Dice) {
            match dice.roll(12) {
                0..=2 => {
                    self.now += TimeDelta::hours(1 + dice.roll(30) as i64);
                    *self.truth.entry(self.today()).or_default() += dice.roll(9000) as u32;
                }
                3 => self.now += TimeDelta::days(dice.roll(50) as i64),
                4..=6 => self.read(dice),
                7 => {
                    let way = north(100.0 + dice.roll(4000) as f64);
                    self.hikes.push(Hike { started: self.now, tz: BERLIN, runs: vec![way] });
                }
                8 if !self.hikes.is_empty() => {
                    let gone = dice.roll(self.hikes.len());
                    self.hikes.remove(gone);
                }
                9 => {
                    let goal = &peaks[dice.roll(peaks.len())].id;
                    let pick = choose(peaks, &self.book, goal, self.today());
                    self.book.picks.extend(pick);
                }
                10 => self.saved.push(self.book.clone()),
                11 if !self.saved.is_empty() => {
                    let saved = self.saved[dice.roll(self.saved.len())].clone();
                    self.book = merge(peaks, self.book.clone(), saved.clone());
                    assert!(not_lower(&reach(peaks, &saved), &reach(peaks, &self.book)));
                    assert_eq!(merge(peaks, self.book.clone(), saved), self.book);
                    self.last_read = None;
                }
                _ => {}
            }
        }
    }

    fn life(start: &str) -> Life {
        let now = start.parse().unwrap();
        Life { now, last_read: None, truth: Tally::new(), hikes: vec![], book: Book::default(), saved: vec![] }
    }

    #[test]
    fn kein_berg_sinkt_je() {
        let all = peaks();
        let (mut summits, mut again) = (0, 0);
        for seed in 0..400 {
            let mut dice = dice(seed);
            // beide Umstellungen liegen in den ersten Wochen
            let start = ["2027-03-10T20:00:00Z", "2027-10-14T20:00:00Z"][seed as usize % 2];
            let peaks = &all[..[2, 5, 44][dice.roll(3)]];
            let mut other = life(start);
            (0..dice.roll(200)).for_each(|_| other.turn(peaks, &mut dice));
            let mut life = life(start);
            life.saved.push(other.book);
            let mut before = reach(peaks, &life.book);
            for turn in 0..250 {
                life.turn(peaks, &mut dice);
                let after = reach(peaks, &life.book);
                assert!(not_lower(&before, &after), "Lauf {seed}, Zug {turn}: {before:?} danach {after:?}");
                before = after;
            }
            summits += climb(peaks, &life.book).summits.len();
            again += before.iter().filter(|(times, _)| *times > 1).count();
        }
        assert!(summits > 400 && again > 50, "nur {summits} Gipfel, {again} mehrfach, der Test prüft zu wenig");
    }

    #[test]
    fn jede_reihenfolge_endet_auf_derselben_hoehe() {
        let peaks = peaks();
        let first = day("2027-03-20");
        let picks = vec![Pick { goal: "dom".into(), at: 0, on: first }];
        let mut dice = dice(7);
        for _ in 0..200 {
            let mut readings: Vec<Tally> = (0..12)
                .map(|_| (0..6).map(|_| (first + Days::new(dice.roll(16) as u64), dice.roll(9000) as u32)).collect())
                .collect();
            let mut ends = Vec::new();
            for _ in 0..5 {
                for i in (1..readings.len()).rev() {
                    readings.swap(i, dice.roll(i + 1));
                }
                let mut book = Book { days: Tally::new(), picks: picks.clone() };
                let mut height = 0;
                for reading in &readings {
                    book.days = larger(&book.days, reading);
                    let now = climb(&peaks, &book).now.unwrap();
                    assert!(now.height >= height);
                    height = now.height;
                }
                ends.push(book);
            }
            assert!(ends.iter().all(|book| *book == ends[0]));
        }
    }

    fn on_watzmann(days: &[(&str, u32)]) -> Book {
        let days = days.iter().map(|(on, steps)| (day(on), *steps)).collect();
        Book { days, picks: vec![Pick { goal: "watzmann".into(), at: 0, on: day("2027-01-04") }] }
    }

    #[test]
    fn fehlender_tag_laesst_den_gespeicherten_stehen() {
        let stored = on_watzmann(&[("2027-01-04", 2000), ("2027-01-05", 4000)]).days;
        let today = day("2027-01-06");
        let window = span(today, Some(day("2027-01-05")), day("2027-01-04")).unwrap();
        let counted = Tally::from([(day("2027-01-04"), 2000), (today, 1000)]);
        let fresh = day_steps(&counted, &[], window);
        assert_eq!(fresh, counted);
        let mut both = stored.clone();
        both.insert(today, 1000);
        assert_eq!(larger(&stored, &fresh), both);
        assert_eq!(larger(&stored, &day_steps(&Tally::new(), &[], window)), stored);
    }

    #[test]
    fn neues_handy_liegt_nie_unter_der_sicherung() {
        let saved = on_watzmann(&[("2027-01-04", 2000), ("2027-01-20", 6000), ("2027-03-01", 4000)]);
        let height = |book: &Book| climb(&peaks(), book).now.unwrap().height;
        assert_eq!(height(&saved), 670 + 80 + 160 + 120);

        let mut book = merge(&peaks(), Book::default(), saved.clone());
        let window = span(day("2027-03-10"), None, book.picks[0].on).unwrap();
        // der 20. Januar liegt vor dem Fenster, der 1. März kommt kleiner zurück
        let counted = [("2027-01-20", 9000), ("2027-02-20", 2000), ("2027-03-01", 500)];
        let counted = on_watzmann(&counted).days;
        book.days = larger(&book.days, &day_steps(&counted, &[], window));
        assert_eq!(height(&book), height(&saved) + 80);
    }

    #[test]
    fn aus_zwei_handys_bleibt_je_berg_der_weitere_stand() {
        let all = peaks();
        let (mut rewritten, mut second_round) = (0, 0);
        for seed in 0..600 {
            let mut dice = dice(seed + 1000);
            let peaks = &all[..[2, 5][dice.roll(2)]];
            let [phone, saved] = [(); 2].map(|()| {
                let mut life = life("2027-03-10T20:00:00Z");
                (0..60 + dice.roll(300)).for_each(|_| life.turn(peaks, &mut dice));
                life.book
            });
            let both = merge(peaks, phone.clone(), saved.clone());
            let sides = reach(peaks, &phone).into_iter().zip(reach(peaks, &saved));
            let now = replay(peaks, &both).current;
            for ((peak, (a, b)), after) in peaks.iter().zip(sides).zip(reach(peaks, &both)) {
                let further = a.max(b);
                let grows = now.as_ref() == Some(&peak.id);
                let fits = after == further || grows && after > further;
                assert!(fits, "Lauf {seed}, {}: {a:?} und {b:?} werden {after:?}", peak.id);
                second_round += usize::from(a != b && a.0.min(b.0) > 0);
            }
            assert_eq!(merge(peaks, both.clone(), saved.clone()), both, "Lauf {seed}");
            assert_eq!(merge(peaks, both.clone(), phone.clone()), both, "Lauf {seed}");
            rewritten += usize::from(both.picks != phone.picks && both.picks != saved.picks);
        }
        assert!(rewritten > 100 && second_round > 50, "{rewritten} neu geschrieben, {second_round} in zweiter Runde");
    }

    // derselbe Stand, nur zählt die Woche vor der Wahl mit
    fn with_old_days(book: &Book, dice: &mut Dice) -> Book {
        let first = book.picks[0].on;
        let old: Tally = (1..=7).map(|back| (first - Days::new(back), dice.roll(20_000) as u32)).collect();
        let more: u32 = old.values().copied().map(meters).sum();
        let mut picks = book.picks.clone();
        for i in 1..picks.len() {
            let from_zero = |p: &Pick| p.at == 0 && !p.goal.is_empty();
            let starts = from_zero(&book.picks[i]) && book.picks.get(i + 1).is_some_and(|next| next.goal.is_empty());
            let length = book.picks[i].goal.is_empty() && from_zero(&book.picks[i - 1]);
            if !starts && !length {
                picks[i].at += more;
            }
        }
        Book { days: larger(&book.days, &old), picks }
    }

    #[test]
    fn alte_tage_vor_der_wahl_aendern_nirgends_etwas() {
        let all = peaks();
        let (mut switched, mut rewritten) = (0, 0);
        for seed in 0..600 {
            let mut dice = dice(seed + 5000);
            let peaks = &all[..[2, 5][dice.roll(2)]];
            let [mut phone, saved, other] = [(); 3].map(|()| {
                let mut life = life("2027-03-10T20:00:00Z");
                (0..60 + dice.roll(200)).for_each(|_| life.turn(peaks, &mut dice));
                life.book
            });
            if [&phone, &saved, &other].iter().any(|book| book.picks.is_empty()) {
                continue;
            }
            if seed % 2 == 0 {
                phone = merge(peaks, phone, other);
            }
            let stored = with_old_days(&phone, &mut dice);
            assert_eq!(climb(peaks, &stored), climb(peaks, &phone), "Lauf {seed}");

            let today = day("2028-06-01");
            for peak in peaks {
                let mut later = [&phone, &stored].map(Book::clone);
                for book in &mut later {
                    book.picks.extend(choose(peaks, book, &peak.id, today));
                    book.days.insert(today, 6000);
                }
                assert_eq!(climb(peaks, &later[1]), climb(peaks, &later[0]), "Lauf {seed}, {}", peak.id);
            }

            let clean = merge(peaks, phone.clone(), saved.clone());
            let both = merge(peaks, stored.clone(), with_old_days(&saved, &mut dice));
            assert_eq!((climb(peaks, &both), &both.picks), (climb(peaks, &clean), &clean.picks), "Lauf {seed}");
            assert_eq!(merge(peaks, both.clone(), stored), both, "Lauf {seed}");
            switched += usize::from(phone.picks.len() > 1);
            rewritten += usize::from(phone.picks.iter().any(|p| p.goal.is_empty()));
        }
        assert!(switched > 200 && rewritten > 20, "{switched} gewechselt, {rewritten} neu geschrieben");
    }

    #[test]
    fn dieselbe_sicherung_zweimal_aendert_nichts() {
        let peaks = peaks();
        let watzmann = on_watzmann(&[("2027-01-04", 2000)]);
        let pick = Pick { goal: "brocken".into(), at: 0, on: day("2027-01-12") };
        let brocken = Book { days: Tally::from([(day("2027-01-12"), 2000)]), picks: vec![pick] };
        let mut book = merge(&peaks, brocken, watzmann.clone());
        let once = climb(&peaks, &book);
        assert_eq!(once.begun, [("brocken".into(), 617 + 160), ("watzmann".into(), 670 + 80)]);
        for _ in 0..3 {
            book = merge(&peaks, book, watzmann.clone());
            assert_eq!(climb(&peaks, &book), once);
        }
        book.picks.extend(choose(&peaks, &book, "watzmann", day("2027-01-13")));
        book.days.insert(day("2027-01-13"), 1000);
        assert_eq!(climb(&peaks, &book).now.unwrap().height, 670 + 80 + 40);
        assert_eq!(merge(&peaks, book.clone(), watzmann), book);
    }
}
