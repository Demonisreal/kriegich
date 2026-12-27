use chrono::DateTime;
use chrono_tz::Tz;
use domain::weather;

use crate::api::motivation::at;
use crate::api::tasks::parse_day;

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

pub enum Motion {
    Water,
    Rain,
    HeavyRain,
    Snow,
    Fog,
    Stars,
    Still,
}

pub struct SunTimes {
    pub rise_s: i64,
    pub set_s: i64,
}

pub struct WeatherInput {
    pub on: bool,
    pub has_place: bool,
    pub code: Option<i32>,
    pub sun: Vec<SunTimes>,
    pub fetched_at_ms: Option<i64>,
    pub tried_at_ms: Option<i64>,
    pub now_ms: i64,
    pub time_zone: String,
}

pub struct WeatherScene {
    pub photo: Option<Photo>,
    pub motion: Motion,
    pub may_fetch: bool,
}

/// `start_s` unverändert aus `daily.time`, `rain` in Prozent.
pub struct DayForecast {
    pub start_s: i64,
    pub max: Option<f64>,
    pub min: Option<f64>,
    pub rain: Option<f64>,
}

pub enum Feel {
    Cold,
    Cool,
    Mild,
    Warm,
}

/// Fehlt `rain`, weiß es niemand; das heißt nicht trocken.
pub struct DayWeather {
    pub max: Option<f64>,
    pub min: Option<f64>,
    pub rain: Option<bool>,
    pub feel: Option<Feel>,
}

