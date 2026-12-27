mod pieces;

use std::collections::{HashMap, HashSet};
use std::error::Error;
use std::f64::consts::TAU;
use std::hash::{BuildHasher, Hasher, RandomState};
use std::path::Path;
use std::{env, fs};

use osmpbf::{Element, ElementReader};
use pieces::{METERS_PER_DEGREE, Way, distance, street_file};

const USAGE: &str = "wege <datei.osm.pbf> <km> <ziel.kwg>";

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<String> = env::args().skip(1).collect();
    let [source, km, target] = &args[..] else {
        return Err(USAGE.into());
    };
    let radius = km.parse::<f64>()? * 1000.0;
    // als Argument stünde die Mitte in der Shell-History
    println!("Mitte als Breite, Länge (zum Beispiel 10.5, 20.25):");
    let mut typed = String::new();
    std::io::stdin().read_line(&mut typed)?;
    let mid = middle(&typed).ok_or("Das ist keine Mitte.")?;
    let file = read(Path::new(source), beside(mid, chance(), chance()), radius + FARTHEST)?;
    // dieselbe Prüfung wie in der App, sonst fiele es erst am Handy auf
    let net = domain::walks::streets(&file).map_err(|_| "Zu groß für Kriegich, nimm weniger Kilometer.")?;
    fs::write(target, &file)?;
    println!("{}", done(net.segments.len(), file.len()));
    Ok(())
}

// dreimal lesen statt alle Knoten eines Bundeslands im Speicher zu halten
fn read(source: &Path, mid: (f64, f64), radius: f64) -> Result<String, Box<dyn Error>> {
    let mut near = HashSet::new();
    each_node(source, |id, at| {
        if distance(mid, at) <= radius {
            near.insert(id);
        }
    })?;

    let mut ways = Vec::new();
    ElementReader::from_path(source)?.for_each(|element| {
        if let Element::Way(way) = element
            && way.refs().any(|node| near.contains(&node))
        {
            ways.extend(Way::from_tags(way.id(), way.tags(), way.refs()));
        }
    })?;

    let used: HashSet<i64> = ways.iter().flat_map(|w| w.nodes.iter().copied()).collect();
    let mut places = HashMap::new();
    each_node(source, |id, at| {
        if used.contains(&id) {
            places.insert(id, at);
        }
    })?;
    street_file(&ways, &places, mid, radius).ok_or_else(|| "Im Umkreis liegt kein Weg.".into())
}

fn each_node(source: &Path, mut seen: impl FnMut(i64, (f64, f64))) -> osmpbf::Result<()> {
    ElementReader::from_path(source)?.for_each(|element| match element {
        Element::Node(node) => seen(node.id(), (node.lat(), node.lon())),
        Element::DenseNode(node) => seen(node.id(), (node.lat(), node.lon())),
        _ => {}
    })
}

// so weit liegt die Mitte der Datei neben der eingegebenen, sonst zeigte ihr Rechteck auf das Haus
const NEAREST: f64 = 500.0;
const FARTHEST: f64 = 1500.0;

fn chance() -> f64 {
    // der Startwert kommt vom Betriebssystem, dafür braucht es kein Paket
    RandomState::new().build_hasher().finish() as f64 / 2f64.powi(64)
}

// turn ist der Anteil einer ganzen Drehung ab Norden
fn beside(mid: (f64, f64), turn: f64, share: f64) -> (f64, f64) {
    let far = (NEAREST + (FARTHEST - NEAREST) * share) / METERS_PER_DEGREE;
    let (east, north) = (turn * TAU).sin_cos();
    (mid.0 + north * far, mid.1 + east * far / mid.0.to_radians().cos())
}

fn middle(typed: &str) -> Option<(f64, f64)> {
    let numbers: Option<Vec<f64>> =
        typed.split([',', ' ']).map(str::trim).filter(|part| !part.is_empty()).map(|part| part.parse().ok()).collect();
    let [lat, lon] = numbers?[..] else { return None };
    (lat.abs() <= 90.0 && lon.abs() <= 180.0).then_some((lat, lon))
}

