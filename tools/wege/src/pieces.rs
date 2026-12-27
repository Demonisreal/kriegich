use std::collections::HashMap;

type Place = (f64, f64);

pub const METERS_PER_DEGREE: f64 = 111_195.0;
const LONGEST: f64 = 50.0;
const KINDS: [&str; 16] = [
    "footway",
    "path",
    "pedestrian",
    "steps",
    "living_street",
    "residential",
    "unclassified",
    "service",
    "tertiary",
    "tertiary_link",
    "secondary",
    "secondary_link",
    "primary",
    "primary_link",
    "track",
    "cycleway",
];

pub struct Way {
    pub id: i64,
    pub kind: String,
    pub name: String,
    pub nodes: Vec<i64>,
}

impl Way {
    /// `None` heißt, hier geht man nicht zu Fuß.
    pub fn from_tags<'a>(
        id: i64,
        tags: impl Iterator<Item = (&'a str, &'a str)>,
        nodes: impl Iterator<Item = i64>,
    ) -> Option<Way> {
        let tags: HashMap<_, _> = tags.collect();
        let is = |key, wanted: &[&str]| tags.get(key).is_some_and(|v| wanted.contains(v));
        let kind = tags.get("highway").filter(|kind| KINDS.contains(kind))?;
        let closed = is("access", &["private", "no"]) && !is("foot", &["yes", "designated"]);
        if closed || is("foot", &["no"]) || is("service", &["parking_aisle", "driveway"]) || is("area", &["yes"]) {
            return None;
        }
        let name = tags.get("name").copied().unwrap_or_default();
        let name = name.split_whitespace().collect::<Vec<_>>().join(" ");
        Some(Way { id, kind: kind.to_string(), name, nodes: nodes.collect() })
    }
}

pub fn distance(a: Place, b: Place) -> f64 {
    let squeeze = a.0.to_radians().cos();
    f64::hypot((b.1 - a.1) * squeeze, b.0 - a.0) * METERS_PER_DEGREE
}

/// Die Straßendatei v1. `None` heißt, im Umkreis liegt kein Weg.
pub fn street_file(ways: &[Way], places: &HashMap<i64, Place>, mid: Place, radius: f64) -> Option<String> {
    let mut touched: HashMap<i64, u32> = HashMap::new();
    for node in ways.iter().flat_map(|w| &w.nodes) {
        *touched.entry(*node).or_default() += 1;
    }

    let mut rows = Vec::new();
    let mut parts: HashMap<(i64, i64, i64), u32> = HashMap::new();
    for way in ways {
        let nodes: Vec<(i64, Place)> = way.nodes.iter().filter_map(|n| Some((*n, *places.get(n)?))).collect();
        let last = nodes.len().saturating_sub(1);
        let joints: Vec<usize> =
            (0..nodes.len()).filter(|&i| i == 0 || i == last || touched[&nodes[i].0] > 1).collect();
        for ends in joints.windows(2) {
            let mut section = nodes[ends[0]..=ends[1]].to_vec();
            if section[0].0 > section[section.len() - 1].0 {
                section.reverse();
            }
            let (from, to) = (section[0].0, section[section.len() - 1].0);
            let line: Vec<Place> = section.iter().map(|(_, at)| *at).collect();
            let part = parts.entry((way.id, from, to)).or_default();
            for piece in cut(&line) {
                let key = (way.id, from, to, *part);
                *part += 1;
                let mut points: Vec<_> = piece.iter().map(|at| (micro(at.0), micro(at.1))).collect();
                points.dedup();
                if points.len() > 1 && piece.iter().any(|&at| distance(mid, at) <= radius) {
                    rows.push((key, way, points));
                }
            }
        }
    }
    rows.sort_by_key(|(key, ..)| *key);

    let all = || rows.iter().flat_map(|(.., points)| points);
    let (south, west) = (all().map(|p| p.0).min()?, all().map(|p| p.1).min()?);
    let (north, east) = (all().map(|p| p.0).max()?, all().map(|p| p.1).max()?);
    let mut file =
        format!("KRGWEGE\t1\t{}\t{}\t{}\t{}\n", degrees(south), degrees(west), degrees(north), degrees(east));
    for ((way_id, from, to, part), way, points) in &rows {
        let points: Vec<_> = points.iter().map(|p| format!("{},{}", degrees(p.0), degrees(p.1))).collect();
        file += &format!("{way_id}:{from}:{to}:{part}\t{}\t{}\t{}\n", way.kind, way.name, points.join(";"));
    }
    Some(file)
}

fn micro(degrees: f64) -> i64 {
    (degrees * 1e6).round() as i64
}

fn degrees(micro: i64) -> String {
    format!("{:.6}", micro as f64 / 1e6)
}

// gleich lange Teile, keiner über LONGEST
fn cut(line: &[Place]) -> Vec<Vec<Place>> {
    let total: f64 = line.windows(2).map(|w| distance(w[0], w[1])).sum();
    let count = (total / LONGEST).ceil().max(1.0);
    let mut pieces = vec![vec![line[0]]];
    let mut left = total / count;
    for w in line.windows(2) {
        let (mut from, to) = (w[0], w[1]);
        let mut way = distance(from, to);
        while way > left && (pieces.len() as f64) < count {
            let share = left / way;
            from = (from.0 + (to.0 - from.0) * share, from.1 + (to.1 - from.1) * share);
            pieces.last_mut().unwrap().push(from);
            pieces.push(vec![from]);
            way -= left;
            left = total / count;
        }
        left -= way;
        pieces.last_mut().unwrap().push(to);
    }
    pieces
}

#[cfg(test)]
mod tests {
    use super::*;

