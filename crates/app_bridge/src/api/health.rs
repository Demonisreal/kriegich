use domain::health;

use crate::api::tasks::parse_day;

pub struct CheckupFact {
    pub id: String,
    pub last: Option<String>,
    pub months: Option<u16>,
    pub next: Option<String>,
    pub quiet_until: Option<String>,
}

fn read(c: CheckupFact) -> Result<health::Checkup, String> {
    let day = |text: Option<String>| text.as_deref().map(parse_day).transpose();
    Ok(health::Checkup {
        id: c.id,
        last: day(c.last)?,
        months: c.months,
        next: day(c.next)?,
        quiet_until: day(c.quiet_until)?,
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn due_on(checkup: CheckupFact) -> Result<Option<String>, String> {
    Ok(health::due_on(&read(checkup)?).map(|d| d.to_string()))
}

/// Die `id` des Eintrags, der sich ab 28 Tagen vorher meldet.
#[flutter_rust_bridge::frb(sync)]
pub fn next_checkup(all: Vec<CheckupFact>, today: String) -> Result<Option<String>, String> {
    let all = all.into_iter().map(read).collect::<Result<Vec<_>, _>>()?;
    Ok(health::next_checkup(&all, parse_day(&today)?))
}

pub enum LabSign {
    Below,
    Above,
}

/// Ohne `value` und mit leerem `either` ist es Text.
pub struct LabReading {
    pub sign: Option<LabSign>,
    pub value: Option<f64>,
    /// `1.200`: 1200 und 1,2
    pub either: Vec<f64>,
}

#[flutter_rust_bridge::frb(sync)]
pub fn reading(raw: String) -> LabReading {
    let (sign, value, either) = match health::reading(&raw) {
        health::Reading::Number { sign, value } => (sign, Some(value), vec![]),
        health::Reading::Unclear(joined, parted) => (None, None, vec![joined, parted]),
        health::Reading::Text => (None, None, vec![]),
    };
    let sign = sign.map(|s| match s {
        health::Sign::Below => LabSign::Below,
        health::Sign::Above => LabSign::Above,
    });
    LabReading { sign, value, either }
}

pub struct DatedText {
    pub day: String,
    pub text: String,
}

pub struct LabMark {
    pub day: String,
    pub text: String,
    pub med_change: bool,
}

#[flutter_rust_bridge::frb(sync)]
pub fn timeline(values: Vec<DatedText>, changes: Vec<DatedText>) -> Result<Vec<LabMark>, String> {
    let dated = |rows: Vec<DatedText>| {
        rows.into_iter().map(|r| Ok((parse_day(&r.day)?, r.text))).collect::<Result<Vec<_>, String>>()
    };
    let marks = health::timeline(&dated(values)?, &dated(changes)?).into_iter().map(|(day, mark)| {
        let (text, med_change) = match mark {
            health::Mark::Value(text) => (text, false),
            health::Mark::MedChange(text) => (text, true),
        };
        LabMark { day: day.to_string(), text, med_change }
    });
    Ok(marks.collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dentist(last: &str, next: Option<&str>, quiet_until: Option<&str>) -> CheckupFact {
        CheckupFact {
            id: "z".into(),
            last: Some(last.into()),
            months: Some(6),
            next: next.map(Into::into),
            quiet_until: quiet_until.map(Into::into),
        }
    }

    #[test]
    fn jedes_feld_kommt_an_seinem_platz_an() {
        let due = |next| due_on(dentist("2026-08-31", next, None)).unwrap();
        assert_eq!(due(None).as_deref(), Some("2027-02-28"));
        assert_eq!(due(Some("2027-01-14")).as_deref(), Some("2027-01-14"));
        let asked = |quiet, today: &str| {
            next_checkup(vec![dentist("2026-07-14", None, quiet)], today.into()).unwrap()
        };
        assert_eq!(asked(None, "2026-12-16"), None);
        assert_eq!(asked(None, "2026-12-17").as_deref(), Some("z"));
        assert_eq!(asked(Some("2027-02-09"), "2027-02-08"), None);
        assert_eq!(asked(Some("2027-02-09"), "2027-02-09").as_deref(), Some("z"));
    }

    #[test]
    fn kaputter_tag_kommt_als_fehler_an() {
        assert_eq!(due_on(dentist("neulich", None, None)).err().unwrap(), "kein Datum: neulich");
    }

    #[test]
    fn werte_kommen_mit_vorzeichen_und_beiden_lesarten_an() {
        let below = reading("<0,5".into());
        assert!(matches!(below.sign, Some(LabSign::Below)));
        assert_eq!(below.value, Some(0.5));
        assert!(matches!(reading("> 60".into()).sign, Some(LabSign::Above)));
        let unclear = reading("1.200".into());
        assert_eq!((unclear.value, unclear.either), (None, vec![1200.0, 1.2]));
        let text = reading("negativ".into());
        assert_eq!((text.value, text.either), (None, vec![]));
    }

    #[test]
    fn eine_aenderung_bleibt_als_solche_erkennbar() {
        let dated = |day: &str, text: &str| DatedText { day: day.into(), text: text.into() };
        let marks = timeline(vec![dated("2026-07-14", "42")], vec![dated("2026-07-13", "Mittel A")]).unwrap();
        let seen: Vec<_> = marks.iter().map(|m| (m.day.as_str(), m.text.as_str(), m.med_change)).collect();
        assert_eq!(seen, [("2026-07-14", "42", false), ("2026-07-13", "Mittel A", true)]);
        assert!(timeline(vec![dated("neulich", "42")], vec![]).is_err());
    }
}
