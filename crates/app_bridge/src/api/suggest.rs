use chrono::NaiveDate;
use domain::shelf;
use domain::suggest::{self, Ask, Found, Hit, Judged, Listing, Mark, Medium, Own, Reason, Sample, Taste, TmdbId, Wished};

use crate::api::evening::{TvMood, to_mood};
use crate::api::shelf::{ShelfTitle, ShelfWhat, to_title, to_what};
use crate::api::tasks::parse_day;

/// Nummer bei TMDB, Filme und Serien zählen dort getrennt.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct FilmId {
    pub series: bool,
    pub number: u32,
}

pub struct FilmOwned {
    pub title: ShelfTitle,
    pub tmdb: Option<u32>,
    pub collection: Option<u32>,
    pub favorite: bool,
    /// Ortszeit ohne Zone.
    pub watched: Option<String>,
}

pub enum FilmVerdict {
    NotForMe,
    RatherNot,
    SoSo,
    Good,
}

/// `genres` sind Nummern von TMDB, hier und in allen Typen darunter.
pub struct FilmJudged {
    pub id: Option<FilmId>,
    pub verdict: FilmVerdict,
    pub genres: Vec<u32>,
}

pub struct FilmWished {
    pub id: Option<FilmId>,
    pub name: String,
}

pub struct FilmHit {
    pub id: FilmId,
    pub name: String,
    pub genres: Vec<u32>,
    pub rating: f32,
    pub votes: u32,
    pub released: Option<String>,
    pub adult: bool,
    /// `mediaInfo.status`, wie Seerr es schickt.
    pub status: Option<u8>,
}

/// Ohne `origin` kommt die Liste aus „Entdecken“.
pub struct FilmListing {
    pub origin: Option<FilmId>,
    pub hits: Vec<FilmHit>,
}

/// `collection` und `age` stehen erst in den Einzelheiten.
pub struct FilmFound {
    pub id: FilmId,
    pub name: String,
    pub genres: Vec<u32>,
    pub released: String,
    pub points: i64,
    pub origins: Vec<FilmId>,
    pub collection: Option<u32>,
    pub age: Option<u8>,
}

pub struct FilmAsk {
    pub mood: TvMood,
    pub what: ShelfWhat,
    pub max_age: Option<u8>,
}

#[derive(Debug, PartialEq)]
pub enum FilmReason {
    Collection,
    Liked,
    Seen,
    Started,
    Owned,
    Genre,
    Popular,
}

/// `name` ist der eigene Titel oder das Genre, `second` ein zweiter gesehener Titel.
pub struct FilmPick {
    pub id: FilmId,
    pub reason: FilmReason,
    pub name: Option<String>,
    pub second: Option<String>,
}

pub struct FilmSample {
    pub bytes: i64,
    pub minutes: u16,
}

/// `gb` 0 heißt unter 1, `left_gb` steht nur da, wenn es danach eng wird.
pub struct FilmSpace {
    pub gb: u32,
    pub left_gb: Option<u32>,
}

/// Bleibt in Rust liegen, damit nicht bei jedem Chip tausende Titel über die Brücke gehen.
#[flutter_rust_bridge::frb(opaque)]
pub struct FilmTaste {
    taste: Taste,
}

impl FilmTaste {
    #[flutter_rust_bridge::frb(sync)]
    pub fn new(
        own: Vec<FilmOwned>,
        judged: Vec<FilmJudged>,
        wished: Vec<FilmWished>,
        never: Vec<u32>,
    ) -> Result<FilmTaste, String> {
        let judged = judged.into_iter().map(|one| Judged {
            id: one.id.map(to_id),
            mark: match one.verdict {
                FilmVerdict::NotForMe => Mark::NotForMe,
                FilmVerdict::RatherNot => Mark::RatherNot,
                FilmVerdict::SoSo => Mark::SoSo,
                FilmVerdict::Good => Mark::Good,
            },
            genres: one.genres,
        });
        let wished = wished.into_iter().map(|one| Wished { id: one.id.map(to_id), name: one.name });
        Ok(FilmTaste {
            taste: Taste {
                own: own.into_iter().map(to_own).collect::<Result<_, _>>()?,
                judged: judged.collect(),
                wished: wished.collect(),
                never,
            },
        })
    }

    /// Wozu Seerr heute Empfehlungen nennen soll.
    #[flutter_rust_bridge::frb(sync)]
    pub fn origins(&self, today: String) -> Result<Vec<FilmId>, String> {
        Ok(suggest::origins(&self.taste, parse_day(&today)?).into_iter().map(from_id).collect())
    }

