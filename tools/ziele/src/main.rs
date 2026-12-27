mod dump;
mod extract;
mod hours;
mod region;
mod spot;

use std::collections::{BTreeMap, HashSet};
use std::error::Error;
use std::path::Path;
use std::{env, fs};

use chrono::NaiveDate;
use extract::{METERS_PER_DEGREE, Place, distance};
use region::REGIONS;

const USAGE: &str = "ziele artikel <page.sql.gz> <page_props.sql.gz> <artikel.tsv>
ziele land <land> <datei.osm.pbf> <artikel.tsv> <ordner>
ziele datei <ordner> <ziele.txt>";

const LICENCE: &str = "© OpenStreetMap-Mitwirkende, ODbL 1.0, https://opendatacommons.org/licenses/odbl/";
const LEFT_OUT: &str = include_str!("../weglassen.txt");
const ABROAD: f64 = 50_000.0;
const SAME: f64 = 150.0;

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<String> = env::args().skip(1).collect();
    match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        ["artikel", pages, props, target] => {
            let count = dump::shrink(Path::new(pages), Path::new(props), Path::new(target))?;
            println!("{count} Artikel");
        }
        ["land", name, source, list, folder] => {
            let region = REGIONS.iter().find(|r| r.name == name).ok_or("Dieses Land kennt das Werkzeug nicht.")?;
            let (source, folder) = (Path::new(source), Path::new(folder));
            let found = extract::read(source, region, Path::new(list))?;
            let border: String = found.border.iter().map(|at| format!("{:.4} {:.4}\n", at.0, at.1)).collect();
            fs::write(folder.join(format!("{name}.grenze")), border)?;
            fs::write(folder.join(format!("{name}.txt")), file(extract::as_of(source)?, &found.rows))?;
            println!("{name}: {} Ziele", found.rows.len());
        }
        ["datei", folder, target] => {
            let whole = join(Path::new(folder))?;
            let read = domain::outing::spots(&whole).map_err(|_| "Kriegich kann die Datei nicht lesen.")?;
            if read.skipped > 0 {
                return Err(format!("Kriegich überspringt {} Zeilen.", read.skipped).into());
            }
            fs::write(target, &whole)?;
            println!("{} Ziele, {} kB, Stand {}", read.spots.len(), whole.len() / 1000, read.as_of);
        }
        _ => return Err(USAGE.into()),
    }
    Ok(())
}

fn file(as_of: NaiveDate, rows: &[String]) -> String {
    let rows: String = rows.iter().map(|row| format!("{row}\n")).collect();
    format!("1\t{as_of}\t{LICENCE}\n{rows}")
}

fn join(folder: &Path) -> Result<String, Box<dyn Error>> {
    let mut border: Vec<Place> = Vec::new();
    let mut lands = Vec::new();
    for region in &REGIONS {
        let Ok(rows) = fs::read_to_string(folder.join(format!("{}.txt", region.name))) else {
            println!("fehlt noch: {}", region.name);
            continue;
        };
        if region.country == "DE" {
            for at in fs::read_to_string(folder.join(format!("{}.grenze", region.name)))?.lines() {
                let (lat, lon) = at.split_once(' ').ok_or("Eine Grenze ist kaputt.")?;
                border.push((lat.parse()?, lon.parse()?));
            }
        }
        lands.push(rows);
    }
    merge(&lands, &border)
}