pub(crate) fn to_sun(s: &SunTimes) -> Option<weather::SunTimes> {
    Some(weather::SunTimes {
        rise: DateTime::from_timestamp_secs(s.rise_s)?,
        set: DateTime::from_timestamp_secs(s.set_s)?,
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn weather_scene(input: WeatherInput) -> Result<WeatherScene, String> {
    let tz: Tz = input.time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {}", input.time_zone))?;
    let scene = weather::scene(&weather::WeatherInput {
        on: input.on,
        has_place: input.has_place,
        code: input.code,
        sun: input.sun.iter().filter_map(to_sun).collect(),
        fetched_at: input.fetched_at_ms.and_then(DateTime::from_timestamp_millis),
        tried_at: input.tried_at_ms.and_then(DateTime::from_timestamp_millis),
        now: at(input.now_ms)?,
        tz,
    });
    Ok(WeatherScene {
        photo: scene.photo.map(|p| match p {
            weather::Photo::Sun => Photo::Sun,
            weather::Photo::Night => Photo::Night,
            weather::Photo::Clouds => Photo::Clouds,
            weather::Photo::Fog => Photo::Fog,
            weather::Photo::Rain => Photo::Rain,
            weather::Photo::Snow => Photo::Snow,
            weather::Photo::Thunder => Photo::Thunder,
            weather::Photo::Spring => Photo::Spring,
            weather::Photo::Summer => Photo::Summer,
            weather::Photo::Autumn => Photo::Autumn,
            weather::Photo::Winter => Photo::Winter,
        }),
        motion: match scene.motion {
            weather::Motion::Water => Motion::Water,
            weather::Motion::Rain => Motion::Rain,
            weather::Motion::HeavyRain => Motion::HeavyRain,
            weather::Motion::Snow => Motion::Snow,
            weather::Motion::Fog => Motion::Fog,
            weather::Motion::Stars => Motion::Stars,
            weather::Motion::Still => Motion::Still,
        },
        may_fetch: scene.may_fetch,
    })
}

/// `time_zone` ist die des Orts; kennt sie hier niemand, gibt es kein Tageswetter.
#[flutter_rust_bridge::frb(sync)]
pub fn day_weather(
    days: Vec<DayForecast>,
    fetched_at_ms: Option<i64>,
    now_ms: i64,
    time_zone: String,
    day: String,
) -> Result<Option<DayWeather>, String> {
    let day = parse_day(&day)?;
    let Ok(tz) = time_zone.parse::<Tz>() else {
        return Ok(None);
    };
    let days: Vec<_> = days
        .iter()
        .filter_map(|d| {
            Some(weather::DayForecast {
                start: DateTime::from_timestamp_secs(d.start_s)?,
                max: d.max,
                min: d.min,
                rain: d.rain,
            })
        })
        .collect();
    let fetched_at = fetched_at_ms.and_then(DateTime::from_timestamp_millis);
    Ok(weather::day_weather(&days, fetched_at, at(now_ms)?, tz, day).map(|w| DayWeather {
        max: w.max,
        min: w.min,
        rain: w.rain,
        feel: w.max.map(|max| match weather::feel(max) {
            weather::Feel::Cold => Feel::Cold,
            weather::Feel::Cool => Feel::Cool,
            weather::Feel::Mild => Feel::Mild,
            weather::Feel::Warm => Feel::Warm,
        }),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    // 2026-12-08 07:00 in Berlin
    const NOW: i64 = 1_796_709_600_000;
    const HALF_HOUR: i64 = 30 * 60 * 1000;

    fn input(code: i32) -> WeatherInput {
        WeatherInput {
            on: true,
            has_place: true,
            code: Some(code),
            // 08:05 bis 16:23, am Tag danach 08:06 bis 16:23
            sun: vec![
                SunTimes { rise_s: 1_796_713_500, set_s: 1_796_743_380 },
                SunTimes { rise_s: 1_796_799_960, set_s: 1_796_829_780 },
            ],
            fetched_at_ms: Some(NOW - HALF_HOUR),
            tried_at_ms: Some(NOW - HALF_HOUR),
            now_ms: NOW,
            time_zone: "Europe/Berlin".into(),
        }
    }

    #[test]
    fn sonnenzeiten_in_sekunden_der_rest_in_millisekunden() {
        let night = weather_scene(input(0)).unwrap();
        assert!(matches!((night.photo, night.motion), (Some(Photo::Night), Motion::Stars)));
        assert!(!night.may_fetch);
        let rise_ms = 1_796_713_500_000;
        let day = weather_scene(WeatherInput { now_ms: rise_ms, ..input(0) }).unwrap();
        assert!(matches!((day.photo, day.motion), (Some(Photo::Sun), Motion::Water)));
        assert!(day.may_fetch);
    }

    #[test]
    fn schalter_aus_ohne_foto() {
        let off = weather_scene(WeatherInput { on: false, tried_at_ms: None, ..input(61) }).unwrap();
        assert!(off.photo.is_none() && matches!(off.motion, Motion::Still) && !off.may_fetch);
    }

    #[test]
    fn kaputter_stand_zaehlt_als_keiner() {
        for ms in [i64::MIN, i64::MAX] {
            let broken = WeatherInput { fetched_at_ms: Some(ms), tried_at_ms: Some(ms), ..input(61) };
            let got = weather_scene(broken).unwrap();
            assert!(matches!((got.photo, got.motion), (Some(Photo::Winter), Motion::Still)));
            assert!(got.may_fetch);
        }
        // ohne brauchbare Sonnenzeiten ist um 07:00 Tag
        let sun = vec![SunTimes { rise_s: i64::MIN, set_s: i64::MAX }];
        let got = weather_scene(WeatherInput { sun, ..input(0) }).unwrap();
        assert!(matches!(got.photo, Some(Photo::Sun)));
    }

    #[test]
    fn fehler_kommen_als_text_an() {
        let err = weather_scene(WeatherInput { time_zone: "Mond/Krater".into(), ..input(0) }).err().unwrap();
        assert_eq!(err, "unbekannte Zeitzone: Mond/Krater");
        let err = weather_scene(WeatherInput { now_ms: i64::MAX, ..input(0) }).err().unwrap();
        assert_eq!(err, format!("ungültige Zeit: {}", i64::MAX));
    }

    fn tomorrow(zone: &str, day: &str) -> Result<Option<DayWeather>, String> {
        // 08.12. und 09.12.2026, je 00:00 in Berlin
        let days = vec![
            DayForecast { start_s: 1_796_684_400, max: Some(7.9), min: None, rain: Some(49.0) },
            DayForecast { start_s: 1_796_770_800, max: None, min: Some(-1.0), rain: Some(50.0) },
        ];
        day_weather(days, Some(NOW - HALF_HOUR), NOW, zone.into(), day.into())
    }

    #[test]
    fn tageswetter_mit_gefuehl_nur_bei_hoechstwert() {
        let today = tomorrow("Europe/Berlin", "2026-12-08").unwrap().unwrap();
        assert_eq!((today.max, today.min, today.rain), (Some(7.9), None, Some(false)));
        assert!(matches!(today.feel, Some(Feel::Cold)));
        let next = tomorrow("Europe/Berlin", "2026-12-09").unwrap().unwrap();
        assert_eq!((next.min, next.rain), (Some(-1.0), Some(true)));
        assert!(next.feel.is_none());
    }

    #[test]
    fn tageswetter_fehlt_ohne_zone_und_ohne_den_tag() {
        assert!(tomorrow("Mond/Krater", "2026-12-08").unwrap().is_none());
        assert!(tomorrow("Europe/Berlin", "2026-12-10").unwrap().is_none());
        assert_eq!(tomorrow("Europe/Berlin", "morgen").err().unwrap(), "kein Datum: morgen");
    }
}
