use std::cmp::Reverse;
use std::collections::HashSet;

use chrono::NaiveDate;
use serde::de::IgnoredAny;
use serde::{Deserialize, Deserializer};

use crate::stats::mean;

pub const RHYTHM_MIN: u32 = 14;
pub const RHYTHM_MAX: u32 = 90;
pub const CORE_ORDER: [&str; 3] = ["who5", "phq9", "gad7"];

/// Die Regelfelder einer Bogen-Datei. Die Texte liest Dart, hier stehen sie nur, damit unbekannte Felder auffallen.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Definition {
    pub id: String,
    pub version: u32,
    pub rhythm_days: u32,
    #[serde(deserialize_with = "option_values")]
    pub options: Vec<u8>,
    pub items: Vec<ItemDef>,
    pub scoring: Scoring,
    pub range: (f32, f32),
    pub bands: Vec<Band>,
    pub bands_source: Option<String>,
    pub safety: Vec<SafetyRule>,
    #[serde(default, rename = "title")]
    _title: IgnoredAny,
    #[serde(default, rename = "about")]
    _about: IgnoredAny,
    #[serde(default, rename = "intro")]
    _intro: IgnoredAny,
    #[serde(default, rename = "timeframe")]
    _timeframe: IgnoredAny,
    #[serde(default, rename = "source")]
    _source: IgnoredAny,
}

/// `reverse` heißt umgepolt, ohne `scored` in der Datei ist die Frage gewertet.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ItemDef {
    pub id: String,
    #[serde(default)]
    pub reverse: bool,
    #[serde(default = "yes")]
    pub scored: bool,
    #[serde(default, rename = "text")]
    _text: IgnoredAny,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Scoring {
    Sum,
    Mean,
    SumTimes { factor: u32 },
}

/// Beide Grenzen gehören zum Band.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Band {
    pub min: f32,
    pub max: f32,
    pub label: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SafetyRule {
    pub item: String,
    pub min: u8,
}

/// `value` ist `None`, solange die Frage nicht beantwortet ist.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QValue {
    pub item: String,
    pub value: Option<u8>,
}

/// `total` gibt es nur, wenn alle gewerteten Fragen beantwortet sind.
#[derive(Debug, Clone, PartialEq)]
pub struct QScore {
    pub complete: bool,
    pub total: Option<f32>,
    pub band: Option<String>,
}

/// `complete` heißt mit „Fertig“ beendet, `safety_max` ist der höchste an einer Sicherheitsfrage getippte Wert.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QAnswer {
    pub day: NaiveDate,
    pub version: u32,
    pub values: Vec<QValue>,
    pub complete: bool,
    pub safety_max: Option<u8>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct QPoint {
    pub day: NaiveDate,
    pub total: f32,
    pub band: Option<String>,
}

/// `safety` je Sicherheitsfrage: ID, letzte Antwort, höchste getippte Antwort.
#[derive(Debug, Clone, PartialEq)]
pub struct QRow {
    pub day: NaiveDate,
    pub complete: bool,
    pub total: Option<f32>,
    pub band: Option<String>,
    pub safety: Vec<(String, u8, u8)>,
}

/// `last` ist der App-Tag des letzten beendeten Ausfüllens.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DuePick {
    pub id: String,
    pub rhythm_days: u32,
    pub last: Option<NaiveDate>,
}

fn yes() -> bool {
    true
}

fn option_values<'de, D: Deserializer<'de>>(de: D) -> Result<Vec<u8>, D::Error> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct OptionDef {
        value: u8,
        #[serde(default, rename = "label")]
        _label: IgnoredAny,
    }
    Ok(Vec::<OptionDef>::deserialize(de)?.into_iter().map(|o| o.value).collect())
}

pub fn parse(json: &str) -> Result<Definition, String> {
    let def: Definition = serde_json::from_str(json).map_err(|e| format!("Fragebogen nicht lesbar: {e}"))?;
    check(&def).map_err(|why| format!("{}: {why}", def.id))?;
    Ok(def)
}

