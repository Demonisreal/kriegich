use std::collections::HashMap;
use std::error::Error;
use std::fs::File;
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::path::Path;

use flate2::read::MultiGzDecoder;

#[derive(Debug, Clone, PartialEq)]
pub struct Article {
    pub id: u64,
    pub bytes: u32,
    pub picture: bool,
    pub title: String,
}

pub fn shrink(pages: &Path, props: &Path, target: &Path) -> Result<usize, Box<dyn Error>> {
    let mut linked: HashMap<u32, (u64, bool)> = HashMap::new();
    rows(props, ["pp_page", "pp_propname", "pp_value"], |[page, prop, id]| {
        let Some(page) = number(page) else { return Ok(()) };
        match prop {
            b"wikibase_item" => linked.entry(page as u32).or_default().0 = id.strip_prefix(b"Q").and_then(number).unwrap_or(0),
            b"page_image" | b"page_image_free" => linked.entry(page as u32).or_default().1 = true,
            _ => {}
        }
        Ok(())
    })?;

    let part = target.with_extension("teil");
    let mut file = BufWriter::new(File::create(&part)?);
    let mut count = 0;
    rows(pages, ["page_id", "page_namespace", "page_title", "page_len"], |[page, space, title, bytes]| {
        let known = number(page).and_then(|page| linked.get(&(page as u32)));
        if space == b"0"
            && let (Some(&(id @ 1.., picture)), Some(bytes)) = (known, number(bytes))
        {
            let title = String::from_utf8_lossy(title).replace('_', " ");
            writeln!(file, "{id}\t{bytes}\t{}\t{title}", u8::from(picture))?;
            count += 1;
        }
        Ok(())
    })?;
    file.into_inner()?.sync_all()?;
    std::fs::rename(part, target)?;
    if count == 0 { Err("In den Listen steht kein Artikel.".into()) } else { Ok(count) }
}

pub fn articles(source: &Path, mut seen: impl FnMut(Article)) -> Result<(), Box<dyn Error>> {
    for row in BufReader::new(File::open(source)?).lines() {
        let row = row?;
        let [id, bytes, picture, title] = row.splitn(4, '\t').collect::<Vec<_>>()[..] else {
            return Err(format!("Keine Artikelzeile: {row}").into());
        };
        seen(Article { id: id.parse()?, bytes: bytes.parse()?, picture: picture == "1", title: title.into() });
    }
    Ok(())
}

fn number(digits: &[u8]) -> Option<u64> {
    std::str::from_utf8(digits).ok()?.parse().ok()
}

fn rows<const N: usize>(
    source: &Path,
    wanted: [&str; N],
    mut seen: impl FnMut([&[u8]; N]) -> std::io::Result<()>,
) -> Result<(), Box<dyn Error>> {
    let mut dump = BufReader::with_capacity(1 << 20, MultiGzDecoder::new(File::open(source)?));
    let (mut names, mut places) = (Vec::new(), None);
    let mut line = Vec::new();
    let mut fields: Vec<Vec<u8>> = Vec::new();
    while { line.clear(); dump.read_until(b'\n', &mut line)? > 0 } {
        if let Some(name) = line.strip_prefix(b"  `") {
            names.push(String::from_utf8_lossy(name.split(|&b| b == b'`').next().unwrap_or_default()).into_owned());
        }
        if !line.starts_with(b"INSERT INTO") && !line.starts_with(b"(") {
            continue;
        }
        let places: &[usize; N] = match &places {
            Some(places) => places,
            None => {
                let found: Option<Vec<usize>> = wanted.iter().map(|w| names.iter().position(|n| n == w)).collect();
                places.insert(found.ok_or("Der Liste fehlt eine Spalte.")?.try_into().expect("so viele wie gesucht"))
            }
        };
        let mut rest = &line[line.iter().position(|&b| b == b'(').unwrap_or(line.len())..];
        while let Some(inside) = rest.strip_prefix(b"(") {
            rest = entry(inside, &mut fields).ok_or("Eine Zeile der Liste ist abgeschnitten.")?;
            if fields.len() != names.len() {
                return Err("Eine Zeile der Liste hat andere Spalten.".into());
            }
            seen(places.map(|i| fields[i].as_slice()))?;
            rest = rest.strip_prefix(b",").unwrap_or(rest);
        }
    }
    Ok(())
}

