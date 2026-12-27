use std::cmp::Reverse;
use std::collections::{HashMap, HashSet, VecDeque};
use std::ops::RangeInclusive;

use chrono::{DateTime, Datelike, NaiveDate, TimeDelta, Timelike, Utc, Weekday};
use chrono_tz::Tz;

use crate::holiday::{Country, maybe_holiday};
use crate::money::Outlook;
use crate::trip::{self, Steps, Trip};
use crate::weather::{DayWeather, Feel, feel};
use crate::{clock, to_utc, walks};

pub const ARRIVE_MIN: u16 = 11 * 60;
pub const SMALL_ARRIVE_MIN: u16 = 14 * 60;
const FORMAT: &str = "1";
const COLUMNS: usize = 13;
const LEAP_YEAR: i32 = 2028;

const DETOUR: f64 = 1.3;
const START_MIN: f64 = 8.0;
const CENTS_PER_KM: f64 = 12.0;
const FAR_KM: f64 = 40.0;

const MEAL_MIN: u16 = 45;
const MEAL_CENTS: i64 = 12_00;
const DUSK: TimeDelta = TimeDelta::minutes(30);
const EARLIEST_SUNSETS: [(u16, u16); 12] =
    [(16, 0), (17, 0), (18, 0), (19, 30), (20, 30), (21, 0), (21, 0), (20, 0), (19, 0), (16, 30), (16, 0), (16, 0)];
const GUSTS_FROM: f64 = 60.0;
const THUNDER_FROM: i32 = 95;
const ICY: [i32; 4] = [56, 57, 66, 67];
const SWIM_FROM: f64 = 22.0;

