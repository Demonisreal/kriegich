use chrono::DateTime;
use domain::holiday::{self, Country};
use domain::{money, outing, weather};

use crate::api::money::{MoneyInput, to_input};
use crate::api::motivation::at;
use crate::api::remind::Busy;
use crate::api::tag::zone_and_start;
use crate::api::tasks::parse_day;
use crate::api::trip::{TripFact, TripSteps, from_steps, to_trip};

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum SpotKind {
    View,
    Tower,
    Waterfall,
    Castle,
    Palace,
    Cave,
    Garden,
    Park,
    Lake,
    Museum,
    Zoo,
    AnimalHouse,
}

pub enum SpotWish {
    Any,
    View,
    Castle,
    Lake,
    Animals,
    Museum,
    Garden,
    Cave,
    Loop,
}

#[derive(Debug, PartialEq)]
pub enum SpotEntry {
    Free,
    Paid,
}

#[derive(Debug, PartialEq)]
pub enum SpotHours {
    Unknown,
    Tricky,
    Week,
}

pub struct SpotLoop {
    pub name: String,
    pub km: f64,
}

pub struct OutingSpot {
    pub id: String,
    pub name: String,
    pub kind: SpotKind,
    pub lat: f64,
    pub lon: f64,
    pub line: String,
    pub entry: Option<SpotEntry>,
    pub hours: SpotHours,
    pub web: Option<String>,
    pub article: Option<String>,
    pub loops: Vec<SpotLoop>,
    pub country: String,
    pub indoors: bool,
}

pub struct OpenSpan {
    pub from: u16,
    pub to: u16,
}

pub struct SpotNote {
    pub spot: String,
    pub saved: bool,
    pub hidden: bool,
    pub visited: Option<String>,
    pub own_drive: Option<u16>,
    pub shown: Option<String>,
}

pub struct OutingSky {
    pub max: Option<f64>,
    pub rain: Option<bool>,
    pub code: Option<i32>,
    pub gusts: Option<f64>,
}

pub struct OutingAsk {
    pub lat: f64,
    pub lon: f64,
    pub day: String,
    pub now_ms: i64,
    pub time_zone: String,
    pub before_drive: u16,
    pub energy: u8,
    pub cost: u8,
    pub cents_per_km: Option<f64>,
    pub max_drive: Option<u16>,
    pub wish: SpotWish,
    pub sky: Option<OutingSky>,
    pub sunset_ms: Option<i64>,
    pub in_rain: bool,
}

pub struct OutingPick {
    pub spot: OutingSpot,
    pub km: f64,
    pub drive: u16,
    pub estimated: bool,
    pub arrive_ms: i64,
    pub stay: u16,
    pub walk: Option<SpotLoop>,
    pub visited: bool,
    pub maybe_holiday: bool,
    pub far: bool,
}

pub struct OutingFound {
    pub picks: Vec<OutingPick>,
    pub rain_only: bool,
}

pub struct OutingWay {
    pub km: f64,
    pub drive: u16,
}

pub struct OutingDay {
    pub day: String,
    pub sky: Option<OutingSky>,
}

#[derive(Clone, Copy)]
pub enum OutingMeal {
    Take,
    There,
    Home,
}

pub struct OutingPlanAsk {
    pub trip: TripFact,
    pub stay: u16,
    pub meal: OutingMeal,
    pub loop_km: Option<f64>,
    pub indoors: bool,
    pub sunset_ms: Option<i64>,
}

pub struct OutingPlan {
    pub steps: TripSteps,
    pub back_ms: i64,
    pub home_ms: i64,
    pub loop_km: Option<f64>,
    pub loop_dark: bool,
    pub cut: bool,
}

#[flutter_rust_bridge::frb(opaque)]
pub struct OutingSpots {
    file: outing::Spots,
}

