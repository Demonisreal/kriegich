use chrono::{DateTime, Datelike, NaiveDate, TimeDelta, TimeZone, Timelike, Utc};
use chrono_tz::Tz;

const VALID: TimeDelta = TimeDelta::hours(6);
const TRY_EVERY: TimeDelta = TimeDelta::hours(1);
const DAY: TimeDelta = TimeDelta::hours(24);
const RAIN_FROM: f64 = 50.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Photo {
    Sun,
    Night,
    Clouds,
    Fog,
    Rain,
    Snow,
    Thunder,
    Spring,
    Summer,
    Autumn,
    Winter,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Motion {
    Water,
    Rain,
    HeavyRain,
    Snow,
    Fog,
    Stars,
    Still,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SunTimes {
    pub rise: DateTime<Utc>,
    pub set: DateTime<Utc>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WeatherInput {
    pub on: bool,
    pub has_place: bool,
    pub code: Option<i32>,
    pub sun: Vec<SunTimes>,
    pub fetched_at: Option<DateTime<Utc>>,
    pub tried_at: Option<DateTime<Utc>>,
    pub now: DateTime<Utc>,
    pub tz: Tz,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Scene {
    pub photo: Option<Photo>,
    pub motion: Motion,
    pub may_fetch: bool,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DayForecast {
    pub start: DateTime<Utc>,
    pub max: Option<f64>,
    pub min: Option<f64>,
    pub rain: Option<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DayWeather {
    pub max: Option<f64>,
    pub min: Option<f64>,
    pub rain: Option<bool>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Feel {
    Cold,
    Cool,
    Mild,
    Warm,
}

pub fn is_day(sun: &[SunTimes], now: DateTime<Utc>, tz: Tz) -> bool {
    let mut near = sun.iter().filter(|s| s.rise < s.set && (-12..24).contains(&(now - s.rise).num_hours())).peekable();
    if near.peek().is_none() {
        return (7..19).contains(&now.with_timezone(&tz).hour());
    }
    near.any(|s| s.rise <= now && now < s.set)
}

pub fn season(now: DateTime<Utc>, tz: Tz) -> Photo {
    match now.with_timezone(&tz).month() {
        3..=5 => Photo::Spring,
        6..=8 => Photo::Summer,
        9..=11 => Photo::Autumn,
        _ => Photo::Winter,
    }
}

pub fn scene(input: &WeatherInput) -> Scene {
    let WeatherInput { now, tz, .. } = *input;
    if !input.on {
        return Scene { photo: None, motion: Motion::Still, may_fetch: false };
    }
    let valid = input.fetched_at.is_some_and(|at| at <= now && now - at <= VALID);
    let tried = input.tried_at.is_some_and(|at| at <= now && now - at < TRY_EVERY);
    let (photo, motion) = match input.code.filter(|_| input.has_place && valid) {
        None => (season(now, tz), Motion::Still),
        Some(0 | 1) if is_day(&input.sun, now, tz) => (Photo::Sun, Motion::Water),
        Some(0 | 1) => (Photo::Night, Motion::Stars),
        Some(45 | 48) => (Photo::Fog, Motion::Fog),
        Some(51..=67 | 80..=82) => (Photo::Rain, Motion::Rain),
        Some(71..=77 | 85 | 86) => (Photo::Snow, Motion::Snow),
        Some(95..=99) => (Photo::Thunder, Motion::HeavyRain),
        Some(_) => (Photo::Clouds, Motion::Still),
    };
    Scene { photo: Some(photo), motion, may_fetch: input.has_place && !tried }
}

pub fn day_weather(
    days: &[DayForecast],
    fetched_at: Option<DateTime<Utc>>,
    now: DateTime<Utc>,
    tz: Tz,
    day: NaiveDate,
) -> Option<DayWeather> {
    fetched_at.filter(|&at| at <= now && now - at <= DAY)?;
    let noon = tz.from_local_datetime(&day.and_hms_opt(12, 0, 0)?).earliest()?.to_utc();
    let forecast = days.iter().find(|d| d.start < noon && noon - d.start < DAY)?;
    let finite = |v: &f64| v.is_finite();
    let max = forecast.max.filter(finite);
    let min = forecast.min.filter(finite);
    let rain = forecast.rain.filter(finite).map(|percent| percent >= RAIN_FROM);
    (max.is_some() || min.is_some() || rain.is_some()).then_some(DayWeather { max, min, rain })
}

pub fn feel(max: f64) -> Feel {
    match max {
        ..8.0 => Feel::Cold,
        8.0..16.0 => Feel::Cool,
        16.0..23.0 => Feel::Mild,
        _ => Feel::Warm,
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        name: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "snake_case")]
    enum Call {
        Input(CaseInput),
        DayWeather(DayArgs),
        Feel(f64),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct DayArgs {
        now: String,
        tz: String,
        day: String,
        days: Vec<CaseDay>,
        fetched_at: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseInput {
        on: bool,
        has_place: bool,
        now: String,
        tz: String,
        code: Option<i32>,
        sun: Vec<(String, String)>,
        fetched_at: Option<String>,
        tried_at: Option<String>,
    }

    fn at(s: &str) -> DateTime<Utc> {
        s.parse().unwrap_or_else(|_| panic!("keine Zeit: {s}"))
    }

    impl CaseInput {
        fn to_input(&self) -> WeatherInput {
            WeatherInput {
                on: self.on,
                has_place: self.has_place,
                code: self.code,
                sun: self.sun.iter().map(|(rise, set)| SunTimes { rise: at(rise), set: at(set) }).collect(),
                fetched_at: self.fetched_at.as_deref().map(at),
                tried_at: self.tried_at.as_deref().map(at),
                now: at(&self.now),
                tz: self.tz.parse().unwrap(),
            }
        }
    }

    #[derive(Deserialize)]
    struct CaseDay(String, Option<f64>, Option<f64>, Option<f64>);

    fn run(call: &Call) -> Value {
        match call {
            Call::Input(input) => {
                let got = scene(&input.to_input());
                json!({
                    "photo": got.photo.map(|p| format!("{p:?}")),
                    "motion": format!("{:?}", got.motion), "may_fetch": got.may_fetch,
                })
            }
            Call::DayWeather(a) => {
                let days: Vec<_> = a.days.iter().map(|d| forecast(at(&d.0), d.1, d.2, d.3)).collect();
                day_weather(&days, a.fetched_at.as_deref().map(at), at(&a.now), a.tz.parse().unwrap(), day(&a.day))
                    .map(|w| json!({ "max": w.max, "min": w.min, "rain": w.rain }))
                    .into()
            }
            Call::Feel(max) => format!("{:?}", feel(*max)).into(),
        }
    }

    fn forecast(start: DateTime<Utc>, max: Option<f64>, min: Option<f64>, rain: Option<f64>) -> DayForecast {
        DayForecast { start, max, min, rain }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/weather");
        let mut paths: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|ext| ext == "json"))
            .collect();
        paths.sort();
        assert_eq!(paths.len(), 52);

        let mut fails = Vec::new();
        for path in &paths {
            let file = path.file_name().unwrap().to_string_lossy();
            let case: Case =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{file}: {e}"));
            let got = run(&case.call);
            if got != case.expect {
                fails.push(format!("{file} ({}): {got}, erwartet {}", case.name, case.expect));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    /// 2026-12-22 um 12:00 in Berlin, Stand eine halbe Stunde alt
    fn noon(code: i32) -> WeatherInput {
        WeatherInput {
            on: true,
            has_place: true,
            code: Some(code),
            sun: vec![
                SunTimes { rise: at("2026-12-22T08:16:00+01:00"), set: at("2026-12-22T16:24:00+01:00") },
                SunTimes { rise: at("2026-12-23T08:17:00+01:00"), set: at("2026-12-23T16:25:00+01:00") },
            ],
            fetched_at: Some(at("2026-12-22T11:30:00+01:00")),
            tried_at: Some(at("2026-12-22T11:30:00+01:00")),
            now: at("2026-12-22T12:00:00+01:00"),
            tz: BERLIN,
        }
    }

    fn photo_and_motion(input: &WeatherInput) -> (Option<Photo>, Motion) {
        let got = scene(input);
        (got.photo, got.motion)
    }

    #[test]
    fn jede_codegrenze() {
        let sun = (Photo::Sun, Motion::Water);
        let clouds = (Photo::Clouds, Motion::Still);
        let fog = (Photo::Fog, Motion::Fog);
        let rain = (Photo::Rain, Motion::Rain);
        let snow = (Photo::Snow, Motion::Snow);
        let thunder = (Photo::Thunder, Motion::HeavyRain);
        for (codes, (photo, motion)) in [
            (0..=1, sun),
            (2..=44, clouds),
            (45..=45, fog),
            (46..=47, clouds),
            (48..=48, fog),
            (49..=50, clouds),
            (51..=67, rain),
            (68..=70, clouds),
            (71..=77, snow),
            (78..=79, clouds),
            (80..=82, rain),
            (83..=84, clouds),
            (85..=86, snow),
            (87..=94, clouds),
            (95..=99, thunder),
            (100..=101, clouds),
            (-1..=-1, clouds),
            (i32::MIN..=i32::MIN, clouds),
            (i32::MAX..=i32::MAX, clouds),
        ] {
            for code in codes {
                assert_eq!(photo_and_motion(&noon(code)), (Some(photo), motion), "Code {code}");
            }
        }
    }

    #[test]
    fn nachts_aendert_sich_nur_der_klare_himmel() {
        let night = |code| WeatherInput { now: at("2026-12-22T17:00:00+01:00"), ..noon(code) };
        for code in 0..=1 {
            assert_eq!(photo_and_motion(&night(code)), (Some(Photo::Night), Motion::Stars), "Code {code}");
        }
        for code in 2..=99 {
            assert_eq!(photo_and_motion(&night(code)), photo_and_motion(&noon(code)), "Code {code}");
        }
    }

    #[test]
    fn jahreszeit_wechselt_um_mitternacht_in_ortszeit() {
        for (before, from, old, new) in [
            ("2026-02-28T23:59:59+01:00", "2026-03-01T00:00:00+01:00", Photo::Winter, Photo::Spring),
            ("2026-05-31T23:59:59+02:00", "2026-06-01T00:00:00+02:00", Photo::Spring, Photo::Summer),
            ("2026-08-31T23:59:59+02:00", "2026-09-01T00:00:00+02:00", Photo::Summer, Photo::Autumn),
            ("2026-11-30T23:59:59+01:00", "2026-12-01T00:00:00+01:00", Photo::Autumn, Photo::Winter),
            ("2026-12-31T23:59:59+01:00", "2027-01-01T00:00:00+01:00", Photo::Winter, Photo::Winter),
            // Schaltjahr
            ("2028-02-29T23:59:59+01:00", "2028-03-01T00:00:00+01:00", Photo::Winter, Photo::Spring),
        ] {
            let season = |now| photo_and_motion(&WeatherInput { has_place: false, now: at(now), ..noon(0) });
            assert_eq!(season(before), (Some(old), Motion::Still), "{before}");
            assert_eq!(season(from), (Some(new), Motion::Still), "{from}");
        }
    }

    #[test]
    fn ohne_sonnenzeiten_ist_von_sieben_bis_neunzehn_uhr_tag() {
        let photo = |now: &str| {
            let now = at(now);
            scene(&WeatherInput { sun: vec![], fetched_at: Some(now), now, ..noon(0) }).photo
        };
        for (now, want) in [
            ("2026-12-22T06:59:59+01:00", Photo::Night),
            ("2026-12-22T07:00:00+01:00", Photo::Sun),
            ("2026-12-22T18:59:59+01:00", Photo::Sun),
            ("2026-12-22T19:00:00+01:00", Photo::Night),
            // am Tag der Umstellung zählt die neue Uhrzeit
            ("2026-03-29T06:59:59+02:00", Photo::Night),
            ("2026-03-29T07:00:00+02:00", Photo::Sun),
            ("2026-10-25T06:59:59+01:00", Photo::Night),
            ("2026-10-25T07:00:00+01:00", Photo::Sun),
        ] {
            assert_eq!(photo(now), Some(want), "{now}");
        }
    }

    #[test]
    fn unbrauchbare_sonnenzeiten_zaehlen_als_fehlend() {
        let [today, tomorrow] = noon(0).sun[..] else { panic!("zwei Tage erwartet") };
        let swapped = SunTimes { rise: today.set, set: today.rise };
        let epoch = DateTime::UNIX_EPOCH;
        for sun in [
            vec![swapped],
            vec![SunTimes { set: today.rise, ..today }],
            vec![SunTimes { rise: epoch, set: epoch }],
            vec![SunTimes { rise: epoch, set: epoch + TimeDelta::hours(8) }],
            vec![SunTimes { rise: DateTime::<Utc>::MIN_UTC, set: DateTime::<Utc>::MAX_UTC }],
            // heute kaputt, morgen sagt über den Mittag nichts
            vec![swapped, tomorrow],
        ] {
            assert_eq!(scene(&WeatherInput { sun: sun.clone(), ..noon(0) }).photo, Some(Photo::Sun), "{sun:?}");
        }
    }

    #[test]
    fn aeusserste_zeiten_ohne_absturz() {
        let edges = [DateTime::<Utc>::MIN_UTC, DateTime::UNIX_EPOCH, DateTime::<Utc>::MAX_UTC];
        for tz in [BERLIN, chrono_tz::Pacific::Kiritimati, chrono_tz::Pacific::Pago_Pago] {
            for now in edges {
                for other in edges {
                    for (rise, set) in [(now, other), (other, now)] {
                        let (fetched_at, tried_at) = (Some(other), Some(other));
                        let sun = vec![SunTimes { rise, set }];
                        let input = WeatherInput { sun, fetched_at, tried_at, now, tz, ..noon(0) };
                        assert!(scene(&input).photo.is_some());
                        assert!(scene(&WeatherInput { fetched_at: Some(now), ..input }).photo.is_some());
                    }
                }
            }
        }
    }

    #[test]
    fn kaputte_zahlen_zaehlen_als_fehlend() {
        let now = at("2026-12-22T12:00:00+01:00");
        let start = at("2026-12-22T00:00:00+01:00");
        let today = |max, min, rain| {
            day_weather(&[forecast(start, Some(max), Some(min), Some(rain))], Some(now), now, BERLIN, day("2026-12-22"))
        };
        for broken in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
            assert_eq!(today(broken, 1.0, 80.0), Some(DayWeather { max: None, min: Some(1.0), rain: Some(true) }));
            assert_eq!(today(5.0, broken, 20.0), Some(DayWeather { max: Some(5.0), min: None, rain: Some(false) }));
            assert_eq!(today(5.0, 1.0, broken), Some(DayWeather { max: Some(5.0), min: Some(1.0), rain: None }));
            assert_eq!(today(broken, broken, broken), None);
        }
    }

    #[test]
    fn aeusserste_tage_ohne_absturz() {
        let edges = [DateTime::<Utc>::MIN_UTC, DateTime::UNIX_EPOCH, DateTime::<Utc>::MAX_UTC];
        for tz in [BERLIN, chrono_tz::Pacific::Kiritimati, chrono_tz::Pacific::Pago_Pago] {
            for now in edges {
                for start in edges {
                    for date in [NaiveDate::MIN, day("2026-12-22"), NaiveDate::MAX] {
                        let days = [forecast(start, Some(5.0), None, None)];
                        day_weather(&days, Some(now), now, tz, date);
                        assert_eq!(day_weather(&days, Some(now), now, tz, day("2026-12-22")), None);
                    }
                }
            }
        }
    }
}