    /// Die liebsten Genres für „Entdecken“.
    #[flutter_rust_bridge::frb(sync)]
    pub fn strongest(&self, series: bool, today: String) -> Result<Vec<u32>, String> {
        Ok(suggest::strongest(&self.taste, medium(series), parse_day(&today)?))
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn shortlist(&self, lists: Vec<FilmListing>, count: u32, today: String) -> Result<Vec<FilmFound>, String> {
        let lists = lists.into_iter().map(to_listing).collect::<Result<Vec<_>, _>>()?;
        let short = suggest::shortlist(&self.taste, &lists, count as usize, parse_day(&today)?);
        Ok(short
            .into_iter()
            .map(|found| FilmFound {
                id: from_id(found.id),
                name: found.name,
                genres: found.genres,
                released: found.released.to_string(),
                points: found.points,
                origins: found.origins.into_iter().map(from_id).collect(),
                collection: found.collection,
                age: found.age,
            })
            .collect())
    }

    /// Höchstens zwölf, in Dreiergruppen gemischt.
    #[flutter_rust_bridge::frb(sync)]
    pub fn choose(&self, found: Vec<FilmFound>, ask: FilmAsk, today: String) -> Result<Vec<FilmPick>, String> {
        let found = found.into_iter().map(to_found).collect::<Result<Vec<_>, _>>()?;
        let ask = Ask { mood: to_mood(ask.mood), what: to_what(ask.what), max_age: ask.max_age };
        let picks = suggest::choose(&self.taste, &found, &ask, parse_day(&today)?);
        Ok(picks
            .into_iter()
            .map(|pick| {
                let (reason, name, second) = told(pick.reason);
                FilmPick { id: from_id(pick.id), reason, name, second }
            })
            .collect())
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn film_mood_genres(mood: TvMood) -> Vec<u32> {
    suggest::mood_genres(to_mood(mood))
}

pub struct FilmGenre {
    pub number: u32,
    pub name: String,
}

#[flutter_rust_bridge::frb(sync)]
pub fn film_genres() -> Vec<FilmGenre> {
    suggest::genre_names().into_iter().map(|(number, name)| FilmGenre { number, name }).collect()
}

/// Genres, wie Jellyfin sie schreibt; Unbekanntes fällt weg.
#[flutter_rust_bridge::frb(sync)]
pub fn film_genre_ids(names: Vec<String>) -> Vec<u32> {
    suggest::genre_ids(&names)
}

/// `None` bei zu wenigen Proben, `free` in Byte.
#[flutter_rust_bridge::frb(sync)]
pub fn film_space(samples: Vec<FilmSample>, minutes: u32, free: Option<i64>) -> Option<FilmSpace> {
    let samples: Vec<_> =
        samples.into_iter().map(|s| Sample { bytes: s.bytes.max(0) as u64, minutes: s.minutes }).collect();
    let space = suggest::space(&samples, minutes, free.map(|free| free.max(0) as u64))?;
    Some(FilmSpace { gb: space.gb as u32, left_gb: space.left_gb.map(|gb| gb as u32) })
}

fn told(reason: Reason) -> (FilmReason, Option<String>, Option<String>) {
    match reason {
        Reason::Collection(name) => (FilmReason::Collection, Some(name), None),
        Reason::Liked(name) => (FilmReason::Liked, Some(name), None),
        Reason::Seen(name, second) => (FilmReason::Seen, Some(name), second),
        Reason::Started(name) => (FilmReason::Started, Some(name), None),
        Reason::Owned(name) => (FilmReason::Owned, Some(name), None),
        Reason::Genre(number) => {
            let name = suggest::genre_names().into_iter().find(|(one, _)| *one == number);
            (FilmReason::Genre, name.map(|(_, name)| name), None)
        }
        Reason::Popular => (FilmReason::Popular, None, None),
    }
}

fn medium(series: bool) -> Medium {
    if series { Medium::Tv } else { Medium::Movie }
}

fn to_id(id: FilmId) -> TmdbId {
    TmdbId { kind: medium(id.series), number: id.number }
}

fn from_id(id: TmdbId) -> FilmId {
    FilmId { series: id.kind == Medium::Tv, number: id.number }
}

fn to_own(owned: FilmOwned) -> Result<Own, String> {
    let title = to_title(owned.title)?;
    let watched = match owned.watched {
        Some(at) => Some(at.parse::<chrono::NaiveDateTime>().map_err(|_| format!("kein Zeitpunkt: {at}"))?.date()),
        None => None,
    };
    Ok(Own {
        kind: medium(matches!(title.kind, shelf::Kind::Series { .. })),
        tmdb: owned.tmdb,
        progress: shelf::progress(&title),
        // gesehen oder dazugekommen, was später war
        last: watched.max(title.added.map(|at| at.date())),
        name: title.name,
        year: title.year,
        genres: title.genres,
        collection: owned.collection,
        favorite: owned.favorite,
    })
}

fn to_listing(list: FilmListing) -> Result<Listing, String> {
    let hits = list.hits.into_iter().map(|hit| {
        Ok(Hit {
            id: to_id(hit.id),
            name: hit.name,
            genres: hit.genres,
            rating: hit.rating,
            votes: hit.votes,
            released: hit.released.as_deref().map(parse_day).transpose()?,
            adult: hit.adult,
            status: hit.status,
        })
    });
    Ok(Listing { origin: list.origin.map(to_id), hits: hits.collect::<Result<_, String>>()? })
}

fn to_found(found: FilmFound) -> Result<Found, String> {
    let released: NaiveDate = parse_day(&found.released)?;
    Ok(Found {
        id: to_id(found.id),
        name: found.name,
        genres: found.genres,
        released,
        points: found.points,
        origins: found.origins.into_iter().map(to_id).collect(),
        collection: found.collection,
        age: found.age,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const TODAY: &str = "2026-12-25";

    fn id(series: bool, number: u32) -> FilmId {
        FilmId { series, number }
    }

    fn owned(number: u32, name: &str, played: bool) -> FilmOwned {
        FilmOwned {
            title: ShelfTitle {
                id: format!("f{number}"),
                series: false,
                name: name.into(),
                original: None,
                year: Some(2016),
                genres: vec!["Drama".into()],
                minutes: Some(100),
                rating: None,
                added: Some("2024-01-01T10:00:00".into()),
                played,
                episodes: 0,
                unseen: 0,
                resumed: false,
            },
            tmdb: Some(number),
            collection: None,
            favorite: false,
            watched: None,
        }
    }

    fn hit(film: FilmId, name: &str) -> FilmHit {
        FilmHit {
            id: film,
            name: name.into(),
            genres: vec![18],
            rating: 7.9,
            votes: 900,
            released: Some("2021-09-15".into()),
            adult: false,
            status: None,
        }
    }

    fn taste(own: Vec<FilmOwned>, judged: Vec<FilmJudged>, wished: Vec<FilmWished>, never: Vec<u32>) -> FilmTaste {
        FilmTaste::new(own, judged, wished, never).unwrap()
    }

    fn found(number: u32, points: i64, origins: Vec<FilmId>) -> FilmFound {
        FilmFound {
            id: id(false, number),
            name: format!("Film {number}"),
            genres: vec![35],
            released: "2021-09-15".into(),
            points,
            origins,
            collection: None,
            age: Some(12),
        }
    }

    fn any() -> FilmAsk {
        FilmAsk { mood: TvMood::Any, what: ShelfWhat::Any, max_age: None }
    }

    fn numbers(taste: &FilmTaste, found: Vec<FilmFound>, ask: FilmAsk) -> Vec<u32> {
        taste.choose(found, ask, TODAY.into()).unwrap().into_iter().map(|pick| pick.id.number).collect()
    }

    #[test]
    fn vom_regal_bis_zur_begruendung() {
        let mine = taste(vec![owned(1, "Arrival", true), owned(2, "Dark", false)], vec![], vec![], vec![]);
        assert_eq!(mine.origins(TODAY.into()).unwrap(), [id(false, 1), id(false, 2)]);
        let list = |origin, hits| FilmListing { origin, hits };
        let lists = vec![
            list(Some(id(false, 1)), vec![hit(id(false, 11), "Dune"), hit(id(false, 1), "Arrival")]),
            list(None, vec![hit(id(true, 11), "Severance"), FilmHit { status: Some(5), ..hit(id(false, 12), "Da") }]),
        ];
        let short = mine.shortlist(lists, 18, TODAY.into()).unwrap();
        let ids: Vec<_> = short.iter().map(|f| f.id).collect();
        assert_eq!(ids, [id(false, 11), id(true, 11)]);
        assert_eq!((short[0].origins.as_slice(), short[0].released.as_str()), ([id(false, 1)].as_slice(), "2021-09-15"));
        let picks = mine.choose(short, any(), TODAY.into()).unwrap();
        assert_eq!((&picks[0].reason, picks[0].name.as_deref()), (&FilmReason::Seen, Some("Arrival")));
        assert_eq!((&picks[1].reason, picks[1].name.as_deref()), (&FilmReason::Popular, None));
    }

    #[test]
    fn urteile_wuensche_und_genres_kommen_an() {
        let list = || vec![found(11, 50, vec![]), found(12, 40, vec![]), found(13, 30, vec![])];
        let all = taste(vec![], vec![], vec![], vec![]);
        assert_eq!(numbers(&all, list(), any()), [11, 12, 13]);
        let judged = |verdict| FilmJudged { id: Some(id(false, 11)), verdict, genres: vec![35] };
        for (verdict, want) in [
            (FilmVerdict::NotForMe, vec![12, 13]),
            (FilmVerdict::RatherNot, vec![12, 13]),
            (FilmVerdict::SoSo, vec![11, 12, 13]),
            (FilmVerdict::Good, vec![11, 12, 13]),
        ] {
            assert_eq!(numbers(&taste(vec![], vec![judged(verdict)], vec![], vec![]), list(), any()), want);
        }
        let wished = vec![FilmWished { id: Some(id(false, 12)), name: "Film 12".into() }];
        assert_eq!(numbers(&taste(vec![], vec![], wished, vec![]), list(), any()), [11, 13]);
        assert!(numbers(&taste(vec![], vec![], vec![], vec![35]), list(), any()).is_empty());
        assert_eq!(numbers(&all, list(), FilmAsk { mood: TvMood::Funny, ..any() }), [11, 12, 13]);
        assert!(numbers(&all, list(), FilmAsk { mood: TvMood::Tense, ..any() }).is_empty());
        assert!(numbers(&all, list(), FilmAsk { what: ShelfWhat::Series, ..any() }).is_empty());
        assert!(numbers(&all, list(), FilmAsk { max_age: Some(6), ..any() }).is_empty());
    }

    #[test]
    fn favorit_und_reihe() {
        let mut arrival = owned(1, "Arrival", true);
        (arrival.favorite, arrival.collection) = (true, Some(77));
        let mine = taste(vec![arrival], vec![], vec![], vec![]);
        let why = |found| {
            let pick = mine.choose(vec![found], any(), TODAY.into()).unwrap().remove(0);
            (pick.reason, pick.name.unwrap())
        };
        assert_eq!(why(found(11, 50, vec![id(false, 1)])), (FilmReason::Liked, "Arrival".into()));
        let part = FilmFound { collection: Some(77), ..found(11, 50, vec![]) };
        assert_eq!(why(part), (FilmReason::Collection, "Arrival".into()));
    }

    #[test]
    fn zuletzt_zaehlt_gesehen_oder_dazugekommen() {
        let last = |watched: Option<&str>| {
            to_own(FilmOwned { watched: watched.map(Into::into), ..owned(1, "Arrival", true) }).unwrap().last
        };
        assert_eq!(last(None), Some(parse_day("2024-01-01").unwrap()));
        assert_eq!(last(Some("2026-11-30T21:00:00.5")), Some(parse_day("2026-11-30").unwrap()));
        assert_eq!(last(Some("2020-11-30T21:00:00")), Some(parse_day("2024-01-01").unwrap()));
    }

    #[test]
    fn platz_nach_laufzeit() {
        let samples = || {
            [58, 65, 70, 72, 140].map(|mb| FilmSample { bytes: mb * 100 * 1_000_000, minutes: 100 }).into_iter().collect()
        };
        let space = film_space(samples(), 116, Some(38_000_000_000)).unwrap();
        assert_eq!((space.gb, space.left_gb), (8, Some(30)));
        assert_eq!(film_space(samples(), 400, None).unwrap().gb, 28);
        assert!(film_space(Vec::new(), 116, None).is_none());
    }

    #[test]
    fn genres_mit_nummer() {
        let ids = film_genre_ids(["Komödie", "drama", "Selbst erfunden"].map(String::from).to_vec());
        assert_eq!(ids, [35, 18]);
        let named = |number| film_genres().into_iter().find(|genre| genre.number == number).map(|genre| genre.name);
        assert_eq!([27, 10752, 10768].map(named).map(|name| name.is_some()), [true; 3]);
        assert_eq!(named(53).as_deref(), Some("Thriller"));
    }
}
