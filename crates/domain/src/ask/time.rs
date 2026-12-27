use std::ops::Range;

use chrono::{Datelike, Days, Months, NaiveDate};

use super::Span;
use super::names::{Token, among};

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Time {
    pub at: Range<usize>,
    pub back: Option<Span>,
    pub ahead: Option<Span>,
    pub night: bool,
}

type Both = (Option<Span>, Option<Span>);

const PAST: &str = "letzte letzten letzter letztes letztem vorige vorigen voriger voriges vergangene vergangenen \
    vergangener vergangenes";
const THIS: &str = "diese diesen dieser dieses diesem";
const COMING: &str = "nächste nächsten nächster nächstes nächstem kommende kommenden kommender kommendes";
const WEEKDAYS: [&str; 7] = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag Sonnabend", "Sonntag"];
const MONTHS: [&str; 12] = [
    "Januar",
    "Februar",
    "März",
    "April",
    "Mai",
    "Juni",
    "Juli",
    "August",
    "September",
    "Oktober",
    "November",
    "Dezember",
];
const NAMESAKES: &str = "April Mai Juni Juli August Sommer Herbst Winter";
const SEASONS: [(&str, u32); 4] = [("Frühling Frühjahr", 3), ("Sommer", 6), ("Herbst", 9), ("Winter", 12)];
const COUNTS: [&str; 12] = [
    "ein eine einen einem einer",
    "zwei",
    "drei",
    "vier",
    "fünf",
    "sechs",
    "sieben",
    "acht",
    "neun",
    "zehn",
    "elf",
    "zwölf",
];

#[derive(Clone, Copy, PartialEq, Eq)]
enum Unit {
    Day,
    Week,
    Month,
    Year,
}

fn unit(key: &str) -> Option<Unit> {
    match key {
        "tag" | "tage" | "tagen" => Some(Unit::Day),
        "woche" | "wochen" => Some(Unit::Week),
        "monat" | "monate" | "monaten" | "monats" => Some(Unit::Month),
        "jahr" | "jahre" | "jahren" | "jahres" => Some(Unit::Year),
        _ => None,
    }
}

fn plural(key: &str) -> bool {
    matches!(key, "wochen" | "monate" | "monaten" | "jahre" | "jahren")
}

fn count(key: &str) -> Option<i32> {
    let word = COUNTS.iter().position(|words| among(words, key)).map(|at| at as i32 + 1);
    word.or_else(|| key.parse().ok().filter(|n| (1..=999).contains(n)))
}

fn year(key: &str) -> Option<i32> {
    key.parse().ok().filter(|y| key.len() == 4 && (1990..2100).contains(y))
}

fn listed(lists: &[&str], key: &str) -> Option<u32> {
    lists.iter().position(|words| among(words, key)).map(|at| at as u32)
}

fn shifted(day: NaiveDate, days: i64) -> Option<NaiveDate> {
    day.checked_add_signed(chrono::TimeDelta::try_days(days)?)
}

fn months(day: NaiveDate, by: i32) -> Option<NaiveDate> {
    let step = Months::new(by.unsigned_abs());
    if by < 0 { day.checked_sub_months(step) } else { day.checked_add_months(step) }
}

fn whole(unit: Unit, by: i32, today: NaiveDate) -> Option<Span> {
    let monday = today.week(chrono::Weekday::Mon).first_day();
    let (from, next) = match unit {
        Unit::Day => (shifted(today, by.into())?, shifted(today, i64::from(by) + 1)?),
        Unit::Week => (shifted(monday, 7 * i64::from(by))?, shifted(monday, 7 * i64::from(by) + 7)?),
        Unit::Month => (months(today.with_day(1)?, by)?, months(today.with_day(1)?, by + 1)?),
        Unit::Year => {
            let first = |y| NaiveDate::from_ymd_opt(y, 1, 1);
            (first(today.year() + by)?, first(today.year() + by + 1)?)
        }
    };
    Some(Span { from, to: next.pred_opt()? })
}

fn both(span: Option<Span>, today: NaiveDate) -> Both {
    let back = span.filter(|s| s.from <= today).map(|s| Span { to: s.to.min(today), ..s });
    let ahead = span.filter(|s| s.to >= today).map(|s| Span { from: s.from.max(today), ..s });
    (back, ahead)
}

fn nearest(spans: impl Iterator<Item = Span> + Clone, today: NaiveDate) -> Both {
    let back = spans.clone().filter(|s| s.from <= today).last();
    let ahead = spans.into_iter().find(|s| s.to >= today);
    (both(back, today).0, both(ahead, today).1)
}

fn one(day: Option<NaiveDate>) -> Option<Span> {
    day.map(|day| Span { from: day, to: day })
}

