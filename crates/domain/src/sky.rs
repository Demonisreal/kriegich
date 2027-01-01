use chrono::{DateTime, Days, NaiveDate, NaiveTime, Offset, TimeDelta, TimeZone, Utc};
use chrono_tz::Tz;

use crate::{clock, local_day, to_utc};

const MIDDLE: SkyPlace = SkyPlace { lat: 51.3, lon: 9.5 };
// weiter weg passen Handyzeit und Ort nicht mehr zusammen
const ZONE_HOURS: f64 = 3.0;
const RISE_ALT: f64 = -0.833;
const DUSK_ALT: f64 = -6.0;
const STARS_ALT: f64 = -9.0;
const MOON_FROM: f64 = 5.0;
const PLANET_FROM: f64 = 8.0;
const LOW: f64 = 15.0;
const HIGH: f64 = 40.0;
const OVERHEAD: f64 = 70.0;
const NEAR: f64 = 4.0;
// kürzer lohnt der Blick nicht, und gerundet stünde zweimal dieselbe Zeit da
const LASTS: TimeDelta = TimeDelta::minutes(15);
const MERCURY_MAG: f64 = 0.5;
const SUN_COVER: f64 = 0.1;
const SUN_LOW: f64 = 5.0;
const SUN_DAYS: i64 = 3;
// der Mond liegt bis zu 0,15 Grad daneben, das sind gut 15 Minuten, und auf Bergen geht die Sonne später unter
const SUN_AFTER: TimeDelta = TimeDelta::minutes(30);
const CLOUDS_VALID: TimeDelta = TimeDelta::hours(24);
const HOUR: TimeDelta = TimeDelta::hours(1);
// in Galicien steht die Sonne im Sommer erst gegen halb drei am tiefsten
const UNTIL_LOWEST: TimeDelta = TimeDelta::hours(15);
const MINUTE: TimeDelta = TimeDelta::minutes(1);