fn check(def: &Definition) -> Result<(), String> {
    let mut steps = def.options.clone();
    steps.sort_unstable();
    if let Some(pair) = steps.windows(2).find(|pair| pair[0] == pair[1]) {
        return Err(format!("Antwortstufe {} doppelt", pair[0]));
    }
    let mut ids = HashSet::new();
    if let Some(twice) = def.items.iter().find(|i| !ids.insert(i.id.as_str())) {
        return Err(format!("Frage {} doppelt", twice.id));
    }
    if let Some(rule) = def.safety.iter().find(|r| !ids.contains(r.item.as_str())) {
        return Err(format!("Sicherheitsfrage {} gibt es nicht", rule.item));
    }
    // je Ausfüllen gibt es nur ein `shown_max`, eine zweite Frage würde Treffer der ersten schlucken
    if def.safety.len() > 1 {
        return Err("mehr als eine Sicherheitsfrage".into());
    }
    if def.id == "phq9" {
        // sonst bliebe die Hilfe-Seite zu, dann lieber gar kein PHQ-9
        if !def.safety.iter().any(|r| r.item == "9" && r.min == 1) {
            return Err("Frage 9 muss ab 1 Sicherheitsfrage sein".into());
        }
        if steps != [0, 1, 2, 3] {
            return Err(format!("Antwortstufen müssen 0, 1, 2, 3 sein: {steps:?}"));
        }
    }
    if !(RHYTHM_MIN..=RHYTHM_MAX).contains(&def.rhythm_days) {
        return Err(format!("Rhythmus außerhalb {RHYTHM_MIN}–{RHYTHM_MAX} Tage: {}", def.rhythm_days));
    }
    if score_range(def) != Some(def.range) {
        return Err(format!("Spanne {:?} passt nicht zu Antwortstufen und Wertung", def.range));
    }
    let mut bands: Vec<&Band> = def.bands.iter().collect();
    bands.sort_by(|a, b| a.min.total_cmp(&b.min));
    if let Some(b) = bands.iter().find(|b| b.min < def.range.0 || b.max < b.min || def.range.1 < b.max) {
        return Err(format!("Band „{}“ liegt außerhalb der Spanne", b.label));
    }
    if let Some(pair) = bands.windows(2).find(|pair| pair[1].min <= pair[0].max) {
        return Err(format!("Bänder „{}“ und „{}“ überlappen sich", pair[0].label, pair[1].label));
    }
    if !bands.is_empty() && def.bands_source.as_deref().is_none_or(|s| s.trim().is_empty()) {
        return Err("Bänder ohne Beleg".into());
    }
    Ok(())
}

/// Kleinste und größte Punktzahl, `None` ohne Antwortstufen oder ohne gewertete Frage.
fn score_range(def: &Definition) -> Option<(f32, f32)> {
    let scored = def.items.iter().filter(|i| i.scored).count();
    let ends = |v: u8| total(def.scoring, &vec![u32::from(v); scored]);
    Some((ends(*def.options.iter().min()?)?, ends(*def.options.iter().max()?)?))
}

fn total(scoring: Scoring, points: &[u32]) -> Option<f32> {
    let avg = mean(points.iter().copied())?;
    let sum = points.iter().sum::<u32>() as f32;
    Some(match scoring {
        Scoring::Sum => sum,
        Scoring::Mean => avg as f32,
        Scoring::SumTimes { factor } => sum * factor as f32,
    })
}

fn answer(values: &[QValue], item: &str) -> Option<u8> {
    values.iter().find(|v| v.item == item)?.value
}

pub fn score(def: &Definition, values: &[QValue]) -> QScore {
    let ends = def.options.iter().min().zip(def.options.iter().max());
    let points: Option<Vec<u32>> = def
        .items
        .iter()
        .filter(|i| i.scored)
        .map(|i| {
            // ein Wert, den es im Bogen nicht gibt, gilt als nicht beantwortet
            let v = answer(values, &i.id).filter(|v| def.options.contains(v))?;
            let (min, max) = ends?;
            Some(if i.reverse { u32::from(*max) + u32::from(*min) - u32::from(v) } else { v.into() })
        })
        .collect();
    let total = points.and_then(|p| total(def.scoring, &p));
    let band = total.and_then(|t| def.bands.iter().find(|b| b.min <= t && t <= b.max)).map(|b| b.label.clone());
    QScore { complete: total.is_some(), total, band }
}

