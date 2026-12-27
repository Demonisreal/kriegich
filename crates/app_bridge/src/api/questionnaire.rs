use domain::questionnaire;

use crate::api::motivation::parse_day;

/// `value` ist `None`, solange die Frage nicht beantwortet ist.
pub struct QValue {
    pub item: String,
    pub value: Option<u8>,
}

/// `total` gibt es nur, wenn alle gewerteten Fragen beantwortet sind.
pub struct QScore {
    pub complete: bool,
    pub total: Option<f32>,
    pub band: Option<String>,
}

/// `complete` heißt mit „Fertig“ beendet, `safety_max` ist der höchste an einer Sicherheitsfrage getippte Wert.
pub struct QAnswer {
    pub day: String,
    pub version: u32,
    pub values: Vec<QValue>,
    pub complete: bool,
    pub safety_max: Option<u8>,
}

pub struct QPoint {
    pub day: String,
    pub total: f32,
    pub band: Option<String>,
}

/// `safety` je Sicherheitsfrage: ID, letzte Antwort, höchste getippte Antwort.
pub struct QRow {
    pub day: String,
    pub complete: bool,
    pub total: Option<f32>,
    pub band: Option<String>,
    pub safety: Vec<(String, u8, u8)>,
}

/// `last` ist der App-Tag des letzten beendeten Ausfüllens.
pub struct DuePick {
    pub id: String,
    pub rhythm_days: u32,
    pub last: Option<String>,
}

fn to_values(values: Vec<QValue>) -> Vec<questionnaire::QValue> {
    values.into_iter().map(|v| questionnaire::QValue { item: v.item, value: v.value }).collect()
}

fn to_answers(answers: Vec<QAnswer>) -> Result<Vec<questionnaire::QAnswer>, String> {
    answers
        .into_iter()
        .map(|a| {
            Ok(questionnaire::QAnswer {
                day: parse_day(&a.day)?,
                version: a.version,
                values: to_values(a.values),
                complete: a.complete,
                safety_max: a.safety_max,
            })
        })
        .collect()
}

/// Prüft eine Bogen-Datei beim Laden, `json` ist überall der ganze Text der Datei.
pub fn questionnaire_check(json: String) -> Result<(), String> {
    questionnaire::parse(&json).map(|_| ())
}

pub fn questionnaire_score(json: String, values: Vec<QValue>) -> Result<QScore, String> {
    let q = questionnaire::score(&questionnaire::parse(&json)?, &to_values(values));
    Ok(QScore { complete: q.complete, total: q.total, band: q.band })
}

/// Für die Kurve: nach Tag, nur beendete der aktuellen Version.
pub fn questionnaire_series(json: String, answers: Vec<QAnswer>) -> Result<Vec<QPoint>, String> {
    let points = questionnaire::series(&questionnaire::parse(&json)?, &to_answers(answers)?);
    Ok(points.into_iter().map(|p| QPoint { day: p.day.to_string(), total: p.total, band: p.band }).collect())
}

/// Die letzten `last` nach Tag; nicht beendete und andere Versionen stehen ohne Punkte dabei.
pub fn questionnaire_pdf_rows(json: String, answers: Vec<QAnswer>, last: u32) -> Result<Vec<QRow>, String> {
    let rows = questionnaire::pdf_rows(&questionnaire::parse(&json)?, &to_answers(answers)?, last as usize);
    Ok(rows
        .into_iter()
        .map(|r| QRow { day: r.day.to_string(), complete: r.complete, total: r.total, band: r.band, safety: r.safety })
        .collect())
}

/// `last` für PHQ-9 und GAD-7 im Psychiater-PDF.
#[flutter_rust_bridge::frb(sync)]
pub fn psych_pdf_fills() -> u32 {
    domain::therapy::PDF_FILLS as u32
}

/// Wochen im Abschnitt Schlaf des Psychiater-PDFs.
#[flutter_rust_bridge::frb(sync)]
pub fn psych_pdf_sleep_weeks() -> u32 {
    domain::therapy::PDF_SLEEP_WEEKS as u32
}

/// `true` öffnet die Hilfe-Seite. Ein Fehler heißt nie „nein“, dann entscheidet Dart nach dem Feld `safety` der Datei.
#[flutter_rust_bridge::frb(sync)]
pub fn questionnaire_safety(json: String, item_id: String, value: u8, shown_max: u8) -> Result<bool, String> {
    let def = questionnaire::parse(&json)?;
    if !def.items.iter().any(|i| i.id == item_id) {
        return Err(format!("{}: Frage {item_id} gibt es nicht", def.id));
    }
    Ok(questionnaire::safety_hit(&def, &item_id, value, shown_max))
}

