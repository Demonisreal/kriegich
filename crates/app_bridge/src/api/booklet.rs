use domain::booklet;

use crate::api::tasks::parse_day;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum BookPart {
    Photos,
    Cooked,
    Out,
    Done,
    Outside,
    Watched,
    Learned,
}

/// `id` ist die ID von Foto, Topf, Ideen-Eintrag, Aufgabe, Weg, `Watched` oder Häppchen.
pub struct BookFind {
    pub part: BookPart,
    pub day: String,
    pub id: String,
    pub title: String,
}

pub struct BookEntry {
    pub id: String,
    pub title: String,
}

pub struct BookPage {
    pub part: BookPart,
    pub entries: Vec<BookEntry>,
}

const PARTS: [(BookPart, booklet::Part); 7] = [
    (BookPart::Photos, booklet::Part::Photos),
    (BookPart::Cooked, booklet::Part::Cooked),
    (BookPart::Out, booklet::Part::Out),
    (BookPart::Done, booklet::Part::Done),
    (BookPart::Outside, booklet::Part::Outside),
    (BookPart::Watched, booklet::Part::Watched),
    (BookPart::Learned, booklet::Part::Learned),
];

fn pages(finds: Vec<BookFind>, skipped: Vec<String>, month: &str) -> Result<Vec<booklet::Page>, String> {
    let finds = finds
        .into_iter()
        .map(|f| {
            let part = PARTS.iter().find(|(own, _)| *own == f.part).expect("jeder Teil steht in PARTS").1;
            Ok(booklet::Find { part, day: parse_day(&f.day)?, id: f.id, title: f.title })
        })
        .collect::<Result<Vec<_>, String>>()?;
    Ok(booklet::booklet(&finds, &skipped, parse_day(month)?))
}

/// `month` ist irgendein Tag darin, `skipped` sind Schlüssel `<teil>:<id>`.
#[flutter_rust_bridge::frb(sync)]
pub fn booklet(finds: Vec<BookFind>, skipped: Vec<String>, month: String) -> Result<Vec<BookPage>, String> {
    let to_page = |page: booklet::Page| BookPage {
        part: PARTS.iter().find(|(_, own)| *own == page.part).expect("jeder Teil steht in PARTS").0,
        entries: page.entries.into_iter().map(|e| BookEntry { id: e.id, title: e.title }).collect(),
    };
    Ok(pages(finds, skipped, &month)?.into_iter().map(to_page).collect())
}

/// Erster Tag des Vormonats, solange sein Heft bereitliegt; `finds` und `skipped` gehören zu diesem Vormonat.
#[flutter_rust_bridge::frb(sync)]
pub fn booklet_due(
    today: String,
    finds: Vec<BookFind>,
    skipped: Vec<String>,
    previous: String,
) -> Result<Option<String>, String> {
    Ok(booklet::due(parse_day(&today)?, &pages(finds, skipped, &previous)?).map(|month| month.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pot(id: &str, day: &str) -> BookFind {
        BookFind { part: BookPart::Cooked, day: day.into(), id: id.into(), title: "Linsensuppe".into() }
    }

    #[test]
    fn heft_mit_tagen_als_text() {
        let pots = || vec![pot("p1", "2026-11-03"), pot("p2", "2026-11-20"), pot("p3", "2026-12-01")];
        let pages = booklet(pots(), vec![], "2026-11-01".into()).unwrap();
        assert_eq!(pages.len(), 1);
        assert_eq!((pages[0].part, pages[0].entries.len(), pages[0].entries[0].id.as_str()), (BookPart::Cooked, 1, "p1"));
        let none = booklet(pots(), vec!["cooked:p2".into()], "2026-11-01".into()).unwrap();
        assert!(none.is_empty());
    }

    #[test]
    fn faellig_nur_mit_inhalt_und_in_der_ersten_woche() {
        let due = |today: &str, finds| booklet_due(today.into(), finds, vec![], "2026-11-01".into()).unwrap();
        assert_eq!(due("2026-12-07", vec![pot("p1", "2026-11-03")]).as_deref(), Some("2026-11-01"));
        assert_eq!(due("2026-12-08", vec![pot("p1", "2026-11-03")]), None);
        assert_eq!(due("2026-12-01", vec![]), None);
    }
}