const CARDS: usize = 3;
const VISITED_DAYS: i64 = 180;
const SHOWN_DAYS: RangeInclusive<i64> = 2..=29;
const TODAY_UNTIL_HOUR: u32 = 13;
const ASK_FOR: TimeDelta = TimeDelta::days(14);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Wish {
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Entry {
    Free,
    Paid,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Open {
    pub season: (u32, u32),
    pub weekdays: Vec<u32>,
    pub from: u16,
    pub to: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Hours {
    Unknown,
    Tricky,
    Week(Vec<Open>),
}

#[derive(Debug, Clone, PartialEq)]
pub struct Loop {
    pub name: String,
    pub km: f64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Spot {
    pub id: String,
    pub name: String,
    pub kind: Kind,
    pub lat: f64,
    pub lon: f64,
    pub rank: u8,
    pub line: String,
    pub entry: Option<Entry>,
    pub hours: Hours,
    pub web: Option<String>,
    pub article: Option<String>,
    pub loops: Vec<Loop>,
    pub country: Country,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Spots {
    pub as_of: NaiveDate,
    pub spots: Vec<Spot>,
    pub skipped: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BadFile;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Note {
    pub spot: String,
    pub saved: bool,
    pub hidden: bool,
    pub visited: Option<NaiveDate>,
    pub own_drive: Option<u16>,
    pub shown: Option<NaiveDate>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Sky {
    pub weather: DayWeather,
    pub code: Option<i32>,
    pub gusts: Option<f64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Ask {
    pub start: (f64, f64),
    pub day: NaiveDate,
    pub now: DateTime<Utc>,
    pub tz: Tz,
    pub before_drive: u16,
    pub energy: u8,
    pub cost: u8,
    pub cents_per_km: Option<f64>,
    pub max_drive: Option<u16>,
    pub wish: Wish,
    pub sky: Option<Sky>,
    pub sunset: Option<DateTime<Utc>>,
    pub in_rain: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Pick<'a> {
    pub spot: &'a Spot,
    pub km: f64,
    pub drive: u16,
    pub estimated: bool,
    pub arrive: DateTime<Utc>,
    pub stay: u16,
    pub walk: Option<&'a Loop>,
    pub points: i32,
    pub visited: bool,
    pub maybe_holiday: bool,
    pub far: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Found<'a> {
    pub picks: Vec<Pick<'a>>,
    pub rain_only: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Food {
    Take,
    There,
    Home,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DayAsk {
    pub trip: Trip,
    pub stay: u16,
    pub food: Food,
    pub loop_km: Option<f64>,
    pub indoors: bool,
    pub sunset: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DayPlan {
    pub steps: Steps,
    pub back: DateTime<Utc>,
    pub home: DateTime<Utc>,
    pub loop_km: Option<f64>,
    pub loop_dark: bool,
    pub cut: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DaySky {
    pub day: NaiveDate,
    pub sky: Option<Sky>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PackAsk {
    pub sky: Option<Sky>,
    pub kind: Option<Kind>,
    pub with_loop: bool,
    pub food: Food,
    pub abroad: bool,
}

struct Limits {
    drive: u16,
    stay: u16,
    loop_km: f64,
    arrive_min: u16,
}

impl Kind {
    fn from_word(word: &str) -> Option<Kind> {
        Some(match word {
            "aussicht" => Kind::View,
            "turm" => Kind::Tower,
            "wasserfall" => Kind::Waterfall,
            "burg" => Kind::Castle,
            "schloss" => Kind::Palace,
            "hoehle" => Kind::Cave,
            "garten" => Kind::Garden,
            "park" => Kind::Park,
            "see" => Kind::Lake,
            "museum" => Kind::Museum,
            "tiere" => Kind::Zoo,
            "tierhaus" => Kind::AnimalHouse,
            _ => return None,
        })
    }

    fn wish(self) -> Wish {
        match self {
            Kind::View | Kind::Tower | Kind::Waterfall => Wish::View,
            Kind::Castle | Kind::Palace => Wish::Castle,
            Kind::Cave => Wish::Cave,
            Kind::Garden | Kind::Park => Wish::Garden,
            Kind::Lake => Wish::Lake,
            Kind::Museum => Wish::Museum,
            Kind::Zoo | Kind::AnimalHouse => Wish::Animals,
        }
    }

    pub fn stay_min(self) -> u16 {
        match self {
            Kind::View | Kind::Tower | Kind::Waterfall => 45,
            Kind::Castle | Kind::Palace | Kind::Cave | Kind::Garden | Kind::Park => 90,
            Kind::Lake | Kind::Museum => 120,
            Kind::Zoo | Kind::AnimalHouse => 180,
        }
    }
}

impl Spot {
    pub fn indoors(&self) -> bool {
        match self.kind {
            Kind::Museum | Kind::Cave | Kind::AnimalHouse => true,
            Kind::Palace => self.hours != Hours::Unknown,
            _ => false,
        }
    }
}

impl Sky {
    fn wet(&self) -> bool {
        self.weather.rain.unwrap_or(matches!(self.code, Some(51..=67 | 71..=77 | 80..=82 | 85 | 86)))
    }

    fn storm(&self) -> bool {
        self.gusts.is_some_and(|gusts| gusts >= GUSTS_FROM)
            || self.code.is_some_and(|code| code >= THUNDER_FROM || ICY.contains(&code))
    }
}

fn some(field: &str) -> Option<String> {
    (!field.is_empty()).then(|| field.to_owned())
}

fn season_day(text: &str) -> Option<u32> {
    let date: u32 = text.parse().ok()?;
    NaiveDate::from_ymd_opt(LEAP_YEAR, date / 100, date % 100).map(|_| date)
}

fn minute(text: &str) -> Option<u16> {
    let time: u16 = text.parse().ok()?;
    let min = time / 100 * 60 + time % 100;
    (time % 100 < 60 && min <= 24 * 60).then_some(min)
}

fn open(text: &str) -> Option<Open> {
    let [season, weekdays, times] = text.split(':').collect::<Vec<_>>()[..] else { return None };
    let (first, last) = season.split_once('-')?;
    let (from, to) = times.split_once('-')?;
    let (from, to) = (minute(from)?, minute(to)?);
    let weekdays: Vec<u32> =
        weekdays.chars().map(|c| c.to_digit(10).filter(|d| (1..=7).contains(d))).collect::<Option<_>>()?;
    (!weekdays.is_empty()).then_some(Open {
        season: (season_day(first)?, season_day(last)?),
        weekdays,
        from,
        to: if to <= from { to + 24 * 60 } else { to },
    })
}

fn hours(field: &str) -> Option<Hours> {
    Some(match field {
        "" => Hours::Unknown,
        "?" => Hours::Tricky,
        _ => Hours::Week(field.split(';').map(open).collect::<Option<_>>()?),
    })
}

fn loops(field: &str) -> Option<Vec<Loop>> {
    let one = |text: &str| {
        let (name, km) = text.split_once('|')?;
        let km: f64 = km.parse().ok().filter(|km| *km > 0.0)?;
        Some(Loop { name: some(name)?, km })
    };
    if field.is_empty() { Some(Vec::new()) } else { field.split(';').map(one).collect() }
}

fn spot(row: &str) -> Option<Spot> {
    let fields: [&str; COLUMNS] = row.split('\t').collect::<Vec<_>>().try_into().ok()?;
    let [id, name, kind, lat, lon, rank, line, entry, times, web, article, round, country] = fields;
    Some(Spot {
        id: some(id)?,
        name: some(name)?,
        kind: Kind::from_word(kind)?,
        lat: lat.parse().ok().filter(|lat| (-90.0..=90.0).contains(lat))?,
        lon: lon.parse().ok().filter(|lon| (-180.0..=180.0).contains(lon))?,
        rank: rank.parse().ok().filter(|rank| (1..=3).contains(rank))?,
        line: line.to_owned(),
        entry: match entry {
            "" => None,
            "frei" => Some(Entry::Free),
            "kostet" => Some(Entry::Paid),
            _ => return None,
        },
        hours: hours(times)?,
        web: some(web),
        article: some(article),
        loops: loops(round)?,
        country: Country::from_code(country)?,
    })
}

pub fn spots(file: &str) -> Result<Spots, BadFile> {
    let (head, rows) = file.split_once('\n').ok_or(BadFile)?;
    let mut head = head.split('\t');
    if head.next() != Some(FORMAT) {
        return Err(BadFile);
    }
    let as_of = head.next().and_then(|date| date.parse().ok()).ok_or(BadFile)?;
    let rows: Vec<&str> = rows.lines().filter(|row| !row.is_empty()).collect();
    let mut seen = HashSet::new();
    let spots: Vec<Spot> = rows.iter().filter_map(|row| spot(row)).filter(|s| seen.insert(s.id.clone())).collect();
    if spots.is_empty() {
        return Err(BadFile);
    }
    Ok(Spots { as_of, skipped: rows.len() - spots.len(), spots })
}

pub fn hours_on(hours: &Hours, day: NaiveDate) -> Option<Vec<(u16, u16)>> {
    let Hours::Week(week) = hours else { return None };
    let date = day.month() * 100 + day.day();
    let in_season = |(first, last): (u32, u32)| {
        if first <= last { (first..=last).contains(&date) } else { date >= first || date <= last }
    };
    let mut times: Vec<(u16, u16)> = week
        .iter()
        .filter(|o| in_season(o.season) && o.weekdays.contains(&day.weekday().number_from_monday()))
        .map(|o| (o.from, o.to))
        .collect();
    times.sort_unstable();
    Some(times)
}

pub fn distance_km(from: (f64, f64), to: (f64, f64)) -> f64 {
    walks::length(&walks::flat(&[from, to], (from.0 + to.0) / 2.0)) / 1000.0
}

pub fn drive_min(km: f64) -> u16 {
    (((START_MIN + DETOUR * km) / 5.0).ceil() * 5.0) as u16
}

fn limits(energy: u8) -> Limits {
    let (drive, stay, loop_km) = match energy {
        ..=1 => (25, 60, 3.0),
        2 => (50, u16::MAX, 8.0),
        _ => (90, u16::MAX, 15.0),
    };
    Limits { drive, stay, loop_km, arrive_min: ARRIVE_MIN }
}

pub fn drive_limit(energy: u8) -> u16 {
    limits(energy).drive
}

fn minutes(min: u16) -> TimeDelta {
    TimeDelta::minutes(min.into())
}

pub fn arrive_at(day: NaiveDate, arrive_min: u16, until_there: u16, now: DateTime<Utc>, tz: Tz) -> DateTime<Utc> {
    let wanted = to_utc(tz, day.and_time(clock(arrive_min)));
    let soonest = now + minutes(until_there);
    if soonest <= wanted {
        return wanted;
    }
    let late = soonest.timestamp().rem_euclid(15 * 60);
    soonest + TimeDelta::seconds((15 * 60 - late) % (15 * 60)) - TimeDelta::nanoseconds(soonest.nanosecond().into())
}

fn dark_from(sunset: Option<DateTime<Utc>>, day: NaiveDate, tz: Tz) -> DateTime<Utc> {
    let (hour, min) = EARLIEST_SUNSETS[day.month0() as usize];
    sunset.unwrap_or_else(|| to_utc(tz, day.and_time(clock(hour * 60 + min)))) - DUSK
}

pub fn mark_shown(before: Option<NaiveDate>, today: NaiveDate) -> NaiveDate {
    before.filter(|day| (0..=*SHOWN_DAYS.end()).contains(&(today - *day).num_days())).unwrap_or(today)
}

fn loop_min(km: f64) -> u16 {
    ((20.0 * km / 15.0).ceil() * 15.0) as u16
}

fn pick_one<'a>(spot: &'a Spot, note: Option<&Note>, ask: &Ask, limits: &Limits) -> Option<Pick<'a>> {
    if note.is_some_and(|n| n.hidden) {
        return None;
    }
    let km = distance_km(ask.start, (spot.lat, spot.lon));
    let own = note.and_then(|n| n.own_drive);
    let drive = own.unwrap_or_else(|| drive_min(km));
    if drive > limits.drive {
        return None;
    }
    let indoors = spot.indoors();
    let outside = ask.sky.is_none_or(|sky| !sky.storm() && (!sky.wet() || ask.in_rain));
    let free = spot.entry == Some(Entry::Free) || spot.entry.is_none() && !indoors && spot.kind != Kind::Zoo;
    if !(indoors || outside) || ask.cost == 0 && !free {
        return None;
    }

    let soonest = arrive_at(ask.day, limits.arrive_min, ask.before_drive + drive, ask.now, ask.tz);
    let local = soonest.with_timezone(&ask.tz);
    let stay = spot.kind.stay_min().min(limits.stay);
    let from = (local.hour() * 60 + local.minute()) as u16;
    let wait = hours_on(&spot.hours, ask.day).map_or(Some(0), |times| {
        times
            .iter()
            .find(|(opens, closes)| from.max(*opens) + stay <= *closes)
            .map(|(opens, _)| opens.saturating_sub(from))
    })?;
    let arrive = soonest + minutes(wait);
    let dark = dark_from(ask.sunset, ask.day, ask.tz);
    let light = |min: u16| arrive + minutes(min) <= dark;
    if arrive.with_timezone(&ask.tz).date_naive() != ask.day || !indoors && !light(stay) {
        return None;
    }
    let walk = spot
        .loops
        .iter()
        .filter(|l| outside && l.km <= limits.loop_km && light(stay + MEAL_MIN + loop_min(l.km)))
        .max_by(|a, b| a.km.total_cmp(&b.km));
    if !(ask.wish == Wish::Any || ask.wish == spot.kind.wish() || ask.wish == Wish::Loop && walk.is_some()) {
        return None;
    }

    let visited = note.and_then(|n| n.visited).is_some_and(|last| (ask.day - last).num_days() <= VISITED_DAYS);
    let mut points = 20 * i32::from(spot.rank) - i32::from(drive / 5);
    points += if note.is_some_and(|n| n.saved) { 30 } else { 0 };
    points -= if visited { 60 } else { 0 };
    points += if walk.is_some() { 5 } else { 0 };
    let today = ask.now.with_timezone(&ask.tz).date_naive();
    let shown = note.and_then(|n| n.shown).is_some_and(|last| SHOWN_DAYS.contains(&(today - last).num_days()));
    points -= if shown { 20 } else { 0 };
    if ask.cost < 2 {
        points -= (drive_cents(km, ask.cents_per_km) / 100) as i32;
        points -= if spot.entry == Some(Entry::Paid) { 20 } else { 0 };
    }
    Some(Pick {
        spot,
        km,
        drive,
        estimated: own.is_none(),
        arrive,
        stay,
        walk,
        points,
        visited,
        maybe_holiday: maybe_holiday(spot.country, ask.day),
        far: km >= FAR_KM,
    })
}

fn by_spot(notes: &[Note]) -> HashMap<&str, Note> {
    let mut merged: HashMap<&str, Note> = HashMap::new();
    for note in notes {
        let all = merged.entry(&note.spot).or_insert_with(|| note.clone());
        all.saved |= note.saved;
        all.hidden |= note.hidden;
        all.visited = all.visited.max(note.visited);
        all.own_drive = all.own_drive.max(note.own_drive);
        all.shown = all.shown.max(note.shown);
    }
    merged
}

fn ranked<'a>(spots: &'a [Spot], notes: &[Note], ask: &Ask, limits: &Limits) -> Vec<Pick<'a>> {
    let notes = by_spot(notes);
    let mut picks: Vec<Pick> =
        spots.iter().filter_map(|s| pick_one(s, notes.get(s.id.as_str()), ask, limits)).collect();
    picks.sort_by_key(|p| (Reverse(p.points), p.drive, &p.spot.id));
    picks
}

fn mixed(ranked: Vec<Pick>) -> Vec<Pick> {
    let mut cards: Vec<Pick> = Vec::with_capacity(ranked.len());
    let mut queues: Vec<VecDeque<(usize, Pick)>> = Vec::new();
    let sort = |p: &Pick| (p.spot.kind.wish(), p.visited);
    for (place, p) in ranked.into_iter().enumerate() {
        match queues.iter_mut().find(|queue| sort(&queue[0].1) == sort(&p)) {
            Some(queue) => queue.push_back((place, p)),
            None => queues.push(VecDeque::from([(place, p)])),
        }
    }
    loop {
        let shown = &cards[cards.len() / CARDS * CARDS..];
        let next = queues
            .iter_mut()
            .filter(|queue| !queue.is_empty())
            .min_by_key(|queue| {
                let (place, p) = &queue[0];
                (p.visited || shown.iter().any(|c| c.spot.kind.wish() == p.spot.kind.wish()), *place)
            })
            .and_then(VecDeque::pop_front);
        let Some((_, card)) = next else { return cards };
        cards.push(card);
    }
}

pub fn pick<'a>(spots: &'a [Spot], notes: &[Note], ask: &Ask) -> Found<'a> {
    let mut limits = limits(ask.energy);
    limits.drive = ask.max_drive.unwrap_or(limits.drive);
    let picks = mixed(ranked(spots, notes, ask, &limits));
    let anyway = Ask { in_rain: true, ..ask.clone() };
    let rain_only = picks.is_empty() && !ranked(spots, notes, &anyway, &limits).is_empty();
    Found { picks, rain_only }
}

pub fn small<'a>(spots: &'a [Spot], notes: &[Note], ask: &Ask) -> Option<Pick<'a>> {
    let limits = Limits { drive: 20, stay: 60, loop_km: 0.0, arrive_min: SMALL_ARRIVE_MIN };
    ranked(spots, notes, &Ask { wish: Wish::Any, in_rain: false, ..ask.clone() }, &limits).into_iter().next()
}

pub fn tipped(indoors: bool, sky: Option<Sky>) -> bool {
    !indoors && sky.is_some_and(|sky| sky.wet() || sky.storm())
}

fn day_points(ahead: &DaySky, events: &[(DateTime<Utc>, DateTime<Utc>)], tz: Tz) -> i32 {
    let [from, to] = [9, 17].map(|hour| to_utc(tz, ahead.day.and_time(clock(hour * 60))));
    let free = !events.iter().any(|(start, end)| *start < to && from < *end);
    let weekend = matches!(ahead.day.weekday(), Weekday::Sat | Weekday::Sun);
    let dry = ahead.sky.is_some_and(|sky| sky.weather.rain == Some(false));
    let storm = ahead.sky.is_some_and(|sky| sky.storm());
    3 * i32::from(dry) + 2 * i32::from(free) + i32::from(weekend) - 5 * i32::from(storm)
}

pub fn best_day(
    days: &[DaySky],
    events: &[(DateTime<Utc>, DateTime<Utc>)],
    now: DateTime<Utc>,
    tz: Tz,
) -> Option<NaiveDate> {
    let local = now.with_timezone(&tz);
    days.iter()
        .filter(|d| d.day > local.date_naive() || d.day == local.date_naive() && local.hour() < TODAY_UNTIL_HOUR)
        .min_by_key(|d| (Reverse(day_points(d, events, tz)), d.day))
        .map(|d| d.day)
}

pub fn plan(ask: &DayAsk, tz: Tz) -> DayPlan {
    let meal = if ask.food == Food::Home { 0 } else { MEAL_MIN };
    let end = |km: Option<f64>| ask.trip.at + minutes(ask.stay) + minutes(meal) + minutes(km.map_or(0, loop_min));
    let dark = dark_from(ask.sunset, ask.trip.at.with_timezone(&tz).date_naive(), tz);
    let loop_km = ask.loop_km.filter(|km| end(Some(*km)) <= dark);
    let wanted = end(loop_km);
    let back = if ask.indoors { wanted } else { wanted.min(dark.max(ask.trip.at)) };
    DayPlan {
        steps: trip::steps(&ask.trip, tz),
        back,
        home: back + minutes(ask.trip.way),
        loop_km,
        loop_dark: loop_km != ask.loop_km,
        cut: back < wanted,
    }
}

pub fn pack(ask: &PackAsk) -> Vec<&'static str> {
    let max = ask.sky.and_then(|sky| sky.weather.max);
    let swim = ask.kind == Some(Kind::Lake) && max.is_some_and(|max| max >= SWIM_FROM);
    let lists: [(bool, &[&str]); 7] = [
        (true, &["Schlüssel", "Handy", "Geldbeutel", "Wasserflasche"]),
        (ask.abroad, &["Ausweis"]),
        (ask.sky.is_some_and(|sky| sky.wet()), &["Regenschirm"]),
        (ask.with_loop, &["Feste Schuhe", "Pflaster"]),
        (swim, &["Handtuch", "Badesachen", "Sonnencreme"]),
        (max.is_some_and(|max| feel(max) == Feel::Cold), &["Mütze", "Handschuhe"]),
        (ask.food == Food::Take, &["Brote", "Obst"]),
    ];
    lists.iter().filter(|(needed, _)| *needed).flat_map(|(_, names)| names.iter().copied()).collect()
}

pub fn drive_cents(km: f64, cents_per_km: Option<f64>) -> i64 {
    (2.0 * DETOUR * km * cents_per_km.unwrap_or(CENTS_PER_KM) / 100.0).round() as i64 * 100
}

pub fn total_cents(drive: i64, food: Food, entry: Option<i64>) -> i64 {
    drive + if food == Food::There { MEAL_CENTS } else { 0 } + entry.unwrap_or(0)
}

pub fn left_after(outlook: &Outlook, day: NaiveDate, cents: i64) -> Option<i64> {
    outlook.left.filter(|_| day <= outlook.to).map(|left| left - cents)
}

pub fn cost_level(outlook: &Outlook, today: NaiveDate) -> u8 {
    let days = (outlook.to - today).num_days() + 1;
    match outlook.left {
        None => 1,
        Some(left) if left < 5_00 * days => 0,
        Some(left) if left < 15_00 * days => 1,
        Some(_) => 2,
    }
}

pub fn asks_for_page(home: DateTime<Utc>, now: DateTime<Utc>) -> bool {
    home <= now && now - home < ASK_FOR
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
    const FILE: &str = include_str!("../fixtures/outing/ziele.txt");

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        Pick(PickArgs),
        Arrive(PickArgs),
        Small(PickArgs),
        Plan(PlanArgs),
        BestDay(BestArgs),
    }

    #[derive(Deserialize)]
    #[serde(default, deny_unknown_fields)]
    struct PickArgs {
        only: Option<Vec<String>>,
        start: (f64, f64),
        day: String,
        now: String,
        energy: u8,
        cost: u8,
        cents_per_km: Option<f64>,
        max_drive: Option<u16>,
        wish: String,
        sky: Option<CaseSky>,
        sunset: Option<String>,
        in_rain: bool,
        notes: Vec<CaseNote>,
    }

    #[derive(Deserialize)]
    #[serde(default, deny_unknown_fields)]
    struct PlanArgs {
        at: String,
        stay: u16,
        food: String,
        loop_km: Option<f64>,
        indoors: bool,
        sunset: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct BestArgs {
        #[serde(default = "friday_evening")]
        now: String,
        days: Vec<(String, Option<CaseSky>)>,
        #[serde(default)]
        events: Vec<(String, String)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseSky {
        rain: Option<bool>,
        max: Option<f64>,
        code: Option<i32>,
        gusts: Option<f64>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseNote {
        spot: String,
        #[serde(default)]
        saved: bool,
        #[serde(default)]
        hidden: bool,
        visited: Option<String>,
        own_drive: Option<u16>,
        shown: Option<String>,
    }

    fn friday_evening() -> String {
        "2026-12-25T18:00:00+01:00".into()
    }

    impl Default for PickArgs {
        fn default() -> Self {
            PickArgs {
                only: None,
                start: (51.3, 9.5),
                day: "2026-12-26".into(),
                now: friday_evening(),
                energy: 3,
                cost: 2,
                cents_per_km: None,
                max_drive: None,
                wish: "any".into(),
                sky: None,
                sunset: Some("2026-12-26T16:19:00+01:00".into()),
                in_rain: false,
                notes: Vec::new(),
            }
        }
    }

    impl Default for PlanArgs {
        fn default() -> Self {
            PlanArgs {
                at: "2026-12-26T11:00:00+01:00".into(),
                stay: 90,
                food: "take".into(),
                loop_km: None,
                indoors: false,
                sunset: Some("2026-12-26T16:19:00+01:00".into()),
            }
        }
    }

    fn at(s: &str) -> DateTime<Utc> {
        s.parse().unwrap_or_else(|_| panic!("keine Zeit: {s}"))
    }

    fn shown(at: DateTime<Utc>) -> String {
        at.with_timezone(&BERLIN).to_rfc3339()
    }

    impl CaseSky {
        fn to_sky(&self) -> Sky {
            let weather = DayWeather { max: self.max, min: None, rain: self.rain };
            Sky { weather, code: self.code, gusts: self.gusts }
        }
    }

    impl PickArgs {
        fn to_ask(&self) -> Ask {
            Ask {
                start: self.start,
                day: day(&self.day),
                now: at(&self.now),
                tz: BERLIN,
                before_drive: 75,
                energy: self.energy,
                cost: self.cost,
                cents_per_km: self.cents_per_km,
                max_drive: self.max_drive,
                wish: match self.wish.as_str() {
                    "any" => Wish::Any,
                    "castle" => Wish::Castle,
                    "cave" => Wish::Cave,
                    "loop" => Wish::Loop,
                    other => panic!("kein Wunsch: {other}"),
                },
                sky: self.sky.as_ref().map(CaseSky::to_sky),
                sunset: self.sunset.as_deref().map(at),
                in_rain: self.in_rain,
            }
        }

        fn spots(&self) -> Vec<Spot> {
            let mut all = spots(FILE).unwrap().spots;
            all.retain(|s| self.only.as_ref().is_none_or(|ids| ids.contains(&s.id)));
            all
        }

        fn notes(&self) -> Vec<Note> {
            let note = |n: &CaseNote| Note {
                spot: n.spot.clone(),
                saved: n.saved,
                hidden: n.hidden,
                visited: n.visited.as_deref().map(day),
                own_drive: n.own_drive,
                shown: n.shown.as_deref().map(day),
            };
            self.notes.iter().map(note).collect()
        }
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Pick(a) => {
                let spots = a.spots();
                let found = pick(&spots, &a.notes(), &a.to_ask());
                let cards: Vec<_> =
                    found.picks.iter().map(|p| (&p.spot.id, p.drive, p.points, p.walk.map(|l| &l.name))).collect();
                json!({ "cards": cards, "rain_only": found.rain_only })
            }
            Call::Arrive(a) => {
                let spots = a.spots();
                let found = pick(&spots, &a.notes(), &a.to_ask());
                json!(found.picks.iter().map(|p| (&p.spot.id, shown(p.arrive))).collect::<Vec<_>>())
            }
            Call::Small(a) => small(&a.spots(), &a.notes(), &a.to_ask())
                .map(|p| {
                    let total = 2 * p.drive + p.stay;
                    json!({ "id": p.spot.id, "arrive": shown(p.arrive), "stay": p.stay, "total": total })
                })
                .into(),
            Call::Plan(a) => {
                let trip = Trip { id: String::new(), at: at(&a.at), way: 50, ready: 45, breakfast: 20, buffer: 10 };
                let food = match a.food.as_str() {
                    "take" => Food::Take,
                    "there" => Food::There,
                    "home" => Food::Home,
                    other => panic!("kein Essen: {other}"),
                };
                let sunset = a.sunset.as_deref().map(at);
                let ask = DayAsk { trip, stay: a.stay, food, loop_km: a.loop_km, indoors: a.indoors, sunset };
                let got = plan(&ask, BERLIN);
                json!({
                    "start": shown(got.steps.start),
                    "breakfast": got.steps.breakfast.map(shown),
                    "leave": shown(got.steps.leave),
                    "back": shown(got.back),
                    "home": shown(got.home),
                    "loop_km": got.loop_km,
                    "loop_dark": got.loop_dark,
                    "cut": got.cut,
                })
            }
            Call::BestDay(a) => {
                let days: Vec<DaySky> =
                    a.days.iter().map(|(d, sky)| day_sky(d, sky.as_ref().map(CaseSky::to_sky))).collect();
                let events: Vec<_> = a.events.iter().map(|(from, to)| (at(from), at(to))).collect();
                best_day(&days, &events, at(&a.now), BERLIN).map(|d| d.to_string()).into()
            }
        }
    }

    fn day_sky(date: &str, sky: Option<Sky>) -> DaySky {
        DaySky { day: day(date), sky }
    }

    fn sky(rain: Option<bool>, max: Option<f64>) -> Sky {
        Sky { weather: DayWeather { max, min: None, rain }, code: None, gusts: None }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/outing");
        let mut paths: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|ext| ext == "json"))
            .collect();
        paths.sort();
        assert_eq!(paths.len(), 91);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn beispieldatei_wird_ganz_gelesen() {
        let Spots { as_of, spots, skipped } = spots(FILE).unwrap();
        assert_eq!((as_of, spots.len(), skipped), (day("2026-12-20"), 19, 0));
        let hanstein = &spots[2];
        assert_eq!((hanstein.name.as_str(), hanstein.kind, hanstein.rank), ("Burg Hanstein", Kind::Castle, 2));
        assert_eq!((hanstein.lat, hanstein.lon, hanstein.line.as_str()), (51.34, 9.93, "Burg in Thüringen"));
        assert_eq!(hanstein.web.as_deref(), Some("https://example.org/hanstein"));
        assert_eq!((hanstein.entry, &hanstein.hours), (None, &Hours::Unknown));
        assert_eq!(hanstein.article.as_deref(), Some("Burg Hanstein"));
        assert_eq!((spots[1].entry, spots[3].entry), (Some(Entry::Free), Some(Entry::Paid)));
        assert_eq!(spots[6].hours, Hours::Tricky);
        assert_eq!(spots[8].loops[1], Loop { name: "Große Runde".into(), km: 9.5 });
        assert_eq!(spots[10].country.name(), "Frankreich");
    }

    const HEAD: &str = "1\t2026-12-20\t© OpenStreetMap-Mitwirkende";
    const GOOD: [&str; COLUMNS] = [
        "Q1",
        "Turm",
        "turm",
        "51.3",
        "9.5",
        "2",
        "Turm in Hessen",
        "frei",
        "0101-1231:1234567:0900-1700",
        "",
        "",
        "Runde|6.2",
        "DE",
    ];

    fn file(rows: &[String]) -> String {
        format!("{HEAD}\n{}\n", rows.join("\n"))
    }

    #[test]
    fn kaputte_zeilen_fallen_einzeln_weg() {
        let good = GOOD.join("\t");
        for (column, broken) in [
            (0, ""),
            (1, ""),
            (2, "parkbank"),
            (2, ""),
            (3, "NaN"),
            (3, "91"),
            (3, ""),
            (4, "9,5"),
            (4, "inf"),
            (5, "0"),
            (5, "4"),
            (7, "gratis"),
            (8, "immer"),
            (8, "0101-1231:1234567"),
            (8, "0101-1231:8:0900-1700"),
            (8, "0101-1231::0900-1700"),
            (8, "0231-1231:1:0900-1700"),
            (8, "0101-1231:1:0960-1700"),
            (8, "0101-1231:1:0900-2430"),
            (8, "0101-1231:1:0900-1700;"),
            (11, "Runde"),
            (11, "Runde|"),
            (11, "Runde|0"),
            (11, "Runde|NaN"),
            (11, "|6.2"),
            (12, ""),
            (12, "XX"),
            (12, "DE\tzu viel"),
        ] {
            let mut fields = GOOD;
            fields[0] = "Q2";
            fields[column] = broken;
            let read = spots(&file(&[good.clone(), fields.join("\t")])).unwrap();
            assert_eq!((read.spots.len(), read.skipped), (1, 1), "Spalte {column}: {broken:?}");
        }
        let cut = &good[..good.len() - 3];
        assert_eq!(spots(&file(&[good.clone(), cut.into(), "Q3".into()])).unwrap().skipped, 2);
    }

    #[test]
    fn doppelte_zeile_zaehlt_einmal() {
        let read = spots(&file(&[GOOD.join("\t"), GOOD.join("\t")])).unwrap();
        assert_eq!((read.spots.len(), read.skipped), (1, 1));
    }

    #[test]
    fn leere_und_defekte_datei() {
        let good = GOOD.join("\t");
        for broken in [
            String::new(),
            HEAD.into(),
            format!("{HEAD}\n"),
            format!("{HEAD}\nkaputt\n"),
            format!("2\t2026-12-20\t©\n{good}\n"),
            format!("1\tgestern\t©\n{good}\n"),
            format!("1\n{good}\n"),
            format!("{good}\n{good}\n"),
        ] {
            assert_eq!(spots(&broken), Err(BadFile), "{broken:?}");
        }
        assert_eq!(spots(&file(&[good]).replace('\n', "\r\n")).unwrap().spots.len(), 1);
    }

    #[test]
    fn zeiten_je_tag() {
        let on = |field: &str, date: &str| hours_on(&hours(field).unwrap(), day(date));
        assert_eq!(on("", "2026-12-26"), None);
        assert_eq!(on("?", "2026-12-26"), None);
        let summer = "0401-1031:67:1000-1700";
        assert_eq!(on(summer, "2026-04-04"), Some(vec![(600, 1020)]));
        assert_eq!(on(summer, "2026-10-31"), Some(vec![(600, 1020)]));
        assert_eq!(on(summer, "2026-11-01"), Some(vec![]));
        assert_eq!(on(summer, "2026-04-03"), Some(vec![]));
        let winter = "1101-0229:1234567:1300-1600;1101-0229:1234567:0900-1200";
        assert_eq!(on(winter, "2026-12-31"), Some(vec![(540, 720), (780, 960)]));
        assert_eq!(on(winter, "2028-02-29"), Some(vec![(540, 720), (780, 960)]));
        assert_eq!(on(winter, "2028-03-01"), Some(vec![]));
        assert_eq!(on("0101-1231:6:1800-0200", "2026-12-26"), Some(vec![(1080, 1560)]));
        assert_eq!(on("0101-1231:6:0000-2400", "2026-12-26"), Some(vec![(0, 1440)]));
    }

    #[test]
    fn fahrzeit_aus_der_luftlinie() {
        for (km, min) in [(0.0, 10), (1.0, 10), (10.0, 25), (31.0, 50), (60.0, 90)] {
            assert_eq!(drive_min(km), min, "{km} km");
        }
        assert_eq!([1, 2, 3].map(drive_limit), [25, 50, 90]);
        assert!((distance_km((51.0, 9.0), (52.0, 9.0)) - 111.195).abs() < 0.001);
    }

    #[test]
    fn aufenthalt_und_runde() {
        for (kind, min) in [
            (Kind::View, 45),
            (Kind::Tower, 45),
            (Kind::Waterfall, 45),
            (Kind::Castle, 90),
            (Kind::Palace, 90),
            (Kind::Cave, 90),
            (Kind::Garden, 90),
            (Kind::Park, 90),
            (Kind::Lake, 120),
            (Kind::Museum, 120),
            (Kind::Zoo, 180),
            (Kind::AnimalHouse, 180),
        ] {
            assert_eq!(kind.stay_min(), min, "{kind:?}");
        }
        assert_eq!([3.0, 6.0, 6.2, 8.0].map(loop_min), [60, 120, 135, 165]);
    }

    #[test]
    fn punkte_des_besten_tages() {
        let points = |date, rain| day_points(&day_sky(date, Some(sky(Some(rain), None))), &[], BERLIN);
        assert_eq!(points("2026-12-26", false), 6);
        assert_eq!(points("2026-12-27", true), 3);
    }

    #[test]
    fn karte_sagt_land_feiertag_und_schaetzung() {
        let args = PickArgs {
            start: (49.2, 7.0),
            day: "2026-07-14".into(),
            now: "2026-07-13T18:00:00+02:00".into(),
            sunset: None,
            only: Some(vec!["Q11".into()]),
            ..PickArgs::default()
        };
        let spots = args.spots();
        let found = pick(&spots, &[], &args.to_ask());
        let card = &found.picks[0];
        assert_eq!(card.spot.country, Country::France);
        assert!(card.maybe_holiday && card.far && card.estimated);

        let near = pick_one_of("Q2", &[]);
        assert_eq!((near.0, near.1, near.2), (true, false, true));
        let own = Note { own_drive: Some(12), ..unknown("Q2") };
        assert!(!pick_one_of("Q2", &[own]).2);
    }

    /// Feiertag, weit weg, geschätzt am 26.12.
    fn pick_one_of(id: &str, notes: &[Note]) -> (bool, bool, bool) {
        let args = PickArgs { only: Some(vec![id.into()]), ..PickArgs::default() };
        let spots = args.spots();
        let card = &pick(&spots, notes, &args.to_ask()).picks[0];
        (card.maybe_holiday, card.far, card.estimated)
    }

    #[test]
    fn gleich_gute_ziele_behalten_ihre_reihenfolge() {
        let first = spots(FILE).unwrap().spots.swap_remove(1);
        let mut twins = ["Qc", "Qa", "Qd", "Qb"].map(|id| Spot { id: id.into(), ..first.clone() });
        let ask = PickArgs::default().to_ask();
        let ids = |spots: &[Spot]| pick(spots, &[], &ask).picks.iter().map(|p| p.spot.id.clone()).collect::<Vec<_>>();
        assert_eq!(ids(&twins), ["Qa", "Qb", "Qc", "Qd"]);
        twins.reverse();
        assert_eq!(ids(&twins), ["Qa", "Qb", "Qc", "Qd"]);
    }

    fn unknown(id: &str) -> Note {
        Note { spot: id.into(), saved: false, hidden: false, visited: None, own_drive: None, shown: None }
    }

    fn sixty(mut seed: u64) -> Vec<Spot> {
        let mut roll = |sides: u64| {
            seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
            (seed >> 33) % sides
        };
        let like = spots(FILE).unwrap().spots.swap_remove(1);
        let kinds = [
            Kind::View,
            Kind::Tower,
            Kind::Castle,
            Kind::Castle,
            Kind::Palace,
            Kind::Museum,
            Kind::Museum,
            Kind::Lake,
            Kind::Park,
            Kind::Zoo,
            Kind::Cave,
        ];
        (0..60)
            .map(|i| Spot {
                id: format!("Q{i}"),
                kind: kinds[roll(11) as usize],
                rank: [1, 1, 1, 2, 2, 3][roll(6) as usize],
                lat: 50.9 + roll(800) as f64 / 1000.0,
                lon: 8.9 + roll(1200) as f64 / 1000.0,
                ..like.clone()
            })
            .collect()
    }

    #[test]
    fn acht_samstage_bringen_abwechslung() {
        let fewest = (0..50)
            .map(|seed| {
                let spots = sixty(seed);
                let mut notes: Vec<Note> = spots.iter().map(|s| unknown(&s.id)).collect();
                let mut seen = HashSet::new();
                for week in 0..8 {
                    let saturday = day("2026-05-02") + TimeDelta::weeks(week);
                    let on = |date: NaiveDate, hour: u16| Ask {
                        day: saturday,
                        now: to_utc(BERLIN, date.and_time(clock(hour * 60))),
                        sunset: None,
                        ..PickArgs::default().to_ask()
                    };
                    let cards = |notes: &[Note], ask: &Ask| -> Vec<String> {
                        pick(&spots, notes, ask).picks.iter().take(3).map(|p| p.spot.id.clone()).collect()
                    };
                    let friday = saturday.pred_opt().unwrap();
                    let evening = cards(&notes, &on(friday, 19));
                    for note in notes.iter_mut().filter(|n| evening.contains(&n.spot)) {
                        note.shown = Some(mark_shown(note.shown, friday));
                    }
                    assert_eq!(cards(&notes, &on(saturday, 7)), evening, "Woche {week}, Ziele {seed}");
                    seen.extend(evening);
                }
                seen.len()
            })
            .min();
        assert!(fewest >= Some(9), "nur {fewest:?} verschiedene");
    }

    #[test]
    fn viele_ziele_gemischt_wie_einzeln_gesucht() {
        let sample = spots(FILE).unwrap().spots;
        let many: Vec<Spot> = (0..400)
            .map(|i| {
                let like = &sample[i * 7 % sample.len()];
                let (lat, lon) = (51.3 + (i % 23) as f64 * 0.02, 9.5 + (i % 31) as f64 * 0.02);
                Spot { id: format!("Q{i:03}"), lat, lon, hours: Hours::Unknown, ..like.clone() }
            })
            .collect();
        let ask = Ask { cost: 1, ..PickArgs::default().to_ask() };
        let been = |s: &Spot| Note { visited: Some(day("2026-10-01")), ..unknown(&s.id) };
        let notes: Vec<Note> = many.iter().step_by(3).map(been).collect();
        let mut left = ranked(&many, &notes, &ask, &limits(3));
        let mut slow: Vec<Pick> = Vec::new();
        while !left.is_empty() {
            let shown = &slow[slow.len() / 3 * 3..];
            let other = |p: &Pick| !p.visited && shown.iter().all(|c| c.spot.kind.wish() != p.spot.kind.wish());
            slow.push(left.remove(left.iter().position(other).unwrap_or(0)));
        }
        assert!(slow.len() > 300 && slow.iter().any(|p| p.visited));
        assert_eq!(pick(&many, &notes, &ask).picks, slow);
    }

    #[test]
    fn gezeigt_gilt_ab_dem_ersten_mal() {
        let today = day("2026-12-26");
        let mark = |before: Option<&str>| mark_shown(before.map(day), today).to_string();
        assert_eq!(mark(None), "2026-12-26");
        assert_eq!(mark(Some("2026-12-26")), "2026-12-26");
        assert_eq!(mark(Some("2026-11-27")), "2026-11-27");
        assert_eq!(mark(Some("2026-11-26")), "2026-12-26");
        assert_eq!(mark(Some("2026-12-27")), "2026-12-26");
    }

    #[test]
    fn notizen_werden_zusammengelegt() {
        let note = |saved, hidden, visited: Option<&str>, own_drive, shown: Option<&str>| Note {
            spot: "Q1".into(),
            saved,
            hidden,
            visited: visited.map(day),
            own_drive,
            shown: shown.map(day),
        };
        let mut notes = [
            note(true, false, Some("2026-06-01"), None, Some("2026-12-20")),
            note(false, true, None, Some(40), None),
            note(false, false, Some("2026-08-01"), Some(35), Some("2026-12-10")),
        ];
        let all = note(true, true, Some("2026-08-01"), Some(40), Some("2026-12-20"));
        assert_eq!(by_spot(&notes)["Q1"], all);
        notes.reverse();
        assert_eq!(by_spot(&notes)["Q1"], all);
    }

    #[test]
    fn ankunft_rueckt_auf_die_naechste_viertelstunde() {
        let arrive = |now| shown(arrive_at(day("2026-12-26"), ARRIVE_MIN, 85, at(now), BERLIN));
        for (now, want) in [
            ("2026-12-25T18:00:00+01:00", "2026-12-26T11:00:00+01:00"),
            ("2026-12-26T09:35:00+01:00", "2026-12-26T11:00:00+01:00"),
            ("2026-12-26T09:35:01+01:00", "2026-12-26T11:15:00+01:00"),
            ("2026-12-26T09:50:00+01:00", "2026-12-26T11:15:00+01:00"),
            ("2026-12-26T09:50:00.5+01:00", "2026-12-26T11:15:00+01:00"),
        ] {
            assert_eq!(arrive(now), want, "{now}");
        }
        let summer = arrive_at(day("2026-03-29"), ARRIVE_MIN, 85, at("2026-03-28T12:00:00+01:00"), BERLIN);
        assert_eq!(shown(summer), "2026-03-29T11:00:00+02:00");
    }

    #[test]
    fn wetter_gekippt() {
        let wet = sky(Some(true), None);
        let gusts = Sky { gusts: Some(60.0), ..sky(Some(false), None) };
        assert!(tipped(false, Some(wet)) && tipped(false, Some(gusts)));
        assert!(!tipped(true, Some(wet)) && !tipped(false, None) && !tipped(false, Some(sky(None, None))));
    }

    #[test]
    fn gefrierender_regen_zaehlt_wie_sturm() {
        let coded = |code| Sky { code: Some(code), ..sky(Some(true), None) };
        for code in [56, 57, 66, 67] {
            assert!(coded(code).storm(), "{code}");
        }
        for code in [55, 61, 65, 71, 94] {
            assert!(!coded(code).storm(), "{code}");
        }
        assert!(tipped(false, Some(Sky { weather: sky(Some(false), None).weather, ..coded(66) })));
    }

    #[test]
    fn packliste() {
        const ALWAYS: [&str; 4] = ["Schlüssel", "Handy", "Geldbeutel", "Wasserflasche"];
        let plain = PackAsk { sky: None, kind: None, with_loop: false, food: Food::Home, abroad: false };
        let weather = |max, rain| Some(sky(Some(rain), Some(max)));
        let lake = PackAsk { kind: Some(Kind::Lake), ..plain };
        for (ask, more) in [
            (plain, &[][..]),
            (PackAsk { sky: weather(11.0, true), ..plain }, &["Regenschirm"]),
            (PackAsk { sky: Some(Sky { code: Some(61), ..sky(None, None) }), ..plain }, &["Regenschirm"]),
            (PackAsk { with_loop: true, ..plain }, &["Feste Schuhe", "Pflaster"]),
            (PackAsk { sky: weather(22.0, false), ..lake }, &["Handtuch", "Badesachen", "Sonnencreme"]),
            (PackAsk { sky: weather(21.9, false), ..lake }, &[]),
            (PackAsk { sky: weather(30.0, false), ..plain }, &[]),
            (PackAsk { sky: weather(7.9, false), ..plain }, &["Mütze", "Handschuhe"]),
            (PackAsk { sky: weather(8.0, false), ..plain }, &[]),
            (PackAsk { food: Food::Take, ..plain }, &["Brote", "Obst"]),
            (PackAsk { food: Food::There, ..plain }, &[]),
            (PackAsk { abroad: true, ..plain }, &["Ausweis"]),
        ] {
            assert_eq!(pack(&ask), [&ALWAYS[..], more].concat(), "{ask:?}");
        }
    }

    #[test]
    fn kosten_der_fahrt() {
        assert_eq!(drive_cents(31.0, None), 10_00);
        assert_eq!(drive_cents(31.0, Some(8_800.0 / 791.0)), 9_00);
        assert_eq!(drive_cents(1.0, None), 0);
        assert_eq!(total_cents(10_00, Food::There, Some(5_00)), 27_00);
        assert_eq!(total_cents(10_00, Food::Take, None), 10_00);
    }

    fn outlook(left: Option<i64>) -> Outlook {
        Outlook { to: day("2026-12-30"), left, coming: Vec::new(), spent: 0 }
    }

    #[test]
    fn was_danach_bleibt() {
        let after = |date| left_after(&outlook(Some(95_00)), day(date), 10_00);
        assert_eq!(after("2026-12-26"), Some(85_00));
        assert_eq!(after("2026-12-30"), Some(85_00));
        assert_eq!(after("2026-12-31"), None);
        assert_eq!(left_after(&outlook(None), day("2026-12-26"), 10_00), None);
        assert_eq!(left_after(&outlook(Some(5_00)), day("2026-12-26"), 10_00), Some(-5_00));
    }

    #[test]
    fn geld_chip_vorgewaehlt() {
        // 26. bis 30.12. sind fünf Tage
        let level = |left| cost_level(&outlook(left), day("2026-12-26"));
        assert_eq!([None, Some(-1), Some(24_99), Some(25_00)].map(level), [1, 0, 0, 1]);
        assert_eq!([Some(74_99), Some(75_00)].map(level), [1, 2]);
        assert_eq!(cost_level(&outlook(Some(5_00)), day("2026-12-30")), 1);
    }

    #[test]
    fn nach_vierzehn_tagen_fragt_die_seite_nicht_mehr() {
        let home = at("2026-12-26T14:05:00+01:00");
        for (now, asks) in [
            ("2026-12-26T14:04:59+01:00", false),
            ("2026-12-26T14:05:00+01:00", true),
            ("2027-01-09T14:04:59+01:00", true),
            ("2027-01-09T14:05:00+01:00", false),
        ] {
            assert_eq!(asks_for_page(home, at(now)), asks, "{now}");
        }
    }
}
