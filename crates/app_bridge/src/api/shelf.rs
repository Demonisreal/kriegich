use domain::shelf::{self, Era, Kind, Order, Progress, Show, What};

use crate::api::tasks::parse_day;

/// `played` zählt nur bei Filmen, `episodes` und `unseen` nur bei Serien.
#[derive(Clone)]
pub struct ShelfTitle {
    pub id: String,
    pub series: bool,
    pub name: String,
    pub original: Option<String>,
    pub year: Option<u16>,
    pub genres: Vec<String>,
    /// Bei Serien die Länge einer Folge.
    pub minutes: Option<u16>,
    pub rating: Option<f32>,
    /// Ortszeit ohne Zone.
    pub added: Option<String>,
    pub played: bool,
    pub episodes: u32,
    pub unseen: u32,
    pub resumed: bool,
}

#[derive(Debug, PartialEq)]
pub enum ShelfProgress {
    Unseen,
    Started,
    Seen,
}

pub enum ShelfStand {
    All,
    Unseen,
    Started,
    Seen,
    Fresh,
}

pub enum ShelfWhat {
    Any,
    Movies,
    Series,
}

pub enum ShelfEra {
    Twenties,
    Tens,
    Noughties,
    Nineties,
    Eighties,
    Older,
}

pub enum ShelfOrder {
    Added,
    Name,
    Newest,
    Rating,
    Shortest,
}

pub struct ShelfAsk {
    pub search: String,
    pub stand: ShelfStand,
    pub what: ShelfWhat,
    pub genres: Vec<String>,
    pub max_minutes: Option<u16>,
    pub era: Option<ShelfEra>,
    pub order: ShelfOrder,
}

/// Bleibt in Rust liegen, damit nicht bei jedem Buchstaben tausende Titel über die Brücke gehen.
#[flutter_rust_bridge::frb(opaque)]
pub struct FilmShelf {
    titles: Vec<shelf::Title>,
}

