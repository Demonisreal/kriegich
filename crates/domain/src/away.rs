use std::iter;

use chrono::NaiveDate;

use crate::repeat::{self, Due, Repeat};

// alle 90 Tage ist der längste Rhythmus
const LONGEST_ROUND: usize = 90;

/// Verschoben: ab `from` nicht fällig und ab `to` wieder dran, ohne `to` weggelegt.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Away {
    pub from: NaiveDate,
    pub to: Option<NaiveDate>,
}

impl Away {
    pub fn covers(&self, day: NaiveDate) -> bool {
        self.from <= day && self.to.is_none_or(|to| day < to)
    }
}

/// Was zu speichern ist und was „Rückgängig“ dafür braucht, `row` zählt in der übergebenen Liste.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Shift {
    /// „Rückgängig“ löscht die Zeile
    New(Away),
    /// „Rückgängig“ setzt `was` wieder ein
    Moved { row: usize, now: Away, was: Away },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DueInfo {
    pub due: Due,
    pub last_done: Option<NaiveDate>,
    /// bei `EveryNDays` und bei verschobenen, weggelegte haben keinen
    pub next_day: Option<NaiveDate>,
    pub put_away: bool,
}

pub fn can_shift(repeat: Repeat) -> bool {
    matches!(repeat, Repeat::Once | Repeat::EveryNDays(_) | Repeat::PerWeek(_))
}

/// Wie `repeat::due_on`, nur ist an verschobenen Tagen nichts offen. Erledigt bleibt erledigt.
pub fn due_on(repeat: Repeat, start: NaiveDate, day: NaiveDate, done: &[NaiveDate], aways: &[Away]) -> Due {
    match repeat::due_on(repeat, start, day, done) {
        Due::Open if aways.iter().any(|a| a.covers(day)) => Due::NotToday,
        due => due,
    }
}

pub fn due_info(repeat: Repeat, start: NaiveDate, day: NaiveDate, done: &[NaiveDate], aways: &[Away]) -> DueInfo {
    let info = repeat::due_info(repeat, start, day, done);
    let due = due_on(repeat, start, day, done, aways);
    let away_on = |d: NaiveDate| aways.iter().find(|a| a.covers(d));
    let Some(mut away) = away_on(day) else {
        return DueInfo { due, last_done: info.last_done, next_day: info.next_day, put_away: false };
    };
    while let Some(next) = away.to.and_then(away_on) {
        away = next;
    }
    let so_far: Vec<NaiveDate> = done.iter().copied().filter(|d| *d <= day).collect();
    // vorher erledigt kann der Rhythmus auch erst nach `to` wieder dran sein
    let next_day = away.to.and_then(|to| {
        let mut ahead = to.iter_days().take(LONGEST_ROUND);
        ahead.find(|d| due_on(repeat, start, *d, &so_far, aways) == Due::Open)
    });
    let over = repeat == Repeat::Once && info.last_done.is_some();
    DueInfo { due, last_done: info.last_done, next_day, put_away: away.to.is_none() && !over }
}

// `from` rückt nur vor, wenn es nach einer Reise nach Westen in der Zukunft liegt, sonst wären Tage davor verpasst
fn move_end(aways: &[Away], today: NaiveDate, to: Option<NaiveDate>) -> Vec<Shift> {
    let reaching = aways.iter().enumerate().filter(|(_, a)| a.to.is_none_or(|end| end > today));
    let ends = iter::once(to).chain(iter::repeat(Some(today)));
    reaching
        .zip(ends)
        .map(|((row, &was), to)| Shift::Moved { row, now: Away { from: was.from.min(today), to }, was })
        .collect()
}

/// „Verschieben“ auf `to`, ohne `to` „Weglegen“.
pub fn shift(aways: &[Away], today: NaiveDate, to: Option<NaiveDate>) -> Vec<Shift> {
    let steps = move_end(aways, today, to);
    if steps.is_empty() { vec![Shift::New(Away { from: today, to })] } else { steps }
}

