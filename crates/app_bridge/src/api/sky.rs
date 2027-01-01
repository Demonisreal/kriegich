use chrono::{DateTime, Utc};
use domain::sky;

use crate::api::motivation::at;
use crate::api::tag::zone_and_start;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Facing {
    N,
    NE,
    E,
    SE,
    S,
    SW,
    W,
    NW,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum SkyHeight {
    Low,
    Half,
    High,
    Overhead,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Wanderer {
    Mercury,
    Venus,
    Mars,
    Jupiter,
    Saturn,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum SkyFigure {
    Plough,
    Cassiopeia,
    Orion,
    Vega,
    Arcturus,
    Regulus,
    Capella,
    Sirius,
    Pegasus,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum MoonShape {
    New,
    Crescent,
    Half,
    Gibbous,
    NearlyFull,
    Full,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum SkyClouds {
    Clear,
    Mixed,
    Overcast,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Meteors {
    Perseids,
    Geminids,
}

pub struct CloudHour {
    pub at_ms: i64,
    pub cover: u8,
}

/// `lat` und `lon` fehlen ohne Ort zusammen. `clouds_ms` ist, wann die Wolken abgerufen wurden.
pub struct SkyAsk {
    pub now_ms: i64,
    pub time_zone: String,
    pub day_start_min: u32,
    pub lat: Option<f64>,
    pub lon: Option<f64>,
    pub clouds: Vec<CloudHour>,
    pub clouds_ms: Option<i64>,
}

/// `from_ms` leer: schon zu sehen, `until_ms` leer: bleibt den Abend. `clears`: kommt über Häuser und Bäume.
pub struct SkySeen {
    pub facing: Facing,
    pub height: SkyHeight,
    pub from_ms: Option<i64>,
    pub until_ms: Option<i64>,
    pub clears: bool,
}

pub struct SkyEdge {
    pub at_ms: i64,
    pub facing: Facing,
}

/// `rise` nur, wenn er am Abend nicht zu sehen ist und noch aufgeht, bevor es hell wird. `gone`: war schon da.
pub struct MoonNight {
    pub shape: MoonShape,
    pub waxing: bool,
    pub seen: Option<SkySeen>,
    pub rise: Option<SkyEdge>,
    pub gone: bool,
}

pub struct SkyPlanet {
    pub planet: Wanderer,
    pub seen: SkySeen,
}

/// Dicht beim Mond, `from_ms` wie in `SkySeen`.
pub struct SkyNear {
    pub planet: Wanderer,
    pub from_ms: Option<i64>,
}

pub struct SkyStars {
    pub figure: SkyFigure,
    pub facing: Facing,
    pub height: SkyHeight,
}

/// `peak`: die Nacht mit den meisten.
pub struct SkyShower {
    pub meteors: Meteors,
    pub peak: bool,
    pub bright_moon: bool,
}

/// `total`: Er liegt ganz im Schatten. `late`: erst spät in der Nacht.
pub struct MoonEclipse {
    pub from_ms: Option<i64>,
    pub deepest_ms: i64,
    pub total: bool,
    pub late: bool,
}

pub struct SunEclipse {
    pub day: String,
    pub from_ms: i64,
    pub deepest_ms: i64,
    pub low: bool,
}

/// `guessed`: ohne Ort. `stars_ms` leer: Es wird nicht richtig dunkel.
pub struct SkyNight {
    pub day: String,
    pub guessed: bool,
    pub sunset: Option<SkyEdge>,
    pub stars_ms: Option<i64>,
    pub late_stars: bool,
    pub moon: MoonNight,
    pub near_moon: Option<SkyNear>,
    pub planets: Vec<SkyPlanet>,
    pub figures: Vec<SkyStars>,
    pub shower: Option<SkyShower>,
    pub eclipse: Option<MoonEclipse>,
    pub clouds: Option<SkyClouds>,
}

pub struct SkyMoon {
    pub shape: MoonShape,
    pub waxing: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum SkyRowKind {
    Eclipse,
    Shower,
    Near,
}

/// `meteors` nur bei `Shower`, `planet` nur bei `Near`.
pub struct SkyRow {
    pub kind: SkyRowKind,
    pub meteors: Option<Meteors>,
    pub planet: Option<Wanderer>,
}

fn facing_out(facing: sky::Facing) -> Facing {
    match facing {
        sky::Facing::N => Facing::N,
        sky::Facing::NE => Facing::NE,
        sky::Facing::E => Facing::E,
        sky::Facing::SE => Facing::SE,
        sky::Facing::S => Facing::S,
        sky::Facing::SW => Facing::SW,
        sky::Facing::W => Facing::W,
        sky::Facing::NW => Facing::NW,
    }
}

fn height_out(height: sky::Height) -> SkyHeight {
    match height {
        sky::Height::Low => SkyHeight::Low,
        sky::Height::Half => SkyHeight::Half,
        sky::Height::High => SkyHeight::High,
        sky::Height::Overhead => SkyHeight::Overhead,
    }
}

fn planet_out(planet: sky::Wanderer) -> Wanderer {
    match planet {
        sky::Wanderer::Mercury => Wanderer::Mercury,
        sky::Wanderer::Venus => Wanderer::Venus,
        sky::Wanderer::Mars => Wanderer::Mars,
        sky::Wanderer::Jupiter => Wanderer::Jupiter,
        sky::Wanderer::Saturn => Wanderer::Saturn,
    }
}

fn figure_out(figure: sky::Figure) -> SkyFigure {
    match figure {
        sky::Figure::Plough => SkyFigure::Plough,
        sky::Figure::Cassiopeia => SkyFigure::Cassiopeia,
        sky::Figure::Orion => SkyFigure::Orion,
        sky::Figure::Vega => SkyFigure::Vega,
        sky::Figure::Arcturus => SkyFigure::Arcturus,
        sky::Figure::Regulus => SkyFigure::Regulus,
        sky::Figure::Capella => SkyFigure::Capella,
        sky::Figure::Sirius => SkyFigure::Sirius,
        sky::Figure::Pegasus => SkyFigure::Pegasus,
    }
}

fn shape_out(shape: sky::MoonShape) -> MoonShape {
    match shape {
        sky::MoonShape::New => MoonShape::New,
        sky::MoonShape::Crescent => MoonShape::Crescent,
        sky::MoonShape::Half => MoonShape::Half,
        sky::MoonShape::Gibbous => MoonShape::Gibbous,
        sky::MoonShape::NearlyFull => MoonShape::NearlyFull,
        sky::MoonShape::Full => MoonShape::Full,
    }
}

fn clouds_out(clouds: sky::Clouds) -> SkyClouds {
    match clouds {
        sky::Clouds::Clear => SkyClouds::Clear,
        sky::Clouds::Mixed => SkyClouds::Mixed,
        sky::Clouds::Overcast => SkyClouds::Overcast,
    }
}

fn meteors_out(meteors: sky::Meteors) -> Meteors {
    match meteors {
        sky::Meteors::Perseids => Meteors::Perseids,
        sky::Meteors::Geminids => Meteors::Geminids,
    }
}

fn ask_in(ask: SkyAsk) -> Result<sky::SkyAsk, String> {
    let (tz, day_start) = zone_and_start(&ask.time_zone, ask.day_start_min)?;
    Ok(sky::SkyAsk {
        now: at(ask.now_ms)?,
        tz,
        day_start,
        place: ask.lat.zip(ask.lon).map(|(lat, lon)| sky::SkyPlace { lat, lon }),
        clouds: ask
            .clouds
            .into_iter()
            .map(|hour| Ok(sky::CloudHour { at: at(hour.at_ms)?, cover: hour.cover }))
            .collect::<Result<_, String>>()?,
        clouds_at: ask.clouds_ms.map(at).transpose()?,
    })
}

fn ms(at: Option<DateTime<Utc>>) -> Option<i64> {
    at.map(|at| at.timestamp_millis())
}

fn seen_out(seen: sky::SkySeen) -> SkySeen {
    SkySeen {
        facing: facing_out(seen.facing),
        height: height_out(seen.height),
        from_ms: ms(seen.from),
        until_ms: ms(seen.until),
        clears: seen.clears,
    }
}

fn edge_out((at, facing): (DateTime<Utc>, sky::Facing)) -> SkyEdge {
    SkyEdge { at_ms: at.timestamp_millis(), facing: facing_out(facing) }
}

/// Leer ohne Ort außerhalb von Deutschland und wenn der Ort weit weg von der Handyzeit liegt.
#[flutter_rust_bridge::frb(sync)]
pub fn sky_night(ask: SkyAsk) -> Result<Option<SkyNight>, String> {
    Ok(sky::sky_night(&ask_in(ask)?).map(|night| SkyNight {
        day: night.day.to_string(),
        guessed: night.guessed,
        sunset: night.sunset.map(edge_out),
        stars_ms: ms(night.stars),
        late_stars: night.late_stars,
        moon: MoonNight {
            shape: shape_out(night.moon.shape),
            waxing: night.moon.waxing,
            seen: night.moon.seen.map(seen_out),
            rise: night.moon.rise.map(edge_out),
            gone: night.moon.gone,
        },
        near_moon: night
            .near_moon
            .map(|(planet, from)| SkyNear { planet: planet_out(planet), from_ms: ms(from) }),
        planets: night
            .planets
            .into_iter()
            .map(|(planet, seen)| SkyPlanet { planet: planet_out(planet), seen: seen_out(seen) })
            .collect(),
        figures: night
            .figures
            .into_iter()
            .map(|(figure, facing, height)| SkyStars {
                figure: figure_out(figure),
                facing: facing_out(facing),
                height: height_out(height),
            })
            .collect(),
        shower: night.shower.map(|s| SkyShower {
            meteors: meteors_out(s.meteors),
            peak: s.peak,
            bright_moon: s.bright_moon,
        }),
        eclipse: night.eclipse.map(|e| MoonEclipse {
            from_ms: ms(e.from),
            deepest_ms: e.deepest.timestamp_millis(),
            total: e.total,
            late: e.late,
        }),
        clouds: night.clouds.map(clouds_out),
    }))
}

/// Ab drei Tage vorher, nur wenn sie am Ort zu sehen ist.
#[flutter_rust_bridge::frb(sync)]
pub fn sky_sun_eclipse(ask: SkyAsk) -> Result<Option<SunEclipse>, String> {
    Ok(sky::sun_eclipse(&ask_in(ask)?).map(|e| SunEclipse {
        day: e.day.to_string(),
        from_ms: e.from.timestamp_millis(),
        deepest_ms: e.deepest.timestamp_millis(),
        low: e.low,
    }))
}

/// Die seltene Zeile auf „Heute“.
#[flutter_rust_bridge::frb(sync)]
pub fn sky_row(ask: SkyAsk) -> Result<Option<SkyRow>, String> {
    let ask = ask_in(ask)?;
    let row = sky::sky_night(&ask).and_then(|night| sky::sky_row(&night, ask.now, ask.tz));
    Ok(row.map(|row| match row {
        sky::SkyRow::Eclipse => SkyRow { kind: SkyRowKind::Eclipse, meteors: None, planet: None },
        sky::SkyRow::Shower(meteors) => {
            SkyRow { kind: SkyRowKind::Shower, meteors: Some(meteors_out(meteors)), planet: None }
        }
        sky::SkyRow::Near(planet) => {
            SkyRow { kind: SkyRowKind::Near, meteors: None, planet: Some(planet_out(planet)) }
        }
    }))
}

/// Braucht keinen Ort.
#[flutter_rust_bridge::frb(sync)]
pub fn sky_moon(now_ms: i64) -> Result<SkyMoon, String> {
    let (shape, waxing) = sky::moon_shape(at(now_ms)?);
    Ok(SkyMoon { shape: shape_out(shape), waxing })
}

/// Braucht keinen Ort und kennt darum weder die Stunde noch hellen Mond.
#[flutter_rust_bridge::frb(sync)]
pub fn sky_shower(now_ms: i64, time_zone: String, day_start_min: u32) -> Result<Option<Meteors>, String> {
    let (tz, day_start) = zone_and_start(&time_zone, day_start_min)?;
    let day = domain::local_day(at(now_ms)?, tz, day_start);
    Ok(sky::shower_on(day, tz).map(|(meteors, _)| meteors_out(meteors)))
}

#[cfg(test)]
mod tests {
    use super::*;

    // 15.01.2027, 18:00 in Kassel
    fn ask(lat: Option<f64>, clouds: Vec<CloudHour>) -> SkyAsk {
        let now_ms = 1_800_032_400_000;
        SkyAsk {
            now_ms,
            time_zone: "Europe/Berlin".into(),
            day_start_min: 240,
            lat,
            lon: Some(9.5),
            clouds,
            clouds_ms: Some(now_ms),
        }
    }

    #[test]
    fn abend_mit_halbem_mond() {
        let night = sky_night(ask(Some(51.3), vec![])).unwrap().unwrap();
        assert_eq!((night.day.as_str(), night.guessed), ("2027-01-15", false));
        assert!(night.moon.waxing && night.moon.seen.is_some() && night.stars_ms.is_some());
        assert!(!night.figures.is_empty() && night.clouds.is_none());
        let moon = sky_moon(1_800_032_400_000).unwrap();
        assert_eq!((moon.shape, moon.waxing), (night.moon.shape, true));
        assert!(sky_night(ask(None, vec![])).unwrap().unwrap().guessed);
    }

    #[test]
    fn wolken_kommen_an_und_kaputte_zone_faellt_auf() {
        let overcast = (0..12).map(|n| CloudHour { at_ms: 1_800_032_400_000 + n * 3_600_000, cover: 100 }).collect();
        assert_eq!(sky_night(ask(Some(51.3), overcast)).unwrap().unwrap().clouds, Some(SkyClouds::Overcast));
        assert!(sky_row(SkyAsk { time_zone: "Mond".into(), ..ask(None, vec![]) }).is_err());
        assert!(sky_sun_eclipse(ask(Some(51.3), vec![])).unwrap().is_none());
    }

    #[test]
    fn sternschnuppen_ohne_ort() {
        let new_york = |now_ms| sky_shower(now_ms, "America/New_York".into(), 240).unwrap();
        // 13.08.2027 und 01.09.2027, jeweils 20:00 UTC
        assert_eq!(new_york(1_818_187_200_000), Some(Meteors::Perseids));
        assert_eq!(new_york(1_819_828_800_000), None);
    }
}