    // erfundene Mitte 10.0/20.0
    fn at(east: f64, north: f64) -> Place {
        let squeeze = 10f64.to_radians().cos();
        (10.0 + north / METERS_PER_DEGREE, 20.0 + east / METERS_PER_DEGREE / squeeze)
    }

    fn way(id: i64, name: &str, nodes: &[i64]) -> Way {
        Way { id, kind: "residential".into(), name: name.into(), nodes: nodes.to_vec() }
    }

    fn keys(ways: &[Way], places: &[(i64, Place)], radius: f64) -> Vec<String> {
        let file = street_file(ways, &places.iter().copied().collect(), at(0.0, 0.0), radius).unwrap();
        // was die App nicht annimmt, ist hier falsch
        let net = domain::walks::streets(&file).unwrap();
        net.segments.into_iter().map(|s| s.key).collect()
    }

    #[test]
    fn neunundneunzig_meter_sind_zwei_teile() {
        let lengths = |meters: f64| cut(&[at(0.0, 0.0), at(meters, 0.0)]).len();
        assert_eq!([30.0, 49.9, 50.1, 99.5, 100.5].map(lengths), [1, 1, 2, 2, 3]);
        let places = [(1, at(0.0, 0.0)), (2, at(99.5, 0.0))];
        assert_eq!(keys(&[way(7, "Ahornweg", &[1, 2])], &places, 3000.0), ["7:1:2:0", "7:1:2:1"]);
    }

    #[test]
    fn schnitt_liegt_auf_der_linie_und_ecken_bleiben() {
        // 80 m mit einer Ecke nach 30 m, geschnitten wird nach 40
        let pieces = cut(&[at(0.0, 0.0), at(30.0, 0.0), at(30.0, 50.0)]);
        assert_eq!(pieces.iter().map(Vec::len).collect::<Vec<_>>(), [3, 2]);
        assert!(distance(pieces[0][2], at(30.0, 10.0)) < 0.1);
        assert_eq!(pieces[0][2], pieces[1][0]);
        assert_eq!(pieces[1][1], at(30.0, 50.0));
    }

    #[test]
    fn kreuzung_teilt_und_die_kleinere_nummer_steht_vorn() {
        let places = [
            (1, at(0.0, 0.0)),
            (9, at(40.0, 0.0)),
            (3, at(80.0, 0.0)),
            (4, at(40.0, 30.0)),
            (5, at(20.0, 0.0)),
        ];
        let ways = [way(7, "Ahornweg", &[1, 5, 9, 3]), way(8, "", &[9, 4])];
        assert_eq!(keys(&ways, &places, 3000.0), ["7:1:9:0", "7:3:9:0", "8:4:9:0"]);
        // 9 liegt vor 4, die Punkte laufen trotzdem ab der kleineren Nummer
        let file = street_file(&ways, &places.into(), at(0.0, 0.0), 3000.0).unwrap();
        let row = file.lines().find(|row| row.starts_with("8:")).unwrap();
        assert!(row.ends_with(&format!("{:.6},{:.6}", at(40.0, 0.0).0, at(40.0, 0.0).1)), "{row}");
    }

    #[test]
    fn schleife_und_zwei_abschnitte_zwischen_denselben_knoten() {
        let places = [(1, at(0.0, 0.0)), (2, at(40.0, 0.0)), (3, at(40.0, 40.0)), (4, at(0.0, 40.0))];
        // 1 und 3 sind durch den zweiten Weg Kreuzungen, dazwischen liegen zwei Bögen
        let ways = [way(7, "Am Teich", &[1, 2, 3, 4, 1]), way(8, "", &[1, 3])];
        assert_eq!(keys(&ways, &places, 3000.0), ["7:1:3:0", "7:1:3:1", "7:1:3:2", "7:1:3:3", "8:1:3:0", "8:1:3:1"]);
        let ring = [way(7, "Am Teich", &[1, 2, 3, 1])];
        assert_eq!(keys(&ring, &places, 3000.0).len(), 3);
    }

    #[test]
    fn umkreis_laesst_stuecke_weg_aber_keine_schluessel_wandern() {
        let places = [(1, at(0.0, 0.0)), (2, at(500.0, 0.0))];
        let ways = [way(7, "Ahornweg", &[1, 2])];
        let all = keys(&ways, &places, 3000.0);
        assert_eq!(all.len(), 10);
        assert_eq!(keys(&ways, &places, 120.0), all[..3]);
        assert!(street_file(&ways, &places.into(), at(0.0, 9000.0), 120.0).is_none());
    }

    #[test]
    fn begehbar_nach_den_regeln() {
        let walkable = |tags: &[(&'static str, &'static str)]| {
            Way::from_tags(1, tags.iter().copied(), [1, 2].into_iter()).is_some()
        };
        for kind in KINDS {
            assert!(walkable(&[("highway", kind)]), "{kind}");
        }
        assert!(!walkable(&[("highway", "motorway")]));
        assert!(!walkable(&[("building", "yes")]));
        for closed in [("access", "private"), ("access", "no")] {
            assert!(!walkable(&[("highway", "path"), closed]));
            assert!(walkable(&[("highway", "path"), closed, ("foot", "yes")]));
            assert!(walkable(&[("highway", "path"), closed, ("foot", "designated")]));
        }
        assert!(!walkable(&[("highway", "path"), ("foot", "no")]));
        assert!(!walkable(&[("highway", "service"), ("service", "driveway")]));
        assert!(!walkable(&[("highway", "service"), ("service", "parking_aisle")]));
        assert!(!walkable(&[("highway", "pedestrian"), ("area", "yes")]));
    }

    #[test]
    fn name_ohne_tabulator() {
        let tags = [("highway", "path"), ("name", "Am\tTeich\n")];
        assert_eq!(Way::from_tags(1, tags.into_iter(), [1].into_iter()).unwrap().name, "Am Teich");
    }
}
