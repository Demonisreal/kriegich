use chrono::NaiveDate;
use domain::away;
use domain::repeat::{self, Due, Repeat};

pub enum RepeatKind {
    Once,
    Daily,
    Weekdays,
    PerWeek,
    EveryNDays,
    Loose,
}

/// `weekdays`: Bit 0 = Montag … Bit 6 = Sonntag, nur bei `Weekdays`. `per_week` nur bei `PerWeek`, `every_n` (2 bis 90) nur bei `EveryNDays` und `Loose`.
pub struct RepeatRule {
    pub kind: RepeatKind,
    pub weekdays: u8,
    pub per_week: u8,
    pub every_n: u16,
}

pub enum DueState {
    Open,
    Done,
    NotToday,
}

/// `next_day` gibt es nur bei `EveryNDays` und bei verschobenen Aufgaben.
pub struct DueInfo {
    pub due: DueState,
    pub last_done: Option<String>,
    pub next_day: Option<String>,
    pub put_away: bool,
}

/// Ab `from_day` nicht fällig, an `to_day` wieder dran, ohne `to_day` weggelegt.
#[derive(Debug, Clone, PartialEq)]
pub struct Away {
    pub from_day: String,
    pub to_day: Option<String>,
}

/// Ohne `row` und `was` ist `now` eine neue Zeile, sonst zählt `row` in der übergebenen Liste.
#[derive(Debug, PartialEq)]
pub struct Shift {
    pub row: Option<u32>,
    pub now: Away,
    pub was: Option<Away>,
}

pub(crate) fn parse_day(s: &str) -> Result<NaiveDate, String> {
    s.parse().map_err(|_| format!("kein Datum: {s}"))
}

pub(crate) fn to_repeat(rule: &RepeatRule) -> Result<Repeat, String> {
    Ok(match rule.kind {
        RepeatKind::Once => Repeat::Once,
        RepeatKind::Daily => Repeat::Daily,
        RepeatKind::Weekdays => Repeat::Weekdays(rule.weekdays),
        RepeatKind::PerWeek => Repeat::PerWeek(rule.per_week),
        RepeatKind::EveryNDays if (2..=90).contains(&rule.every_n) => Repeat::EveryNDays(rule.every_n),
        RepeatKind::Loose if (2..=90).contains(&rule.every_n) => Repeat::Loose(rule.every_n),
        RepeatKind::EveryNDays | RepeatKind::Loose => return Err(format!("alle {} Tage geht nicht, erlaubt sind 2 bis 90", rule.every_n)),
    })
}

pub(crate) fn to_aways(aways: &[Away]) -> Result<Vec<away::Away>, String> {
    aways
        .iter()
        .map(|a| Ok(away::Away { from: parse_day(&a.from_day)?, to: a.to_day.as_deref().map(parse_day).transpose()? }))
        .collect()
}

fn from_away(a: away::Away) -> Away {
    Away { from_day: a.from.to_string(), to_day: a.to.map(|d| d.to_string()) }
}

fn from_shifts(steps: Vec<away::Shift>) -> Vec<Shift> {
    steps
        .into_iter()
        .map(|step| match step {
            away::Shift::New(now) => Shift { row: None, now: from_away(now), was: None },
            away::Shift::Moved { row, now, was } => {
                Shift { row: Some(row as u32), now: from_away(now), was: Some(from_away(was)) }
            }
        })
        .collect()
}

