use std::cmp::{Ordering, Reverse};
use std::collections::BTreeMap;

use chrono::{NaiveDate, NaiveDateTime};

const FRESH_DAYS: i64 = 30;
const OLDER_THAN: u16 = 1980;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Movie { played: bool },
    Series { episodes: u32, unseen: u32 },
}

#[derive(Debug, Clone, PartialEq)]
pub struct Title {
    pub id: String,
    pub kind: Kind,
    pub name: String,
    pub original: Option<String>,
    pub year: Option<u16>,
    pub genres: Vec<String>,
    pub minutes: Option<u16>,
    pub rating: Option<f32>,
    pub added: Option<NaiveDateTime>,
    pub resumed: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Progress {
    Unseen,
    Started,
    Seen,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Show {
    All,
    Unseen,
    Started,
    Seen,
    Fresh,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum What {
    Any,
    Movies,
    Series,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Era {
    Decade(u16),
    Older,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Order {
    Added,
    Name,
    Newest,
    Rating,
    Shortest,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ask {
    pub search: String,
    pub show: Show,
    pub what: What,
    pub genres: Vec<String>,
    pub max_minutes: Option<u16>,
    pub era: Option<Era>,
    pub order: Order,
}

pub fn progress(title: &Title) -> Progress {
    match title.kind {
        Kind::Movie { played: true } => Progress::Seen,
        Kind::Series { episodes: 0, .. } => Progress::Unseen,
        Kind::Series { unseen: 0, .. } => Progress::Seen,
        Kind::Series { episodes, unseen } if unseen < episodes => Progress::Started,
        _ if title.resumed => Progress::Started,
        _ => Progress::Unseen,
    }
}

pub(crate) fn folded(text: &str) -> String {
    let mut plain = String::with_capacity(text.len());
    for c in text.chars().flat_map(char::to_lowercase) {
        match c {
            'ä' | 'æ' => plain.push_str("ae"),
            'ö' | 'œ' => plain.push_str("oe"),
            'ü' => plain.push_str("ue"),
            'ß' => plain.push_str("ss"),
            '\u{308}' if plain.ends_with(['a', 'o', 'u']) => plain.push('e'),
            '\u{300}'..='\u{36f}' => {}
            'á' | 'à' | 'â' | 'ã' | 'å' | 'ā' | 'ă' | 'ą' => plain.push('a'),
            'ç' | 'ć' | 'ĉ' | 'ċ' | 'č' => plain.push('c'),
            'ď' | 'đ' | 'ð' => plain.push('d'),
            'é' | 'è' | 'ê' | 'ë' | 'ē' | 'ĕ' | 'ė' | 'ę' | 'ě' => plain.push('e'),
            'ĝ' | 'ğ' | 'ġ' | 'ģ' => plain.push('g'),
            'ĥ' | 'ħ' => plain.push('h'),
            'í' | 'ì' | 'î' | 'ï' | 'ĩ' | 'ī' | 'ĭ' | 'į' | 'ı' => plain.push('i'),
            'ĵ' => plain.push('j'),
            'ķ' => plain.push('k'),
            'ĺ' | 'ļ' | 'ľ' | 'ŀ' | 'ł' => plain.push('l'),
            'ñ' | 'ń' | 'ņ' | 'ň' => plain.push('n'),
            'ó' | 'ò' | 'ô' | 'õ' | 'ø' | 'ō' | 'ŏ' | 'ő' => plain.push('o'),
            'ŕ' | 'ŗ' | 'ř' => plain.push('r'),
            'ś' | 'ŝ' | 'ş' | 'š' | 'ș' => plain.push('s'),
            'ţ' | 'ť' | 'ŧ' | 'ț' => plain.push('t'),
            'ú' | 'ù' | 'û' | 'ũ' | 'ū' | 'ŭ' | 'ů' | 'ű' | 'ų' => plain.push('u'),
            'ŵ' => plain.push('w'),
            'ý' | 'ÿ' | 'ŷ' => plain.push('y'),
            'ź' | 'ż' | 'ž' => plain.push('z'),
            _ => plain.push(c),
        }
    }
    plain
}

pub(crate) fn words(plain: &str) -> impl Iterator<Item = &str> {
    plain.split(|c: char| !c.is_alphanumeric()).filter(|word| !word.is_empty())
}

#[derive(PartialEq, Eq, PartialOrd, Ord)]
enum Rank<'name> {
    Number(u64),
    Word(&'name str),
}

fn ranks(plain: &str) -> impl Iterator<Item = Rank<'_>> {
    words(plain).map(|word| word.parse().map_or(Rank::Word(word), Rank::Number))
}

fn starts(plain: &str, typed: &str) -> bool {
    let mut letters = plain.chars().filter(|c| c.is_alphanumeric());
    typed.chars().all(|c| letters.next() == Some(c))
}

fn has_word(plain: &str, typed: &str) -> bool {
    plain.split_whitespace().any(|chunk| {
        let mut inside = false;
        chunk.char_indices().any(|(at, c)| {
            let first = c.is_alphanumeric() && !inside;
            inside = c.is_alphanumeric();
            first && starts(&chunk[at..], typed)
        })
    })
}

fn fits(title: &Title, ask: &Ask, genres: &[String], today: NaiveDate) -> bool {
    let shown = match ask.show {
        Show::All => true,
        Show::Unseen => progress(title) == Progress::Unseen,
        Show::Started => progress(title) == Progress::Started,
        Show::Seen => progress(title) == Progress::Seen,
        Show::Fresh => title.added.is_some_and(|at| (-1..=FRESH_DAYS).contains(&(today - at.date()).num_days())),
    };
    let wanted = match ask.what {
        What::Any => true,
        What::Movies => matches!(title.kind, Kind::Movie { .. }),
        What::Series => matches!(title.kind, Kind::Series { .. }),
    };
    let from_era = |era| {
        title.year.is_some_and(|year| match era {
            Era::Decade(first) => year / 10 * 10 == first,
            Era::Older => year < OLDER_THAN,
        })
    };
    shown
        && wanted
        && ask.max_minutes.is_none_or(|max| title.minutes.is_some_and(|min| min <= max))
        && ask.era.is_none_or(from_era)
        && (genres.is_empty() || title.genres.iter().any(|own| genres.contains(&folded(own))))
}

fn by_order(a: &Title, b: &Title, order: Order) -> Ordering {
    let rating = |title: &Title| title.rating.unwrap_or(f32::NEG_INFINITY);
    let minutes = |title: &Title| title.minutes.unwrap_or(u16::MAX);
    match order {
        Order::Added => b.added.cmp(&a.added),
        Order::Name => Ordering::Equal,
        Order::Newest => b.year.cmp(&a.year),
        Order::Rating => rating(b).total_cmp(&rating(a)),
        Order::Shortest => minutes(a).cmp(&minutes(b)),
    }
}

pub fn shelf(titles: &[Title], ask: &Ask, today: NaiveDate) -> Vec<String> {
    let search = folded(&ask.search).replace(['\'', '’', '‘', '´', '`'], "");
    let typed: Vec<&str> = words(&search).collect();
    if typed.is_empty() && !ask.search.trim().is_empty() {
        return Vec::new();
    }
    let genres: Vec<String> = ask.genres.iter().map(|genre| folded(genre)).collect();
    let mut found: Vec<(bool, String, &Title)> = titles
        .iter()
        .filter(|title| fits(title, ask, &genres, today))
        .filter_map(|title| {
            let name = folded(&title.name);
            let original = title.original.as_deref().filter(|_| !typed.is_empty()).map(folded).unwrap_or_default();
            let hit = typed.iter().all(|word| has_word(&name, word) || has_word(&original, word));
            let further_in = typed.first().is_some_and(|word| !starts(&name, word));
            hit.then_some((further_in, name, title))
        })
        .collect();
    found.sort_unstable_by(|(a_in, a_name, a), (b_in, b_name, b)| {
        a_in.cmp(b_in)
            .then_with(|| by_order(a, b, ask.order))
            .then_with(|| ranks(a_name).cmp(ranks(b_name)))
            .then_with(|| a.id.cmp(&b.id))
    });
    found.into_iter().map(|(.., title)| title.id.clone()).collect()
}

pub fn genres(titles: &[Title]) -> Vec<String> {
    let mut counts: BTreeMap<String, (usize, &str)> = BTreeMap::new();
    for genre in titles.iter().flat_map(|title| &title.genres) {
        let (count, name) = counts.entry(folded(genre)).or_insert((0, genre));
        *count += 1;
        *name = genre.as_str().min(*name);
    }
    let mut ranked: Vec<(usize, &str)> = counts.into_values().collect();
    ranked.sort_by_key(|(count, _)| Reverse(*count));
    ranked.into_iter().map(|(_, name)| name.into()).collect()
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

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Args {
        titles: Vec<Row>,
        #[serde(default)]
        ask: AskRow,
        #[serde(default)]
        today: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Row {
        id: String,
        #[serde(default)]
        name: String,
        original: Option<String>,
        year: Option<u16>,
        #[serde(default)]
        genres: Vec<String>,
        minutes: Option<u16>,
        rating: Option<f32>,
        added: Option<String>,
        #[serde(default)]
        played: bool,
        #[serde(default)]
        resumed: bool,
        /// Folgen, davon ungesehen
        series: Option<(u32, u32)>,
    }

    #[derive(Deserialize, Default)]
    #[serde(deny_unknown_fields, default)]
    struct AskRow {
        search: String,
        show: Option<String>,
        what: Option<String>,
        genres: Vec<String>,
        max_minutes: Option<u16>,
        era: Option<String>,
        order: Option<String>,
    }

    fn title(row: Row) -> Title {
        let kind = match row.series {
            Some((episodes, unseen)) => Kind::Series { episodes, unseen },
            None => Kind::Movie { played: row.played },
        };
        Title {
            id: row.id,
            kind,
            name: row.name,
            original: row.original,
            year: row.year,
            genres: row.genres,
            minutes: row.minutes,
            rating: row.rating,
            added: row.added.map(|at| at.parse().unwrap()),
            resumed: row.resumed,
        }
    }

    fn ask(row: AskRow) -> Ask {
        Ask {
            search: row.search,
            show: match row.show.as_deref() {
                None => Show::All,
                Some("unseen") => Show::Unseen,
                Some("started") => Show::Started,
                Some("seen") => Show::Seen,
                Some("fresh") => Show::Fresh,
                Some(other) => panic!("kein Stand: {other}"),
            },
            what: match row.what.as_deref() {
                None => What::Any,
                Some("movies") => What::Movies,
                Some("series") => What::Series,
                Some(other) => panic!("keine Art: {other}"),
            },
            genres: row.genres,
            max_minutes: row.max_minutes,
            era: row.era.map(|era| if era == "older" { Era::Older } else { Era::Decade(era.parse().unwrap()) }),
            order: match row.order.as_deref() {
                None => Order::Added,
                Some("name") => Order::Name,
                Some("newest") => Order::Newest,
                Some("rating") => Order::Rating,
                Some("shortest") => Order::Shortest,
                Some(other) => panic!("keine Reihenfolge: {other}"),
            },
        }
    }

    fn run(call: &str, args: Args) -> Value {
        let titles: Vec<Title> = args.titles.into_iter().map(title).collect();
        match call {
            "shelf" => json!(shelf(&titles, &ask(args.ask), day(args.today.as_deref().unwrap_or("2026-12-25")))),
            "genres" => json!(genres(&titles)),
            "progress" => titles
                .iter()
                .map(|t| match progress(t) {
                    Progress::Unseen => "unseen",
                    Progress::Started => "started",
                    Progress::Seen => "seen",
                })
                .collect(),
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/shelf");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 52);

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

    fn many(count: usize) -> Vec<Title> {
        const NAMES: [&str; 7] = ["Fluss", "Über", "Nacht", "Straße", "Ring", "Kassel", "Zug-Reise"];
        const GENRES: [&str; 5] = ["Komödie", "Drama", "Krimi", "Science Fiction", "Familie"];
        let start = day("2020-01-01").and_hms_opt(20, 15, 0).unwrap();
        (0..count)
            .map(|n| Title {
                id: format!("{:032x}", n * 7919 % count),
                kind: match n % 5 {
                    0 => Kind::Series { episodes: 10, unseen: (n / 5 % 11) as u32 },
                    _ => Kind::Movie { played: n % 3 == 0 },
                },
                name: format!("Der {} und die {} {}", NAMES[n % 7], NAMES[n / 7 % 7], n % 400),
                original: Some(format!("The {} of {}", NAMES[n / 3 % 7], n % 90)),
                year: (n % 50 != 0).then_some(1960 + (n % 67) as u16),
                genres: vec![GENRES[n % 5].into(), GENRES[n / 5 % 5].into()],
                minutes: (n % 40 != 0).then_some(20 + (n % 160) as u16),
                rating: (n % 30 != 0).then_some((n % 100) as f32 / 10.0),
                added: Some(start + TimeDelta::hours((n * 31 % 60_000) as i64)),
                resumed: n % 17 == 0,
            })
            .collect()
    }

    #[test]
    fn fuenftausend_titel_sind_schnell() {
        let titles = many(5000);
        let asks = [
            json!({}),
            json!({ "order": "name" }),
            json!({ "search": "stra ri", "order": "rating" }),
            json!({ "search": "d", "genres": ["Komödie", "Drama"], "order": "name" }),
            json!({ "show": "unseen", "max_minutes": 90, "era": "2010", "order": "shortest" }),
        ];
        for row in asks {
            let ask = ask(serde_json::from_value(row).unwrap());
            let start = Instant::now();
            let ids = shelf(&titles, &ask, day("2026-12-25"));
            let took = start.elapsed();
            assert!(!ids.is_empty(), "{ask:?}");
            assert!(took < Duration::from_millis(500), "{took:?} für {ask:?}");
        }
        let start = Instant::now();
        assert_eq!(genres(&titles).len(), 5);
        assert!(start.elapsed() < Duration::from_millis(500), "{:?}", start.elapsed());
    }

    #[test]
    fn jeder_titel_steht_genau_einmal_da() {
        let mut titles = many(700);
        let today = day("2026-12-25");
        for order in ["name", "newest", "rating", "shortest"] {
            let ids = |titles: &[Title], show: Option<&str>| {
                let row = AskRow { show: show.map(Into::into), order: Some(order.into()), ..AskRow::default() };
                shelf(titles, &ask(row), today)
            };
            let all = ids(&titles, None);
            let mut split: Vec<String> =
                ["unseen", "started", "seen"].iter().flat_map(|show| ids(&titles, Some(show))).collect();
            titles.reverse();
            assert_eq!(ids(&titles, None), all, "{order}");
            split.sort();
            let mut sorted = all;
            sorted.sort();
            assert_eq!(split, sorted);
            sorted.dedup();
            assert_eq!(sorted.len(), 700);
        }
    }
}