/// Höchstens ein Bogen je App-Tag, keiner neben einer anderen sichtbaren Vorschlagszeile.
#[flutter_rust_bridge::frb(sync)]
pub fn questionnaire_due(picks: Vec<DuePick>, today: String, others_visible: bool) -> Result<Option<String>, String> {
    let picks = picks
        .into_iter()
        .map(|p| {
            Ok(questionnaire::DuePick {
                id: p.id,
                rhythm_days: p.rhythm_days,
                last: p.last.as_deref().map(parse_day).transpose()?,
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    Ok(questionnaire::due(&picks, parse_day(&today)?, others_visible))
}

#[cfg(test)]
mod tests {
    use super::*;

    const PHQ9: &str = include_str!("../../../../app/test/assets/questionnaires/phq9.json");

    fn filled(day: &str, nine: u8, complete: bool, safety_max: Option<u8>) -> QAnswer {
        let value = |i: u8| QValue { item: i.to_string(), value: Some(if i == 9 { nine } else { 1 }) };
        QAnswer { day: day.into(), version: 1, values: (1..=9).map(value).collect(), complete, safety_max }
    }

    fn safety(json: &str, item: &str, value: u8, shown_max: u8) -> Result<bool, String> {
        questionnaire_safety(json.into(), item.into(), value, shown_max)
    }

    #[test]
    fn hilfe_seite_bei_frage_9() {
        assert_eq!(safety(PHQ9, "9", 0, 0), Ok(false));
        assert_eq!(safety(PHQ9, "9", 1, 0), Ok(true));
        assert_eq!(safety(PHQ9, "9", 1, 1), Ok(false));
        assert_eq!(safety(PHQ9, "9", 2, 1), Ok(true));
        assert_eq!(safety(PHQ9, "8", 3, 0), Ok(false));
    }

    #[test]
    fn hilfe_seite_nie_still_nein() {
        assert!(safety("{", "9", 3, 0).is_err());
        let ohne_regel = PHQ9.replace(r#"[{ "item": "9", "min": 1 }]"#, "[]");
        assert_eq!(safety(&ohne_regel, "9", 3, 0).unwrap_err(), "phq9: Frage 9 muss ab 1 Sicherheitsfrage sein");
        assert_eq!(safety(PHQ9, "09", 3, 0).unwrap_err(), "phq9: Frage 09 gibt es nicht");
    }

    #[test]
    fn punkte_kurve_und_pdf() {
        assert_eq!(questionnaire_check(PHQ9.into()), Ok(()));
        assert!(questionnaire_check("{}".into()).is_err());
        let q = questionnaire_score(PHQ9.into(), filled("2026-12-07", 0, true, None).values).unwrap();
        assert_eq!((q.complete, q.total), (true, Some(8.0)));

        let answers = || vec![filled("2026-12-21", 0, false, Some(2)), filled("2026-12-07", 1, true, Some(1))];
        let points = questionnaire_series(PHQ9.into(), answers()).unwrap();
        assert_eq!(points.iter().map(|p| (p.day.as_str(), p.total)).collect::<Vec<_>>(), [("2026-12-07", 9.0)]);
        let rows = questionnaire_pdf_rows(PHQ9.into(), answers(), 1).unwrap();
        assert_eq!((rows[0].day.as_str(), rows[0].complete, rows[0].total), ("2026-12-21", false, None));
        assert_eq!(rows[0].safety, [("9".to_string(), 0, 2)]);
        let bad = vec![filled("7.12.", 0, true, None)];
        assert_eq!(questionnaire_series(PHQ9.into(), bad).err().unwrap(), "ungültiger Tag: 7.12.");
    }

    #[test]
    fn faelliger_bogen() {
        let picks = |last: Option<&str>| {
            vec![
                DuePick { id: "phq9".into(), rhythm_days: 14, last: None },
                DuePick { id: "who5".into(), rhythm_days: 14, last: last.map(String::from) },
            ]
        };
        let due = |last, others| questionnaire_due(picks(last), "2026-12-21".into(), others);
        assert_eq!(due(None, false), Ok(Some("who5".into())));
        assert_eq!(due(Some("2026-12-20"), false), Ok(Some("phq9".into())));
        assert_eq!(due(None, true), Ok(None));
        assert_eq!(due(Some("gestern"), false).unwrap_err(), "ungültiger Tag: gestern");
    }
}