fn due_state(due: Due) -> DueState {
    match due {
        Due::Open => DueState::Open,
        Due::Done => DueState::Done,
        Due::NotToday => DueState::NotToday,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn due_info(
    rule: RepeatRule,
    start: String,
    day: String,
    done: Vec<String>,
    aways: Vec<Away>,
) -> Result<DueInfo, String> {
    let rep = to_repeat(&rule)?;
    let done = done.iter().map(|d| parse_day(d)).collect::<Result<Vec<_>, _>>()?;
    let info = away::due_info(rep, parse_day(&start)?, parse_day(&day)?, &done, &to_aways(&aways)?);
    Ok(DueInfo {
        due: due_state(info.due),
        last_done: info.last_done.map(|d| d.to_string()),
        next_day: info.next_day.map(|d| d.to_string()),
        put_away: info.put_away,
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn can_shift(rule: RepeatRule) -> Result<bool, String> {
    Ok(away::can_shift(to_repeat(&rule)?))
}

/// „Verschieben“ auf `to_day`, ohne `to_day` „Weglegen“. `aways` sind alle lebenden Zeilen der Aufgabe.
#[flutter_rust_bridge::frb(sync)]
pub fn shift(aways: Vec<Away>, today: String, to_day: Option<String>) -> Result<Vec<Shift>, String> {
    let to = to_day.as_deref().map(parse_day).transpose()?;
    Ok(from_shifts(away::shift(&to_aways(&aways)?, parse_day(&today)?, to)))
}

/// Leer, wenn nichts verschoben ist.
#[flutter_rust_bridge::frb(sync)]
pub fn fetch_back(aways: Vec<Away>, today: String) -> Result<Vec<Shift>, String> {
    Ok(from_shifts(away::fetch_back(&to_aways(&aways)?, parse_day(&today)?)))
}

#[flutter_rust_bridge::frb(sync)]
pub fn step_period(rule: RepeatRule, day: String, done: Vec<String>) -> Result<String, String> {
    let done = done.iter().map(|d| parse_day(d)).collect::<Result<Vec<_>, _>>()?;
    Ok(repeat::step_period(to_repeat(&rule)?, parse_day(&day)?, &done))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn every(n: u16) -> RepeatRule {
        RepeatRule { kind: RepeatKind::EveryNDays, weekdays: 0, per_week: 0, every_n: n }
    }

    #[test]
    fn alle_n_tage_nur_von_2_bis_90() {
        assert_eq!(to_repeat(&every(1)).err().unwrap(), "alle 1 Tage geht nicht, erlaubt sind 2 bis 90");
        assert!(to_repeat(&every(0)).is_err());
        assert!(to_repeat(&every(91)).is_err());
        assert_eq!(to_repeat(&every(2)), Ok(Repeat::EveryNDays(2)));
        assert_eq!(to_repeat(&every(90)), Ok(Repeat::EveryNDays(90)));
    }

    #[test]
    fn bei_gelegenheit_mit_demselben_rhythmus() {
        let loose = |n| RepeatRule { kind: RepeatKind::Loose, ..every(n) };
        assert!(to_repeat(&loose(1)).is_err());
        assert!(to_repeat(&loose(91)).is_err());
        assert_eq!(to_repeat(&loose(2)), Ok(Repeat::Loose(2)));
        assert_eq!(to_repeat(&loose(90)), Ok(Repeat::Loose(90)));
    }

    #[test]
    fn due_info_tage_als_text() {
        let info = due_info(every(7), "2026-11-01".into(), "2026-12-02".into(), vec!["2026-11-30".into()], vec![]).unwrap();
        assert!(matches!(info.due, DueState::NotToday));
        assert_eq!(info.last_done.as_deref(), Some("2026-11-30"));
        assert_eq!(info.next_day.as_deref(), Some("2026-12-07"));
    }

    #[test]
    fn ungueltige_regel_kommt_als_fehler_an() {
        assert!(due_info(every(1), "2026-12-01".into(), "2026-12-02".into(), vec![], vec![]).is_err());
        assert!(step_period(every(1), "2026-12-02".into(), vec![]).is_err());
    }

    fn away(from: &str, to: Option<&str>) -> Away {
        Away { from_day: from.into(), to_day: to.map(Into::into) }
    }

    fn once() -> RepeatRule {
        RepeatRule { kind: RepeatKind::Once, ..every(0) }
    }

    #[test]
    fn verschobenes_kommt_am_neuen_tag_wieder() {
        let on = |day: &str, aways| due_info(once(), "2026-12-01".into(), day.into(), vec![], aways).unwrap();
        let shifted = on("2026-12-02", vec![away("2026-12-02", Some("2026-12-04"))]);
        assert!(matches!(shifted.due, DueState::NotToday));
        assert_eq!((shifted.next_day.as_deref(), shifted.put_away), (Some("2026-12-04"), false));
        let put_away = on("2026-12-02", vec![away("2026-12-02", None)]);
        assert_eq!((put_away.next_day, put_away.put_away), (None, true));
        assert!(matches!(on("2026-12-04", vec![away("2026-12-02", Some("2026-12-04"))]).due, DueState::Open));
        assert!(due_info(once(), "2026-12-01".into(), "2026-12-02".into(), vec![], vec![away("bald", None)]).is_err());
    }

    #[test]
    fn schritte_sagen_was_zu_speichern_ist() {
        let today = || "2026-12-02".to_string();
        let new = shift(vec![], today(), Some("2026-12-04".into())).unwrap();
        assert_eq!(new, [Shift { row: None, now: away("2026-12-02", Some("2026-12-04")), was: None }]);
        let old = away("2026-11-01", Some("2026-11-03"));
        let live = away("2026-12-01", Some("2026-12-03"));
        assert_eq!(
            shift(vec![old.clone(), live.clone()], today(), None).unwrap(),
            [Shift { row: Some(1), now: away("2026-12-01", None), was: Some(live.clone()) }]
        );
        assert_eq!(
            fetch_back(vec![old.clone(), live.clone()], today()).unwrap(),
            [Shift { row: Some(1), now: away("2026-12-01", Some("2026-12-02")), was: Some(live) }]
        );
        assert_eq!(fetch_back(vec![old], today()).unwrap(), []);
        assert!(can_shift(once()).unwrap());
        assert!(!can_shift(RepeatRule { kind: RepeatKind::Daily, ..every(0) }).unwrap());
    }
}