fn run(year: i32, month: u32, length: i32) -> Option<Span> {
    let from = NaiveDate::from_ymd_opt(year, month, 1)?;
    Some(Span { from, to: months(from, length)?.pred_opt()? })
}

fn stretch(words: &[Token], month: u32, length: i32, past: bool, today: NaiveDate) -> (usize, Both) {
    if let Some(y) = words.first().and_then(|w| year(&w.key)) {
        return (1, both(run(y, month, length), today));
    }
    let years = today.year() - 2..=today.year() + 2;
    let mut spans = years.filter_map(move |y| run(y, month, length));
    if past {
        return (0, (spans.rfind(|s| s.to < today), None));
    }
    (0, nearest(spans, today))
}

fn date(words: &[Token], on: bool, today: NaiveDate) -> Option<(usize, Both)> {
    let day: u32 = words.first()?.key.parse().ok().filter(|d| (1..=31).contains(d))?;
    let second = words.get(1)?;
    let named = listed(&MONTHS, &second.key).map(|m| m + 1);
    let numbered = || second.key.parse().ok().filter(|m| words[0].dot && (on || second.dot) && (1..=12).contains(m));
    let month = named.or_else(numbered)?;
    let short = |w: &Token| w.key.parse().ok().filter(|_| w.key.len() == 2 && second.dot).map(|y: i32| 2000 + y);
    if let Some(y) = words.get(2).and_then(|w| year(&w.key).or_else(|| short(w))) {
        return Some((3, both(one(NaiveDate::from_ymd_opt(y, month, day)), today)));
    }
    let days = (today.year() - 8..=today.year() + 8).filter_map(move |y| one(NaiveDate::from_ymd_opt(y, month, day)));
    Some((2, nearest(days, today)))
}

fn weekday(at: u32, which: Option<&str>, today: NaiveDate) -> Both {
    let gap = i64::from((today.weekday().num_days_from_monday() + 7 - at) % 7);
    let back = one(shifted(today, if gap == 0 { -7 } else { -gap }));
    let ahead = one(shifted(today, 7 - gap));
    match which {
        Some(PAST) => (back, None),
        Some(COMING) => (None, ahead),
        Some(_) => both(one(shifted(today.week(chrono::Weekday::Mon).first_day(), at.into())), today),
        None => (back, ahead),
    }
}

fn weekend(which: Option<&str>, today: NaiveDate) -> Both {
    let of = |by| {
        let week = whole(Unit::Week, by, today)?;
        Some(Span { from: shifted(week.to, -1)?, ..week })
    };
    let (back, ahead) = both(of(0), today);
    match which {
        Some(PAST) => (of(-1), None),
        Some(COMING) => (None, if back.is_some() { of(1) } else { ahead }),
        Some(_) => (back, ahead),
        None => (back.or_else(|| of(-1)), ahead),
    }
}

fn since(words: &[Token], today: NaiveDate) -> Option<(usize, Both)> {
    let ago = words.first().and_then(|w| count(&w.key)).zip(words.get(1).and_then(|w| unit(&w.key)));
    let (length, from) = match ago {
        Some((n, unit)) => (2, back_by(n, unit, today)?),
        None => {
            let (length, (back, _), _) = read(words, true, today)?;
            (length, back?.from)
        }
    };
    Some((length, (Some(Span { from, to: today }), None)))
}

fn back_by(n: i32, unit: Unit, today: NaiveDate) -> Option<NaiveDate> {
    match unit {
        Unit::Day => shifted(today, -i64::from(n)),
        Unit::Week => shifted(today, -7 * i64::from(n)),
        Unit::Month => months(today, -n),
        Unit::Year => months(today, -12 * n),
    }
}

