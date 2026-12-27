use std::collections::BTreeMap;
use std::ops::RangeInclusive;

use chrono::{Datelike, NaiveDate};
use opening_hours::{OpeningHours, RuleKind};

type Times = Vec<(u16, u16)>;

const YEARS: RangeInclusive<i32> = 2028..=2055;
const MOST_SEASONS: usize = 4;
const TRICKY: [&str; 7] = ["\"", "+", "SH", "sunrise", "sunset", "dawn", "dusk"];

pub fn hours(tag: &str) -> String {
    plan(tag).unwrap_or_else(|| "?".into())
}

fn plan(tag: &str) -> Option<String> {
    if TRICKY.iter().any(|word| tag.contains(word)) {
        return None;
    }
    let hours = tag.parse::<OpeningHours>().ok()?;
    let mut year: BTreeMap<u32, [Option<Times>; 7]> = BTreeMap::new();
    let first = NaiveDate::from_ymd_opt(*YEARS.start(), 1, 1)?;
    for day in first.iter_days().take_while(|day| YEARS.contains(&day.year())) {
        let times = times(&hours, day)?;
        let weekdays = year.entry(day.month() * 100 + day.day()).or_default();
        let known = &mut weekdays[day.weekday().num_days_from_monday() as usize];
        if known.get_or_insert_with(|| times.clone()) != &times {
            return None;
        }
    }

    let mut seasons: Vec<(u32, u32, [Option<Times>; 7])> = Vec::new();
    for (date, week) in year {
        match seasons.last_mut() {
            Some((_, last, same)) if *same == week => *last = date,
            _ => seasons.push((date, date, week)),
        }
    }
    if seasons.len() > 1 && seasons[0].2 == seasons[seasons.len() - 1].2 {
        seasons[0].0 = seasons.pop()?.0;
    }
    seasons.retain(|(.., week)| week.iter().flatten().any(|times| !times.is_empty()));
    if seasons.is_empty() || seasons.len() > MOST_SEASONS {
        return None;
    }

    let mut rows = Vec::new();
    for (first, last, week) in &seasons {
        let mut spans: BTreeMap<(u16, u16), String> = BTreeMap::new();
        for (weekday, times) in (1..).zip(week) {
            for span in times.iter().flatten() {
                *spans.entry(*span).or_default() += &format!("{weekday}");
            }
        }
        rows.extend(spans.into_iter().map(|((from, to), weekdays)| {
            format!("{first:04}-{last:04}:{weekdays}:{}-{}", clock(from), clock(to))
        }));
    }
    Some(rows.join(";"))
}

fn times(hours: &OpeningHours, day: NaiveDate) -> Option<Times> {
    let mut times = Times::new();
    for part in hours.schedule_at(day) {
        let (from, to) = (part.range.start.mins_from_midnight(), part.range.end.mins_from_midnight());
        match part.kind {
            RuleKind::Closed => {}
            RuleKind::Open => times.push((from, to)),
            _ => return None,
        }
    }
    Some(times)
}

fn clock(min: u16) -> String {
    format!("{:02}{:02}", min / 60, min % 60)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn einfache_wochenplaene() {
        for (tag, want) in [
            ("Tu-Su 10:00-17:00", "0101-1231:234567:1000-1700"),
            ("24/7", "0101-1231:1234567:0000-2400"),
            ("Apr-Oct: Sa,Su 10:00-17:00", "0401-1031:67:1000-1700"),
            ("Mo-Fr 10:00-12:00,14:00-17:00", "0101-1231:12345:1000-1200;0101-1231:12345:1400-1700"),
            ("Nov-Mar Mo-Su 09:00-16:00; Apr-Oct Mo-Su 09:00-18:00", "1101-0331:1234567:0900-1600;0401-1031:1234567:0900-1800"),
            ("Mo-Su 18:00-02:00", "0101-1231:1234567:0000-0200;0101-1231:1234567:1800-2400"),
            ("Mo-Su 10:00-18:00; Mo off", "0101-1231:234567:1000-1800"),
        ] {
            assert_eq!(hours(tag), want, "{tag}");
        }
    }

    #[test]
    fn feiertage_und_vergangene_jahre_stoeren_nicht() {
        assert_eq!(hours("Tu-Su,PH 10:00-17:00"), "0101-1231:234567:1000-1700");
        assert_eq!(hours("Tu-Su 10:00-17:00; PH off"), "0101-1231:234567:1000-1700");
        assert_eq!(hours("Tu-Su 10:00-17:00; 2026 Dec 28 off"), "0101-1231:234567:1000-1700");
    }

    #[test]
    fn weihnachten_zu_teilt_das_jahr() {
        assert_eq!(hours("Mo-Su 10:00-17:00; Dec 24-26 off"), "1227-1223:1234567:1000-1700");
    }

    #[test]
    fn verzwickt() {
        for tag in [
            "Mo-Su sunrise-sunset",
            "Su[1] 14:00-17:00",
            "easter-Oct 31 10:00-17:00",
            "week 1-20 Mo 10:00-12:00",
            "Mo-Fr 10:00+",
            "\"nach Vereinbarung\"",
            "Mo-Fr 10:00-12:00 \"nur mit Führung\"",
            "SH Mo-Fr 10:00-12:00",
            "2026 Mo-Su 10:00-12:00",
            "off",
            "täglich 10 bis 17 Uhr",
            "",
        ] {
            assert_eq!(hours(tag), "?", "{tag}");
        }
    }
}
