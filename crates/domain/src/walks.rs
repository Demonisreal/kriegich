use std::collections::{HashMap, HashSet};

use chrono::{DateTime, NaiveDate, TimeDelta, Utc};

const METERS_PER_DEGREE: f64 = 111_195.0;

const MAX_BLUR: f32 = 30.0;
const MAX_PAUSE: TimeDelta = TimeDelta::seconds(60);
const MAX_SPEED: f64 = 4.0;
const MIN_RUN: f64 = 30.0;
const MAX_BEND: f64 = 5.0;

const PROBE_GAP: f64 = 5.0;
const REACH: f64 = 20.0;
const NEEDED_PERCENT: usize = 70;
const CELL: f64 = 100.0;

const MAX_BYTES: usize = 5_000_000;
const MAX_SIDE: f64 = 0.200_000_1;
const MAX_PIECE: f64 = 60.0;
const WAYS: [&str; 16] = [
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

#[derive(Debug, Clone, PartialEq)]
pub struct Fix {
    pub at: DateTime<Utc>,
    pub lat: f64,
    pub lon: f64,
    pub accuracy: f32,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Segment {
    pub key: String,
    pub name: Option<String>,
    pub line: Vec<(f64, f64)>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Streets {
    pub area: (f64, f64, f64, f64),
    pub segments: Vec<Segment>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Walk {
    pub day: NaiveDate,
    pub runs: Vec<Vec<(f64, f64)>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BadFile;

pub fn runs(fixes: &[Fix]) -> Vec<Vec<(f64, f64)>> {
    let sharp: Vec<&Fix> = fixes.iter().filter(|f| f.accuracy <= MAX_BLUR).collect();
    sharp
        .chunk_by(|a, b| on_foot(a, b))
        .filter_map(|part| {
            let line: Vec<_> = part.iter().map(|f| (f.lat, f.lon)).collect();
            let ground = flat(&line, line[0].0);
            (length(&ground) >= MIN_RUN).then(|| corners(&ground).into_iter().map(|i| line[i]).collect())
        })
        .collect()
}

pub fn streets(file: &str) -> Result<Streets, BadFile> {
    read(file).ok_or(BadFile)
}

pub fn walked(runs: &[Vec<(f64, f64)>], streets: &[Segment]) -> Vec<String> {
    let lines: Vec<_> = runs.iter().map(|run| ((), run.as_slice())).collect();
    reached(&lines, streets).into_iter().map(|(key, ())| key).collect()
}

pub fn first_days(walks: &[Walk], streets: &[Segment]) -> Vec<(String, NaiveDate)> {
    let mut lines: Vec<_> = walks.iter().flat_map(|w| w.runs.iter().map(|run| (w.day, run.as_slice()))).collect();
    lines.sort_by_key(|(day, _)| *day);
    reached(&lines, streets)
}

fn on_foot(a: &Fix, b: &Fix) -> bool {
    let pause = b.at - a.at;
    let meters = length(&flat(&[(a.lat, a.lon), (b.lat, b.lon)], a.lat));
    pause <= MAX_PAUSE && meters <= MAX_SPEED * pause.num_milliseconds() as f64 / 1000.0
}

pub(crate) fn flat(line: &[(f64, f64)], mid_lat: f64) -> Vec<(f64, f64)> {
    let squeeze = mid_lat.to_radians().cos();
    line.iter().map(|(lat, lon)| (lon * squeeze * METERS_PER_DEGREE, lat * METERS_PER_DEGREE)).collect()
}

fn minus(a: (f64, f64), b: (f64, f64)) -> (f64, f64) {
    (a.0 - b.0, a.1 - b.1)
}

fn dot(a: (f64, f64), b: (f64, f64)) -> f64 {
    a.0 * b.0 + a.1 * b.1
}

fn between(a: (f64, f64), b: (f64, f64), share: f64) -> (f64, f64) {
    (a.0 + (b.0 - a.0) * share, a.1 + (b.1 - a.1) * share)
}

fn distance(a: (f64, f64), b: (f64, f64)) -> f64 {
    f64::hypot(a.0 - b.0, a.1 - b.1)
}

pub(crate) fn length(line: &[(f64, f64)]) -> f64 {
    line.windows(2).map(|w| distance(w[0], w[1])).sum()
}

fn aside(at: (f64, f64), from: (f64, f64), to: (f64, f64)) -> f64 {
    let along = minus(to, from);
    let span = dot(along, along);
    let share = if span > 0.0 { (dot(minus(at, from), along) / span).clamp(0.0, 1.0) } else { 0.0 };
    distance(at, between(from, to, share))
}

fn corners(line: &[(f64, f64)]) -> Vec<usize> {
    let end = line.len() - 1;
    let mut kept = vec![0, end];
    let mut open = vec![(0, end)];
    while let Some((from, to)) = open.pop() {
        let bends = (from + 1..to).map(|i| (aside(line[i], line[from], line[to]), i));
        if let Some((bend, i)) = bends.max_by(|a, b| a.0.total_cmp(&b.0))
            && bend > MAX_BEND
        {
            kept.push(i);
            open.extend([(from, i), (i, to)]);
        }
    }
    kept.sort_unstable();
    kept
}

fn reached<D: Copy + Ord>(lines: &[(D, &[(f64, f64)])], streets: &[Segment]) -> Vec<(String, D)> {
    let lats = || streets.iter().flat_map(|s| s.line.iter().map(|at| at.0));
    let mid_lat = (lats().fold(f64::MAX, f64::min) + lats().fold(f64::MIN, f64::max)) / 2.0;

    let mut nearby: HashMap<(i64, i64), Vec<(D, Edge)>> = HashMap::new();
    for (day, line) in lines {
        for w in flat(line, mid_lat).windows(2) {
            let edge = Edge { from: w[0], to: w[1] };
            for cell in edge.cells() {
                nearby.entry(cell).or_default().push((*day, edge));
            }
        }
    }

    let reached_on = |street: &Segment| {
        let probes = probes(&flat(&street.line, mid_lat));
        let mut days: Vec<D> = probes
            .iter()
            .filter_map(|p| nearby.get(&cell(p.at))?.iter().find(|(_, edge)| edge.covers(p)).map(|(day, _)| *day))
            .collect();
        days.sort_unstable();
        let needed = (probes.len() * NEEDED_PERCENT).div_ceil(100);
        days.get(needed.checked_sub(1)?).copied()
    };
    streets.iter().filter_map(|s| Some((s.key.clone(), reached_on(s)?))).collect()
}

struct Probe {
    at: (f64, f64),
    along: (f64, f64),
}

fn probes(line: &[(f64, f64)]) -> Vec<Probe> {
    let total = length(line);
    let steps = (total / PROBE_GAP).round().max(1.0) as u32;
    let mut edges = Vec::new();
    let mut start = 0.0;
    for w in line.windows(2).filter(|w| w[0] != w[1]) {
        edges.push((start, w[0], w[1]));
        start += distance(w[0], w[1]);
    }
    (0..=steps)
        .filter_map(|i| {
            let way = total * f64::from(i) / f64::from(steps);
            let &(start, from, to) = edges.iter().rfind(|(start, ..)| *start <= way)?;
            Some(Probe { at: between(from, to, (way - start) / distance(from, to)), along: minus(to, from) })
        })
        .collect()
}

#[derive(Clone, Copy)]
struct Edge {
    from: (f64, f64),
    to: (f64, f64),
}

impl Edge {
    fn covers(&self, probe: &Probe) -> bool {
        let along = minus(self.to, self.from);
        let span = dot(along, along);
        let foot = dot(minus(probe.at, self.from), along) / span;
        (0.0..=1.0).contains(&foot)
            && distance(probe.at, between(self.from, self.to, foot)) <= REACH
            && 2.0 * dot(along, probe.along).powi(2) >= span * dot(probe.along, probe.along)
    }

    fn cells(&self) -> impl Iterator<Item = (i64, i64)> {
        let (a, b) = (self.from, self.to);
        let low = cell((a.0.min(b.0) - REACH, a.1.min(b.1) - REACH));
        let high = cell((a.0.max(b.0) + REACH, a.1.max(b.1) + REACH));
        (low.0..=high.0).flat_map(move |x| (low.1..=high.1).map(move |y| (x, y)))
    }
}

fn cell(at: (f64, f64)) -> (i64, i64) {
    ((at.0 / CELL).floor() as i64, (at.1 / CELL).floor() as i64)
}

fn read(file: &str) -> Option<Streets> {
    if file.len() > MAX_BYTES {
        return None;
    }
    let (head, rows) = file.strip_suffix('\n')?.split_once('\n')?;
    let ["KRGWEGE", "1", south, west, north, east] = head.split('\t').collect::<Vec<_>>()[..] else {
        return None;
    };
    let ((south, west), (north, east)) = (place(south, west)?, place(north, east)?);
    if south > north || west > east || north - south > MAX_SIDE || east - west > MAX_SIDE {
        return None;
    }

    let mut seen = HashSet::new();
    let mut segments = Vec::new();
    for row in rows.split('\n') {
        let [key, way, name, points] = row.split('\t').collect::<Vec<_>>()[..] else {
            return None;
        };
        let line = points
            .split(';')
            .map(|at| at.split_once(',').and_then(|(lat, lon)| place(lat, lon)))
            .collect::<Option<Vec<_>>>()?;
        let inside = |&(lat, lon): &(f64, f64)| (south..=north).contains(&lat) && (west..=east).contains(&lon);
        if !WAYS.contains(&way)
            || !seen.insert(key_numbers(key)?)
            || line.len() < 2
            || !line.iter().all(inside)
            || length(&flat(&line, south)) > MAX_PIECE
        {
            return None;
        }
        segments.push(Segment { key: key.into(), name: (!name.is_empty()).then(|| name.into()), line });
    }
    Some(Streets { area: (south, west, north, east), segments })
}

pub(crate) fn place(lat: &str, lon: &str) -> Option<(f64, f64)> {
    let (lat, lon) = (lat.parse().ok()?, lon.parse().ok()?);
    ((-90.0..=90.0).contains(&lat) && (-180.0..=180.0).contains(&lon)).then_some((lat, lon))
}

fn key_numbers(key: &str) -> Option<[u64; 4]> {
    if key.contains('+') {
        return None;
    }
    let numbers = key.split(':').map(|n| n.parse().ok()).collect::<Option<Vec<u64>>>()?;
    <[u64; 4]>::try_from(numbers).ok().filter(|[_, a, b, _]| a <= b)
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::{Path, PathBuf};

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

    type Meters = Vec<(f64, f64)>;

    // erfundene Mitte 50.0/8.0, Fixtures rechnen von dort in Metern nach Osten und Norden
    const NORTH: f64 = 111_195.0;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        Runs { fixes: Vec<CaseFix> },
        Walked { runs: Vec<Meters>, streets: Vec<CaseSegment> },
        Trip { fixes: Vec<CaseFix>, streets: Vec<CaseSegment> },
        FirstDays { walks: Vec<(String, Vec<Meters>)>, streets: Vec<CaseSegment> },
        Streets { file: String },
    }

    /// (Sekunde, Ost, Nord, Genauigkeit)
    #[derive(Deserialize)]
    struct CaseFix(i64, f64, f64, f32);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseSegment {
        key: String,
        line: Meters,
    }

    fn east() -> f64 {
        NORTH * 50f64.to_radians().cos()
    }

    fn degrees(line: &[(f64, f64)]) -> Vec<(f64, f64)> {
        line.iter().map(|&(e, n)| (50.0 + n / NORTH, 8.0 + e / east())).collect()
    }

    fn meters(line: &[(f64, f64)]) -> Vec<(i64, i64)> {
        let whole = |meters: f64| meters.round() as i64;
        line.iter().map(|&(lat, lon)| (whole((lon - 8.0) * east()), whole((lat - 50.0) * NORTH))).collect()
    }

    fn fixes(points: &[CaseFix]) -> Vec<Fix> {
        let start = DateTime::from_timestamp(1_796_000_000, 0).unwrap();
        points
            .iter()
            .map(|&CaseFix(sec, e, n, accuracy)| {
                let (lat, lon) = degrees(&[(e, n)])[0];
                Fix { at: start + TimeDelta::seconds(sec), lat, lon, accuracy }
            })
            .collect()
    }

    fn net(segments: &[CaseSegment]) -> Vec<Segment> {
        segments.iter().map(|s| Segment { key: s.key.clone(), name: None, line: degrees(&s.line) }).collect()
    }

    fn all_degrees(runs: &[Meters]) -> Vec<Vec<(f64, f64)>> {
        runs.iter().map(|run| degrees(run)).collect()
    }

    fn run(call: Call) -> Value {
        match call {
            Call::Runs { fixes: points } => {
                json!(runs(&fixes(&points)).iter().map(|line| meters(line)).collect::<Vec<_>>())
            }
            Call::Walked { runs, streets } => json!(walked(&all_degrees(&runs), &net(&streets))),
            Call::Trip { fixes: points, streets } => json!(walked(&runs(&fixes(&points)), &net(&streets))),
            Call::FirstDays { walks, streets } => {
                let walks: Vec<Walk> =
                    walks.iter().map(|(on, runs)| Walk { day: day(on), runs: all_degrees(runs) }).collect();
                let first = first_days(&walks, &net(&streets));
                json!(first.iter().map(|(key, on)| (key, on.to_string())).collect::<Vec<_>>())
            }
            Call::Streets { file } => match streets(&file) {
                Ok(Streets { area, segments }) => {
                    let segments: Vec<_> = segments.iter().map(|s| json!([s.key, s.name, s.line])).collect();
                    json!({ "area": area, "segments": segments })
                }
                Err(BadFile) => Value::Null,
            },
        }
    }

    fn dir() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/walks")
    }

    fn sample() -> String {
        fs::read_to_string(dir().join("beispiel.kwg")).unwrap()
    }

    #[test]
    fn alle_fixtures() {
        let mut paths: Vec<_> = fs::read_dir(dir()).unwrap().map(|e| e.unwrap().path()).collect();
        paths.retain(|p| p.extension().is_some_and(|ext| ext == "json"));
        paths.sort();
        assert_eq!(paths.len(), 89);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "{} von {}\n{}", fails.len(), paths.len(), fails.join("\n"));
    }

    #[test]
    fn beispieldatei_mit_kuenstlichem_knoten() {
        let Streets { area, segments } = streets(&sample()).unwrap();
        assert_eq!(area, (0.01, 0.02, 0.0108, 0.0204));
        let short: Vec<_> = segments.iter().map(|s| (s.key.as_str(), s.name.as_deref(), s.line.len())).collect();
        assert_eq!(
            short,
            [("101:1:2:0", Some("Ahornweg"), 2), ("102:2:3:0", Some("Am Teich"), 2), ("102:2:3:1", Some("Am Teich"), 2)]
        );
        // bis kurz hinter den künstlichen Knoten gegangen
        let walk = vec![(0.01, 0.02), (0.01, 0.0204), (0.0105, 0.0204)];
        assert_eq!(walked(&[walk], &segments), ["101:1:2:0", "102:2:3:0"]);
    }

    const PLANNED: &str = "footway path pedestrian steps living_street residential unclassified service tertiary \
        tertiary_link secondary secondary_link primary primary_link track cycleway";

    #[test]
    fn jede_wegart() {
        for way in PLANNED.split(' ') {
            assert!(streets(&sample().replace("residential", way)).is_ok(), "{way}");
        }
    }

    #[test]
    fn datei_ueber_fuenf_megabyte() {
        let name_of = |len: usize| sample().replace("Ahornweg", &"a".repeat(len));
        let rest = name_of(0).len();
        assert!(streets(&name_of(5_000_000 - rest)).is_ok());
        assert_eq!(streets(&name_of(5_000_001 - rest)), Err(BadFile));
    }

    #[test]
    fn abgeschnitten_gilt_nur_an_einer_zeilengrenze() {
        let file = sample();
        for end in 0..file.len() {
            let whole_lines = file[..end].ends_with('\n') && file[..end].lines().count() > 1;
            assert_eq!(streets(&file[..end]).is_ok(), whole_lines, "nach {end} Bytes");
        }
    }

    #[test]
    fn verschoben_kommt_ueberall_dasselbe_heraus() {
        for shift in (0..200).step_by(7).map(f64::from) {
            let at = |line: [(f64, f64); 2]| degrees(&line.map(|(e, n)| (e + shift, n + shift)));
            let street = Segment { key: "1:1:2:0".into(), name: None, line: at([(0.0, 0.0), (50.0, 0.0)]) };
            for side in [-19.0, 19.0] {
                let near = at([(-1.0, side), (51.0, side)]);
                assert_eq!(walked(&[near], std::slice::from_ref(&street)), ["1:1:2:0"], "{shift} m, {side} m");
            }
        }
    }

    #[test]
    fn kein_veraendertes_zeichen_stuerzt_ab() {
        let file = sample();
        for at in 0..file.len() {
            for other in ["", "\t", "\n", ";", ",", ":", "-", ".", "9", "e", "ä"] {
                let broken = format!("{}{other}{}", &file[..at], &file[at + 1..]);
                if let Ok(net) = streets(&broken) {
                    walked(&[vec![(0.01, 0.02), (0.01, 0.0204)]], &net.segments);
                }
            }
        }
    }
}