fn read(words: &[Token], dated: bool, today: NaiveDate) -> Option<(usize, Both, bool)> {
    let first = &*words.first()?.key;
    let lead = words
        .iter()
        .take(2)
        .take_while(|w| matches!(&*w.key, "am" | "im" | "in" | "vom" | "der" | "den" | "dem" | "die" | "das"))
        .count();
    let rest = &words[lead..];
    let key = |at: usize| rest.get(at).map_or("", |w| &*w.key);
    let done = |length: usize, spans: Both| Some((lead + length, spans, false));

    if lead == 0 {
        let day = |by| one(shifted(today, by));
        match key(0) {
            "heute" if key(1) == "nacht" => return Some((2, (day(0), None), true)),
            "heute" => return done(1, (day(0), day(0))),
            "gestern" => return done(1, (day(-1), None)),
            "vorgestern" => return done(1, (day(-2), None)),
            "morgen" => return done(1, (None, day(1))),
            "ubermorgen" => return done(1, (None, day(2))),
            "seit" => return since(&rest[1..], today).map(|(length, spans)| (1 + length, spans, false)),
            "vor" => {
                let (n, unit) = (count(key(1))?, unit(key(2))?);
                return done(3, (whole(unit, -n, today), None));
            }
            _ => {}
        }
    }
    if first == "in"
        && lead == 1
        && let Some((n, unit)) = count(key(0)).zip(unit(key(1)))
    {
        return done(2, (None, whole(unit, n, today)));
    }
    if let Some((length, spans)) = date(rest, lead > 0 && first != "in", today) {
        return done(length, spans);
    }

    let which = [PAST, THIS, COMING].into_iter().find(|list| among(list, key(0)));
    let skip = usize::from(which.is_some());
    let noun = key(skip);
    if which == Some(PAST) {
        if noun == "nacht" {
            return Some((lead + 2, (one(Some(today)), None), true));
        }
        if let Some((n, unit)) = count(noun).zip(unit(key(2))) {
            let from = back_by(n, unit, today)?.checked_add_days(Days::new(1))?;
            return done(3, (Some(Span { from, to: today }), None));
        }
    }
    if let Some(which) = which
        && let Some(unit) = unit(noun).filter(|u| *u != Unit::Day && !plural(noun))
    {
        return done(
            2,
            match which {
                PAST => (whole(unit, -1, today), None),
                COMING => (None, whole(unit, 1, today)),
                _ => both(whole(unit, 0, today), today),
            },
        );
    }
    if lead > 0 && words[lead - 1].key == "die" && matches!(key(0), "letzten" | "vorigen" | "vergangenen") {
        return None;
    }
    if noun == "wochenende" {
        return done(skip + 1, weekend(which, today));
    }
    if let Some(at) = listed(&WEEKDAYS, noun) {
        return done(skip + 1, weekday(at, which, today));
    }
    if matches!(which, None | Some(PAST)) {
        let season = SEASONS.iter().find(|(words, _)| among(words, noun)).map(|(_, month)| (*month, 3));
        if let Some((month, length)) = listed(&MONTHS, noun).map(|m| (m + 1, 1)).or(season) {
            let (more, spans) = stretch(&rest[skip + 1..], month, length, which.is_some(), today);
            let bare = !dated && more == 0 && which.is_none() && !words[..lead].iter().any(|w| w.key == "im");
            if bare && (rest[skip].owned || among(NAMESAKES, noun)) {
                return None;
            }
            return done(skip + 1 + more, spans);
        }
    }
    let named = usize::from(key(0) == "jahr");
    let y = year(key(named))?;
    done(named + 1, both(whole(Unit::Year, y - today.year(), today), today))
}

pub(super) fn find(words: &[Token], today: NaiveDate) -> Option<Time> {
    (0..words.len()).find_map(|at| {
        let several = at > 0 && words[at - 1].key == "die" && among("letzten vorigen vergangenen", &words[at].key);
        if several && !words.get(at + 1).is_some_and(|w| count(&w.key).is_some()) {
            return None;
        }
        let (length, (back, ahead), night) = read(&words[at..], false, today)?;
        Some(Time { at: at..at + length, back, ahead, night })
    })
}

#[cfg(test)]
mod tests {
    use super::super::names::tokens;
    use super::*;
    use crate::motivation::tests::day;

    fn check(today: &str, cases: &[(&str, &str, &str)]) {
        let show = |s: Option<Span>| s.map_or("-".into(), |s| format!("{}..{}", s.from, s.to));
        for (said, back, ahead) in cases {
            let words = tokens(said);
            let time = find(&words, day(today)).unwrap_or_else(|| panic!("{said}: keine Zeit"));
            assert_eq!(time.at, 0..words.len(), "{today} {said}");
            assert_eq!((&*show(time.back), &*show(time.ahead)), (*back, *ahead), "{today} {said}");
        }
    }

    #[test]
    fn uebliche_zeitangaben() {
        check(
            "2026-12-25",
            &[
                ("gestern", "2026-12-24..2026-12-24", "-"),
                ("vorgestern", "2026-12-23..2026-12-23", "-"),
                ("letzte Woche", "2026-12-14..2026-12-20", "-"),
                ("diese Woche", "2026-12-21..2026-12-25", "2026-12-25..2026-12-27"),
                ("vor zwei Wochen", "2026-12-07..2026-12-13", "-"),
                ("letzten Freitag", "2026-12-18..2026-12-18", "-"),
                ("im November", "2026-11-01..2026-11-30", "2027-11-01..2027-11-30"),
                ("im Januar", "2026-01-01..2026-01-31", "2027-01-01..2027-01-31"),
                ("letzten Monat", "2026-11-01..2026-11-30", "-"),
                ("im Sommer", "2026-06-01..2026-08-31", "2027-06-01..2027-08-31"),
                ("dieses Jahr", "2026-01-01..2026-12-25", "2026-12-25..2026-12-31"),
                ("2025", "2025-01-01..2025-12-31", "-"),
                ("seit dem 1. Dezember", "2026-12-01..2026-12-25", "-"),
                ("in den letzten 30 Tagen", "2026-11-26..2026-12-25", "-"),
            ],
        );
    }