// Minuten der Ortszeit
const EVENING_FROM: u16 = 21 * 60;
const LATE_STARS: u16 = 22 * 60;
const ROW_FROM: u16 = 12 * 60;
const ROW_UNTIL: u16 = 22 * 60 + 30;
const EVENING_UNTIL: u16 = 23 * 60;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SkyPlace {
    pub lat: f64,
    pub lon: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CloudHour {
    pub at: DateTime<Utc>,
    pub cover: u8,
}

#[derive(Debug, Clone, PartialEq)]
pub struct SkyAsk {
    pub now: DateTime<Utc>,
    pub tz: Tz,
    pub day_start: NaiveTime,
    pub place: Option<SkyPlace>,
    pub clouds: Vec<CloudHour>,
    pub clouds_at: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Height {
    Low,
    Half,
    High,
    Overhead,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Wanderer {
    Mercury,
    Venus,
    Mars,
    Jupiter,
    Saturn,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Figure {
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MoonShape {
    New,
    Crescent,
    Half,
    Gibbous,
    NearlyFull,
    Full,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Clouds {
    Clear,
    Mixed,
    Overcast,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Meteors {
    Perseids,
    Geminids,
}

/// `from` leer: schon zu sehen. `until` leer: bleibt bis zum Ende des Abends.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SkySeen {
    pub facing: Facing,
    pub height: Height,
    pub from: Option<DateTime<Utc>>,
    pub until: Option<DateTime<Utc>>,
    /// kommt im Lauf des Abends über 15 Grad
    pub clears: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MoonNight {
    pub shape: MoonShape,
    pub waxing: bool,
    pub seen: Option<SkySeen>,
    /// nur, wenn er am Abend nicht zu sehen ist und noch aufgeht, bevor es hell wird
    pub rise: Option<(DateTime<Utc>, Facing)>,
    /// war in dieser Nacht schon zu sehen
    pub gone: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Shower {
    pub meteors: Meteors,
    pub peak: bool,
    pub bright_moon: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MoonEclipse {
    pub from: Option<DateTime<Utc>>,
    pub deepest: DateTime<Utc>,
    /// im dunkelsten Moment, den man hier sieht, liegt er ganz im Schatten
    pub total: bool,
    pub late: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SunEclipse {
    pub day: NaiveDate,
    pub from: DateTime<Utc>,
    pub deepest: DateTime<Utc>,
    /// steht dann unter 5 Grad
    pub low: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct SkyNight {
    pub day: NaiveDate,
    /// ohne Ort, gerechnet für die Mitte von Deutschland
    pub guessed: bool,
    pub sunset: Option<(DateTime<Utc>, Facing)>,
    /// leer: Es wird nicht richtig dunkel.
    pub stars: Option<DateTime<Utc>>,
    pub late_stars: bool,
    pub moon: MoonNight,
    pub near_moon: Option<(Wanderer, Option<DateTime<Utc>>)>,
    pub planets: Vec<(Wanderer, SkySeen)>,
    pub figures: Vec<(Figure, Facing, Height)>,
    pub shower: Option<Shower>,
    pub eclipse: Option<MoonEclipse>,
    pub clouds: Option<Clouds>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SkyRow {
    Eclipse,
    Shower(Meteors),
    Near(Wanderer),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Body {
    Sun,
    Moon,
    Planet(Wanderer),
}

// Bahnelemente nach Schlyter, je Wert am 31.12.1999 und Änderung je Tag
struct Orbit {
    node: (f64, f64),
    tilt: (f64, f64),
    peri: (f64, f64),
    axis: f64,
    ecc: (f64, f64),
    mean: (f64, f64),
}

const SUN: Orbit = Orbit {
    node: (0.0, 0.0),
    tilt: (0.0, 0.0),
    peri: (282.9404, 4.70935e-5),
    axis: 1.0,
    ecc: (0.016709, -1.151e-9),
    mean: (356.0470, 0.9856002585),
};
const MOON: Orbit = Orbit {
    node: (125.1228, -0.0529538083),
    tilt: (5.1454, 0.0),
    peri: (318.0634, 0.1643573223),
    axis: 60.2666,
    ecc: (0.0549, 0.0),
    mean: (115.3654, 13.0649929509),
};
const MERCURY: Orbit = Orbit {
    node: (48.3313, 3.24587e-5),
    tilt: (7.0047, 5.00e-8),
    peri: (29.1241, 1.01444e-5),
    axis: 0.387098,
    ecc: (0.205635, 5.59e-10),
    mean: (168.6562, 4.0923344368),
};
const VENUS: Orbit = Orbit {
    node: (76.6799, 2.46590e-5),
    tilt: (3.3946, 2.75e-8),
    peri: (54.8910, 1.38374e-5),
    axis: 0.723330,
    ecc: (0.006773, -1.302e-9),
    mean: (48.0052, 1.6021302244),
};
const MARS: Orbit = Orbit {
    node: (49.5574, 2.11081e-5),
    tilt: (1.8497, -1.78e-8),
    peri: (286.5016, 2.92961e-5),
    axis: 1.523688,
    ecc: (0.093405, 2.516e-9),
    mean: (18.6021, 0.5240207766),
};
const JUPITER: Orbit = Orbit {
    node: (100.4542, 2.76854e-5),
    tilt: (1.3030, -1.557e-7),
    peri: (273.8777, 1.64505e-5),
    axis: 5.20256,
    ecc: (0.048498, 4.469e-9),
    mean: (19.8950, 0.0830853001),
};
const SATURN: Orbit = Orbit {
    node: (113.6634, 2.38980e-5),
    tilt: (2.4886, -1.081e-7),
    peri: (339.3939, 2.97661e-5),
    axis: 9.55475,
    ecc: (0.055546, -9.499e-9),
    mean: (316.9670, 0.0334442282),
};

// Reihenfolge ist Vorrang, dazu Rektaszension, Deklination (Epoche 2000) und Mindesthöhe
const FIGURES: [(Figure, f64, f64, f64); 9] = [
    (Figure::Orion, 84.053, -1.202, 15.0),
    (Figure::Sirius, 101.287, -16.716, 10.0),
    (Figure::Plough, 193.507, 55.960, 20.0),
    (Figure::Vega, 279.235, 38.784, 20.0),
    (Figure::Arcturus, 213.915, 19.183, 20.0),
    (Figure::Pegasus, 346.07, 21.64, 20.0),
    (Figure::Cassiopeia, 14.177, 60.717, 20.0),
    (Figure::Regulus, 152.093, 11.967, 20.0),
    (Figure::Capella, 79.172, 45.998, 20.0),
];

// Länge der Sonne am Höhepunkt, Epoche 2000 (IMO 2027)
const METEORS: [(Meteors, f64); 2] = [(Meteors::Perseids, 140.0), (Meteors::Geminids, 262.2)];

// Höhepunkt in UTC, Dauer im Kernschatten, Dauer der Totalität in Minuten (Espenak, NASA)
const MOON_ECLIPSES: [(&str, i64, i64); 18] = [
    ("2028-07-06T18:20:00Z", 141, 0),
    ("2028-12-31T16:52:00Z", 209, 71),
    ("2029-06-26T03:22:00Z", 220, 102),
    ("2029-12-20T22:42:00Z", 213, 54),
    ("2030-06-15T18:33:00Z", 144, 0),
    ("2032-04-25T15:14:00Z", 211, 66),
    ("2032-10-18T19:02:00Z", 196, 47),
    ("2033-04-14T19:13:00Z", 215, 49),
    ("2033-10-08T10:55:00Z", 202, 79),
    ("2035-08-19T01:11:00Z", 77, 0),
    ("2036-02-11T22:12:00Z", 202, 74),
    ("2036-08-07T02:51:00Z", 231, 95),
    ("2037-01-31T14:00:00Z", 197, 64),
    ("2037-07-27T04:09:00Z", 192, 0),
    ("2039-06-06T18:53:00Z", 179, 0),
    ("2039-11-30T16:55:00Z", 206, 0),
    ("2040-05-26T11:45:00Z", 211, 92),
    ("2040-11-18T19:03:00Z", 220, 88),
];

// Höhepunkt irgendwo auf der Erde in UTC, was der Ort sieht, wird gerechnet (Espenak, NASA)
const SUN_ECLIPSES: [&str; 32] = [
    "2027-02-06T15:59:00Z",
    "2027-08-02T10:06:00Z",
    "2028-01-26T15:07:00Z",
    "2028-07-22T02:55:00Z",
    "2029-01-14T17:12:00Z",
    "2029-06-12T04:05:00Z",
    "2029-07-11T15:36:00Z",
    "2029-12-05T15:02:00Z",
    "2030-06-01T06:28:00Z",
    "2030-11-25T06:50:00Z",
    "2031-05-21T07:14:00Z",
    "2031-11-14T21:06:00Z",
    "2032-05-09T13:25:00Z",
    "2032-11-03T05:33:00Z",
    "2033-03-30T18:01:00Z",
    "2033-09-23T13:53:00Z",
    "2034-03-20T10:17:00Z",
    "2034-09-12T16:18:00Z",
    "2035-03-09T23:04:00Z",
    "2035-09-02T01:55:00Z",
    "2036-02-27T04:45:00Z",
    "2036-07-23T10:30:00Z",
    "2036-08-21T17:24:00Z",
    "2037-01-16T09:47:00Z",
    "2037-07-13T02:39:00Z",
    "2038-01-05T13:45:00Z",
    "2038-07-02T13:31:00Z",
    "2038-12-26T00:58:00Z",
    "2039-06-21T17:11:00Z",
    "2039-12-15T16:22:00Z",
    "2040-05-11T03:41:00Z",
    "2040-11-04T19:07:00Z",
];

fn sin(deg: f64) -> f64 {
    deg.to_radians().sin()
}

fn cos(deg: f64) -> f64 {
    deg.to_radians().cos()
}

fn atan2(y: f64, x: f64) -> f64 {
    y.atan2(x).to_degrees()
}

fn asin(ratio: f64) -> f64 {
    ratio.clamp(-1.0, 1.0).asin().to_degrees()
}

fn acos(ratio: f64) -> f64 {
    ratio.clamp(-1.0, 1.0).acos().to_degrees()
}

// Tage seit dem 31.12.1999, 0:00 UTC
fn epoch_days(at: DateTime<Utc>) -> f64 {
    at.timestamp() as f64 / 86_400.0 - 10_956.0
}

impl Orbit {
    fn mean_at(&self, d: f64) -> f64 {
        (self.mean.0 + self.mean.1 * d).rem_euclid(360.0)
    }

    fn peri_at(&self, d: f64) -> f64 {
        self.peri.0 + self.peri.1 * d
    }

    fn node_at(&self, d: f64) -> f64 {
        self.node.0 + self.node.1 * d
    }

    // Länge, Breite und Abstand vom Körper in der Mitte
    fn at(&self, d: f64) -> (f64, f64, f64) {
        let (node, tilt, ecc) = (self.node_at(d), self.tilt.0 + self.tilt.1 * d, self.ecc.0 + self.ecc.1 * d);
        let mean = self.mean_at(d).to_radians();
        let mut anomaly = mean + ecc * mean.sin() * (1.0 + ecc * mean.cos());
        for _ in 0..6 {
            anomaly -= (anomaly - ecc * anomaly.sin() - mean) / (1.0 - ecc * anomaly.cos());
        }
        let x = self.axis * (anomaly.cos() - ecc);
        let y = self.axis * (1.0 - ecc * ecc).sqrt() * anomaly.sin();
        let along = atan2(y, x) + self.peri_at(d);
        let lon = atan2(
            sin(node) * cos(along) + cos(node) * sin(along) * cos(tilt),
            cos(node) * cos(along) - sin(node) * sin(along) * cos(tilt),
        );
        (lon, asin(sin(along) * sin(tilt)), x.hypot(y))
    }
}

// von der Erdmitte aus; `dist` beim Mond in Erdradien, sonst in astronomischen Einheiten
struct Spotted {
    lon: f64,
    lat: f64,
    dist: f64,
    from_sun: f64,
}

fn spot(body: Body, d: f64) -> Spotted {
    let (sun_lon, _, sun_dist) = SUN.at(d);
    let planet = match body {
        Body::Sun => return Spotted { lon: sun_lon, lat: 0.0, dist: sun_dist, from_sun: 0.0 },
        Body::Moon => return moon_spot(d),
        Body::Planet(planet) => planet,
    };
    let (jup, sat) = (JUPITER.mean_at(d), SATURN.mean_at(d));
    let (mut lon, mut lat, r) = match planet {
        Wanderer::Mercury => MERCURY.at(d),
        Wanderer::Venus => VENUS.at(d),
        Wanderer::Mars => MARS.at(d),
        Wanderer::Jupiter => JUPITER.at(d),
        Wanderer::Saturn => SATURN.at(d),
    };
    match planet {
        Wanderer::Jupiter => {
            lon += -0.332 * sin(2.0 * jup - 5.0 * sat - 67.6) - 0.056 * sin(2.0 * jup - 2.0 * sat + 21.0)
                + 0.042 * sin(3.0 * jup - 5.0 * sat + 21.0)
                - 0.036 * sin(jup - 2.0 * sat)
                + 0.022 * cos(jup - sat)
                + 0.023 * sin(2.0 * jup - 3.0 * sat + 52.0)
                - 0.016 * sin(jup - 5.0 * sat - 69.0);
        }
        Wanderer::Saturn => {
            lon += 0.812 * sin(2.0 * jup - 5.0 * sat - 67.6) - 0.229 * cos(2.0 * jup - 4.0 * sat - 2.0)
                + 0.119 * sin(jup - 2.0 * sat - 3.0)
                + 0.046 * sin(2.0 * jup - 6.0 * sat - 69.0)
                + 0.014 * sin(jup - 3.0 * sat + 32.0);
            lat += -0.020 * cos(2.0 * jup - 4.0 * sat - 2.0) + 0.018 * sin(2.0 * jup - 6.0 * sat - 49.0);
        }
        _ => {}
    }
    let x = r * cos(lon) * cos(lat) + sun_dist * cos(sun_lon);
    let y = r * sin(lon) * cos(lat) + sun_dist * sin(sun_lon);
    let z = r * sin(lat);
    let dist = (x * x + y * y + z * z).sqrt();
    Spotted { lon: atan2(y, x), lat: asin(z / dist), dist, from_sun: r }
}

fn moon_spot(d: f64) -> Spotted {
    let (lon, lat, dist) = MOON.at(d);
    let (sun, moon) = (SUN.mean_at(d), MOON.mean_at(d));
    let mean_lon = moon + MOON.peri_at(d) + MOON.node_at(d);
    let away = mean_lon - sun - SUN.peri_at(d);
    let arg = mean_lon - MOON.node_at(d);
    let lon = lon - 1.274 * sin(moon - 2.0 * away) + 0.658 * sin(2.0 * away)
        - 0.186 * sin(sun)
        - 0.059 * sin(2.0 * moon - 2.0 * away)
        - 0.057 * sin(moon - 2.0 * away + sun)
        + 0.053 * sin(moon + 2.0 * away)
        + 0.046 * sin(2.0 * away - sun)
        + 0.041 * sin(moon - sun)
        - 0.035 * sin(away)
        - 0.031 * sin(moon + sun)
        - 0.015 * sin(2.0 * arg - 2.0 * away)
        + 0.011 * sin(moon - 4.0 * away);
    let lat = lat - 0.173 * sin(arg - 2.0 * away)
        - 0.055 * sin(moon - arg - 2.0 * away)
        - 0.046 * sin(moon + arg - 2.0 * away)
        + 0.033 * sin(arg + 2.0 * away)
        + 0.017 * sin(2.0 * moon + arg);
    let dist = dist - 0.58 * cos(moon - 2.0 * away) - 0.46 * cos(2.0 * away);
    Spotted { lon, lat, dist, from_sun: 0.0 }
}

#[derive(Debug, Clone, Copy, PartialEq)]
struct Aim {
    az: f64,
    alt: f64,
}

impl Aim {
    fn apart(self, other: Aim) -> f64 {
        acos(sin(self.alt) * sin(other.alt) + cos(self.alt) * cos(other.alt) * cos(self.az - other.az))
    }

    fn facing(self) -> Facing {
        use Facing::*;
        [N, NE, E, SE, S, SW, W, NW][((self.az + 22.5) / 45.0) as usize % 8]
    }

    fn height(self) -> Height {
        match self.alt {
            ..LOW => Height::Low,
            ..HIGH => Height::Half,
            ..OVERHEAD => Height::High,
            _ => Height::Overhead,
        }
    }
}

fn star_aim(ra: f64, dec: f64, at: DateTime<Utc>, place: SkyPlace) -> Aim {
    let d = epoch_days(at);
    let sidereal = SUN.mean_at(d) + SUN.peri_at(d) + 180.0 + d.rem_euclid(1.0) * 360.0 + place.lon;
    let hour = sidereal - ra;
    let (x, y, z) = (cos(hour) * cos(dec), sin(hour) * cos(dec), sin(dec));
    let south = x * sin(place.lat) - z * cos(place.lat);
    let up = x * cos(place.lat) + z * sin(place.lat);
    Aim { az: (atan2(y, south) + 180.0).rem_euclid(360.0), alt: asin(up) }
}

fn aim(body: Body, at: DateTime<Utc>, place: SkyPlace) -> Aim {
    let d = epoch_days(at);
    let Spotted { lon, lat, dist, .. } = spot(body, d);
    let axis = 23.4393 - 3.563e-7 * d;
    let (x, y, z) = (cos(lon) * cos(lat), sin(lon) * cos(lat), sin(lat));
    let ra = atan2(y * cos(axis) - z * sin(axis), x);
    let mut aim = star_aim(ra, asin(y * sin(axis) + z * cos(axis)), at, place);
    // der Mond ist so nah, dass er von der Oberfläche aus tiefer steht
    if body == Body::Moon {
        aim.alt -= asin(cos(aim.alt) / dist);
    }
    aim
}

fn crossing(
    body: Body,
    place: SkyPlace,
    (from, to): (DateTime<Utc>, DateTime<Utc>),
    limit: f64,
    rising: bool,
) -> Option<DateTime<Utc>> {
    let step = TimeDelta::minutes(10);
    let above = |at| aim(body, at, place).alt >= limit;
    let mut at = from;
    while at < to {
        if above(at) != rising && above(at + step) == rising {
            let (mut before, mut after) = (at, at + step);
            while after - before > TimeDelta::seconds(5) {
                let mid = before + (after - before) / 2;
                if above(mid) == rising { after = mid } else { before = mid }
            }
            return Some(after).filter(|&at| at <= to);
        }
        at += step;
    }
    None
}

// auf Viertelstunden, genauer stimmt es zwischen Häusern und Bäumen nicht.
fn quarter(at: DateTime<Utc>) -> DateTime<Utc> {
    let secs = (at.timestamp() + 450).div_euclid(900) * 900;
    DateTime::from_timestamp(secs, 0).unwrap()
}

fn moon_angle(at: DateTime<Utc>) -> f64 {
    let d = epoch_days(at);
    (spot(Body::Moon, d).lon - spot(Body::Sun, d).lon).rem_euclid(360.0)
}

fn moon_lit(at: DateTime<Utc>) -> f64 {
    (1.0 - cos(moon_angle(at)) * cos(spot(Body::Moon, epoch_days(at)).lat)) / 2.0
}

/// Form und ob er zunimmt, dafür braucht es keinen Ort.
pub fn moon_shape(at: DateTime<Utc>) -> (MoonShape, bool) {
    let angle = moon_angle(at);
    let shape = match angle.min(360.0 - angle) {
        ..=12.0 => MoonShape::New,
        ..84.0 => MoonShape::Crescent,
        ..=96.0 => MoonShape::Half,
        ..135.0 => MoonShape::Gibbous,
        ..168.0 => MoonShape::NearlyFull,
        _ => MoonShape::Full,
    };
    (shape, angle < 180.0)
}

/// Der Strom dieser Nacht und ob es die mit den meisten ist, die Nächte daneben zählen mit.
pub fn shower_on(day: NaiveDate, tz: Tz) -> Option<(Meteors, bool)> {
    let off = |peak: f64, day: NaiveDate| {
        let d = epoch_days(to_utc(tz, (day + Days::new(1)).and_time(clock(60))));
        // zurück auf die Epoche 2000, dort steht die Tabelle
        let lon = spot(Body::Sun, d).lon - 3.82394e-5 * d;
        ((lon - peak + 180.0).rem_euclid(360.0) - 180.0).abs()
    };
    METEORS.iter().find_map(|&(meteors, peak)| {
        let nearest = |day| {
            off(peak, day) < 2.0
                && off(peak, day) < off(peak, day - Days::new(1))
                && off(peak, day) <= off(peak, day + Days::new(1))
        };
        if nearest(day) {
            return Some((meteors, true));
        }
        (nearest(day - Days::new(1)) || nearest(day + Days::new(1))).then_some((meteors, false))
    })
}

struct Evening {
    place: SkyPlace,
    now: DateTime<Utc>,
    noon: DateTime<Utc>,
    dusk: Option<DateTime<Utc>>,
    stars: Option<DateTime<Utc>>,
    // der ganze Abend, egal wie spät es ist
    end: DateTime<Utc>,
    // was davon noch kommt
    from: DateTime<Utc>,
    until: DateTime<Utc>,
    day_end: DateTime<Utc>,
}

// Stunden zwischen Handyzeit und Sonnenzeit am Ort
fn zone_gap(tz: Tz, at: DateTime<Utc>, place: SkyPlace) -> f64 {
    let offset = tz.offset_from_utc_datetime(&at.naive_utc()).fix().local_minus_utc();
    (f64::from(offset) / 3600.0 - place.lon / 15.0 + 12.0).rem_euclid(24.0) - 12.0
}

fn sky_place(ask: &SkyAsk) -> Option<(SkyPlace, bool)> {
    match ask.place {
        Some(place) => (zone_gap(ask.tz, ask.now, place).abs() <= ZONE_HOURS).then_some((place, false)),
        None => (ask.tz == chrono_tz::Europe::Berlin).then_some((MIDDLE, true)),
    }
}

impl Evening {
    fn new(ask: &SkyAsk, day: NaiveDate, place: SkyPlace) -> Evening {
        let local = |min| to_utc(ask.tz, day.and_time(clock(min)));
        let noon = local(12 * 60);
        let below = |limit| {
            if aim(Body::Sun, noon, place).alt < limit {
                return Some(noon);
            }
            crossing(Body::Sun, place, (noon, noon + UNTIL_LOWEST), limit, false)
        };
        let (dusk, stars) = (below(DUSK_ALT), below(STARS_ALT));
        let day_end = to_utc(ask.tz, (day + Days::new(1)).and_time(ask.day_start));
        let dark = stars.or(dusk).map(|at| at + HOUR);
        let end = dark.into_iter().fold(local(EVENING_UNTIL), DateTime::max).min(day_end);
        let from = ask.now.max(dusk.unwrap_or(local(EVENING_FROM)));
        let until = if ask.now > end { (ask.now + HOUR).min(day_end) } else { end };
        Evening { place, now: ask.now, noon, dusk, stars, end, from, until, day_end }
    }

    fn visible(&self, body: Body, at: DateTime<Utc>) -> bool {
        let sun = match body {
            // im hohen Norden bleibt es hell, der Mond ist trotzdem da
            Body::Moon if self.dusk.is_none() => 90.0,
            Body::Planet(Wanderer::Mars | Wanderer::Saturn) => STARS_ALT,
            _ => DUSK_ALT,
        };
        let lowest = if body == Body::Moon { MOON_FROM } else { PLANET_FROM };
        aim(body, at, self.place).alt >= lowest && aim(Body::Sun, at, self.place).alt <= sun + 0.01
    }

    fn minutes(&self, step: i32) -> impl Iterator<Item = DateTime<Utc>> + use<> {
        let (from, until) = (self.from, self.until);
        (0..).map(move |n| from + MINUTE * step * n).take_while(move |&at| at <= until)
    }

    fn still_to_come(&self, at: DateTime<Utc>) -> Option<DateTime<Utc>> {
        (at > self.now).then(|| quarter(at))
    }

    fn seen(&self, body: Body) -> Option<SkySeen> {
        let first = self.minutes(1).find(|&at| self.visible(body, at))?;
        let gone = self.minutes(1).find(|&at| at > first && !self.visible(body, at));
        if gone.is_some_and(|gone| gone - first <= LASTS) {
            return None;
        }
        let clears = self
            .minutes(5)
            .filter(|&at| at >= first && gone.is_none_or(|gone| at < gone))
            .any(|at| aim(body, at, self.place).alt >= LOW);
        let there = aim(body, first, self.place);
        Some(SkySeen {
            facing: there.facing(),
            height: there.height(),
            from: self.still_to_come(first),
            until: gone.map(|gone| quarter(gone - MINUTE)),
            clears,
        })
    }

    fn planet(&self, planet: Wanderer) -> Option<SkySeen> {
        let bright = planet != Wanderer::Mercury || mercury_mag(self.from) < MERCURY_MAG;
        self.seen(Body::Planet(planet)).filter(|_| bright)
    }

    fn moon(&self) -> MoonNight {
        let (shape, waxing) = moon_shape(self.from);
        if shape == MoonShape::New {
            return MoonNight { shape, waxing, seen: None, rise: None, gone: false };
        }
        let seen = self.seen(Body::Moon);
        // im Winter dämmert es erst lange nach vier
        let light = crossing(Body::Sun, self.place, (self.day_end, self.noon + HOUR * 24), DUSK_ALT, true);
        // gerade aufgegangen zählt mit, unter 5 Grad sieht man ihn noch nicht
        let night = (self.from - HOUR, light.unwrap_or(self.day_end));
        let rise = crossing(Body::Moon, self.place, night, RISE_ALT, true).filter(|_| seen.is_none());
        let since = self.dusk.unwrap_or(self.from);
        let gone = seen.is_none()
            && rise.is_none()
            && Evening { from: since, until: self.from + LASTS, ..*self }.seen(Body::Moon).is_some();
        MoonNight {
            shape,
            waxing,
            seen,
            rise: rise.map(|at| (quarter(at), aim(Body::Moon, at, self.place).facing())),
            gone,
        }
    }

    fn near_moon(&self, planets: &[(Wanderer, SkySeen)]) -> Option<(Wanderer, Option<DateTime<Utc>>)> {
        let mut best: Option<(f64, Wanderer, DateTime<Utc>)> = None;
        for at in self.minutes(5).filter(|&at| self.visible(Body::Moon, at)) {
            let moon = aim(Body::Moon, at, self.place);
            // Merkur ist dafür zu unscheinbar
            for &(planet, _) in planets.iter().filter(|(planet, _)| *planet != Wanderer::Mercury) {
                let gap = moon.apart(aim(Body::Planet(planet), at, self.place));
                if gap > NEAR || !self.visible(Body::Planet(planet), at) {
                    continue;
                }
                best = match best {
                    Some((least, held, since)) if held == planet => Some((least.min(gap), planet, since)),
                    Some((least, ..)) if least <= gap => best,
                    _ => Some((gap, planet, at)),
                };
            }
        }
        best.map(|(_, planet, since)| (planet, self.still_to_come(since)))
    }

    fn figures(&self) -> Vec<(Figure, Facing, Height)> {
        let Some(at) = self.stars.map(|stars| stars.max(self.now)) else {
            return Vec::new();
        };
        FIGURES
            .iter()
            .map(|&(figure, ra, dec, lowest)| (figure, star_aim(ra, dec, at, self.place), lowest))
            .filter(|(_, there, lowest)| there.alt >= *lowest)
            .map(|(figure, there, _)| (figure, there.facing(), there.height()))
            .take(2)
            .collect()
    }

    fn eclipse(&self) -> Option<MoonEclipse> {
        MOON_ECLIPSES.iter().find_map(|&(peak, minutes, total)| {
            let peak: DateTime<Utc> = peak.parse().unwrap();
            let half = TimeDelta::seconds(minutes * 30);
            if peak + half < self.now || peak - half > self.noon + HOUR * 24 {
                return None;
            }
            let up = |at: &DateTime<Utc>| aim(Body::Moon, *at, self.place).alt >= MOON_FROM;
            let shaded = || (0..=minutes).map(|n| peak - half + MINUTE * n as i32);
            let (first, last) = (shaded().find(up)?, shaded().rfind(up)?);
            if last < self.now || last - first <= LASTS {
                return None;
            }
            let deepest = peak.clamp(first, last);
            Some(MoonEclipse {
                from: self.still_to_come(first),
                deepest: quarter(deepest),
                total: total > 0 && (deepest - peak).abs() <= TimeDelta::seconds(total * 30),
                late: deepest > self.end,
            })
        })
    }

    fn clouds(&self, ask: &SkyAsk) -> Option<Clouds> {
        ask.clouds_at.filter(|&at| at <= ask.now && ask.now - at <= CLOUDS_VALID)?;
        let first = DateTime::from_timestamp(self.from.timestamp().div_euclid(3600) * 3600, 0)?;
        let covers = (0..)
            .map(|n| first + HOUR * n)
            .take_while(|&at| at <= self.until)
            .map(|at| ask.clouds.iter().find(|hour| hour.at == at).map(|hour| u32::from(hour.cover)))
            .collect::<Option<Vec<_>>>()?;
        Some(match f64::from(covers.iter().sum::<u32>()) / covers.len() as f64 {
            ..=30.0 => Clouds::Clear,
            ..=70.0 => Clouds::Mixed,
            _ => Clouds::Overcast,
        })
    }
}

fn mercury_mag(at: DateTime<Utc>) -> f64 {
    let d = epoch_days(at);
    let Spotted { dist, from_sun, .. } = spot(Body::Planet(Wanderer::Mercury), d);
    let sun = SUN.at(d).2;
    let phase = acos((from_sun * from_sun + dist * dist - sun * sun) / (2.0 * from_sun * dist));
    -0.36 + 5.0 * (from_sun * dist).log10() + 0.027 * phase + 2.2e-13 * phase.powi(6)
}

/// Leer ohne Ort außerhalb von Deutschland und wenn der Ort weit weg von der Handyzeit liegt.
pub fn sky_night(ask: &SkyAsk) -> Option<SkyNight> {
    use Wanderer::*;
    let (place, guessed) = sky_place(ask)?;
    let day = local_day(ask.now, ask.tz, ask.day_start);
    let evening = Evening::new(ask, day, place);
    let sunset = crossing(Body::Sun, place, (evening.noon, evening.noon + UNTIL_LOWEST), RISE_ALT, false);
    let moon = evening.moon();
    let mut planets: Vec<_> = [Mercury, Venus, Mars, Jupiter, Saturn]
        .into_iter()
        .filter_map(|planet| evening.planet(planet).map(|seen| (planet, seen)))
        .collect();
    planets.sort_by_key(|(_, seen)| seen.from);
    Some(SkyNight {
        day,
        guessed,
        sunset: sunset.map(|at| (quarter(at), aim(Body::Sun, at, place).facing())),
        stars: evening.stars.map(quarter),
        late_stars: evening.stars.is_some_and(|at| at > to_utc(ask.tz, day.and_time(clock(LATE_STARS)))),
        near_moon: evening.near_moon(&planets),
        planets,
        figures: evening.figures(),
        shower: shower_on(day, ask.tz).map(|(meteors, peak)| Shower {
            meteors,
            peak,
            bright_moon: moon.seen.is_some() && moon_lit(evening.from) >= 0.5,
        }),
        eclipse: evening.eclipse(),
        clouds: evening.clouds(ask),
        moon,
    })
}

// welcher Teil der Sonnenscheibe bedeckt ist
fn sun_cover(at: DateTime<Utc>, place: SkyPlace) -> f64 {
    let d = epoch_days(at);
    let (sun, moon) = (aim(Body::Sun, at, place), aim(Body::Moon, at, place));
    let away = spot(Body::Moon, d).dist;
    let a = 0.266564 / spot(Body::Sun, d).dist;
    let b = 15.6142 / away * (1.0 + sin(moon.alt) / away);
    let gap = sun.apart(moon);
    if gap >= a + b {
        return 0.0;
    }
    if gap <= (a - b).abs() {
        return (b / a).powi(2).min(1.0);
    }
    let of_sun = a * a * ((gap * gap + a * a - b * b) / (2.0 * gap * a)).acos();
    let of_moon = b * b * ((gap * gap + b * b - a * a) / (2.0 * gap * b)).acos();
    let kite = ((a + b - gap) * (gap + a - b) * (gap - a + b) * (gap + a + b)).sqrt() / 2.0;
    (of_sun + of_moon - kite) / (std::f64::consts::PI * a * a)
}

/// Ab drei Tage vorher bis nach dem Ende, auch bei tiefer Sonne, denn der Schutzhinweis steht nur hier.
pub fn sun_eclipse(ask: &SkyAsk) -> Option<SunEclipse> {
    let (place, _) = sky_place(ask)?;
    let today = local_day(ask.now, ask.tz, ask.day_start);
    SUN_ECLIPSES.iter().find_map(|peak| {
        let peak: DateTime<Utc> = peak.parse().unwrap();
        let ahead = peak.with_timezone(&ask.tz).date_naive() - today;
        if !(-1..=SUN_DAYS + 1).contains(&ahead.num_days()) {
            return None;
        }
        let covered: Vec<_> = (-240..=240)
            .map(|n| peak + MINUTE * n)
            .map(|at| (at, aim(Body::Sun, at, place).alt, sun_cover(at, place)))
            .filter(|&(_, alt, cover)| alt >= RISE_ALT && cover > 0.0)
            .collect();
        let (from, ..) = *covered.first()?;
        let (last, ..) = *covered.last()?;
        let &(deepest, alt, most) = covered.iter().max_by(|a, b| a.2.total_cmp(&b.2))?;
        let day = deepest.with_timezone(&ask.tz).date_naive();
        if most < SUN_COVER || last + SUN_AFTER < ask.now || (day - today).num_days() > SUN_DAYS {
            return None;
        }
        Some(SunEclipse { day, from: quarter(from), deepest: quarter(deepest), low: alt < SUN_LOW })
    })
}

/// Die seltene Zeile auf „Heute“, nur für etwas, das vor 22:30 zu sehen ist.
pub fn sky_row(night: &SkyNight, now: DateTime<Utc>, tz: Tz) -> Option<SkyRow> {
    let local = |min| to_utc(tz, night.day.and_time(clock(min)));
    let last = local(ROW_UNTIL);
    if now < local(ROW_FROM) || now > last || night.clouds == Some(Clouds::Overcast) {
        return None;
    }
    let early = |from: Option<DateTime<Utc>>| from.is_none_or(|at| at <= last);
    if night.eclipse.is_some_and(|eclipse| early(eclipse.from)) {
        return Some(SkyRow::Eclipse);
    }
    if let Some(Shower { meteors, peak: true, bright_moon: false }) = night.shower
        && night.stars.is_some_and(|at| at <= last)
    {
        return Some(SkyRow::Shower(meteors));
    }
    night.near_moon.filter(|(_, from)| early(*from)).map(|(planet, _)| SkyRow::Near(planet))
}

#[cfg(test)]
mod tests {
    use std::{fs, path::Path};

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    #[derive(Deserialize, Clone, Copy)]
    #[serde(try_from = "String")]
    struct At(DateTime<Utc>);

    impl TryFrom<String> for At {
        type Error = chrono::ParseError;

        fn try_from(text: String) -> Result<At, Self::Error> {
            text.parse().map(At)
        }
    }

    #[derive(Deserialize)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case", deny_unknown_fields)]
    enum Call {
        Aims(Vec<AimRef>),
        Crossings(Vec<CrossingRef>),
        Night(Asked),
        SunEclipse(Asked),
        Shapes(Vec<At>),
        Showers(Vec<String>),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct AimRef {
        body: String,
        at: At,
        az: f64,
        alt: f64,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CrossingRef {
        body: String,
        limit: f64,
        rising: bool,
        at: At,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Asked {
        now: At,
        #[serde(default = "berlin")]
        tz: String,
        #[serde(default = "kassel")]
        place: Option<(f64, f64)>,
        // Abrufzeit, erste Stunde, dann je Stunde ein Wert
        clouds: Option<(At, At, Vec<u8>)>,
    }

    fn berlin() -> String {
        "Europe/Berlin".into()
    }

    fn kassel() -> Option<(f64, f64)> {
        Some((51.3, 9.5))
    }

    fn ask(asked: Asked) -> SkyAsk {
        let (clouds_at, clouds) = asked.clouds.map_or((None, Vec::new()), |(At(at), At(first), covers)| {
            let hours = covers.iter().enumerate();
            (Some(at), hours.map(|(n, &cover)| CloudHour { at: first + HOUR * n as i32, cover }).collect())
        });
        SkyAsk {
            now: asked.now.0,
            tz: asked.tz.parse().unwrap(),
            day_start: clock(240),
            place: asked.place.map(|(lat, lon)| SkyPlace { lat, lon }),
            clouds,
            clouds_at,
        }
    }

    fn body(name: &str) -> Body {
        match name {
            "sun" => Body::Sun,
            "moon" => Body::Moon,
            "mercury" => Body::Planet(Wanderer::Mercury),
            "venus" => Body::Planet(Wanderer::Venus),
            "mars" => Body::Planet(Wanderer::Mars),
            "jupiter" => Body::Planet(Wanderer::Jupiter),
            "saturn" => Body::Planet(Wanderer::Saturn),
            _ => panic!("{name}"),
        }
    }

    fn word(name: impl std::fmt::Debug) -> Value {
        json!(format!("{name:?}"))
    }

    fn show(night: &SkyNight, ask: &SkyAsk) -> Value {
        let local = |at: DateTime<Utc>| json!(at.with_timezone(&ask.tz).format("%d.%m. %H:%M").to_string());
        let maybe = |at: Option<DateTime<Utc>>| at.map_or(Value::Null, local);
        let seen = |s: &SkySeen| {
            json!({
                "facing": word(s.facing),
                "height": word(s.height),
                "from": maybe(s.from),
                "until": maybe(s.until),
                "clears": s.clears,
            })
        };
        json!({
            "day": night.day.to_string(),
            "guessed": night.guessed,
            "sunset": night.sunset.map(|(at, facing)| json!([local(at), word(facing)])),
            "stars": maybe(night.stars),
            "late_stars": night.late_stars,
            "moon": [word(night.moon.shape), night.moon.waxing],
            "moon_seen": night.moon.seen.as_ref().map(seen),
            "moon_rise": night.moon.rise.map(|(at, facing)| json!([local(at), word(facing)])),
            "moon_gone": night.moon.gone,
            "near": night.near_moon.map(|(planet, from)| json!([word(planet), maybe(from)])),
            "planets": night.planets.iter().map(|(planet, _)| word(planet)).collect::<Vec<_>>(),
            "seen": night.planets.iter().map(|(planet, s)| (format!("{planet:?}"), seen(s))).collect::<serde_json::Map<_, _>>(),
            "figures": night.figures.iter().map(|(f, facing, height)| json!([word(f), word(facing), word(height)])).collect::<Vec<_>>(),
            "shower": night.shower.map(|s| json!([word(s.meteors), s.peak, s.bright_moon])),
            "eclipse": night.eclipse.map(|e| {
                json!({ "from": maybe(e.from), "deepest": local(e.deepest), "total": e.total, "late": e.late })
            }),
            "clouds": night.clouds.map(word),
            "row": sky_row(night, ask.now, ask.tz).map(word),
        })
    }

    // verglichen wird nur, was der Fall nennt
    fn differs(got: &Value, expect: &Value) -> bool {
        match (got, expect) {
            (Value::Object(got), Value::Object(expect)) => {
                expect.iter().any(|(key, want)| got.get(key).is_none_or(|have| differs(have, want)))
            }
            (Value::Array(got), Value::Array(expect)) => {
                got.len() != expect.len() || got.iter().zip(expect).any(|(have, want)| differs(have, want))
            }
            _ => got != expect,
        }
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Aims(refs) => {
                let mut worst: std::collections::BTreeMap<_, f64> = Default::default();
                for r in &refs {
                    let At(at) = r.at;
                    let gap = aim(body(&r.body), at, MIDDLE).apart(Aim { az: r.az, alt: r.alt });
                    let most = worst.entry(r.body.clone()).or_default();
                    *most = most.max(gap);
                    assert!(gap <= if r.body == "moon" { 0.15 } else { 0.06 }, "{} {at}: {gap:.3} Grad", r.body);
                }
                println!("Horizons, größte Abweichung in Grad: {worst:.3?}");
                json!(refs.len())
            }
            Call::Crossings(refs) => {
                let mut worst = (0, "");
                for r in &refs {
                    let At(at) = r.at;
                    let span = (at - HOUR * 3, at + HOUR * 3);
                    let got = crossing(body(&r.body), MIDDLE, span, r.limit, r.rising).unwrap();
                    let off = (got - at).num_seconds().abs();
                    worst = worst.max((off, r.body.as_str()));
                    assert!(off <= 120, "{} {at}: {off} s", r.body);
                }
                println!("USNO, größte Abweichung in Sekunden: {worst:?} bei {} Zeiten", refs.len());
                json!(refs.len())
            }
            Call::Night(asked) => {
                let ask = ask(asked);
                sky_night(&ask).map_or(Value::Null, |night| show(&night, &ask))
            }
            Call::SunEclipse(asked) => {
                let ask = ask(asked);
                let time = |at: DateTime<Utc>| at.with_timezone(&ask.tz).format("%H:%M").to_string();
                sun_eclipse(&ask).map_or(Value::Null, |e| json!([e.day.to_string(), time(e.from), time(e.deepest), e.low]))
            }
            Call::Shapes(times) => times.into_iter().map(|At(at)| json!([word(moon_shape(at).0), moon_shape(at).1])).collect(),
            Call::Showers(days) => {
                let night = |day: String| shower_on(day.parse().unwrap(), BERLIN);
                days.into_iter().map(|day| json!(night(day).map(|(m, peak)| json!([word(m), peak])))).collect()
            }
        }
    }

    #[test]
    fn besondere_abende_in_vier_jahren() {
        let first: NaiveDate = "2027-01-01".parse().unwrap();
        let rows: Vec<_> = first
            .iter_days()
            .take(1461)
            .filter_map(|day| {
                let now = to_utc(BERLIN, day.and_time(clock(ROW_FROM)));
                let ask = SkyAsk { now, tz: BERLIN, day_start: clock(240), place: None, clouds: vec![], clouds_at: None };
                sky_row(&sky_night(&ask).unwrap(), now, BERLIN).map(|row| format!("{day} {row:?}"))
            })
            .collect();
        assert_eq!(
            rows,
            [
                "2027-01-23 Near(Jupiter)",
                "2027-04-15 Near(Jupiter)",
                "2027-05-12 Near(Jupiter)",
                "2028-02-29 Near(Venus)",
                "2028-04-27 Near(Venus)",
                "2028-08-12 Shower(Perseids)",
                "2028-12-13 Shower(Geminids)",
                "2028-12-31 Eclipse",
                "2029-08-12 Shower(Perseids)",
                "2029-12-08 Near(Mars)",
                "2029-12-20 Eclipse",
                "2030-10-15 Near(Saturn)",
                "2030-11-11 Near(Saturn)",
                "2030-12-08 Near(Saturn)",
            ]
        );
    }

    #[test]
    fn mond_fehlt_nur_wenn_er_nicht_mehr_kommt() {
        let first: NaiveDate = "2027-01-01".parse().unwrap();
        for day in first.iter_days().take(365) {
            let evening = |now| {
                let ask = SkyAsk { now, tz: BERLIN, day_start: clock(240), place: None, clouds: vec![], clouds_at: None };
                Evening::new(&ask, day, MIDDLE)
            };
            let start = to_utc(BERLIN, day.and_time(clock(ROW_FROM)));
            let mut shown = false;
            for now in (0..32).map(|n| start + MINUTE * 30 * n) {
                let night = evening(now);
                if now >= night.day_end {
                    break;
                }
                let moon = night.moon();
                if moon.shape == MoonShape::New {
                    continue;
                }
                if moon.seen.is_none() && moon.rise.is_none() {
                    let later = (0..12 * 60).map(|n| night.from + MINUTE * n).filter(|&at| night.visible(Body::Moon, at));
                    // bis Mittag, danach kommt schon der nächste Abend
                    let later = later.filter(|&at| at < start + HOUR * 24).count();
                    assert!(later <= 16, "{now}: noch {later} Minuten zu sehen");
                }
                assert!(moon.seen.is_some() || moon.gone || !shown, "{now}: stand vorhin da");
                assert!(!(moon.gone && !shown), "{now}: war nie da");
                shown |= moon.seen.is_some();
            }
        }
    }

    #[test]
    fn karte_steht_solange_die_sonne_bedeckt_ist() {
        let places = [
            ("Kassel", 51.3, 9.5, BERLIN),
            ("Flensburg", 54.8, 9.4, BERLIN),
            ("Aachen", 50.8, 6.1, BERLIN),
            ("Görlitz", 51.2, 15.0, BERLIN),
            ("Oberstdorf", 47.4, 10.3, BERLIN),
            ("Berchtesgaden", 47.6, 13.0, BERLIN),
            ("Lissabon", 38.7, -9.1, chrono_tz::Europe::Lisbon),
        ];
        let mut told = Vec::new();
        for (name, lat, lon, tz) in places {
            let place = SkyPlace { lat, lon };
            for peak in SUN_ECLIPSES {
                let middle: DateTime<Utc> = peak.parse().unwrap();
                let covered: Vec<_> = (-360..=360)
                    .map(|n| middle + MINUTE * n)
                    .map(|at| (at, aim(Body::Sun, at, place).alt, sun_cover(at, place)))
                    .filter(|&(_, alt, cover)| alt >= RISE_ALT && cover > 0.0)
                    .collect();
                let card = |now| {
                    let day_start = clock(240);
                    sun_eclipse(&SkyAsk { now, tz, day_start, place: Some(place), clouds: vec![], clouds_at: None })
                };
                let most = covered.iter().map(|&(.., cover)| cover).fold(0.0, f64::max);
                if most < SUN_COVER {
                    assert!(covered.iter().step_by(30).all(|&(at, ..)| card(at).is_none()), "{name} {peak}");
                    continue;
                }
                let ends = covered.last().copied();
                for (at, ..) in covered.iter().copied().step_by(5).chain(ends) {
                    let shown = card(at).unwrap_or_else(|| panic!("{name} {at}: Karte fehlt"));
                    // auf Viertelstunden gerundet
                    let near = |&&(at, ..): &&(DateTime<Utc>, f64, f64)| (at - shown.deepest).abs() <= MINUTE * 8;
                    assert!(covered.iter().filter(near).any(|&(.., cover)| cover == most), "{name} {at}");
                }
                told.push(format!("{name} {}", &peak[..10]));
            }
        }
        let kassel: Vec<_> = told.iter().filter_map(|day| day.strip_prefix("Kassel ")).collect();
        assert_eq!(kassel, ["2027-08-02", "2029-06-12", "2030-06-01", "2036-08-21", "2037-01-16", "2039-06-21"]);
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/sky");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 57);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(call);
            if differs(&got, &expect) {
                fails.push(format!("{name} ({fall}):\n  ist      {got}\n  erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }
}
