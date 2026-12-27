use std::cmp::Reverse;
use std::collections::btree_map::Entry;
use std::collections::{BTreeMap, HashMap, HashSet};

use chrono::{Datelike, NaiveDate};

use crate::evening::{MoodPick, Offer, Source, suits};
use crate::shelf::{Progress, What, folded, words};

const TMDB_GENRES: &str = include_str!("../data/tmdb_genres.tsv");
const RECENT_DAYS: i64 = 90;
const TOP_WEIGHT: u32 = 4;
const ORIGINS: usize = 8;
const FIXED_ORIGINS: usize = 5;
const ORIGINS_PER_KIND: usize = 5;
const STRONG_GENRES: usize = 3;
const MANY_TITLES: usize = 5;
const SHORT_PER_ORIGIN: usize = 3;
const LIST_LEN: u32 = 20;
const FEWEST_VOTES: u32 = 20;
const LOWEST_NOTE: i64 = 55;
const MIDDLE_NOTE: i64 = 65;
const MIDDLE_VOTES: i64 = 200;
const PICKS: usize = 12;
const PER_GROUP: usize = 3;
const PER_ORIGIN: usize = 2;
const PER_GENRE: usize = 4;
const FEWEST_SAMPLES: usize = 5;
const GB: u64 = 1_000_000_000;
const TIGHT_GB: u64 = 50;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum Medium {
    Movie,
    Tv,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct TmdbId {
    pub kind: Medium,
    pub number: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Own {
    pub kind: Medium,
    pub tmdb: Option<u32>,
    pub name: String,
    pub year: Option<u16>,
    pub genres: Vec<String>,
    pub collection: Option<u32>,
    pub progress: Progress,
    pub favorite: bool,
    pub last: Option<NaiveDate>,
}

impl Own {
    fn id(&self) -> Option<TmdbId> {
        self.tmdb.map(|number| TmdbId { kind: self.kind, number })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mark {
    NotForMe,
    RatherNot,
    SoSo,
    Good,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Judged {
    pub id: Option<TmdbId>,
    pub mark: Mark,
    pub genres: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Wished {
    pub id: Option<TmdbId>,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Taste {
    pub own: Vec<Own>,
    pub judged: Vec<Judged>,
    pub wished: Vec<Wished>,
    pub never: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Hit {
    pub id: TmdbId,
    pub name: String,
    pub genres: Vec<u32>,
    pub rating: f32,
    pub votes: u32,
    pub released: Option<NaiveDate>,
    pub adult: bool,
    pub status: Option<u8>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Listing {
    pub origin: Option<TmdbId>,
    pub hits: Vec<Hit>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reason {
    Collection(String),
    Liked(String),
    Seen(String, Option<String>),
    Started(String),
    Owned(String),
    Genre(u32),
    Popular,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Found {
    pub id: TmdbId,
    pub name: String,
    pub genres: Vec<u32>,
    pub released: NaiveDate,
    pub points: i64,
    pub origins: Vec<TmdbId>,
    pub collection: Option<u32>,
    pub age: Option<u8>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ask {
    pub mood: MoodPick,
    pub what: What,
    pub max_age: Option<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pick {
    pub id: TmdbId,
    pub reason: Reason,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Sample {
    pub bytes: u64,
    pub minutes: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Space {
    pub gb: u64,
    pub left_gb: Option<u64>,
}

fn genre_rows() -> impl Iterator<Item = (u32, &'static str, &'static str)> {
    TMDB_GENRES.lines().filter_map(|line| {
        let mut columns = line.split('\t');
        Some((columns.next()?.parse().ok()?, columns.next()?, columns.next()?))
    })
}

pub fn genre_names() -> Vec<(u32, String)> {
    genre_rows().map(|(number, german, _)| (number, german.into())).collect()
}

fn spelled(name: &str) -> String {
    words(&folded(name)).collect::<Vec<_>>().join(" ")
}

fn genre_numbers() -> HashMap<String, u32> {
    genre_rows().flat_map(|(number, german, english)| [german, english].map(|name| (spelled(name), number))).collect()
}

pub fn genre_ids(names: &[String]) -> Vec<u32> {
    let numbers = genre_numbers();
    names.iter().filter_map(|name| numbers.get(&spelled(name)).copied()).collect()
}

fn in_mood(genres: &[u32], mood: MoodPick) -> bool {
    let names = genre_rows().filter(|(number, ..)| genres.contains(number)).map(|(_, german, _)| german.into());
    suits(&Offer { id: String::new(), source: Source::Unseen, left: 0, genres: names.collect() }, mood)
}

pub fn mood_genres(mood: MoodPick) -> Vec<u32> {
    genre_rows().map(|(number, ..)| number).filter(|number| in_mood(&[*number], mood)).collect()
}

struct Liking {
    weight: u32,
    liked: bool,
}

struct Shelf<'taste> {
    taste: &'taste Taste,
    today: NaiveDate,
    marks: HashMap<TmdbId, Mark>,
    numbered: BTreeMap<TmdbId, Own>,
    unnumbered: Vec<&'taste Own>,
    names: HashSet<(Medium, String, u16)>,
    noted: HashSet<String>,
}

impl<'taste> Shelf<'taste> {
    fn new(taste: &'taste Taste, today: NaiveDate) -> Self {
        let mut numbered: BTreeMap<TmdbId, Own> = BTreeMap::new();
        for own in &taste.own {
            let Some(id) = own.id() else { continue };
            match numbered.entry(id) {
                Entry::Vacant(free) => {
                    free.insert(own.clone());
                }
                Entry::Occupied(mut twin) => {
                    let twin = twin.get_mut();
                    twin.progress = twin.progress.max(own.progress);
                    twin.favorite |= own.favorite;
                    twin.last = twin.last.max(own.last);
                    twin.collection = twin.collection.or(own.collection);
                }
            }
        }
        let unnumbered: Vec<&Own> = taste.own.iter().filter(|own| own.tmdb.is_none()).collect();
        let names = unnumbered.iter().filter_map(|own| Some((own.kind, spelled(&own.name), own.year?))).collect();
        let noted = taste.wished.iter().filter(|wish| wish.id.is_none()).map(|wish| spelled(&wish.name)).collect();
        let marks = taste.judged.iter().filter_map(|j| Some((j.id?, j.mark))).collect();
        Shelf { taste, today, marks, numbered, unnumbered, names, noted }
    }

    fn liking(&self, own: &Own) -> Option<Liking> {
        let mark = own.id().and_then(|id| self.marks.get(&id));
        if mark.is_some_and(|mark| *mark != Mark::Good) {
            return None;
        }
        let base = match own.progress {
            _ if own.favorite || mark.is_some() => TOP_WEIGHT,
            Progress::Unseen => 1,
            Progress::Started | Progress::Seen => 2,
        };
        let recent = own.last.is_some_and(|day| (self.today - day).num_days() <= RECENT_DAYS);
        Some(Liking {
            weight: TOP_WEIGHT.min(base + u32::from(recent)),
            liked: mark.is_some() || own.favorite && own.progress != Progress::Unseen,
        })
    }

    fn strongest(&self, kind: Medium) -> Vec<(u32, usize)> {
        let numbers = genre_numbers();
        let mut sums: BTreeMap<u32, (u32, usize)> = BTreeMap::new();
        for own in self.numbered.values().chain(self.unnumbered.iter().copied()).filter(|own| own.kind == kind) {
            let Some(Liking { weight, .. }) = self.liking(own) else { continue };
            for number in own.genres.iter().filter_map(|name| numbers.get(&spelled(name))) {
                let (sum, titles) = sums.entry(*number).or_default();
                *sum += weight;
                *titles += 1;
            }
        }
        let mut ranked: Vec<_> = sums.into_iter().filter(|(genre, _)| !self.taste.never.contains(genre)).collect();
        ranked.sort_by_key(|(_, (sum, _))| Reverse(*sum));
        ranked.into_iter().take(STRONG_GENRES).map(|(genre, (_, titles))| (genre, titles)).collect()
    }

    fn wished(&self, id: TmdbId, name: &str) -> bool {
        self.taste.wished.iter().any(|wish| wish.id == Some(id)) || self.noted.contains(&spelled(name))
    }

    fn there(&self, id: TmdbId, name: &str, released: NaiveDate) -> bool {
        self.numbered.contains_key(&id) || self.names.contains(&(id.kind, spelled(name), released.year() as u16))
    }

    fn unwanted(&self, id: TmdbId, genres: &[u32]) -> bool {
        matches!(self.marks.get(&id), Some(Mark::NotForMe | Mark::RatherNot))
            || genres.iter().any(|genre| self.taste.never.contains(genre))
    }

    fn reason(&self, found: &Found, strong: &[Vec<(u32, usize)>; 2]) -> Option<(Option<TmdbId>, Reason)> {
        if found.origins.is_empty() {
            let mut many = strong[found.id.kind as usize].iter().filter(|(_, titles)| *titles >= MANY_TITLES);
            let genre = many.find(|(genre, _)| found.genres.contains(genre));
            return Some((None, genre.map_or(Reason::Popular, |(genre, _)| Reason::Genre(*genre))));
        }
        let mut origins = found.origins.iter().filter_map(|id| {
            let own = self.numbered.get(id)?;
            Some((*id, own, self.liking(own)?))
        });
        let (id, own, best) = origins.next()?;
        let name = own.name.clone();
        let reason = match own.progress {
            _ if best.liked => Reason::Liked(name),
            Progress::Seen => {
                let equal = origins.next().filter(|(_, other, liking)| {
                    !liking.liked
                        && liking.weight == best.weight
                        && other.progress == Progress::Seen
                        && other.name != own.name
                });
                Reason::Seen(name, equal.map(|(_, other, _)| other.name.clone()))
            }
            Progress::Started => Reason::Started(name),
            Progress::Unseen => Reason::Owned(name),
        };
        Some((Some(id), reason))
    }
}

pub fn origins(taste: &Taste, today: NaiveDate) -> Vec<TmdbId> {
    let shelf = Shelf::new(taste, today);
    let mut ranked: Vec<(u32, TmdbId, &Own)> =
        shelf.numbered.iter().filter_map(|(id, own)| Some((shelf.liking(own)?.weight, *id, own))).collect();
    ranked.sort_unstable_by_key(|(weight, id, own)| (Reverse(*weight), Reverse(own.last), *id));

    let turn = today.num_days_from_ce() as usize * (ORIGINS - FIXED_ORIGINS);
    let mut chosen: Vec<(TmdbId, Option<u32>)> = Vec::new();
    while chosen.len() < ORIGINS {
        let mut free: Vec<(TmdbId, Option<u32>)> = ranked
            .iter()
            .map(|(_, id, own)| (*id, own.collection))
            .filter(|(id, part)| chosen.iter().all(|(other, of)| id != other && (part.is_none() || part != of)))
            .collect();
        let room = |kind| chosen.iter().filter(|(id, _)| id.kind == kind).count() < ORIGINS_PER_KIND;
        if free.iter().any(|(id, _)| room(id.kind)) {
            free.retain(|(id, _)| room(id.kind));
        }
        if free.is_empty() {
            break;
        }
        let at = if chosen.len() < FIXED_ORIGINS { 0 } else { turn % free.len() };
        chosen.push(free[at]);
    }
    chosen.into_iter().map(|(id, _)| id).collect()
}

pub fn strongest(taste: &Taste, kind: Medium, today: NaiveDate) -> Vec<u32> {
    Shelf::new(taste, today).strongest(kind).into_iter().map(|(genre, _)| genre).collect()
}

fn disliked(judged: &[Judged]) -> Vec<u32> {
    let mut counts: BTreeMap<u32, (u32, u32)> = BTreeMap::new();
    for one in judged {
        for genre in &one.genres {
            let (bad, good) = counts.entry(*genre).or_default();
            match one.mark {
                Mark::NotForMe | Mark::RatherNot => *bad += 1,
                Mark::Good => *good += 1,
                Mark::SoSo => {}
            }
        }
    }
    counts.into_iter().filter(|(_, (bad, good))| *bad >= 3 * (*good).max(1)).map(|(genre, _)| genre).collect()
}

fn note(rating: f32, votes: u32) -> i64 {
    let thousandths = (f64::from(rating) * 1000.0).round() as i64;
    let votes = i64::from(votes);
    (thousandths * votes + 100 * MIDDLE_NOTE * MIDDLE_VOTES) / (100 * (votes + MIDDLE_VOTES))
}

struct Pull {
    strength: u32,
    weight: u32,
    id: TmdbId,
}

pub fn shortlist(taste: &Taste, lists: &[Listing], count: usize, today: NaiveDate) -> Vec<Found> {
    let shelf = Shelf::new(taste, today);
    let mut hits: BTreeMap<TmdbId, (&Hit, Vec<Pull>)> = BTreeMap::new();
    for list in lists {
        let origin = match list.origin {
            None => None,
            Some(id) => {
                let Some(liking) = shelf.numbered.get(&id).and_then(|own| shelf.liking(own)) else { continue };
                Some((id, liking.weight))
            }
        };
        for (hit, points) in list.hits.iter().zip((0..=LIST_LEN).rev().chain(std::iter::repeat(0))) {
            let (_, pulls) = hits.entry(hit.id).or_insert((hit, Vec::new()));
            pulls.extend(origin.map(|(id, weight)| Pull { strength: weight * points, weight, id }));
        }
    }

    let strong = [Medium::Movie, Medium::Tv].map(|kind| shelf.strongest(kind));
    let disliked = disliked(&taste.judged);
    let mut short: Vec<Found> = hits
        .into_values()
        .filter_map(|(hit, mut pulls)| {
            let released = hit.released.filter(|day| *day <= today)?;
            let note = note(hit.rating, hit.votes);
            let weak = hit.votes < FEWEST_VOTES || note < LOWEST_NOTE;
            let listed = matches!(hit.status, Some(2..=7)) || shelf.wished(hit.id, &hit.name);
            let there = shelf.there(hit.id, &hit.name, released);
            if hit.adult || weak || listed || there || shelf.unwanted(hit.id, &hit.genres) {
                return None;
            }
            pulls.sort_by_key(|pull| (Reverse(pull.strength), Reverse(pull.weight), pull.id));
            let near = |at: usize| pulls.get(at).map_or(0, |pull| i64::from(pull.strength));
            let strong = &strong[hit.id.kind as usize];
            let shared = strong.iter().filter(|(genre, _)| hit.genres.contains(genre)).count() as i64;
            let malus = if hit.genres.iter().any(|genre| disliked.contains(genre)) { 20 } else { 0 };
            let genre_points = (10 * shared).min(20) - malus;
            let points = near(0) + near(1) / 2 + genre_points + (2 * (note - MIDDLE_NOTE)).clamp(-20, 30);
            Some(Found {
                id: hit.id,
                name: hit.name.clone(),
                genres: hit.genres.clone(),
                released,
                points,
                origins: pulls.into_iter().map(|pull| pull.id).collect(),
                collection: None,
                age: None,
            })
        })
        .collect();
    short.sort_by_key(|found| (Reverse(found.points), found.id));
    let mut per_origin: HashMap<TmdbId, usize> = HashMap::new();
    let (mut short, surplus): (Vec<Found>, Vec<Found>) = short.into_iter().partition(|found| {
        let Some(origin) = found.origins.first() else { return true };
        let seats = per_origin.entry(*origin).or_default();
        *seats += 1;
        *seats <= SHORT_PER_ORIGIN
    });
    short.extend(surplus);
    short.truncate(count);
    short
}

struct Card<'found> {
    found: &'found Found,
    origin: Option<TmdbId>,
    reason: Reason,
}

pub fn choose(taste: &Taste, found: &[Found], ask: &Ask, today: NaiveDate) -> Vec<Pick> {
    let shelf = Shelf::new(taste, today);
    let strong = [Medium::Movie, Medium::Tv].map(|kind| shelf.strongest(kind));
    let missing = found.iter().filter(|f| !shelf.there(f.id, &f.name, f.released));
    let (wished, mut open): (Vec<&Found>, Vec<&Found>) = missing.partition(|f| shelf.wished(f.id, &f.name));
    let taken: HashSet<u32> = wished.iter().filter_map(|f| f.collection).collect();
    open.sort_by_key(|f| (Reverse(f.points), f.id));
    let mut met = HashSet::new();
    let mut waiting: Vec<Card> = open
        .into_iter()
        .filter(|f| met.insert(f.id) && f.collection.is_none_or(|collection| !taken.contains(&collection)))
        .filter(|f| !shelf.unwanted(f.id, &f.genres))
        .filter(|f| ask.max_age.is_none_or(|max| f.age.is_some_and(|age| age <= max)))
        .filter_map(|found| {
            let (origin, reason) = shelf.reason(found, &strong)?;
            let parts = taste.own.iter().filter(|own| own.collection.is_some() && own.collection == found.collection);
            let first = parts.min_by_key(|own| (own.year.unwrap_or(u16::MAX), &own.name));
            let reason = first.map_or(reason, |own| Reason::Collection(own.name.clone()));
            Some(Card { found, origin, reason })
        })
        .collect();

    let mut first_part: HashMap<u32, (NaiveDate, TmdbId)> = HashMap::new();
    for Card { found, .. } in &waiting {
        let Some(collection) = found.collection else { continue };
        let part = (found.released, found.id);
        first_part.entry(collection).and_modify(|first| *first = part.min(*first)).or_insert(part);
    }
    waiting.retain(|Card { found, .. }| {
        let first = found.collection.is_none_or(|collection| first_part[&collection].1 == found.id);
        let wanted = match ask.what {
            What::Any => true,
            What::Movies => found.id.kind == Medium::Movie,
            What::Series => found.id.kind == Medium::Tv,
        };
        first && wanted && in_mood(&found.genres, ask.mood)
    });

    let mut picks: Vec<Card> = Vec::new();
    while picks.len() < PICKS {
        waiting.retain(|card| {
            let same_origin = picks.iter().filter(|p| card.origin.is_some() && p.origin == card.origin).count();
            let genre = card.found.genres.first();
            let same_genre = picks.iter().filter(|p| genre.is_some() && p.found.genres.first() == genre).count();
            same_origin < PER_ORIGIN && same_genre < PER_GENRE
        });
        if waiting.is_empty() {
            break;
        }
        let group = &picks[picks.len() / PER_GROUP * PER_GROUP..];
        let fresh = waiting.iter().position(|card| group.iter().all(|shown| shown.reason != card.reason));
        picks.push(waiting.remove(fresh.unwrap_or(0)));
    }
    picks.into_iter().map(|card| Pick { id: card.found.id, reason: card.reason }).collect()
}

pub fn space(samples: &[Sample], minutes: u32, free: Option<u64>) -> Option<Space> {
    let mut rates: Vec<u64> =
        samples.iter().filter(|s| s.minutes > 0).map(|s| s.bytes / u64::from(s.minutes)).collect();
    if rates.len() < FEWEST_SAMPLES || minutes == 0 {
        return None;
    }
    rates.sort_unstable();
    let middle = (rates[(rates.len() - 1) / 2] + rates[rates.len() / 2]) / 2;
    let bytes = middle * u64::from(minutes);
    let rounded = |bytes: u64| (bytes + GB / 2) / GB;
    let left = free.map(|free| free.saturating_sub(bytes)).filter(|left| *left < TIGHT_GB * GB);
    Some(Space { gb: if bytes < GB { 0 } else { rounded(bytes) }, left_gb: left.map(rounded) })
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;
    use std::time::{Duration, Instant};

    use chrono::TimeDelta;
    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        call: String,
        args: Args,
        expect: Value,
    }

    #[derive(Deserialize, Default)]
    #[serde(deny_unknown_fields, default)]
    struct Args {
        today: Option<String>,
        own: Vec<OwnRow>,
        /// id, mark, genres
        judged: Vec<(Option<String>, String, Vec<u32>)>,
        /// id, name
        wished: Vec<(Option<String>, String)>,
        never: Vec<u32>,
        kind: Option<String>,
        hits: Vec<HitRow>,
        /// origin, Treffer der Reihe nach, null steht für einen, der nie infrage kommt
        lists: Vec<(Option<String>, Vec<Option<String>>)>,
        count: Option<usize>,
        found: Vec<FoundRow>,
        mood: Option<String>,
        what: Option<String>,
        max_age: Option<u8>,
        names: Vec<String>,
        /// MB, Minuten
        samples: Vec<(u64, u16)>,
        minutes: u32,
        free_gb: Option<u64>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct OwnRow {
        id: String,
        name: Option<String>,
        year: Option<u16>,
        #[serde(default)]
        genres: Vec<String>,
        collection: Option<u32>,
        progress: Option<String>,
        #[serde(default)]
        favorite: bool,
        last: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct HitRow {
        id: String,
        name: Option<String>,
        #[serde(default)]
        genres: Vec<u32>,
        rating: f32,
        votes: u32,
        released: Option<String>,
        #[serde(default)]
        adult: bool,
        status: Option<u8>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct FoundRow {
        id: String,
        name: Option<String>,
        #[serde(default)]
        genres: Vec<u32>,
        released: Option<String>,
        points: i64,
        #[serde(default)]
        origins: Vec<String>,
        collection: Option<u32>,
        age: Option<u8>,
    }

    fn medium(name: &str) -> Medium {
        match name {
            "movie" => Medium::Movie,
            "tv" => Medium::Tv,
            other => panic!("keine Art: {other}"),
        }
    }

    // „movie-11“, ohne Nummer „movie-“
    fn split(id: &str) -> (Medium, Option<u32>) {
        let (kind, number) = id.split_once('-').unwrap();
        (medium(kind), (!number.is_empty()).then(|| number.parse().unwrap()))
    }

    fn tmdb(id: &str) -> TmdbId {
        let (kind, number) = split(id);
        TmdbId { kind, number: number.unwrap() }
    }

    fn shown(id: TmdbId) -> String {
        format!("{}-{}", if id.kind == Medium::Movie { "movie" } else { "tv" }, id.number)
    }

    fn told(reason: &Reason) -> String {
        match reason {
            Reason::Collection(name) => format!("collection {name}"),
            Reason::Liked(name) => format!("liked {name}"),
            Reason::Seen(name, None) => format!("seen {name}"),
            Reason::Seen(name, Some(other)) => format!("seen {name}, {other}"),
            Reason::Started(name) => format!("started {name}"),
            Reason::Owned(name) => format!("owned {name}"),
            Reason::Genre(number) => format!("genre {number}"),
            Reason::Popular => "popular".into(),
        }
    }

    fn mood(name: Option<&str>) -> MoodPick {
        match name {
            None => MoodPick::Any,
            Some("light") => MoodPick::Light,
            Some("funny") => MoodPick::Funny,
            Some("tense") => MoodPick::Tense,
            Some(other) => panic!("keine Laune: {other}"),
        }
    }

    fn own(row: OwnRow) -> Own {
        let (kind, tmdb) = split(&row.id);
        Own {
            kind,
            tmdb,
            name: row.name.unwrap_or(row.id),
            year: row.year,
            genres: row.genres,
            collection: row.collection,
            progress: match row.progress.as_deref() {
                None => Progress::Unseen,
                Some("started") => Progress::Started,
                Some("seen") => Progress::Seen,
                Some(other) => panic!("kein Stand: {other}"),
            },
            favorite: row.favorite,
            last: row.last.as_deref().map(day),
        }
    }

    fn hit(row: HitRow) -> Hit {
        Hit {
            id: tmdb(&row.id),
            name: row.name.unwrap_or(row.id),
            genres: row.genres,
            rating: row.rating,
            votes: row.votes,
            released: row.released.as_deref().map(day),
            adult: row.adult,
            status: row.status,
        }
    }

    fn found(row: FoundRow) -> Found {
        Found {
            id: tmdb(&row.id),
            name: row.name.unwrap_or(row.id),
            genres: row.genres,
            released: day(row.released.as_deref().unwrap_or("2020-01-01")),
            points: row.points,
            origins: row.origins.iter().map(|id| tmdb(id)).collect(),
            collection: row.collection,
            age: row.age,
        }
    }

    fn listings(hits: &[Hit], lists: Vec<(Option<String>, Vec<Option<String>>)>) -> Vec<Listing> {
        let filler = Hit {
            id: tmdb("movie-999999"),
            name: "Lückenfüller".into(),
            genres: vec![],
            rating: 8.0,
            votes: 9000,
            released: Some(day("2020-01-01")),
            adult: true,
            status: None,
        };
        let by_id = |id: Option<String>| match id {
            Some(id) => hits.iter().find(|hit| hit.id == tmdb(&id)).unwrap_or_else(|| panic!("{id} fehlt")).clone(),
            None => filler.clone(),
        };
        lists
            .into_iter()
            .map(|(origin, ids)| Listing {
                origin: origin.as_deref().map(tmdb),
                hits: ids.into_iter().map(by_id).collect(),
            })
            .collect()
    }

    fn run(call: &str, a: Args) -> Value {
        let today = day(a.today.as_deref().unwrap_or("2026-12-25"));
        let taste = Taste {
            own: a.own.into_iter().map(own).collect(),
            judged: a
                .judged
                .into_iter()
                .map(|(id, mark, genres)| Judged {
                    id: id.as_deref().map(tmdb),
                    mark: match mark.as_str() {
                        "not_for_me" => Mark::NotForMe,
                        "rather_not" => Mark::RatherNot,
                        "so_so" => Mark::SoSo,
                        "good" => Mark::Good,
                        other => panic!("kein Urteil: {other}"),
                    },
                    genres,
                })
                .collect(),
            wished: a
                .wished
                .into_iter()
                .map(|(id, name)| Wished { id: id.as_deref().map(tmdb), name })
                .collect(),
            never: a.never,
        };
        match call {
            "origins" => origins(&taste, today).into_iter().map(shown).collect(),
            "strongest" => json!(strongest(&taste, medium(a.kind.as_deref().unwrap_or("movie")), today)),
            "shortlist" => {
                let hits: Vec<Hit> = a.hits.into_iter().map(hit).collect();
                let short = shortlist(&taste, &listings(&hits, a.lists), a.count.unwrap_or(18), today);
                let shelf = Shelf::new(&taste, today);
                let strong = [Medium::Movie, Medium::Tv].map(|kind| shelf.strongest(kind));
                let why = |f: &Found| told(&shelf.reason(f, &strong).unwrap().1);
                short.iter().map(|f| json!([shown(f.id), f.points, why(f)])).collect()
            }
            "choose" => {
                let found: Vec<Found> = a.found.into_iter().map(found).collect();
                let what = match a.what.as_deref() {
                    None => What::Any,
                    Some("movies") => What::Movies,
                    Some("series") => What::Series,
                    Some(other) => panic!("keine Art: {other}"),
                };
                let ask = Ask { mood: mood(a.mood.as_deref()), what, max_age: a.max_age };
                choose(&taste, &found, &ask, today).iter().map(|p| json!([shown(p.id), told(&p.reason)])).collect()
            }
            "mood_genres" => json!(mood_genres(mood(a.mood.as_deref()))),
            "genre_ids" => json!(genre_ids(&a.names)),
            "space" => {
                let samples: Vec<Sample> =
                    a.samples.iter().map(|(mb, minutes)| Sample { bytes: mb * 1_000_000, minutes: *minutes }).collect();
                json!(space(&samples, a.minutes, a.free_gb.map(|gb| gb * GB)).map(|s| (s.gb, s.left_gb)))
            }
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/suggest");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 71);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(&case.call, case.args);
            if got != case.expect {
                fails.push(format!("{name} ({}): ist {got}, erwartet {}", case.fall, case.expect));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn genre_tabelle_passt_zu_den_launen() {
        let rows: Vec<_> = genre_rows().collect();
        assert_eq!(rows.len(), 27);
        assert_eq!(TMDB_GENRES.lines().count(), 27);
        assert_eq!(rows.iter().map(|(number, ..)| number).collect::<HashSet<_>>().len(), 27);
        let known: HashSet<&str> = rows.iter().flat_map(|(_, german, english)| [*german, *english]).collect();
        let moods = include_str!("../data/tv_genres.tsv").lines().map(|line| line.split_once('\t').unwrap().1);
        let missing: HashSet<&str> = moods.filter(|name| !known.contains(name)).collect();
        // „Kinder“ heißt bei TMDB auch auf Deutsch „Kids“
        assert_eq!(missing, HashSet::from(["Kinder"]));
    }

    #[test]
    fn ausgangspunkte_wandern_durch_das_ganze_regal() {
        let own: Vec<Own> = (1..=60)
            .map(|number| Own {
                kind: if number % 6 == 0 { Medium::Tv } else { Medium::Movie },
                tmdb: Some(number),
                name: format!("Titel {number}"),
                year: None,
                genres: vec![],
                collection: None,
                progress: if number <= 5 { Progress::Seen } else { Progress::Unseen },
                favorite: false,
                last: None,
            })
            .collect();
        let taste = Taste { own, ..Taste::default() };
        let mut met = HashSet::new();
        for today in day("2026-12-25").iter_days().take(60) {
            let ids = origins(&taste, today);
            assert_eq!(ids.len(), 8);
            assert_eq!(ids.iter().collect::<HashSet<_>>().len(), 8);
            // die fünf gesehenen sind alle Filme
            assert_eq!(ids.iter().filter(|id| id.kind == Medium::Tv).count(), 3);
            met.extend(ids);
        }
        assert_eq!(met.iter().filter(|id| id.kind == Medium::Tv).count(), 10);

        let movies = taste.own.into_iter().filter(|own| own.kind == Medium::Movie).collect();
        let taste = Taste { own: movies, ..Taste::default() };
        let met: HashSet<_> =
            day("2026-12-25").iter_days().take(60).flat_map(|today| origins(&taste, today)).collect();
        assert_eq!(met.len(), 50);
    }

    struct Dice(u32);

    impl Dice {
        fn below(&mut self, below: u32) -> u32 {
            self.0 = self.0.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (self.0 >> 16) % below
        }

        fn id(&mut self, below: u32) -> TmdbId {
            let kind = if self.below(3) == 0 { Medium::Tv } else { Medium::Movie };
            TmdbId { kind, number: self.below(below) }
        }

        fn genres(&mut self) -> Vec<u32> {
            let rows: Vec<u32> = genre_rows().map(|(number, ..)| number).collect();
            (0..1 + self.below(3)).map(|_| rows[self.below(27) as usize]).collect()
        }
    }

    fn random_taste(dice: &mut Dice, titles: u32, numbers: u32) -> Taste {
        let names = genre_names();
        let own = (0..titles)
            .map(|n| {
                let TmdbId { kind, number } = dice.id(numbers);
                let genres = dice.genres();
                Own {
                    kind,
                    tmdb: (n % 9 != 0).then_some(number),
                    name: format!("Titel {number}"),
                    year: Some(2000 + (number % 25) as u16),
                    genres: names.iter().filter(|(g, _)| genres.contains(g)).map(|(_, name)| name.clone()).collect(),
                    collection: (kind == Medium::Movie && n % 4 == 0).then(|| dice.below(30)),
                    progress: [Progress::Unseen, Progress::Started, Progress::Seen][dice.below(3) as usize],
                    favorite: n % 13 == 0,
                    last: Some(day("2026-12-25") - TimeDelta::days(dice.below(900).into())),
                }
            })
            .collect();
        let marks = [Mark::NotForMe, Mark::RatherNot, Mark::SoSo, Mark::Good];
        let judged = (0..12)
            .map(|n| Judged { id: Some(dice.id(numbers)), mark: marks[n % 4], genres: dice.genres() })
            .collect();
        let wished = (0..10)
            .map(|n| {
                let id = dice.id(numbers);
                Wished { id: (n % 2 == 0).then_some(id), name: format!("Titel {}", id.number) }
            })
            .collect();
        Taste { own, judged, wished, never: vec![27, 10764] }
    }

    fn random_lists(dice: &mut Dice, origins: &[TmdbId], numbers: u32) -> Vec<Listing> {
        let sources = origins.iter().copied().map(Some).chain([None, None]);
        sources
            .map(|origin| Listing {
                origin,
                hits: (0..20)
                    .map(|_| {
                        let id = dice.id(numbers);
                        Hit {
                            id,
                            name: format!("Titel {}", id.number),
                            genres: dice.genres(),
                            rating: dice.below(100) as f32 / 10.0,
                            votes: dice.below(3000),
                            released: Some(day("2000-06-01") + TimeDelta::days(i64::from(id.number % 28) * 365)),
                            adult: dice.below(20) == 0,
                            status: (dice.below(8) == 0).then(|| 1 + dice.below(7) as u8),
                        }
                    })
                    .collect(),
            })
            .collect()
    }

    #[test]
    fn nie_vorhandenes_gewuenschtes_oder_weggelassenes() {
        let today = day("2026-12-25");
        let mut dice = Dice(7);
        let mut shown = 0;
        for _ in 0..300 {
            let taste = random_taste(&mut dice, 60, 400);
            let lists = random_lists(&mut dice, &origins(&taste, today), 400);
            let mut short = shortlist(&taste, &lists, 18, today);
            assert!(short.len() <= 18);
            for f in &mut short {
                f.collection = (f.id.kind == Medium::Movie).then(|| dice.below(12));
                f.age = [None, Some(0), Some(12), Some(16), Some(18)][dice.below(5) as usize];
            }
            let ask = Ask { mood: MoodPick::Any, what: What::Any, max_age: (dice.below(2) == 0).then_some(12) };
            let picks = choose(&taste, &short, &ask, today);
            let of = |id: TmdbId| short.iter().find(|f| f.id == id).unwrap();
            for pick in &picks {
                let name = format!("Titel {}", pick.id.number);
                assert!(!taste.own.iter().any(|own| own.id() == Some(pick.id)));
                let year = Some(of(pick.id).released.year() as u16);
                let twin = |own: &Own| own.tmdb.is_none() && own.kind == pick.id.kind && own.name == name;
                assert!(!taste.own.iter().any(|own| twin(own) && own.year == year));
                assert!(!taste.wished.iter().any(|w| w.id.map_or(w.name == name, |id| id == pick.id)));
                let down = |j: &Judged| matches!(j.mark, Mark::NotForMe | Mark::RatherNot);
                assert!(!taste.judged.iter().any(|j| down(j) && j.id == Some(pick.id)));
                assert!(!of(pick.id).genres.iter().any(|genre| taste.never.contains(genre)));
                assert!(of(pick.id).released <= today);
                assert!(ask.max_age.is_none_or(|max| of(pick.id).age.unwrap() <= max));
            }
            let parts: Vec<u32> = picks.iter().filter_map(|p| of(p.id).collection).collect();
            assert_eq!(parts.iter().collect::<HashSet<_>>().len(), parts.len());
            for f in &short {
                let origin = f.origins.first();
                assert!(picks.iter().filter(|p| origin.is_some() && of(p.id).origins.first() == origin).count() <= 2);
                assert!(picks.iter().filter(|p| of(p.id).genres[0] == f.genres[0]).count() <= 4);
            }
            shown += picks.len();
        }
        assert!(shown > 1000, "{shown}");
    }

    #[test]
    fn ein_favorit_verdraengt_die_anderen_nicht() {
        let today = day("2026-12-25");
        let own = |number| Own {
            kind: Medium::Movie,
            tmdb: Some(number),
            name: format!("Titel {number}"),
            year: None,
            genres: vec![],
            collection: None,
            progress: Progress::Unseen,
            favorite: number == 1,
            last: None,
        };
        let taste = Taste { own: (1..=8).map(own).collect(), ..Taste::default() };
        let hit = |number| Hit {
            id: TmdbId { kind: Medium::Movie, number },
            name: format!("Titel {number}"),
            genres: vec![],
            rating: 8.0,
            votes: 9000,
            released: Some(today),
            adult: false,
            status: None,
        };
        let lists: Vec<Listing> = origins(&taste, today)
            .into_iter()
            .map(|id| Listing { origin: Some(id), hits: (1..=20).map(|at| hit(100 * id.number + at)).collect() })
            .collect();
        let short = shortlist(&taste, &lists, 18, today);
        assert_eq!(short.len(), 18);
        let ask = Ask { mood: MoodPick::Any, what: What::Any, max_age: None };
        assert_eq!(choose(&taste, &short, &ask, today).len(), 12);
    }

    #[test]
    fn grosses_regal_ist_schnell() {
        let today = day("2026-12-25");
        let mut dice = Dice(11);
        let taste = random_taste(&mut dice, 5000, 60_000);
        let start = Instant::now();
        let from = origins(&taste, today);
        assert_eq!(from.len(), 8);
        let lists = random_lists(&mut dice, &from, 60_000);
        let short = shortlist(&taste, &lists, 18, today);
        assert_eq!(short.len(), 18);
        let ask = Ask { mood: MoodPick::Any, what: What::Any, max_age: None };
        assert!(!choose(&taste, &short, &ask, today).is_empty());
        assert!(start.elapsed() < Duration::from_secs(1), "{:?}", start.elapsed());
    }
}