impl FilmShelf {
    #[flutter_rust_bridge::frb(sync)]
    pub fn new(titles: Vec<ShelfTitle>) -> Result<FilmShelf, String> {
        Ok(FilmShelf { titles: titles.into_iter().map(to_title).collect::<Result<_, _>>()? })
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn ids(&self, ask: ShelfAsk, today: String) -> Result<Vec<String>, String> {
        Ok(shelf::shelf(&self.titles, &to_ask(ask), parse_day(&today)?))
    }

    /// Das häufigste zuerst.
    #[flutter_rust_bridge::frb(sync)]
    pub fn genres(&self) -> Vec<String> {
        shelf::genres(&self.titles)
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn shelf_progress(title: ShelfTitle) -> Result<ShelfProgress, String> {
    Ok(match shelf::progress(&to_title(title)?) {
        Progress::Unseen => ShelfProgress::Unseen,
        Progress::Started => ShelfProgress::Started,
        Progress::Seen => ShelfProgress::Seen,
    })
}

pub(crate) fn to_title(title: ShelfTitle) -> Result<shelf::Title, String> {
    let at = |added: String| added.parse().map_err(|_| format!("kein Zeitpunkt: {added}"));
    Ok(shelf::Title {
        id: title.id,
        kind: match title.series {
            true => Kind::Series { episodes: title.episodes, unseen: title.unseen },
            false => Kind::Movie { played: title.played },
        },
        name: title.name,
        original: title.original,
        year: title.year,
        genres: title.genres,
        minutes: title.minutes,
        rating: title.rating,
        added: title.added.map(at).transpose()?,
        resumed: title.resumed,
    })
}

pub(crate) fn to_what(what: ShelfWhat) -> What {
    match what {
        ShelfWhat::Any => What::Any,
        ShelfWhat::Movies => What::Movies,
        ShelfWhat::Series => What::Series,
    }
}

fn to_ask(ask: ShelfAsk) -> shelf::Ask {
    shelf::Ask {
        search: ask.search,
        show: match ask.stand {
            ShelfStand::All => Show::All,
            ShelfStand::Unseen => Show::Unseen,
            ShelfStand::Started => Show::Started,
            ShelfStand::Seen => Show::Seen,
            ShelfStand::Fresh => Show::Fresh,
        },
        what: to_what(ask.what),
        genres: ask.genres,
        max_minutes: ask.max_minutes,
        era: ask.era.map(|era| match era {
            ShelfEra::Twenties => Era::Decade(2020),
            ShelfEra::Tens => Era::Decade(2010),
            ShelfEra::Noughties => Era::Decade(2000),
            ShelfEra::Nineties => Era::Decade(1990),
            ShelfEra::Eighties => Era::Decade(1980),
            ShelfEra::Older => Era::Older,
        }),
        order: match ask.order {
            ShelfOrder::Added => Order::Added,
            ShelfOrder::Name => Order::Name,
            ShelfOrder::Newest => Order::Newest,
            ShelfOrder::Rating => Order::Rating,
            ShelfOrder::Shortest => Order::Shortest,
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn film(id: &str, year: u16, minutes: u16, rating: f32, added: &str) -> ShelfTitle {
        ShelfTitle {
            id: id.into(),
            series: false,
            name: format!("Film {id}"),
            original: None,
            year: Some(year),
            genres: vec!["Drama".into()],
            minutes: Some(minutes),
            rating: Some(rating),
            added: Some(added.into()),
            played: false,
            episodes: 0,
            unseen: 0,
            resumed: false,
        }
    }

    // a bis f, je Jahrzehnt einer, g ist die Serie
    fn titles() -> Vec<ShelfTitle> {
        vec![
            ShelfTitle { played: true, ..film("a", 2024, 90, 5.0, "2026-12-20T20:15:00") },
            ShelfTitle { resumed: true, ..film("b", 2011, 91, 9.0, "2026-01-02T00:00:00.123456") },
            film("c", 2005, 120, 7.0, "2026-01-03T00:00:00"),
            film("d", 1999, 121, 6.0, "2026-01-04T00:00:00"),
            film("e", 1980, 45, 4.0, "2026-01-05T00:00:00"),
            film("f", 1979, 200, 3.0, "2026-01-06T00:00:00"),
            ShelfTitle {
                series: true,
                genres: vec!["Krimi".into(), "Drama".into()],
                episodes: 10,
                unseen: 4,
                ..film("g", 2021, 50, 8.0, "2026-01-07T00:00:00")
            },
        ]
    }

    fn all() -> ShelfAsk {
        ShelfAsk {
            search: String::new(),
            stand: ShelfStand::All,
            what: ShelfWhat::Any,
            genres: Vec::new(),
            max_minutes: None,
            era: None,
            order: ShelfOrder::Name,
        }
    }

    fn ids(ask: ShelfAsk) -> String {
        FilmShelf::new(titles()).unwrap().ids(ask, "2026-12-25".into()).unwrap().concat()
    }

    #[test]
    fn jede_auswahl_kommt_richtig_an() {
        assert_eq!(ids(all()), "abcdefg");
        for (stand, want) in [
            (ShelfStand::Unseen, "cdef"),
            (ShelfStand::Started, "bg"),
            (ShelfStand::Seen, "a"),
            (ShelfStand::Fresh, "a"),
        ] {
            assert_eq!(ids(ShelfAsk { stand, ..all() }), want);
        }
        assert_eq!(ids(ShelfAsk { what: ShelfWhat::Movies, ..all() }), "abcdef");
        assert_eq!(ids(ShelfAsk { what: ShelfWhat::Series, ..all() }), "g");
        assert_eq!(ids(ShelfAsk { genres: vec!["Krimi".into()], ..all() }), "g");
        assert_eq!(ids(ShelfAsk { max_minutes: Some(90), ..all() }), "aeg");
        assert_eq!(ids(ShelfAsk { search: "film c".into(), ..all() }), "c");
        for (era, want) in [
            (ShelfEra::Twenties, "ag"),
            (ShelfEra::Tens, "b"),
            (ShelfEra::Noughties, "c"),
            (ShelfEra::Nineties, "d"),
            (ShelfEra::Eighties, "e"),
            (ShelfEra::Older, "f"),
        ] {
            assert_eq!(ids(ShelfAsk { era: Some(era), ..all() }), want);
        }
        for (order, want) in [
            (ShelfOrder::Added, "agfedcb"),
            (ShelfOrder::Newest, "agbcdef"),
            (ShelfOrder::Rating, "bgcdaef"),
            (ShelfOrder::Shortest, "egabcdf"),
        ] {
            assert_eq!(ids(ShelfAsk { order, ..all() }), want);
        }
    }

    #[test]
    fn stand_und_genres() {
        let stand = |at: usize| shelf_progress(titles().swap_remove(at)).unwrap();
        assert_eq!(
            [stand(0), stand(1), stand(2), stand(6)],
            [ShelfProgress::Seen, ShelfProgress::Started, ShelfProgress::Unseen, ShelfProgress::Started]
        );
        assert_eq!(FilmShelf::new(titles()).unwrap().genres(), ["Drama", "Krimi"]);
        assert!(FilmShelf::new(vec![film("a", 2024, 90, 5.0, "gestern")]).is_err());
    }
}