fn merge(lands: &[String], border: &[Place]) -> Result<String, Box<dyn Error>> {
    let left_out: HashSet<&str> = LEFT_OUT.lines().filter_map(|row| row.split_whitespace().next()).collect();
    let mut oldest = NaiveDate::MAX;
    let mut spots = BTreeMap::new();
    for land in lands {
        let (head, rows) = land.split_once('\n').ok_or("Ein Zwischenstand ist leer.")?;
        oldest = oldest.min(head.split('\t').nth(1).ok_or("Einem Zwischenstand fehlt der Stand.")?.parse()?);
        for row in rows.lines() {
            let fields: Vec<&str> = row.split('\t').collect();
            let [id, name, kind, lat, lon, rank, _, _, _, _, title, _, country] = fields[..] else {
                return Err(format!("Keine Zielzeile: {row}").into());
            };
            let at: Place = (lat.parse()?, lon.parse()?);
            if left_out.contains(id) || spot::no_day_out(kind, name, title) || country != "DE" && !is_near(at, border) {
                continue;
            }
            let number: u64 = id.trim_start_matches('Q').parse()?;
            spots.entry(number).or_insert((rank.parse::<u8>()?, at, row));
        }
    }

    let mut best: Vec<_> = spots.iter().collect();
    best.sort_by_key(|(number, (rank, ..))| (std::cmp::Reverse(*rank), **number));
    let mut kept: Vec<(u64, Place, &str)> = Vec::new();
    for (number, (_, at, row)) in best {
        if kept.iter().all(|(_, other, _)| distance(*other, *at) > SAME) {
            kept.push((*number, *at, row));
        }
    }
    kept.sort_by_key(|(number, ..)| *number);
    let rows: Vec<String> = kept.iter().map(|(.., row)| row.to_string()).collect();
    Ok(file(oldest, &rows))
}

fn is_near(at: Place, border: &[Place]) -> bool {
    border.iter().any(|&b| (b.0 - at.0).abs() * METERS_PER_DEGREE <= ABROAD && distance(b, at) <= ABROAD)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(id: u64, lat: f64, rank: u8, country: &str) -> String {
        format!("Q{id}\tZiel {id}\tsee\t{lat:.4}\t20.0000\t{rank}\tSee in Hessen\t\t\t\t\t\t{country}")
    }

    fn land(day: &str, rows: &[String]) -> String {
        file(day.parse().unwrap(), rows)
    }

    fn kept(whole: &str) -> Vec<&str> {
        whole.lines().skip(1).map(|row| row.split('\t').next().unwrap()).collect()
    }

    #[test]
    fn doppelte_und_zu_nahe_fallen_weg() {
        let first = land("2026-12-24", &[row(5, 10.0, 1, "DE"), row(3, 10.001, 2, "DE"), row(9, 10.01, 1, "DE")]);
        let second = land("2026-12-23", &[row(9, 10.02, 3, "DE")]);
        let whole = merge(&[first, second], &[]).unwrap();
        assert_eq!(kept(&whole), ["Q3", "Q9"]);
        assert!(whole.starts_with("1\t2026-12-23\t© OpenStreetMap-Mitwirkende, ODbL 1.0, "));
        let read = domain::outing::spots(&whole).unwrap();
        assert_eq!((read.spots.len(), read.skipped, read.spots[1].rank), (2, 0, 1));
    }

    #[test]
    fn hinter_der_grenze_nur_ein_streifen() {
        let border = [(10.0, 20.0)];
        let abroad = land("2026-12-24", &[row(1, 10.44, 1, "FR"), row(2, 10.46, 1, "FR"), row(3, 12.0, 1, "DE")]);
        assert_eq!(kept(&merge(&[abroad], &border).unwrap()), ["Q1", "Q3"]);
    }

    #[test]
    fn jedes_land_steht_einmal_da_und_die_app_kennt_es() {
        let names: HashSet<&str> = REGIONS.iter().map(|r| r.name).collect();
        assert_eq!(names.len(), REGIONS.len());
        for region in &REGIONS {
            assert!(domain::outing::spots(&land("2026-12-24", &[row(1, 10.0, 1, region.country)])).is_ok(), "{}", region.name);
        }
    }

    #[test]
    fn weglassen_nennt_nummer_und_name() {
        for row in LEFT_OUT.lines() {
            let (id, name) = row.split_once(' ').unwrap_or_default();
            assert!(id.strip_prefix('Q').is_some_and(|n| n.parse::<u64>().is_ok()) && !name.is_empty(), "{row}");
        }
    }
}