fn entry<'line>(mut rest: &'line [u8], fields: &mut Vec<Vec<u8>>) -> Option<&'line [u8]> {
    fields.clear();
    loop {
        let mut field = Vec::new();
        if let Some(mut text) = rest.strip_prefix(b"'") {
            loop {
                match text {
                    [b'\\', escaped, after @ ..] => {
                        field.push(*escaped);
                        text = after;
                    }
                    [b'\'', after @ ..] => {
                        rest = after;
                        break;
                    }
                    [byte, after @ ..] => {
                        field.push(*byte);
                        text = after;
                    }
                    [] => return None,
                }
            }
        } else {
            let end = rest.iter().position(|b| matches!(b, b',' | b')'))?;
            field.extend(&rest[..end]);
            rest = &rest[end..];
        }
        fields.push(field);
        match rest {
            [b',', after @ ..] => rest = after,
            [b')', after @ ..] => return Some(after),
            _ => return None,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::{Compression, write::GzEncoder};
    use std::{env, fs, path::PathBuf};

    fn list(name: &str, text: &str) -> PathBuf {
        let path = env::temp_dir().join(format!("ziele-{}-{name}.sql.gz", std::process::id()));
        let mut file = GzEncoder::new(File::create(&path).unwrap(), Compression::fast());
        file.write_all(text.as_bytes()).unwrap();
        file.finish().unwrap();
        path
    }

    const PAGE: &str = "CREATE TABLE `page` (\n  `page_id` int(8),\n  `page_namespace` int(11),\n  `page_title` varbinary(255),\n  `page_len` int(8),\n  PRIMARY KEY (`page_id`)\n);\n";
    const PROPS: &str = "CREATE TABLE `page_props` (\n  `pp_page` int(8),\n  `pp_propname` varbinary(60),\n  `pp_value` blob,\n  `pp_sortkey` float\n);\n";

    fn shrunk(name: &str, pages: &str, props: &str) -> Result<Vec<Article>, String> {
        let (pages, props) = (list(&format!("{name}-p"), pages), list(&format!("{name}-pp"), props));
        let target = pages.with_extension("tsv");
        let outcome = shrink(&pages, &props, &target).map_err(|e| e.to_string());
        let mut found = Vec::new();
        if outcome.is_ok() {
            articles(&target, |a| found.push(a)).unwrap();
        }
        for path in [&pages, &props, &target, &target.with_extension("teil")] {
            fs::remove_file(path).ok();
        }
        outcome.map(|_| found)
    }

    #[test]
    fn artikel_mit_nummer_laenge_und_bild() {
        let pages = format!(
            "{PAGE}INSERT INTO `page` VALUES (1,0,'Karlsaue',21000),(2,1,'Karlsaue',90),(3,0,'Burg_O\\'Hara_(a),(b)',8000);\nINSERT INTO `page` VALUES (4,0,'Ohne_Nummer',5);\n"
        );
        let props = format!(
            "{PROPS}INSERT INTO `page_props` VALUES (1,'wikibase_item','Q2',NULL),(1,'page_image_free','Aue.jpg',NULL),(2,'wikibase_item','Q9',NULL),(3,'wikibase_item','Q3',NULL),(4,'page_image','X.jpg',1.5);\n"
        );
        let article = |id, bytes, picture, title: &str| Article { id, bytes, picture, title: title.into() };
        let want = vec![article(2, 21000, true, "Karlsaue"), article(3, 8000, false, "Burg O'Hara (a),(b)")];
        assert_eq!(shrunk("alt", &pages, &props).unwrap(), want);
        let lines = |text: &str| text.replace("VALUES (", "VALUES\n(").replace("),(1", "),\n(1").replace("),(2", "),\n(2");
        assert_eq!(shrunk("neu", &lines(&pages), &lines(&props)).unwrap(), want);
    }

    #[test]
    fn kaputte_listen_fallen_auf() {
        let props = format!("{PROPS}INSERT INTO `page_props` VALUES (1,'wikibase_item','Q2',NULL);\n");
        let cut = format!("{PAGE}INSERT INTO `page` VALUES (1,0,'Karls");
        assert_eq!(shrunk("kurz", &cut, &props).unwrap_err(), "Eine Zeile der Liste ist abgeschnitten.");
        assert_eq!(shrunk("leer", PAGE, &props).unwrap_err(), "In den Listen steht kein Artikel.");
        let other = "  `page_id` int,\nINSERT INTO `page` VALUES (1);\n";
        assert_eq!(shrunk("fremd", other, &props).unwrap_err(), "Der Liste fehlt eine Spalte.");
    }
}