/// Punktzahl eines beendeten Ausfüllens, eine andere Version hat keine.
fn finished(def: &Definition, a: &QAnswer) -> Option<QScore> {
    (a.complete && a.version == def.version).then(|| score(def, &a.values))
}

/// Für die Kurve: nach Tag, ohne nicht beendete und ohne andere Versionen.
pub fn series(def: &Definition, answers: &[QAnswer]) -> Vec<QPoint> {
    let mut points: Vec<QPoint> = answers
        .iter()
        .filter_map(|a| {
            let q = finished(def, a)?;
            Some(QPoint { day: a.day, total: q.total?, band: q.band })
        })
        .collect();
    points.sort_by_key(|p| p.day);
    points
}

/// Die letzten `last` nach Tag, auch nicht beendete und andere Versionen, dann ohne Punkte.
pub fn pdf_rows(def: &Definition, answers: &[QAnswer], last: usize) -> Vec<QRow> {
    let mut answers: Vec<&QAnswer> = answers.iter().collect();
    answers.sort_by_key(|a| a.day);
    answers[answers.len().saturating_sub(last)..]
        .iter()
        .map(|a| {
            let q = finished(def, a);
            QRow {
                day: a.day,
                complete: a.complete,
                total: q.as_ref().and_then(|q| q.total),
                band: q.and_then(|q| q.band),
                safety: def
                    .safety
                    .iter()
                    .filter_map(|r| {
                        // ohne letzte Antwort zählt die höchste getippte, sonst fehlte sie im PDF
                        let v = answer(&a.values, &r.item).or(a.safety_max)?;
                        Some((r.item.clone(), v, a.safety_max.map_or(v, |max| max.max(v))))
                    })
                    .collect(),
            }
        })
        .collect()
}

/// Öffnet die Hilfe-Seite. `shown_max` ist die höchste Antwort, zu der sie in diesem Ausfüllen schon kam, sonst 0.
pub fn safety_hit(def: &Definition, item_id: &str, value: u8, shown_max: u8) -> bool {
    value > shown_max && def.safety.iter().any(|r| r.item == item_id && value >= r.min)
}

