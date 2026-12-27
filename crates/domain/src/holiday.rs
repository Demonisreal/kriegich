use chrono::{Datelike, NaiveDate, Weekday};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Country {
    Germany,
    Austria,
    Belgium,
    Switzerland,
    Czechia,
    Denmark,
    France,
    Luxembourg,
    Netherlands,
    Poland,
}

const COUNTRIES: [Country; 10] = [
    Country::Germany,
    Country::Austria,
    Country::Belgium,
    Country::Switzerland,
    Country::Czechia,
    Country::Denmark,
    Country::France,
    Country::Luxembourg,
    Country::Netherlands,
    Country::Poland,
];

impl Country {
    pub fn from_code(code: &str) -> Option<Country> {
        COUNTRIES.into_iter().find(|country| country.code() == code)
    }

    pub fn code(self) -> &'static str {
        match self {
            Country::Germany => "DE",
            Country::Austria => "AT",
            Country::Belgium => "BE",
            Country::Switzerland => "CH",
            Country::Czechia => "CZ",
            Country::Denmark => "DK",
            Country::France => "FR",
            Country::Luxembourg => "LU",
            Country::Netherlands => "NL",
            Country::Poland => "PL",
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Country::Germany => "Deutschland",
            Country::Austria => "Österreich",
            Country::Belgium => "Belgien",
            Country::Switzerland => "Schweiz",
            Country::Czechia => "Tschechien",
            Country::Denmark => "Dänemark",
            Country::France => "Frankreich",
            Country::Luxembourg => "Luxemburg",
            Country::Netherlands => "Niederlande",
            Country::Poland => "Polen",
        }
    }

    fn easter_offsets_and_dates(self) -> (&'static [i64], &'static [(u32, u32)]) {
        match self {
            Country::Germany => (
                &[-2, 39, 50, 60],
                &[(1, 6), (3, 8), (5, 1), (8, 8), (8, 15), (9, 20), (10, 3), (10, 31), (11, 1), (12, 26)],
            ),
            Country::Austria => (&[39, 50, 60], &[(1, 6), (5, 1), (8, 15), (10, 26), (11, 1), (12, 8), (12, 26)]),
            Country::Belgium => (&[39, 50], &[(5, 1), (7, 21), (8, 15), (11, 1), (11, 11)]),
            Country::Switzerland => (
                &[-2, 39, 50, 60],
                &[(1, 2), (1, 6), (3, 19), (5, 1), (6, 23), (8, 1), (8, 15), (11, 1), (12, 8), (12, 26)],
            ),
            Country::Czechia => {
                (&[-2], &[(5, 1), (5, 8), (7, 5), (7, 6), (9, 28), (10, 28), (11, 17), (12, 24), (12, 26)])
            }
            Country::Denmark => (&[-3, -2, 39, 50], &[(6, 5), (12, 24), (12, 26)]),
            Country::France => (&[-2, 39, 50], &[(5, 1), (5, 8), (7, 14), (8, 15), (11, 1), (11, 11), (12, 26)]),
            Country::Luxembourg => (&[39, 50], &[(5, 1), (5, 9), (6, 23), (8, 15), (11, 1), (12, 26)]),
            Country::Netherlands => (&[-2, 39, 50], &[(5, 5), (12, 26)]),
            Country::Poland => (&[60], &[(1, 6), (5, 1), (5, 3), (8, 15), (11, 1), (11, 11), (12, 24), (12, 26)]),
        }
    }
}

const EVERYWHERE: (&[i64], &[(u32, u32)]) = (&[0, 1, 49], &[(1, 1), (12, 25)]);

fn easter(year: i32) -> Option<NaiveDate> {
    let (a, b, c) = (year.rem_euclid(19), year.div_euclid(100), year.rem_euclid(100));
    let h = (19 * a + b - b / 4 - (b - (b + 8) / 25 + 1) / 3 + 15).rem_euclid(30);
    let l = (32 + 2 * (b % 4) + 2 * (c / 4) - h - c % 4).rem_euclid(7);
    let m = (a + 11 * h + 22 * l) / 451;
    let n = h + l - 7 * m + 114;
    NaiveDate::from_ymd_opt(year, (n / 31) as u32, (n % 31 + 1) as u32)
}

pub fn maybe_holiday(country: Country, day: NaiveDate) -> bool {
    let after_easter = easter(day.year()).map(|sunday| (day - sunday).num_days());
    let date = (day.month(), day.day());
    let listed = [country.easter_offsets_and_dates(), EVERYWHERE]
        .iter()
        .any(|(moving, fixed)| after_easter.is_some_and(|days| moving.contains(&days)) || fixed.contains(&date));
    let buss_und_bettag =
        country == Country::Germany && day.weekday() == Weekday::Wed && date.0 == 11 && (16..=22).contains(&date.1);
    let koningsdag = country == Country::Netherlands
        && (date == (4, 27) && day.weekday() != Weekday::Sun || date == (4, 26) && day.weekday() == Weekday::Sat);
    listed || buss_und_bettag || koningsdag
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::motivation::tests::day;

    #[test]
    fn ostersonntag() {
        for sunday in ["2000-04-23", "2024-03-31", "2025-04-20", "2026-04-05", "2027-03-28", "2038-04-25"] {
            assert_eq!(easter(day(sunday).year()), Some(day(sunday)));
        }
    }

    #[test]
    fn feiertage_je_land() {
        use Country::*;
        for (country, date, free) in [
            (Germany, "2026-12-26", true),
            (Germany, "2026-10-03", true),
            (Germany, "2026-04-03", true),
            (Germany, "2026-06-04", true),
            (Germany, "2026-11-18", true),
            (Germany, "2026-11-11", false),
            (Germany, "2026-07-14", false),
            (France, "2026-07-14", true),
            (France, "2026-10-03", false),
            (France, "2026-04-03", true),
            (Austria, "2026-10-26", true),
            (Austria, "2026-04-03", false),
            (Belgium, "2026-07-21", true),
            (Switzerland, "2026-08-01", true),
            (Czechia, "2026-11-17", true),
            (Czechia, "2026-05-14", false),
            (Denmark, "2026-04-02", true),
            (Denmark, "2026-05-01", false),
            (Luxembourg, "2026-06-23", true),
            (Poland, "2026-11-11", true),
            (Poland, "2026-05-25", false),
            (Germany, "2026-08-08", true),
            (Switzerland, "2026-03-19", true),
            (Switzerland, "2026-06-23", true),
            (Denmark, "2026-06-05", true),
            (Denmark, "2026-12-24", true),
            (Belgium, "2026-12-26", false),
            (France, "2026-12-26", true),
            (Netherlands, "2026-04-03", true),
            (Netherlands, "2026-04-27", true),
            (Netherlands, "2025-04-26", true),
            (Netherlands, "2025-04-27", false),
            (Netherlands, "2026-04-26", false),
        ] {
            assert_eq!(maybe_holiday(country, day(date)), free, "{country:?} {date}");
        }
    }

    #[test]
    fn aeusserste_jahre_ohne_absturz() {
        for date in [NaiveDate::MIN, NaiveDate::MAX] {
            maybe_holiday(Country::Germany, date);
        }
    }
}