impl OutingSpots {
    pub fn read(file: Vec<u8>) -> Option<OutingSpots> {
        let file = outing::spots(std::str::from_utf8(&file).ok()?).ok()?;
        Some(OutingSpots { file })
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn as_of(&self) -> String {
        self.file.as_of.to_string()
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn skipped(&self) -> u32 {
        self.file.skipped as u32
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn spot(&self, id: String) -> Option<OutingSpot> {
        self.by_id(&id).map(from_spot)
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn open_on(&self, id: String, day: String) -> Result<Option<Vec<OpenSpan>>, String> {
        let day = parse_day(&day)?;
        let times = self.by_id(&id).and_then(|spot| outing::hours_on(&spot.hours, day));
        Ok(times.map(|times| times.into_iter().map(|(from, to)| OpenSpan { from, to }).collect()))
    }

    pub fn find(&self, notes: Vec<SpotNote>, ask: OutingAsk) -> Result<OutingFound, String> {
        let (notes, ask) = (to_notes(notes)?, to_ask(ask)?);
        let found = outing::pick(&self.file.spots, &notes, &ask);
        Ok(OutingFound { picks: found.picks.into_iter().map(from_pick).collect(), rain_only: found.rain_only })
    }

    pub fn small(&self, notes: Vec<SpotNote>, ask: OutingAsk) -> Result<Option<OutingPick>, String> {
        Ok(outing::small(&self.file.spots, &to_notes(notes)?, &to_ask(ask)?).map(from_pick))
    }

    fn by_id(&self, id: &str) -> Option<&outing::Spot> {
        self.file.spots.iter().find(|spot| spot.id == id)
    }
}

fn to_kind(kind: SpotKind) -> outing::Kind {
    match kind {
        SpotKind::View => outing::Kind::View,
        SpotKind::Tower => outing::Kind::Tower,
        SpotKind::Waterfall => outing::Kind::Waterfall,
        SpotKind::Castle => outing::Kind::Castle,
        SpotKind::Palace => outing::Kind::Palace,
        SpotKind::Cave => outing::Kind::Cave,
        SpotKind::Garden => outing::Kind::Garden,
        SpotKind::Park => outing::Kind::Park,
        SpotKind::Lake => outing::Kind::Lake,
        SpotKind::Museum => outing::Kind::Museum,
        SpotKind::Zoo => outing::Kind::Zoo,
        SpotKind::AnimalHouse => outing::Kind::AnimalHouse,
    }
}

fn from_kind(kind: outing::Kind) -> SpotKind {
    match kind {
        outing::Kind::View => SpotKind::View,
        outing::Kind::Tower => SpotKind::Tower,
        outing::Kind::Waterfall => SpotKind::Waterfall,
        outing::Kind::Castle => SpotKind::Castle,
        outing::Kind::Palace => SpotKind::Palace,
        outing::Kind::Cave => SpotKind::Cave,
        outing::Kind::Garden => SpotKind::Garden,
        outing::Kind::Park => SpotKind::Park,
        outing::Kind::Lake => SpotKind::Lake,
        outing::Kind::Museum => SpotKind::Museum,
        outing::Kind::Zoo => SpotKind::Zoo,
        outing::Kind::AnimalHouse => SpotKind::AnimalHouse,
    }
}

fn from_loop(walk: &outing::Loop) -> SpotLoop {
    SpotLoop { name: walk.name.clone(), km: walk.km }
}

fn from_spot(spot: &outing::Spot) -> OutingSpot {
    OutingSpot {
        id: spot.id.clone(),
        name: spot.name.clone(),
        kind: from_kind(spot.kind),
        lat: spot.lat,
        lon: spot.lon,
        line: spot.line.clone(),
        entry: spot.entry.map(|entry| match entry {
            outing::Entry::Free => SpotEntry::Free,
            outing::Entry::Paid => SpotEntry::Paid,
        }),
        hours: match spot.hours {
            outing::Hours::Unknown => SpotHours::Unknown,
            outing::Hours::Tricky => SpotHours::Tricky,
            outing::Hours::Week(_) => SpotHours::Week,
        },
        web: spot.web.clone(),
        article: spot.article.clone(),
        loops: spot.loops.iter().map(from_loop).collect(),
        country: spot.country.code().into(),
        indoors: spot.indoors(),
    }
}

fn from_pick(pick: outing::Pick) -> OutingPick {
    OutingPick {
        spot: from_spot(pick.spot),
        km: pick.km,
        drive: pick.drive,
        estimated: pick.estimated,
        arrive_ms: pick.arrive.timestamp_millis(),
        stay: pick.stay,
        walk: pick.walk.map(from_loop),
        visited: pick.visited,
        maybe_holiday: pick.maybe_holiday,
        far: pick.far,
    }
}

fn to_notes(notes: Vec<SpotNote>) -> Result<Vec<outing::Note>, String> {
    let day = |text: Option<String>| text.as_deref().map(parse_day).transpose();
    notes
        .into_iter()
        .map(|n| {
            Ok(outing::Note {
                spot: n.spot,
                saved: n.saved,
                hidden: n.hidden,
                visited: day(n.visited)?,
                own_drive: n.own_drive,
                shown: day(n.shown)?,
            })
        })
        .collect()
}

fn to_sky(sky: OutingSky) -> outing::Sky {
    let weather = weather::DayWeather { max: sky.max, min: None, rain: sky.rain };
    outing::Sky { weather, code: sky.code, gusts: sky.gusts }
}

fn to_ask(ask: OutingAsk) -> Result<outing::Ask, String> {
    let (tz, _) = zone_and_start(&ask.time_zone, 0)?;
    Ok(outing::Ask {
        start: (ask.lat, ask.lon),
        day: parse_day(&ask.day)?,
        now: at(ask.now_ms)?,
        tz,
        before_drive: ask.before_drive,
        energy: ask.energy,
        cost: ask.cost,
        cents_per_km: ask.cents_per_km,
        max_drive: ask.max_drive,
        wish: match ask.wish {
            SpotWish::Any => outing::Wish::Any,
            SpotWish::View => outing::Wish::View,
            SpotWish::Castle => outing::Wish::Castle,
            SpotWish::Lake => outing::Wish::Lake,
            SpotWish::Animals => outing::Wish::Animals,
            SpotWish::Museum => outing::Wish::Museum,
            SpotWish::Garden => outing::Wish::Garden,
            SpotWish::Cave => outing::Wish::Cave,
            SpotWish::Loop => outing::Wish::Loop,
        },
        sky: ask.sky.map(to_sky),
        sunset: ask.sunset_ms.and_then(DateTime::from_timestamp_millis),
        in_rain: ask.in_rain,
    })
}

fn to_meal(meal: OutingMeal) -> outing::Food {
    match meal {
        OutingMeal::Take => outing::Food::Take,
        OutingMeal::There => outing::Food::There,
        OutingMeal::Home => outing::Food::Home,
    }
}

fn to_country(code: &str) -> Result<Country, String> {
    Country::from_code(code).ok_or_else(|| format!("unbekanntes Land: {code}"))
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_way(from_lat: f64, from_lon: f64, lat: f64, lon: f64) -> OutingWay {
    let km = outing::distance_km((from_lat, from_lon), (lat, lon));
    OutingWay { km, drive: outing::drive_min(km) }
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_drive_limit(energy: u8) -> u16 {
    outing::drive_limit(energy)
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_stay(kind: SpotKind) -> u16 {
    to_kind(kind).stay_min()
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_arrive(
    day: String,
    small: bool,
    until_there: u16,
    now_ms: i64,
    time_zone: String,
) -> Result<i64, String> {
    let (tz, _) = zone_and_start(&time_zone, 0)?;
    let wanted = if small { outing::SMALL_ARRIVE_MIN } else { outing::ARRIVE_MIN };
    Ok(outing::arrive_at(parse_day(&day)?, wanted, until_there, at(now_ms)?, tz).timestamp_millis())
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_mark_shown(before: Option<String>, today: String) -> Result<String, String> {
    let before = before.as_deref().map(parse_day).transpose()?;
    Ok(outing::mark_shown(before, parse_day(&today)?).to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_tipped(indoors: bool, sky: Option<OutingSky>) -> bool {
    outing::tipped(indoors, sky.map(to_sky))
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_best_day(
    days: Vec<OutingDay>,
    events: Vec<Busy>,
    now_ms: i64,
    time_zone: String,
) -> Result<Option<String>, String> {
    let (tz, _) = zone_and_start(&time_zone, 0)?;
    let days = days
        .into_iter()
        .map(|d| Ok(outing::DaySky { day: parse_day(&d.day)?, sky: d.sky.map(to_sky) }))
        .collect::<Result<Vec<_>, String>>()?;
    let events = events.iter().map(|b| Ok((at(b.from_ms)?, at(b.to_ms)?))).collect::<Result<Vec<_>, String>>()?;
    Ok(outing::best_day(&days, &events, at(now_ms)?, tz).map(|day| day.to_string()))
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_plan(ask: OutingPlanAsk, time_zone: String) -> Result<OutingPlan, String> {
    let (tz, _) = zone_and_start(&time_zone, 0)?;
    let ask = outing::DayAsk {
        trip: to_trip(ask.trip)?,
        stay: ask.stay,
        food: to_meal(ask.meal),
        loop_km: ask.loop_km,
        indoors: ask.indoors,
        sunset: ask.sunset_ms.and_then(DateTime::from_timestamp_millis),
    };
    let plan = outing::plan(&ask, tz);
    Ok(OutingPlan {
        steps: from_steps(&plan.steps, tz),
        back_ms: plan.back.timestamp_millis(),
        home_ms: plan.home.timestamp_millis(),
        loop_km: plan.loop_km,
        loop_dark: plan.loop_dark,
        cut: plan.cut,
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_pack(
    sky: Option<OutingSky>,
    kind: Option<SpotKind>,
    with_loop: bool,
    meal: OutingMeal,
    abroad: bool,
) -> Vec<String> {
    let ask = outing::PackAsk { sky: sky.map(to_sky), kind: kind.map(to_kind), with_loop, food: to_meal(meal), abroad };
    outing::pack(&ask).into_iter().map(String::from).collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_drive_cents(km: f64, cents_per_km: Option<f64>) -> i64 {
    outing::drive_cents(km, cents_per_km)
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_total_cents(drive_cents: i64, meal: OutingMeal, entry_cents: Option<i64>) -> i64 {
    outing::total_cents(drive_cents, to_meal(meal), entry_cents)
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_euros_after(money: MoneyInput, day: String, cents: i64) -> Result<Option<i64>, String> {
    let outlook = money::outlook(&to_input(money)?);
    Ok(outing::left_after(&outlook, parse_day(&day)?, cents).map(money::whole_euros))
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_cost_level(money: MoneyInput) -> Result<u8, String> {
    let money = to_input(money)?;
    Ok(outing::cost_level(&money::outlook(&money), money.today))
}

#[flutter_rust_bridge::frb(sync)]
pub fn outing_asks_for_page(home_ms: i64, now_ms: i64) -> Result<bool, String> {
    Ok(outing::asks_for_page(at(home_ms)?, at(now_ms)?))
}

#[flutter_rust_bridge::frb(sync)]
pub fn country_name(code: String) -> Result<String, String> {
    Ok(to_country(&code)?.name().into())
}

#[flutter_rust_bridge::frb(sync)]
pub fn maybe_holiday(country: String, day: String) -> Result<bool, String> {
    Ok(holiday::maybe_holiday(to_country(&country)?, parse_day(&day)?))
}
