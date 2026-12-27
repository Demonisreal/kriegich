use std::collections::{HashMap, HashSet};

use chrono::DateTime;

use crate::walks::{Fix, Segment, Streets, flat, length, place, walked};

pub type Line = Vec<(f64, f64)>;
/// Süd, West, Nord, Ost oder links, oben, rechts, unten.
type Rect = (f64, f64, f64, f64);

// ohne Straßen gehört so viel um den letzten Weg noch zur Gegend
const NEARBY: f64 = 5000.0;
const MIN_SIDE: f64 = 300.0;

/// Meter, x nach Osten und y nach Süden. `frame` ist links, oben, Breite, Höhe.
#[derive(Debug, Clone, PartialEq)]
pub struct Sketch {
    pub frame: (f64, f64, f64, f64),
    pub own: Vec<Line>,
    /// Nullpunkt ist dann die Nordwestecke der Straßendatei, sonst die des gezeigten Wegs.
    pub on_streets: bool,
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Fresh {
    pub any: bool,
    pub names: Vec<String>,
    pub more: bool,
}

/// Sagt die Schlusszeile, seit wann er nur noch dasaß, endet der Weg dort.
pub fn fixes(rows: &[String]) -> Vec<Fix> {
    let settled = rows.last().and_then(|row| row.split_once(',')?.1.parse::<i64>().ok());
    rows.iter()
        .filter_map(|row| {
            let [ms, lat, lon, accuracy] = row.split(',').collect::<Vec<_>>()[..] else {
                return None;
            };
            let (lat, lon) = place(lat, lon)?;
            let at = DateTime::from_timestamp_millis(ms.parse().ok()?)?;
            Some(Fix { at, lat, lon, accuracy: accuracy.parse().ok()? })
        })
        .filter(|fix| settled.is_none_or(|ms| fix.at.timestamp_millis() <= ms))
        .collect()
}

pub fn to_text(runs: &[Line]) -> String {
    let short = |degrees: f64| (degrees * 1e6).round() / 1e6;
    let runs: Vec<Line> = runs.iter().map(|run| run.iter().map(|at| (short(at.0), short(at.1))).collect()).collect();
    serde_json::to_string(&runs).unwrap()
}

pub fn from_text(text: &str) -> Vec<Line> {
    serde_json::from_str(text).unwrap_or_default()
}

pub fn street_lines(streets: &Streets) -> Vec<Line> {
    let sheet = Sheet::of(streets.area);
    streets.segments.iter().map(|s| sheet.draw(&s.line)).collect()
}

/// `after` ist der eben gegangene Weg. Nur er zeigt eine Gegend außerhalb der Straßen.
pub fn sketch(walks: &[Vec<Line>], streets: Option<&Streets>, after: Option<usize>) -> Option<Sketch> {
    let fresh = after.and_then(|i| walks.get(i)).filter(|runs| !runs.is_empty());
    let newest = fresh.or_else(|| walks.iter().rfind(|runs| !runs.is_empty()));
    let boxes = || newest.into_iter().flatten().filter_map(|run| bounds(run));
    let area = streets.map(|s| s.area).filter(|&area| fresh.is_none() || boxes().any(|b| touch(b, area)));
    let anchor = area.or(boxes().next_back())?;

    let sheet = Sheet::of(anchor);
    let home = bounds(&sheet.draw(&[(anchor.0, anchor.1), (anchor.2, anchor.3)]))?;
    let around = if area.is_some() { home } else { grow(home, NEARBY) };
    let mut frame = home;
    let mut own = Vec::new();
    for run in walks.iter().flatten() {
        let drawn = sheet.draw(run);
        let Some(edges) = bounds(&drawn) else { continue };
        if !touch(edges, around) {
            continue;
        }
        frame = join(frame, edges);
        own.push(drawn);
    }

    let (width, height) = (frame.2 - frame.0, frame.3 - frame.1);
    let (wide, high) = (width.max(MIN_SIDE), height.max(MIN_SIDE));
    let frame = (frame.0 - (wide - width) / 2.0, frame.1 - (high - height) / 2.0, wide, high);
    Some(Sketch { frame, own, on_streets: area.is_some() })
}

pub fn fresh(walks: &[Vec<Line>], which: usize, streets: &[Segment]) -> Fresh {
    let Some(walk) = walks.get(which) else {
        return Fresh::default();
    };
    let mut others = walks.to_vec();
    others.remove(which);
    let others = others.concat();
    let known: HashSet<String> = walked(&others, streets).into_iter().collect();
    let gained: HashSet<String> =
        walked(&[others, walk.clone()].concat(), streets).into_iter().filter(|key| !known.contains(key)).collect();

    let mut meters: HashMap<&str, f64> = HashMap::new();
    for s in streets.iter().filter(|s| gained.contains(&s.key)) {
        if let Some(name) = &s.name {
            *meters.entry(name).or_default() += length(&flat(&s.line, s.line[0].0));
        }
    }
    let mut names: Vec<_> = meters.into_iter().map(|(name, meters)| (name, meters.round() as i64)).collect();
    names.sort_by_key(|&(name, meters)| (-meters, name));
    let more = names.len() > 3;
    let names = names.into_iter().take(3).map(|(name, _)| name.to_owned()).collect();
    Fresh { any: !gained.is_empty(), names, more }
}

struct Sheet {
    mid_lat: f64,
    left: f64,
    top: f64,
}

impl Sheet {
    fn of((south, west, north, _): Rect) -> Self {
        let mid_lat = (south + north) / 2.0;
        let (left, top) = flat(&[(north, west)], mid_lat)[0];
        Sheet { mid_lat, left, top }
    }