/// Der am längsten überfällige Bogen. Keiner neben anderen Vorschlagszeilen und höchstens einer je App-Tag.
pub fn due(picks: &[DuePick], today: NaiveDate, others_visible: bool) -> Option<String> {
    if others_visible || picks.iter().any(|p| p.last == Some(today)) {
        return None;
    }
    let overdue = |p: &DuePick| p.last.map_or(i64::MAX, |last| (today - last).num_days() - i64::from(p.rhythm_days));
    let rank = |p: &DuePick| CORE_ORDER.iter().position(|id| *id == p.id).unwrap_or(CORE_ORDER.len());
    picks
        .iter()
        .filter(|p| overdue(p) >= 0)
        .min_by_key(|p| (Reverse(overdue(p)), rank(p), &p.id))
        .map(|p| p.id.clone())
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::fs;
    use std::path::{Path, PathBuf};
    use std::time::Instant;

    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;
    use crate::stats::tests::close;

    const BOEGEN: &str = "../../app/test/assets/questionnaires";

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        definition: Value,
        call: String,
        args: CaseArgs,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseArgs {
        #[serde(default)]
        values: BTreeMap<String, Option<u8>>,
        #[serde(default)]
        answers: Vec<CaseAnswer>,
        #[serde(default)]
        last: usize,
    }

    /// `answers` wie in der DB: Frage-ID auf Wert, `null` ist unbeantwortet.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseAnswer {
        day: String,
        version: u32,
        answers: BTreeMap<String, Option<u8>>,
        complete: bool,
        safety_max: Option<u8>,
    }

    fn values(by_id: &BTreeMap<String, Option<u8>>) -> Vec<QValue> {
        by_id.iter().map(|(item, value)| QValue { item: item.clone(), value: *value }).collect()
    }

    impl CaseAnswer {
        fn answer(&self) -> QAnswer {
            QAnswer {
                day: day(&self.day),
                version: self.version,
                values: values(&self.answers),
                complete: self.complete,
                safety_max: self.safety_max,
            }
        }
    }

    fn json_files(dir: &str) -> Vec<PathBuf> {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join(dir);
        let mut paths: Vec<_> = fs::read_dir(&dir)
            .unwrap()
            .map(|e| e.unwrap().path())
            .filter(|p| p.extension().is_some_and(|ext| ext == "json"))
            .collect();
        paths.sort();
        paths
    }

    #[test]
    fn alle_fixtures() {
        let paths = json_files("fixtures/questionnaire");
        assert_eq!(paths.len(), 14);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let def = parse(&case.definition.to_string()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let answers: Vec<QAnswer> = case.args.answers.iter().map(CaseAnswer::answer).collect();
            let got = match case.call.as_str() {
                "score" => {
                    let q = score(&def, &values(&case.args.values));
                    json!({ "complete": q.complete, "total": q.total, "band": q.band })
                }
                "series" => series(&def, &answers)
                    .iter()
                    .map(|p| json!({ "day": p.day.to_string(), "total": p.total, "band": p.band }))
                    .collect(),
                "pdf_rows" => pdf_rows(&def, &answers, case.args.last)
                    .iter()
                    .map(|r| json!({
                        "day": r.day.to_string(), "complete": r.complete, "total": r.total, "band": r.band,
                        "safety": r.safety,
                    }))
                    .collect(),
                other => panic!("{name}: unbekannter Aufruf {other}"),
            };
            if !close(&got, &case.expect) {
                fails.push(format!("{name} ({}): ist {got}, erwartet {}", case.fall, case.expect));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn alle_boegen_laden() {
        let mut ids = Vec::new();
        for path in json_files(BOEGEN) {
            let def = parse(&fs::read_to_string(&path).unwrap()).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
            // an der ID hängt die Pflicht zur Sicherheitsfrage
            assert_eq!(path.file_stem().unwrap().to_str(), Some(def.id.as_str()));
            ids.push(def.id);
        }
        for core in ["who5", "phq9", "gad7"] {
            assert!(ids.iter().any(|id| id == core), "{core} fehlt");
        }
    }

    /// Form wie PHQ-9: neun gewertete Fragen 0 bis 3 und eine Zusatzfrage
    fn phq9() -> Value {
        let mut items: Vec<Value> =
            (1..=9).map(|i| json!({ "id": i.to_string(), "text": format!("Frage {i}") })).collect();
        items.push(json!({ "id": "10", "text": "Frage 10", "scored": false }));
        json!({
            "id": "phq9",
            "version": 1,
            "title": "Form",
            "rhythm_days": 14,
            "options": (0..=3).map(|v| json!({ "value": v, "label": format!("Stufe {v}") })).collect::<Vec<_>>(),
            "items": items,
            "scoring": { "kind": "sum" },
            "range": [0, 27],
            "bands": [],
            "bands_source": null,
            "safety": [{ "item": "9", "min": 1 }],
        })
    }

    fn def() -> Definition {
        parse(&phq9().to_string()).unwrap()
    }

    fn with(field: &str, to: Value) -> Result<Definition, String> {
        let mut form = phq9();
        form[field] = to;
        parse(&form.to_string())
    }

    fn with_bands(bands: &[(f32, f32)], source: Value) -> Result<Definition, String> {
        let mut form = phq9();
        form["bands"] = bands.iter().map(|(min, max)| json!({ "min": min, "max": max, "label": "x" })).collect();
        form["bands_source"] = source;
        parse(&form.to_string())
    }

    #[test]
    fn datei_mit_regelfeldern() {
        let def = def();
        assert_eq!(def.options, [0, 1, 2, 3]);
        assert_eq!(def.items.iter().filter(|i| i.scored).count(), 9);
        assert!(def.items.iter().all(|i| !i.reverse));
        let mut form = phq9();
        form["scoring"] = json!({ "kind": "sum_times", "factor": 4 });
        form["range"] = json!([0, 108]);
        assert_eq!(parse(&form.to_string()).unwrap().scoring, Scoring::SumTimes { factor: 4 });
    }

    #[test]
    fn unlesbare_dateien() {
        assert!(parse("{").unwrap_err().starts_with("Fragebogen nicht lesbar"));
        assert!(with("scoring", json!({ "kind": "median" })).is_err());
        let mut form = phq9();
        form.as_object_mut().unwrap().remove("safety");
        assert!(parse(&form.to_string()).unwrap_err().contains("safety"));
    }

    #[test]
    fn fragen_und_sicherheitsfragen() {
        let mut form = phq9();
        form["items"][3]["id"] = json!("3");
        assert_eq!(parse(&form.to_string()).unwrap_err(), "phq9: Frage 3 doppelt");
        let unknown = with("safety", json!([{ "item": "12", "min": 1 }]));
        assert_eq!(unknown.unwrap_err(), "phq9: Sicherheitsfrage 12 gibt es nicht");
        let two = with("safety", json!([{ "item": "9", "min": 1 }, { "item": "8", "min": 1 }]));
        assert_eq!(two.unwrap_err(), "phq9: mehr als eine Sicherheitsfrage");
    }

    fn steps(values: &[u8]) -> Value {
        values.iter().map(|v| json!({ "value": v, "label": "x" })).collect()
    }

    #[test]
    fn antwortstufen_nicht_doppelt() {
        // in jedem Bogen, auch wenn die Spanne passt
        let mut form = phq9();
        form["id"] = json!("gad7");
        form["options"] = steps(&[0, 1, 1, 3]);
        assert_eq!(parse(&form.to_string()).unwrap_err(), "gad7: Antwortstufe 1 doppelt");
    }

    #[test]
    fn phq9_nur_mit_stufen_0_bis_3() {
        for values in [&[0, 1, 3][..], &[0, 1, 2, 3, 4], &[1, 2, 3, 4], &[0, 3]] {
            assert!(with("options", steps(values)).unwrap_err().contains("0, 1, 2, 3"), "{values:?}");
        }
        assert!(with("options", steps(&[3, 2, 1, 0])).is_ok());
    }

    #[test]
    fn unbekannte_felder_fallen_auf() {
        let places = ["", "/items/0", "/options/0", "/bands/0", "/safety/0", "/scoring"];
        for place in places {
            let mut form = phq9();
            form["id"] = json!("form");
            form["scoring"] = json!({ "kind": "sum_times", "factor": 1 });
            form["bands"] = json!([{ "min": 0, "max": 4, "label": "x" }]);
            form["bands_source"] = json!("Manual");
            assert!(parse(&form.to_string()).is_ok());
            form.pointer_mut(place).unwrap()["reversed"] = json!(true);
            let why = parse(&form.to_string()).unwrap_err();
            assert!(why.contains("unknown field `reversed`"), "{place}: {why}");
        }
    }

    #[test]
    fn phq9_nur_mit_frage_9_ab_1() {
        let why = "phq9: Frage 9 muss ab 1 Sicherheitsfrage sein";
        assert_eq!(with("safety", json!([])).unwrap_err(), why);
        assert_eq!(with("safety", json!([{ "item": "8", "min": 1 }])).unwrap_err(), why);
        assert_eq!(with("safety", json!([{ "item": "9", "min": 2 }])).unwrap_err(), why);
        let mut other = phq9();
        other["id"] = json!("gad7");
        other["safety"] = json!([]);
        assert!(parse(&other.to_string()).is_ok());
    }

    #[test]
    fn rhythmus_14_bis_90_tage() {
        for (days, ok) in [(13, false), (14, true), (90, true), (91, false)] {
            assert_eq!(with("rhythm_days", json!(days)).is_ok(), ok, "{days}");
        }
    }

    #[test]
    fn spanne_passt_zu_stufen_und_wertung() {
        // 30 wäre es mit der Zusatzfrage
        for range in [json!([0, 30]), json!([1, 27]), json!([0, 26])] {
            assert!(with("range", range.clone()).unwrap_err().contains("Spanne"), "{range}");
        }
        for scoring in [json!({ "kind": "mean" }), json!({ "kind": "sum_times", "factor": 4 })] {
            assert!(with("scoring", scoring).unwrap_err().contains("Spanne"));
        }
        let mut form = phq9();
        form["id"] = json!("form");
        form["options"] = json!([]);
        assert!(parse(&form.to_string()).unwrap_err().contains("Spanne"));
        let mut form = phq9();
        form["scoring"] = json!({ "kind": "mean" });
        form["range"] = json!([0, 3]);
        assert!(parse(&form.to_string()).is_ok());
    }

    #[test]
    fn baender_mit_beleg_in_der_spanne_ohne_ueberlappung() {
        let source = json!("Manual, S. 5");
        assert!(with_bands(&[(5.0, 9.0), (0.0, 4.0), (10.0, 27.0)], source.clone()).is_ok());
        for bands in [[(0.0, 4.0), (4.0, 9.0)], [(5.0, 9.0), (0.0, 20.0)]] {
            assert!(with_bands(&bands, source.clone()).unwrap_err().contains("überlappen"), "{bands:?}");
        }
        for band in [(-1.0, 4.0), (20.0, 28.0), (9.0, 5.0)] {
            assert!(with_bands(&[band], source.clone()).unwrap_err().contains("außerhalb"), "{band:?}");
        }
        for none in [json!(null), json!(" ")] {
            assert_eq!(with_bands(&[(0.0, 4.0)], none).unwrap_err(), "phq9: Bänder ohne Beleg");
        }
    }

    #[test]
    fn hilfe_seite_je_antwort_und_schon_gezeigter() {
        let def = def();
        for shown in 0..=3 {
            for value in 0..=3 {
                assert_eq!(safety_hit(&def, "9", value, shown), value > shown, "Antwort {value}, gezeigt {shown}");
            }
        }
        for item in ["1", "8", "10", "99"] {
            assert!((0..=3).all(|value| !safety_hit(&def, item, value, 0)), "Frage {item}");
        }
    }

    #[test]
    fn hilfe_seite_in_jeder_reihenfolge() {
        let def = def();
        // wie der Bogen: nach einem Treffer gilt der getippte Wert als gezeigt
        let opened = |taps: &[u8]| {
            let mut shown = 0;
            let hits = taps.iter().map(|&value| {
                let hit = safety_hit(&def, "9", value, shown);
                if hit {
                    shown = value;
                }
                hit
            });
            hits.collect::<Vec<bool>>()
        };
        for (taps, want) in [
            (&[0][..], &[false][..]),
            (&[1], &[true]),
            (&[2], &[true]),
            (&[3], &[true]),
            (&[0, 1], &[false, true]),
            (&[1, 1], &[true, false]),
            (&[1, 2], &[true, true]),
            (&[2, 1], &[true, false]),
            (&[2, 1, 3], &[true, false, true]),
            (&[2, 1, 2], &[true, false, false]),
            (&[1, 0, 1], &[true, false, false]),
            (&[3, 0, 3], &[true, false, false]),
        ] {
            assert_eq!(opened(taps), want, "{taps:?}");
        }
    }

    #[test]
    fn hilfe_seite_erst_ab_min() {
        let mut def = def();
        def.safety[0].min = 2;
        assert!(!safety_hit(&def, "9", 1, 0));
        assert!(safety_hit(&def, "9", 2, 0));
    }

    fn same(value: u8) -> Vec<QValue> {
        (1..=9).map(|i| QValue { item: i.to_string(), value: Some(value) }).collect()
    }

    #[test]
    fn fremde_werte_und_fragen_zaehlen_nicht() {
        let def = def();
        let mut answers = same(1);
        answers.push(QValue { item: "99".into(), value: Some(3) });
        assert_eq!(score(&def, &answers).total, Some(9.0));
        answers[0].value = Some(7);
        assert_eq!(score(&def, &answers), QScore { complete: false, total: None, band: None });
    }

    #[test]
    fn hoechste_antwort_auch_ohne_safety_max() {
        let filled = |safety_max| QAnswer {
            day: day("2026-12-07"),
            version: 1,
            values: same(2),
            complete: true,
            safety_max,
        };
        for (safety_max, want) in [(None, 2), (Some(1), 2), (Some(3), 3)] {
            assert_eq!(pdf_rows(&def(), &[filled(safety_max)], 4)[0].safety, [("9".to_string(), 2, want)]);
        }
        for (safety_max, want) in [(None, vec![]), (Some(2), vec![("9".to_string(), 2, 2)])] {
            let mut open = QAnswer { complete: false, ..filled(safety_max) };
            open.values.retain(|v| v.item != "9");
            assert_eq!(pdf_rows(&def(), &[open.clone()], 4)[0].safety, want);
            open.values.push(QValue { item: "9".into(), value: None });
            assert_eq!(pdf_rows(&def(), &[open], 4)[0].safety, want);
        }
    }

    fn pick(id: &str, last: Option<&str>) -> DuePick {
        DuePick { id: id.into(), rhythm_days: 14, last: last.map(day) }
    }

    fn due_on(today: &str, picks: &[DuePick]) -> Option<String> {
        due(picks, day(today), false)
    }

    #[test]
    fn kern_verteilt_sich_auf_drei_tage() {
        let mut picks = [pick("gad7", None), pick("phq9", None), pick("who5", None)];
        assert_eq!(due(&picks, day("2026-12-07"), true), None);
        for round in [["2026-12-07", "2026-12-08", "2026-12-09"], ["2026-12-21", "2026-12-22", "2026-12-23"]] {
            for (today, id) in round.into_iter().zip(["who5", "phq9", "gad7"]) {
                assert_eq!(due_on(today, &picks).as_deref(), Some(id), "{today}");
                picks.iter_mut().find(|p| p.id == id).unwrap().last = Some(day(today));
                assert_eq!(due_on(today, &picks), None, "zweiter Bogen am {today}");
            }
            assert_eq!(due_on("2026-12-10", &picks), None);
        }
    }

    #[test]
    fn am_laengsten_ueberfaellig_zuerst() {
        let today = "2026-12-21";
        assert_eq!(due_on(today, &[pick("who5", Some("2026-12-08"))]), None);
        assert_eq!(due_on(today, &[pick("who5", Some("2026-12-07"))]).as_deref(), Some("who5"));
        let late = [pick("who5", Some("2026-12-06")), pick("gad7", Some("2026-12-05"))];
        assert_eq!(due_on(today, &late).as_deref(), Some("gad7"));
        // 30 Tage her bei Rhythmus 30 ist weniger überfällig als 15 bei 14
        let monthly = DuePick { rhythm_days: 30, ..pick("pss10", Some("2026-11-21")) };
        assert_eq!(due_on(today, &[monthly, late[0].clone()]).as_deref(), Some("who5"));
        assert_eq!(due_on(today, &[late[1].clone(), pick("wsas", None)]).as_deref(), Some("wsas"));
        assert_eq!(due_on(today, &[pick("wsas", None), pick("pss10", None)]).as_deref(), Some("pss10"));
        assert_eq!(due_on(today, &[pick("pss10", None), pick("gad7", None)]).as_deref(), Some("gad7"));
        assert_eq!(due_on(today, &[]), None);
    }

    #[test]
    fn boegen_bleiben_schnell() {
        // grob, im Debug-Build; die Bridge liest die Datei bei jedem Aufruf neu
        let text = phq9().to_string();
        let t0 = Instant::now();
        assert!(safety_hit(&parse(&text).unwrap(), "9", 1, 0));
        assert!(t0.elapsed().as_millis() < 10, "{:?}", t0.elapsed());

        let filled: Vec<QAnswer> = day("2026-01-01")
            .iter_days()
            .step_by(14)
            .take(30)
            .map(|d| QAnswer { day: d, version: 1, values: same(2), complete: true, safety_max: Some(2) })
            .collect();
        let t0 = Instant::now();
        assert_eq!(series(&parse(&text).unwrap(), &filled).len(), 30);
        assert!(t0.elapsed().as_millis() < 50, "{:?}", t0.elapsed());
    }
}