fn done(pieces: usize, bytes: usize) -> String {
    // jede ist anders verschoben, aus zweien lässt sich die Mitte eingrenzen
    format!(
        "{pieces} Stücke, {} kB\nLösch ältere Straßendateien, am PC und am Handy. Zwei zusammen verraten deine Mitte.",
        bytes / 1000
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bittet_darum_aeltere_dateien_zu_loeschen() {
        let text = done(1200, 345_678);
        assert!(text.starts_with("1200 Stücke, 345 kB\n"));
        assert!(text.ends_with("Lösch ältere Straßendateien, am PC und am Handy. Zwei zusammen verraten deine Mitte."));
    }

    #[test]
    fn mitte_liegt_daneben_und_der_umkreis_bleibt_ganz() {
        let mid = (10.0, 20.0);
        for turn in [0.0, 0.2, 0.5, 0.8, 0.99] {
            for (share, away) in [(0.0, 500.0), (0.5, 1000.0), (1.0, 1500.0)] {
                assert!((distance(mid, beside(mid, turn, share)) - away).abs() < 1.0, "{turn} {share}");
            }
        }
        let (north, east) = (beside(mid, 0.0, 0.0), beside(mid, 0.25, 0.0));
        assert!(north.0 > mid.0 && east.1 > mid.1);
    }

    #[test]
    fn mitte_aus_der_eingabe() {
        assert_eq!(middle("10.5, 20.25\n"), Some((10.5, 20.25)));
        assert_eq!(middle("-10.5 20.25"), Some((-10.5, 20.25)));
        for wrong in ["", "10.5", "10,5, 20,25", "91, 20", "10, 181", "NaN, 20", "zehn, zwanzig"] {
            assert_eq!(middle(wrong), None, "{wrong}");
        }
    }

    #[test]
    fn der_zufall_trifft_nicht_zweimal_dasselbe() {
        let (a, b) = (chance(), chance());
        assert!((0.0..1.0).contains(&a) && (0.0..1.0).contains(&b));
        assert_ne!(a, b);
    }

    fn varint(mut n: u64) -> Vec<u8> {
        let mut bytes = Vec::new();
        while n >= 128 {
            bytes.push(n as u8 | 128);
            n >>= 7;
        }
        bytes.push(n as u8);
        bytes
    }

    fn zigzag(n: i64) -> Vec<u8> {
        varint(((n << 1) ^ (n >> 63)) as u64)
    }

    fn number(field: u64, value: Vec<u8>) -> Vec<u8> {
        [varint(field << 3), value].concat()
    }

    fn block(field: u64, inside: &[u8]) -> Vec<u8> {
        [varint(field << 3 | 2), varint(inside.len() as u64), inside.to_vec()].concat()
    }

    fn blob(kind: &str, inside: &[u8]) -> Vec<u8> {
        let blob = block(1, inside);
        let head = [block(1, kind.as_bytes()), number(3, varint(blob.len() as u64))].concat();
        [(head.len() as u32).to_be_bytes().to_vec(), head, blob].concat()
    }

    fn deltas(numbers: impl Iterator<Item = i64>) -> Vec<u8> {
        let mut before = 0;
        numbers.flat_map(|n| zigzag(n - std::mem::replace(&mut before, n))).collect()
    }

    // eine kleine erfundene Gegend als echtes PBF: Ahornweg, Am Teich, eine Einfahrt und weit weg ein Pfad
    fn village() -> Vec<u8> {
        let words = ["", "highway", "residential", "name", "Ahornweg", "footway", "Am Teich", "service", "driveway", "path"];
        let table: Vec<u8> = words.iter().flat_map(|w| block(1, w.as_bytes())).collect();
        // Nummer, lat, lon in 100 Nanograd
        let nodes = [(1, 100_000, 200_000), (2, 100_000, 204_000), (3, 108_000, 204_000), (8, 900_000, 900_000), (9, 900_000, 904_000)];
        let dense = [
            block(1, &deltas(nodes.iter().map(|n| n.0))),
            block(8, &deltas(nodes.iter().map(|n| n.1))),
            block(9, &deltas(nodes.iter().map(|n| n.2))),
        ]
        .concat();
        let way = |id: u64, tags: &[(u8, u8)], refs: &[i64]| {
            let (keys, vals): (Vec<u8>, Vec<u8>) = tags.iter().copied().unzip();
            let refs = deltas(refs.iter().copied());
            block(3, &[number(1, varint(id)), block(2, &keys), block(3, &vals), block(8, &refs)].concat())
        };
        let ways = [
            way(102, &[(1, 5), (3, 6)], &[2, 3]),
            way(101, &[(1, 2), (3, 4)], &[2, 1]),
            way(103, &[(1, 7), (7, 8)], &[1, 3]),
            way(104, &[(1, 9)], &[8, 9]),
        ]
        .concat();
        let content = [block(1, &table), block(2, &block(2, &dense)), block(2, &ways)].concat();
        [blob("OSMHeader", &block(4, b"OsmSchema-V0.6")), blob("OSMData", &content)].concat()
    }

    #[test]
    fn aus_dem_paket_wird_die_beispieldatei() {
        let source = env::temp_dir().join(format!("wege-{}.osm.pbf", std::process::id()));
        fs::write(&source, village()).unwrap();
        let first = read(&source, (0.01, 0.02), 3000.0);
        let second = read(&source, (0.01, 0.02), 3000.0);
        fs::remove_file(&source).unwrap();
        let first = first.unwrap();
        assert_eq!(first, include_str!("../../../crates/domain/fixtures/walks/beispiel.kwg"));
        assert_eq!(first, second.unwrap());
    }
}