    fn draw(&self, line: &[(f64, f64)]) -> Line {
        flat(line, self.mid_lat).into_iter().map(|(x, y)| (x - self.left, self.top - y)).collect()
    }
}

fn bounds(line: &[(f64, f64)]) -> Option<Rect> {
    line.iter().map(|&(a, b)| (a, b, a, b)).reduce(join)
}

fn join(a: Rect, b: Rect) -> Rect {
    (a.0.min(b.0), a.1.min(b.1), a.2.max(b.2), a.3.max(b.3))
}

fn grow(r: Rect, by: f64) -> Rect {
    (r.0 - by, r.1 - by, r.2 + by, r.3 + by)
}

fn touch(a: Rect, b: Rect) -> bool {
    a.0 <= b.2 && b.0 <= a.2 && a.1 <= b.3 && b.1 <= a.3
}

#[cfg(test)]
mod tests {
    use super::*;

    const NORTH: f64 = 111_195.0;

    // erfundene Mitte 50.0/8.0, Meter nach Osten und Norden
    fn line(meters: &[(f64, f64)]) -> Line {
        let east = NORTH * 50f64.to_radians().cos();
        meters.iter().map(|(e, n)| (50.0 + n / NORTH, 8.0 + e / east)).collect()
    }

    fn whole(line: &Line) -> Vec<(i64, i64)> {
        line.iter().map(|(x, y)| (x.round() as i64, y.round() as i64)).collect()
    }

    fn frame(sketch: &Sketch) -> [i64; 4] {
        let (left, top, width, height) = sketch.frame;
        [left, top, width, height].map(|m| m.round() as i64)
    }

    fn piece(way: u32, name: &str, meters: &[(f64, f64)]) -> Segment {
        Segment { key: format!("{way}:1:2:0"), name: (!name.is_empty()).then(|| name.into()), line: line(meters) }
    }

    // 1000 mal 1000 Meter ab der Mitte
    fn town(segments: Vec<Segment>) -> Streets {
        let (north, east) = line(&[(1000.0, 1000.0)])[0];
        Streets { area: (50.0, 8.0, north, east), segments }
    }

