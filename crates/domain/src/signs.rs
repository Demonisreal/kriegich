use std::cmp::Reverse;
use std::collections::HashMap;

use chrono::{Days, NaiveDate};

use crate::motivation::{self, DayStatus, EventKind};
use crate::stats::StatsInput;

pub const WINDOW: u64 = 7;
pub const TRY_DAYS: u64 = 90;
pub const TRY_MIN_ENTRIES: u32 = 28;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SignKind {
    Own,
    Left,
    Anxious,
    DriveLow,
    MoodLow,
    SleepShort,
    SleepLong,
    Elevated,
    Silent,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sign {
    pub id: String,
    pub kind: SignKind,
    pub bound: Option<u32>,
    pub days: u32,
    pub from: NaiveDate,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SignDay {
    pub sign_id: String,
    pub day: NaiveDate,
    pub yes: bool,
}

#[derive(Debug, Clone, Copy)]
pub struct SignInput<'a> {
    pub stats: &'a StatsInput,
    pub traces: &'a [NaiveDate],
    pub own: &'a [SignDay],
    pub small: &'a [NaiveDate],
    pub signs: &'a [Sign],
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SignHit {
    pub id: String,
    pub hits: u32,
    pub entries: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Answered {
    pub any: Option<NaiveDate>,
    pub high: Option<NaiveDate>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Notice {
    High(SignHit),
    Together(Vec<SignHit>),
    Silent { id: String, days: u32 },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Tries {
    pub count: Option<u32>,
    pub thin: Vec<String>,
}

fn statuses(stats: &StatsInput) -> HashMap<NaiveDate, DayStatus> {
    let days = motivation::day_statuses(&stats.motivation());
    stats.first_day.min(stats.today).iter_days().zip(days).collect()
}

fn counts(input: &SignInput, statuses: &HashMap<NaiveDate, DayStatus>, sign: &Sign, day: NaiveDate) -> Option<bool> {
    let stats = input.stats;
    let empty = !input.traces.contains(&day);
    let sleep = || stats.sleep.iter().find(|s| s.day == day).map(|s| s.minutes);
    match sign.kind {
        SignKind::Own => input.own.iter().find(|o| o.sign_id == sign.id && o.day == day).map(|o| o.yes),
        SignKind::Anxious if empty => None,
        SignKind::Anxious => {
            let bound = sign.bound?;
            Some(stats.anxiety.iter().any(|a| a.day == day && u32::from(a.strength) >= bound))
        }
        SignKind::SleepShort => Some(sleep()? < sign.bound?),
        SignKind::SleepLong => Some(sleep()? > sign.bound?),
        SignKind::DriveLow => {
            let drive = stats.moods.iter().find(|m| m.day == day)?.drive?;
            Some(u32::from(drive) <= sign.bound?)
        }
        SignKind::MoodLow => {
            let mood = stats.moods.iter().find(|m| m.day == day)?.mood?;
            Some(u32::from(mood) <= sign.bound?)
        }
        SignKind::Elevated => stats.elevated.iter().find(|e| e.day == day).map(|e| e.yes),
        SignKind::Left => {
            let off = stats.events.iter().any(|ev| ev.for_day == day && ev.kind != EventKind::Rescue);
            if empty || off || input.small.contains(&day) {
                return None;
            }
            match statuses.get(&day)? {
                DayStatus::Missed | DayStatus::Rescued => {
                    let (mut due, mut done) = (false, false);
                    for t in &stats.tasks {
                        let days: Vec<NaiveDate> = t.facts.done.iter().map(|dd| dd.day).collect();
                        due |= motivation::counts_on(&t.facts, &days, day);
                        done |= days.contains(&day);
                    }
                    // war nur ein Medikament offen, sagt der Tag nichts über den Alltag
                    (due || done).then_some(!done)
                }
                DayStatus::Reached => Some(false),
                _ => None,
            }
        }
        SignKind::Silent => Some(empty),
    }
}

fn notice_on(
    input: &SignInput,
    statuses: &HashMap<NaiveDate, DayStatus>,
    today: NaiveDate,
    need: u32,
) -> Option<Notice> {
    let closed = input.stats.span(today.pred_opt()?);
    let back = |sign: &Sign| {
        let from = sign.from;
        closed.iter().rev().copied().take_while(move |d| from <= *d)
    };
    let hit = |sign: &Sign| {
        let days: Vec<bool> =
            back(sign).take(WINDOW as usize).filter_map(|d| counts(input, statuses, sign, d)).collect();
        let hits = days.iter().filter(|yes| **yes).count() as u32;
        (1..=hits).contains(&sign.days).then(|| SignHit { id: sign.id.clone(), hits, entries: days.len() as u32 })
    };

    if let Some(high) = input.signs.iter().filter(|s| s.kind == SignKind::Elevated).find_map(hit) {
        return Some(Notice::High(high));
    }
    let silent = input.signs.iter().filter(|s| s.kind == SignKind::Silent).find_map(|sign| {
        let days = back(sign).take_while(|d| !input.traces.contains(d)).count() as u32;
        (1..=days).contains(&sign.days).then(|| Notice::Silent { id: sign.id.clone(), days })
    });
    if silent.is_some() {
        return silent;
    }
    let others: Vec<&Sign> =
        input.signs.iter().filter(|s| !matches!(s.kind, SignKind::Elevated | SignKind::Silent)).collect();
    let mut hits: Vec<SignHit> = others.iter().copied().filter_map(hit).collect();
    if hits.is_empty() || hits.len() < others.len().min(need as usize) {
        return None;
    }
    hits.sort_by_key(|h| Reverse(h.hits));
    Some(Notice::Together(hits))
}

fn resting(day: NaiveDate, answered: Option<NaiveDate>, rest: u32) -> bool {
    answered.is_some_and(|d| (day - d).num_days() < rest.into())
}

// „Aufgedreht“ ruht nur nach einer Antwort darauf, sonst verdeckt es ein „Nein danke“ zu etwas anderem
fn silenced(notice: &Notice, day: NaiveDate, answered: Answered, rest: u32) -> bool {
    let last = if matches!(notice, Notice::High(_)) { answered.high } else { answered.any };
    resting(day, last, rest)
}

pub fn notice(input: &SignInput, need: u32, rest: u32, answered: Answered) -> Option<Notice> {
    let today = input.stats.today;
    notice_on(input, &statuses(input.stats), today, need).filter(|n| !silenced(n, today, answered, rest))
}

pub fn tries(input: &SignInput, need: u32, rest: u32) -> Tries {
    let today = input.stats.today;
    let start = today - Days::new(TRY_DAYS);
    let signs: Vec<Sign> = input.signs.iter().map(|s| Sign { from: start, ..s.clone() }).collect();
    let input = SignInput { signs: &signs, ..*input };
    let statuses = statuses(input.stats);

    let span: Vec<NaiveDate> = input.stats.span(today).into_iter().filter(|d| start <= *d && *d < today).collect();
    let thin: Vec<String> = signs
        .iter()
        .filter(|s| (span.iter().filter_map(|d| counts(&input, &statuses, s, *d)).count() as u32) < TRY_MIN_ENTRIES)
        .map(|s| s.id.clone())
        .collect();
    if !thin.is_empty() {
        return Tries { count: None, thin };
    }

    let (mut count, mut answered) = (0, Answered::default());
    for day in start.iter_days().skip(1).take(TRY_DAYS as usize) {
        let Some(shown) = notice_on(&input, &statuses, day, need) else { continue };
        if silenced(&shown, day, answered, rest) {
            continue;
        }
        count += 1;
        answered.any = Some(day);
        if matches!(shown, Notice::High(_)) {
            answered.high = Some(day);
        }
    }
    Tries { count: Some(count), thin }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::{Path, PathBuf};

    use chrono::NaiveTime;
    use serde::Deserialize;
    use serde_json::{Map, Value, json};

    use super::*;
    use crate::local_day;
    use crate::motivation::tests::{day, local};
    use crate::stats::tests::CaseInput as CaseStats;
    use crate::stats::{AnxietyFact, MoodDay};

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        input: CaseInput,
        need: u32,
        rest: u32,
        last_answer: Option<String>,
        #[serde(default)]
        last_high: Option<String>,
        expect: Map<String, Value>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseInput {
        stats: CaseStats,
        traces: Vec<String>,
        #[serde(default)]
        own: Vec<CaseSignDay>,
        #[serde(default)]
        small: Vec<String>,
        signs: Vec<CaseSign>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseSignDay {
        sign_id: String,
        day: String,
        yes: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseSign {
        id: String,
        kind: String,
        bound: Option<u32>,
        days: u32,
        from: String,
    }

    struct Facts {
        stats: StatsInput,
        traces: Vec<NaiveDate>,
        own: Vec<SignDay>,
        small: Vec<NaiveDate>,
        signs: Vec<Sign>,
    }

    impl Facts {
        fn input(&self) -> SignInput<'_> {
            SignInput {
                stats: &self.stats,
                traces: &self.traces,
                own: &self.own,
                small: &self.small,
                signs: &self.signs,
            }
        }
    }

    impl CaseInput {
        fn facts(&self) -> Facts {
            Facts {
                stats: self.stats.to_input(),
                traces: self.traces.iter().map(|d| day(d)).collect(),
                own: self
                    .own
                    .iter()
                    .map(|o| SignDay { sign_id: o.sign_id.clone(), day: day(&o.day), yes: o.yes })
                    .collect(),
                small: self.small.iter().map(|d| day(d)).collect(),
                signs: self
                    .signs
                    .iter()
                    .map(|s| Sign {
                        id: s.id.clone(),
                        kind: kind(&s.kind),
                        bound: s.bound,
                        days: s.days,
                        from: day(&s.from),
                    })
                    .collect(),
            }
        }
    }

    /// Namen wie `SignKind` in der DB
    fn kind(name: &str) -> SignKind {
        match name {
            "own" => SignKind::Own,
            "left" => SignKind::Left,
            "anxious" => SignKind::Anxious,
            "driveLow" => SignKind::DriveLow,
            "moodLow" => SignKind::MoodLow,
            "sleepShort" => SignKind::SleepShort,
            "sleepLong" => SignKind::SleepLong,
            "elevated" => SignKind::Elevated,
            "silent" => SignKind::Silent,
            other => panic!("unbekannte Art: {other}"),
        }
    }

    fn notice_json(notice: &Notice) -> Value {
        let hit = |h: &SignHit| json!({ "id": h.id, "hits": h.hits, "entries": h.entries });
        match notice {
            Notice::High(h) => json!({ "high": hit(h) }),
            Notice::Together(hits) => json!({ "together": hits.iter().map(hit).collect::<Vec<_>>() }),
            Notice::Silent { id, days } => json!({ "silent": { "id": id, "days": days } }),
        }
    }

    fn read(path: &Path) -> Case {
        serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{}: {e}", path.display()))
    }

    fn dir() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/signs")
    }

    fn fixture(name: &str) -> Facts {
        read(&dir().join(format!("{name}.json"))).input.facts()
    }

    #[test]
    fn alle_fixtures() {
        let mut paths: Vec<_> = fs::read_dir(dir()).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 59);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case = read(path);
            let facts = case.input.facts();
            let input = facts.input();
            assert!(!case.expect.is_empty(), "{name}: nichts erwartet");
            for (key, want) in &case.expect {
                let have = match key.as_str() {
                    "notice" => {
                        let last = Answered {
                            any: case.last_answer.as_deref().map(day),
                            high: case.last_high.as_deref().map(day),
                        };
                        notice(&input, case.need, case.rest, last).as_ref().map(notice_json).into()
                    }
                    "tries" => {
                        let tries = tries(&input, case.need, case.rest);
                        json!({ "count": tries.count, "thin": tries.thin })
                    }
                    other => panic!("{name}: unbekanntes Feld {other}"),
                };
                if have != *want {
                    fails.push(format!("{name} ({}): {key} ist {have}, erwartet {want}", case.fall));
                }
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    /// Antrieb 1 an den letzten `n` Tagen vor heute, gesetzt ist nur `driveLow` an 4 Tagen
    fn low_drive(n: usize) -> Facts {
        let mut facts = fixture("02_eines_reicht");
        facts.stats.first_day = day("2026-01-01");
        facts.traces = facts.stats.today.pred_opt().unwrap().iter_days().rev().take(n).collect();
        facts.stats.moods =
            facts.traces.iter().map(|d| MoodDay { day: *d, mood: None, drive: Some(1), word: None }).collect();
        facts.signs.truncate(1);
        facts
    }

    #[test]
    fn probe_ab_28_tagen_mit_eintrag() {
        let thin = tries(&low_drive(27).input(), 1, 14);
        assert_eq!(thin, Tries { count: None, thin: vec!["antrieb".into()] });
        // erster Hinweis nach vier Tagen, der zweite vierzehn Tage später
        assert_eq!(tries(&low_drive(28).input(), 1, 14), Tries { count: Some(2), thin: vec![] });
    }

    #[test]
    fn probe_rechnet_genau_90_tage_und_ohne_from() {
        let mut facts = low_drive(90);
        assert_eq!(tries(&facts.input(), 1, 14).count, Some(7));
        facts.signs[0].from = facts.stats.today;
        assert_eq!(tries(&facts.input(), 1, 14).count, Some(7));
        // lädt Dart wegen eines alten Zeichens weiter zurück, bleibt die Zahl gleich
        let mut older = low_drive(200);
        older.stats.from = day("2026-06-01");
        assert_eq!(tries(&older.input(), 1, 14).count, Some(7));
        assert_eq!(tries(&older.input(), 1, 30).count, Some(3));
        // der dritte fällt genau auf heute
        assert_eq!(tries(&older.input(), 1, 43).count, Some(3));
    }

    #[test]
    fn probe_zaehlt_eintraege_nur_von_gestern_bis_vor_90_tagen() {
        let mut facts = low_drive(27);
        facts.stats.from = day("2026-06-01");
        for outside in ["2026-12-22", "2026-09-22"] {
            facts.stats.moods.push(MoodDay { day: day(outside), mood: None, drive: Some(1), word: None });
        }
        assert_eq!(tries(&facts.input(), 1, 14).thin, ["antrieb"]);
        facts.stats.moods.push(MoodDay { day: day("2026-09-23"), mood: None, drive: Some(1), word: None });
        assert_eq!(tries(&facts.input(), 1, 14), Tries { count: Some(2), thin: vec![] });
    }

    #[test]
    fn probe_ohne_treffer_und_ohne_zeichen() {
        let mut facts = low_drive(90);
        facts.signs[0].bound = Some(0);
        assert_eq!(tries(&facts.input(), 1, 14).count, Some(0));
        facts.signs.clear();
        assert_eq!(tries(&facts.input(), 1, 14), Tries { count: Some(0), thin: vec![] });
    }

    #[test]
    fn ohne_antwort_bleibt_der_hinweis_solange_er_stimmt() {
        let mut facts = low_drive(10);
        for today in day("2026-12-22").iter_days().take(4) {
            facts.stats.today = today;
            assert!(notice(&facts.input(), 1, 14, Answered::default()).is_some(), "{today}");
        }
        facts.stats.today = day("2026-12-26");
        assert_eq!(notice(&facts.input(), 1, 14, Answered::default()), None);
    }

    #[test]
    fn luecken_loesen_ausser_silent_nie_etwas_aus() {
        let mut facts = fixture("03_beide_zusammen");
        facts.stats.moods.clear();
        facts.stats.sleep.clear();
        let measured =
            ["own", "left", "anxious", "driveLow", "moodLow", "sleepShort", "sleepLong", "elevated"].map(kind);
        for traces in [vec![], facts.traces.clone()] {
            facts.traces = traces;
            for kind in measured {
                facts.signs = vec![Sign { id: "x".into(), kind, bound: Some(5), days: 1, from: day("2026-11-01") }];
                assert_eq!(notice(&facts.input(), 1, 14, Answered::default()), None, "{kind:?}");
            }
        }
    }

    #[test]
    fn gerettet_zaehlt_wie_verpasst() {
        let facts = fixture("31_left_verpasst_und_gerettet");
        assert_eq!(statuses(&facts.stats)[&day("2026-12-18")], DayStatus::Rescued);
        assert_eq!(statuses(&facts.stats)[&day("2026-12-19")], DayStatus::Missed);
    }

    #[test]
    fn nachts_vor_der_tagesgrenze_zaehlt_zum_vortag() {
        let tz = chrono_tz::Europe::Berlin;
        let four = NaiveTime::from_hms_opt(4, 0, 0).unwrap();
        let mut facts = fixture("16_anxious_leerer_tag");
        facts.signs[0].days = 1;
        let mut hits_at = |time: &str| {
            let at = local(tz, time);
            let day = local_day(at, tz, four);
            facts.stats.anxiety =
                vec![AnxietyFact { day, at, strength: 7, minutes: None, trigger: None, helped: None, after: None }];
            facts.traces = vec![day];
            notice(&facts.input(), 1, 14, Answered::default())
        };
        assert!(hits_at("2026-12-22T03:59").is_some());
        assert_eq!(hits_at("2026-12-22T04:00"), None);
        assert_eq!(hits_at("2026-12-15T03:59"), None);
        assert!(hits_at("2026-12-15T04:00").is_some());
    }
}