    #[test]
    fn weitere_schreibweisen() {
        check(
            "2026-12-25",
            &[
                ("am Montag", "2026-12-21..2026-12-21", "2026-12-28..2026-12-28"),
                ("am Freitag", "2026-12-18..2026-12-18", "2027-01-01..2027-01-01"),
                ("diesen Mittwoch", "2026-12-23..2026-12-23", "-"),
                ("am Wochenende", "2026-12-19..2026-12-20", "2026-12-26..2026-12-27"),
                ("nächste Woche", "-", "2026-12-28..2027-01-03"),
                ("übermorgen", "-", "2026-12-27..2026-12-27"),
                ("vor 3 Tagen", "2026-12-22..2026-12-22", "-"),
                ("vor einem Monat", "2026-11-01..2026-11-30", "-"),
                ("in zwei Wochen", "-", "2027-01-04..2027-01-10"),
                ("in den letzten zwei Wochen", "2026-12-12..2026-12-25", "-"),
                ("im Dezember", "2026-12-01..2026-12-25", "2026-12-25..2026-12-31"),
                ("letzten Dezember", "2025-12-01..2025-12-31", "-"),
                ("im November 2025", "2025-11-01..2025-11-30", "-"),
                ("im Winter", "2026-12-01..2026-12-25", "2026-12-25..2027-02-28"),
                ("letzten Winter", "2025-12-01..2026-02-28", "-"),
                ("am 8.12.", "2026-12-08..2026-12-08", "2027-12-08..2027-12-08"),
                ("am 8.12.25", "2025-12-08..2025-12-08", "-"),
                ("8 dezember", "2026-12-08..2026-12-08", "2027-12-08..2027-12-08"),
                ("seit letzter Woche", "2026-12-14..2026-12-25", "-"),
                ("seit zwei Wochen", "2026-12-11..2026-12-25", "-"),
                ("seit November", "2026-11-01..2026-12-25", "-"),
                ("seit Mai", "2026-05-01..2026-12-25", "-"),
                ("die letzten drei Monate", "2026-09-26..2026-12-25", "-"),
                ("im Jahr 2025", "2025-01-01..2025-12-31", "-"),
            ],
        );
    }

    #[test]
    fn am_ersten_januar() {
        check(
            "2027-01-01",
            &[
                ("gestern", "2026-12-31..2026-12-31", "-"),
                ("letzte Woche", "2026-12-21..2026-12-27", "-"),
                ("diese Woche", "2026-12-28..2027-01-01", "2027-01-01..2027-01-03"),
                ("letzten Monat", "2026-12-01..2026-12-31", "-"),
                ("letztes Jahr", "2026-01-01..2026-12-31", "-"),
                ("dieses Jahr", "2027-01-01..2027-01-01", "2027-01-01..2027-12-31"),
                ("im Dezember", "2026-12-01..2026-12-31", "2027-12-01..2027-12-31"),
                ("im Januar", "2027-01-01..2027-01-01", "2027-01-01..2027-01-31"),
                ("im Winter", "2026-12-01..2027-01-01", "2027-01-01..2027-02-28"),
            ],
        );
    }

    #[test]
    fn am_schalttag() {
        check(
            "2028-02-29",
            &[
                ("gestern", "2028-02-28..2028-02-28", "-"),
                ("morgen", "-", "2028-03-01..2028-03-01"),
                ("im Februar", "2028-02-01..2028-02-29", "2028-02-29..2028-02-29"),
                ("vor einem Jahr", "2027-01-01..2027-12-31", "-"),
                ("in den letzten zwölf Monaten", "2027-03-01..2028-02-29", "-"),
                ("im Winter", "2027-12-01..2028-02-29", "2028-02-29..2028-02-29"),
            ],
        );
        check("2027-03-01", &[("am 29. Februar", "2024-02-29..2024-02-29", "2028-02-29..2028-02-29")]);
    }

    #[test]
    fn halbe_zeitangaben_sind_keine() {
        for said in [
            "vor kurzem",
            "in der Küche",
            "am besten",
            "1.5 Liter",
            "in 1.5 Liter",
            "die letzten Tage",
            "seit wann",
            "99",
        ] {
            assert_eq!(find(&tokens(said), day("2026-12-25")), None, "{said}");
        }
    }
}