    #[test]
    fn was_nach_dem_hinsetzen_kam_zaehlt_nicht() {
        let rows = |last: &str| -> Vec<String> {
            ["1000,10,20,5", "2000,10.1,20,5", "3000,10.2,20,5", last].map(String::from).to_vec()
        };
        let times = |last: &str| fixes(&rows(last)).iter().map(|f| f.at.timestamp_millis()).collect::<Vec<_>>();
        for last in ["ende,2000", "luecke,2000", "abbruch,2000"] {
            assert_eq!(times(last), [1000, 2000], "{last}");
        }
        for last in ["ende", "luecke", "ende,", "ende,bald", "3000,10.2,20,5"] {
            assert!(times(last).len() >= 3, "{last}");
        }
    }

    #[test]
    fn rohzeilen_ohne_halbe_und_kaputte() {
        let rows = ["1796000000000,50.0,8.0,5.5", "1796000005000,50.1", "x,50.0,8.0,5", "1796000010000,91.0,8.0,5", ""];
        let got = fixes(&rows.map(String::from));
        assert_eq!(got.len(), 1);
        assert_eq!((got[0].at.timestamp_millis(), got[0].lat, got[0].lon, got[0].accuracy), (1_796_000_000_000, 50.0, 8.0, 5.5));
    }

    #[test]
    fn gespeichert_wird_auf_sechs_stellen() {
        let runs = vec![vec![(50.0, 8.0), (50.123_456_78, 8.000_000_4)], vec![(50.2, 8.2), (50.3, 8.3)]];
        assert_eq!(to_text(&runs), "[[[50.0,8.0],[50.123457,8.0]],[[50.2,8.2],[50.3,8.3]]]");
        assert_eq!(from_text(&to_text(&runs))[1], runs[1]);
        assert_eq!(from_text("[[[50.0"), Vec::<Line>::new());
        // so steht ein gelöschter Weg nach einem Tag da
        assert_eq!(from_text("[]"), Vec::<Line>::new());
    }

    #[test]
    fn nichts_zu_zeichnen() {
        assert_eq!(sketch(&[], None, None), None);
        assert_eq!(sketch(&[vec![]], None, None), None);
    }

    #[test]
    fn nur_eigene_linien_norden_ist_oben() {
        let got = sketch(&[vec![line(&[(0.0, 0.0), (400.0, 0.0), (400.0, 500.0)])]], None, None).unwrap();
        assert_eq!(frame(&got), [0, 0, 400, 500]);
        assert_eq!(whole(&got.own[0]), [(0, 500), (400, 500), (400, 0)]);
        assert!(!got.on_streets);
    }

    #[test]
    fn kurzer_weg_wird_nicht_riesig() {
        let got = sketch(&[vec![line(&[(0.0, 0.0), (40.0, 0.0)])]], None, None).unwrap();
        assert_eq!(frame(&got), [-130, -150, 300, 300]);
    }

    #[test]
    fn ohne_strassen_zaehlt_die_gegend_des_letzten_wegs() {
        let home = vec![line(&[(0.0, 0.0), (400.0, 400.0)])];
        let near = vec![line(&[(3000.0, 0.0), (3400.0, 0.0)])];
        let trip = vec![line(&[(90_000.0, 0.0), (90_500.0, 500.0)])];
        let got = sketch(&[trip.clone(), near.clone(), home.clone()], None, None).unwrap();
        assert_eq!((frame(&got), got.own.len()), ([0, 0, 3400, 400], 2));
        let away = sketch(&[near, home, trip], None, None).unwrap();
        assert_eq!(((away.frame.2 / 10.0).round() as i64, away.own.len()), (50, 1));
    }