/// „Zurückholen“, auch wenn sich die Wiederholung ändert. Leer, wenn nichts verschoben ist.
pub fn fetch_back(aways: &[Away], today: NaiveDate) -> Vec<Shift> {
    move_end(aways, today, Some(today))
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::fs;
    use std::path::Path;

    use chrono::{NaiveTime, TimeZone, Utc};
    use serde::Deserialize;

    use super::*;
    use crate::local_day;
    use crate::motivation::tests::day;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        repeat: CaseRepeat,
        start: String,
        #[serde(default)]
        done: Vec<String>,
        #[serde(default)]
        aways: Vec<CaseAway>,
        #[serde(default)]
        taps: Vec<Tap>,
        expect: Expect,
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "snake_case")]
    enum CaseRepeat {
        Once,
        Daily,
        PerWeek(u8),
        EveryNDays(u16),
    }

    type CaseAway = (String, Option<String>);

    #[derive(Deserialize)]
    #[serde(rename_all = "snake_case")]
    enum Tap {
        Shift { on: String, to: String },
        PutAway { on: String },
        FetchBack { on: String },
        Undo,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Expect {
        /// so stehen die Zeilen nach allen `taps` da
        aways: Option<Vec<CaseAway>>,
        #[serde(default)]
        due: BTreeMap<String, String>,
        /// Tag, dann `next_day` und `put_away`
        #[serde(default)]
        info: BTreeMap<String, (Option<String>, bool)>,
    }

    fn rows(aways: &[CaseAway]) -> Vec<Away> {
        aways.iter().map(|(from, to)| Away { from: day(from), to: to.as_deref().map(day) }).collect()
    }

    fn save(aways: &mut Vec<Away>, step: Shift) {
        match step {
            Shift::New(away) => aways.push(away),
            Shift::Moved { row, now, .. } => aways[row] = now,
        }
    }

    fn undo(aways: &mut Vec<Away>, step: Shift) {
        match step {
            Shift::New(_) => drop(aways.pop()),
            Shift::Moved { row, was, .. } => aways[row] = was,
        }
    }

    fn tapped(mut aways: Vec<Away>, taps: &[Tap]) -> Vec<Away> {
        let mut last = Vec::new();
        for tap in taps {
            let steps = match tap {
                Tap::Shift { on, to } => shift(&aways, day(on), Some(day(to))),
                Tap::PutAway { on } => shift(&aways, day(on), None),
                Tap::FetchBack { on } => fetch_back(&aways, day(on)),
                Tap::Undo => {
                    last.drain(..).for_each(|step| undo(&mut aways, step));
                    continue;
                }
            };
            steps.iter().for_each(|step| save(&mut aways, *step));
            last = steps;
        }
        aways
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/away");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 42);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let repeat = match case.repeat {
                CaseRepeat::Once => Repeat::Once,
                CaseRepeat::Daily => Repeat::Daily,
                CaseRepeat::PerWeek(n) => Repeat::PerWeek(n),
                CaseRepeat::EveryNDays(n) => Repeat::EveryNDays(n),
            };
            let (start, done) = (day(&case.start), case.done.iter().map(|d| day(d)).collect::<Vec<_>>());
            let aways = tapped(rows(&case.aways), &case.taps);
            let fall = format!("{name} ({})", case.fall);
            if let Some(want) = case.expect.aways.map(|a| rows(&a))
                && aways != want
            {
                fails.push(format!("{fall}: Zeilen sind {aways:?}, erwartet {want:?}"));
            }
            for (on, want) in &case.expect.due {
                let have = format!("{:?}", due_on(repeat, start, day(on), &done, &aways));
                if have != *want {
                    fails.push(format!("{fall}: {on} ist {have}, erwartet {want}"));
                }
            }
            for (on, (next, put_away)) in &case.expect.info {
                let info = due_info(repeat, start, day(on), &done, &aways);
                if (info.next_day, info.put_away) != (next.as_deref().map(day), *put_away) {
                    fails.push(format!("{fall}: {on} ist {info:?}, erwartet {next:?}, {put_away}"));
                }
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn nur_was_am_neuen_tag_wieder_dran_waere() {
        for repeat in [Repeat::Once, Repeat::EveryNDays(3), Repeat::PerWeek(2)] {
            assert!(can_shift(repeat), "{repeat:?}");
        }
        for repeat in [Repeat::Daily, Repeat::Weekdays(1), Repeat::Loose(7)] {
            assert!(!can_shift(repeat), "{repeat:?}");
        }
    }

    #[test]
    fn ohne_zeilen_wie_repeat() {
        let start = day("2026-12-01");
        let done = [day("2026-12-03"), day("2026-12-09")];
        let rules = [
            Repeat::Once,
            Repeat::Daily,
            Repeat::Weekdays(0b1001),
            Repeat::PerWeek(1),
            Repeat::EveryNDays(3),
            Repeat::Loose(3),
        ];
        for repeat in rules {
            for d in day("2026-11-29").iter_days().take(20) {
                let plain = repeat::due_info(repeat, start, d, &done);
                let info = due_info(repeat, start, d, &done, &[]);
                assert_eq!((info.due, info.last_done, info.next_day), (plain.due, plain.last_done, plain.next_day));
                assert!(!info.put_away);
            }
        }
    }

    #[test]
    fn um_kurz_vor_vier_zaehlt_noch_der_vortag() {
        let four = NaiveTime::from_hms_opt(4, 0, 0).unwrap();
        let berlin = chrono_tz::Europe::Berlin;
        // 02:59 und 03:00 UTC sind im Winter 03:59 und 04:00
        let [before, after] = [(2, 59), (3, 0)]
            .map(|(h, m)| local_day(Utc.with_ymd_and_hms(2026, 12, 22, h, m, 0).unwrap(), berlin, four));
        let to = Some(day("2026-12-24"));
        assert_eq!(shift(&[], before, to), [Shift::New(Away { from: day("2026-12-21"), to })]);
        assert_eq!(shift(&[], after, to), [Shift::New(Away { from: day("2026-12-22"), to })]);
        // die Zeile bis heute ist um 04:00 abgelaufen und wird nicht noch einmal verlängert
        let row = [Away { from: day("2026-12-20"), to: Some(day("2026-12-22")) }];
        assert_eq!(shift(&row, before, to), [Shift::Moved { row: 0, now: Away { to, ..row[0] }, was: row[0] }]);
        assert_eq!(shift(&row, after, to), [Shift::New(Away { from: day("2026-12-22"), to })]);
    }
}
