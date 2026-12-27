use std::collections::HashSet;

use domain::walk_map::{self, Line};
use domain::walks;

pub struct NewWalk {
    pub started_ms: i64,
    /// Für `Walks.line`.
    pub line: String,
}

/// x und y im Wechsel, `counts` sagt je Linie, wie viele Punkte sie hat.
pub struct Strokes {
    pub xy: Vec<f32>,
    pub counts: Vec<u32>,
}

/// Meter, y zeigt nach Süden. `walked` zählt in `StreetNet.strokes`.
pub struct Sketch {
    pub left: f64,
    pub top: f64,
    pub width: f64,
    pub height: f64,
    pub own: Strokes,
    pub on_streets: bool,
    pub walked: Vec<u32>,
}

pub struct Fresh {
    pub any: bool,
    pub names: Vec<String>,
    pub more: bool,
}

#[flutter_rust_bridge::frb(opaque)]
pub struct StreetNet {
    streets: walks::Streets,
}

impl StreetNet {
    /// `None` heißt, die Datei passt nicht.
    pub fn read(file: Vec<u8>) -> Option<StreetNet> {
        let streets = walks::streets(std::str::from_utf8(&file).ok()?).ok()?;
        Some(StreetNet { streets })
    }

    pub fn strokes(&self) -> Strokes {
        strokes(&walk_map::street_lines(&self.streets))
    }

    /// `lines` sind alle Wege, der letzte zuletzt. `after` ist der eben gegangene.
    pub fn sketch(&self, lines: Vec<String>, after: Option<u32>) -> Option<Sketch> {
        let walks = all_runs(&lines);
        let drawn = walk_map::sketch(&walks, Some(&self.streets), after.map(|i| i as usize))?;
        let walked = if drawn.on_streets { self.walked(&walks) } else { Vec::new() };
        Some(to_sketch(drawn, walked))
    }

    /// Was der Weg an der Stelle `which` dazugebracht hat.
    pub fn fresh(&self, lines: Vec<String>, which: u32) -> Fresh {
        let walk_map::Fresh { any, names, more } =
            walk_map::fresh(&all_runs(&lines), which as usize, &self.streets.segments);
        Fresh { any, names, more }
    }

    fn walked(&self, runs: &[Vec<Line>]) -> Vec<u32> {
        let segments = &self.streets.segments;
        let keys: HashSet<String> = walks::walked(&runs.concat(), segments).into_iter().collect();
        (0..).zip(segments).filter(|(_, s)| keys.contains(&s.key)).map(|(i, _)| i).collect()
    }
}

/// Die Zeichnung ohne Straßendatei. `None` heißt, es gibt noch keinen Weg.
pub fn sketch_alone(lines: Vec<String>) -> Option<Sketch> {
    Some(to_sketch(walk_map::sketch(&all_runs(&lines), None, None)?, Vec::new()))
}

/// Aus den Zeilen einer Rohdatei. `None` heißt, es war kein Weg dabei.
pub fn read_walk(rows: Vec<String>) -> Option<NewWalk> {
    let fixes = walk_map::fixes(&rows);
    let runs = walks::runs(&fixes);
    if runs.is_empty() {
        return None;
    }
    Some(NewWalk { started_ms: fixes[0].at.timestamp_millis(), line: walk_map::to_text(&runs) })
}

fn all_runs(lines: &[String]) -> Vec<Vec<Line>> {
    lines.iter().map(|text| walk_map::from_text(text)).collect()
}

fn strokes(lines: &[Line]) -> Strokes {
    Strokes {
        xy: lines.iter().flatten().flat_map(|&(x, y)| [x as f32, y as f32]).collect(),
        counts: lines.iter().map(|line| line.len() as u32).collect(),
    }
}

fn to_sketch(drawn: walk_map::Sketch, walked: Vec<u32>) -> Sketch {
    let (left, top, width, height) = drawn.frame;
    Sketch { left, top, width, height, own: strokes(&drawn.own), on_streets: drawn.on_streets, walked }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FILE: &[u8] = include_bytes!("../../../domain/fixtures/walks/beispiel.kwg");

    // 5 m je 5 s, so weit wie der Ahornweg im Beispiel
    fn stroll() -> Vec<String> {
        (0..=9).map(|i| format!("{},0.01,{},5", 1_796_000_000_000i64 + i * 5000, 0.02 + i as f64 * 0.000_045)).collect()
    }

    #[test]
    fn vom_rohpunkt_bis_zur_strasse() {
        let walk = read_walk(stroll()).unwrap();
        assert_eq!((walk.started_ms, walk.line.as_str()), (1_796_000_000_000, "[[[0.01,0.02],[0.01,0.020405]]]"));
        let net = StreetNet::read(FILE.to_vec()).unwrap();
        assert_eq!(net.strokes().counts, [2, 2, 2]);
        let drawn = net.sketch(vec![walk.line.clone()], None).unwrap();
        assert_eq!((drawn.on_streets, drawn.walked), (true, vec![0]));
        let fresh = net.fresh(vec![walk.line.clone()], 0);
        assert_eq!((fresh.any, fresh.names, fresh.more), (true, vec!["Ahornweg".into()], false));
        assert_eq!(sketch_alone(vec![walk.line]).unwrap().own.counts, [2]);
    }

    #[test]
    fn falsche_datei_und_zu_kurzer_weg() {
        assert!(StreetNet::read(b"KRGWEGE\t1\xff".to_vec()).is_none());
        assert!(StreetNet::read(Vec::new()).is_none());
        assert!(read_walk(stroll()[..4].to_vec()).is_none());
        assert!(sketch_alone(vec![]).is_none());
    }
}