    #[test]
    fn mit_strassen_gilt_ihr_rechteck_und_eigene_linien_bleiben() {
        let streets = town(vec![piece(1, "Ahornweg", &[(100.0, 100.0), (150.0, 100.0)])]);
        let empty = sketch(&[], Some(&streets), None).unwrap();
        assert_eq!((frame(&empty), empty.on_streets), ([0, 0, 1000, 1000], true));
        assert_eq!(whole(&street_lines(&streets)[0]), [(100, 900), (150, 900)]);

        // quer durch den Park, dort kennt die Datei keinen Weg
        let park = vec![line(&[(300.0, 300.0), (600.0, 700.0)])];
        let out = vec![line(&[(900.0, 500.0), (1300.0, 500.0)])];
        let got = sketch(&[park, out], Some(&streets), None).unwrap();
        assert_eq!(frame(&got), [0, 0, 1300, 1000]);
        assert_eq!(
            got.own.iter().map(whole).collect::<Vec<_>>(),
            [[(300, 700), (600, 300)], [(900, 500), (1300, 500)]]
        );
    }

    #[test]
    fn auswaerts_nur_direkt_nach_diesem_weg() {
        let streets = town(vec![piece(1, "", &[(100.0, 100.0), (150.0, 100.0)])]);
        let inside = vec![line(&[(100.0, 100.0), (500.0, 100.0)])];
        let trip = vec![line(&[(90_000.0, 0.0), (90_000.0, 700.0)])];
        let both = [inside, trip];
        let away = sketch(&both, Some(&streets), Some(1)).unwrap();
        assert_eq!((away.on_streets, away.own.len(), away.frame.3.round()), (false, 1, 700.0));
        for after in [None, Some(0)] {
            let home = sketch(&both, Some(&streets), after).unwrap();
            assert_eq!((home.on_streets, frame(&home), home.own.len()), (true, [0, 0, 1000, 1000], 1));
        }
    }

    #[test]
    fn busfahrt_mittendrin_zieht_das_bild_nicht_auseinander() {
        let streets = town(vec![]);
        let walk = vec![line(&[(100.0, 100.0), (500.0, 100.0)]), line(&[(40_000.0, 0.0), (40_400.0, 0.0)])];
        let got = sketch(std::slice::from_ref(&walk), Some(&streets), Some(0)).unwrap();
        assert_eq!((got.on_streets, frame(&got), got.own.len()), (true, [0, 0, 1000, 1000], 1));
    }

    fn row(way: u32, name: &str, north: f64) -> Segment {
        piece(way, name, &[(0.0, north), (50.0, north)])
    }

    fn along(north: f64) -> Line {
        line(&[(0.0, north), (50.0, north)])
    }

    #[test]
    fn neu_ist_nur_was_vorher_fehlte() {
        let streets = [row(1, "Ahornweg", 0.0), row(2, "Am Teich", 100.0), row(3, "", 200.0)];
        let walks = [vec![along(0.0)], vec![along(0.0), along(100.0)]];
        let got = fresh(&walks, 1, &streets);
        assert_eq!(got, Fresh { any: true, names: vec!["Am Teich".into()], more: false });
        // der andere Weg brachte allein nichts, was der zweite nicht auch hat
        assert_eq!(fresh(&walks, 0, &streets), Fresh::default());
        assert_eq!(fresh(&[vec![along(200.0)]], 0, &streets), Fresh { any: true, names: vec![], more: false });
        assert_eq!(fresh(&[], 0, &streets), Fresh::default());
    }

    #[test]
    fn hoechstens_drei_namen_das_laengste_zuerst() {
        let streets = [
            row(1, "Ahornweg", 0.0),
            row(2, "Am Teich", 100.0),
            row(3, "Birkenpfad", 200.0),
            row(4, "Lindenhof", 300.0),
            row(5, "Lindenhof", 400.0),
        ];
        let runs: Vec<_> = (0..5).map(|n| along(f64::from(n) * 100.0)).collect();
        let got = fresh(std::slice::from_ref(&runs), 0, &streets);
        assert_eq!((got.names, got.more), (vec!["Lindenhof".into(), "Ahornweg".into(), "Am Teich".into()], true));
        let three = fresh(&[runs[..3].to_vec()], 0, &streets);
        assert_eq!((three.names.len(), three.more), (3, false));
    }
}
