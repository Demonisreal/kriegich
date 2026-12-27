use chrono::{DateTime, Days, NaiveDate, TimeDelta, Utc};
use chrono_tz::Tz;

use crate::meds::{self, MedFacts, OnFrom, WAKE_SLOT};
use crate::motivation::{TaskFacts, rule_on};
use crate::repeat::{Due, Repeat, same_iso_week};
use crate::{away, to_utc};

/// Ob die Aufgabe an `day` offen blieb und am Tag danach noch nachgetragen werden kann.
pub fn task_open(task: &TaskFacts, day: NaiveDate) -> bool {
    if task.deleted_day.is_some_and(|del| del <= day) {
        return false;
    }
    let Some(rule) = rule_on(&task.rules, day) else { return false };
    let done: Vec<NaiveDate> = task.done.iter().map(|dd| dd.day).collect();
    // heute schon abgehakt, dann wäre dieselbe Sache doppelt erledigt
    let since = done.iter().any(|d| match rule {
        Repeat::EveryNDays(_) => *d > day,
        Repeat::PerWeek(_) => *d > day && same_iso_week(*d, day),
        _ => false,
    });
    !since && away::due_on(rule, task.start_day, day, &done, &task.aways) == Due::Open
}

/// Einnahmezeiten, die an `day` fällig waren und keinen Haken haben.
pub fn slots_open(med: &MedFacts, switches: &[OnFrom], day: NaiveDate, day_start_min: u16) -> Vec<u16> {
    if meds::due_on(med, switches, day) { meds::open_slots(med, day, day_start_min) } else { vec![] }
}

/// Wann eine Einnahme an `day` geplant war, nach dem Aufwachen eine Stunde nach dem Ende der Ruhezeit.
pub fn planned_at(day: NaiveDate, slot_min: u16, quiet_to_min: u16, tz: Tz, day_start_min: u16) -> DateTime<Utc> {
    let min = if slot_min == WAKE_SLOT { (quiet_to_min + 60) % (24 * 60) } else { slot_min };
    let date = if min < day_start_min { day + Days::new(1) } else { day };
    clock_at(date, min, tz)
}

/// Anfang und Ende des App-Tags `day`.
pub fn day_span(day: NaiveDate, tz: Tz, day_start_min: u16) -> (DateTime<Utc>, DateTime<Utc>) {
    (clock_at(day, day_start_min, tz), clock_at(day + Days::new(1), day_start_min, tz))
}

fn clock_at(date: NaiveDate, min: u16, tz: Tz) -> DateTime<Utc> {
    to_utc(tz, date.and_hms_opt(0, 0, 0).unwrap() + TimeDelta::minutes(min.into()))
}

#[cfg(test)]
mod tests {
    use chrono_tz::Europe::Berlin;

    use super::*;
    use crate::away::Away;
    use crate::meds::{Intake, SlotsFrom, WAKE_SLOT};
    use crate::motivation::tests::day;
    use crate::motivation::{DoneDay, RuleFrom};
    use crate::repeat::Repeat;

    /// Dienstag, der Tag danach ist Mittwoch, der 23.
    const YESTERDAY: &str = "2026-12-22";

    fn task(rule: Repeat, done: &[&str]) -> TaskFacts {
        TaskFacts {
            rules: vec![RuleFrom { from_day: day("2026-12-01"), rule }],
            start_day: day("2026-12-01"),
            deleted_day: None,
            done: done.iter().map(|d| DoneDay { day: day(d), with_proof: false }).collect(),
            aways: vec![],
        }
    }

    fn open(rule: Repeat, done: &[&str]) -> bool {
        task_open(&task(rule, done), day(YESTERDAY))
    }

    #[test]
    fn jede_regel_mit_und_ohne_haken_heute() {
        let today = "2026-12-23";
        for (rule, free, ticked_today) in [
            (Repeat::Daily, true, true),
            (Repeat::Weekdays(0b10), true, true),
            (Repeat::Weekdays(0b100), false, false),
            (Repeat::Once, true, false),
            (Repeat::EveryNDays(3), true, false),
            (Repeat::PerWeek(1), true, false),
            (Repeat::PerWeek(3), true, false),
            (Repeat::Loose(7), false, false),
        ] {
            assert_eq!(open(rule, &[]), free, "{rule:?}");
            assert_eq!(open(rule, &[today]), ticked_today, "{rule:?} mit Haken heute");
            assert!(!open(rule, &[YESTERDAY]), "{rule:?} schon erledigt");
        }
        assert!(open(Repeat::EveryNDays(3), &["2026-12-19"]));
        assert!(!open(Repeat::EveryNDays(3), &["2026-12-20"]));
        assert!(!open(Repeat::Once, &["2026-12-05"]));
    }

    #[test]
    fn pro_woche_sperrt_nur_dieselbe_iso_woche() {
        // Sonntag, der 20., nachgetragen am Montag
        let weekly = task(Repeat::PerWeek(1), &["2026-12-21"]);
        assert!(task_open(&weekly, day("2026-12-20")));
        let done = task(Repeat::PerWeek(1), &["2026-12-16", "2026-12-21"]);
        assert!(!task_open(&done, day("2026-12-20")));
    }

    #[test]
    fn es_gilt_was_gestern_galt() {
        let mut changed = task(Repeat::Daily, &[]);
        changed.rules.push(RuleFrom { from_day: day("2026-12-23"), rule: Repeat::Loose(7) });
        assert!(task_open(&changed, day(YESTERDAY)));
        changed.rules[1].from_day = day(YESTERDAY);
        assert!(!task_open(&changed, day(YESTERDAY)));

        let mut gone = task(Repeat::Daily, &[]);
        gone.deleted_day = Some(day("2026-12-23"));
        assert!(task_open(&gone, day(YESTERDAY)));
        gone.deleted_day = Some(day(YESTERDAY));
        assert!(!task_open(&gone, day(YESTERDAY)));

        let mut new = task(Repeat::Daily, &[]);
        new.start_day = day("2026-12-23");
        assert!(!task_open(&new, day(YESTERDAY)));

        let mut away = task(Repeat::Once, &[]);
        away.aways = vec![Away { from: day(YESTERDAY), to: Some(day("2026-12-23")) }];
        assert!(!task_open(&away, day(YESTERDAY)));
    }

    fn med() -> MedFacts {
        MedFacts {
            id: "m".into(),
            start: day("2026-12-01"),
            deleted_day: None,
            slots: vec![SlotsFrom { from: day("2026-12-01"), slots_min: vec![30, 480, WAKE_SLOT], pieces: vec![] }],
            intakes: vec![],
            counts: vec![],
            per_intake: 1.0,
            warn_days: 7,
            restart_of: None,
            as_needed: false,
            max_in_24h: None,
        }
    }

    #[test]
    fn einnahmen_auch_von_heute_abgesetzten() {
        let on = |from: &str, on| OnFrom { from: day(from), on };
        let open = |m: &MedFacts, switches: &[OnFrom]| slots_open(m, switches, day(YESTERDAY), 240);
        let always = [on("2026-12-01", true)];
        let mut m = med();
        assert_eq!(open(&m, &always), [WAKE_SLOT, 480, 30]);
        m.deleted_day = Some(day("2026-12-23"));
        assert_eq!(open(&m, &always), [WAKE_SLOT, 480, 30]);
        // erst heute ausgeschaltet, gestern aus
        assert_eq!(open(&m, &[always[0], on("2026-12-23", false)]), [WAKE_SLOT, 480, 30]);
        assert_eq!(open(&m, &[always[0], on(YESTERDAY, false)]), [0; 0]);
        let taken_at = planned_at(day(YESTERDAY), 480, 480, Berlin, 240);
        m.intakes = vec![Intake { day: day(YESTERDAY), slot_min: 480, amount: 1.0, taken_at, span: None }];
        assert_eq!(open(&m, &always), [WAKE_SLOT, 30]);
        m.deleted_day = Some(day(YESTERDAY));
        assert_eq!(open(&m, &always), [0; 0]);
        m.deleted_day = None;
        m.slots[0].slots_min = vec![];
        assert_eq!(open(&m, &always), [0; 0]);
    }

    #[test]
    fn geplante_zeit_mit_tagesgrenze_und_zeitumstellung() {
        let planned = |on: &str, slot| planned_at(day(on), slot, 8 * 60, Berlin, 240).format("%m-%dT%H:%M").to_string();
        assert_eq!(planned(YESTERDAY, 20 * 60), "12-22T19:00");
        assert_eq!(planned(YESTERDAY, 30), "12-22T23:30");
        assert_eq!(planned(YESTERDAY, WAKE_SLOT), "12-22T08:00");
        // 02:30 gibt es am 28.03. nicht, am 25.10. zweimal
        assert_eq!(planned("2027-03-27", 150), "03-28T01:00");
        assert_eq!(planned("2026-10-24", 150), "10-25T00:30");
    }

    #[test]
    fn spanne_reicht_von_grenze_zu_grenze() {
        let (from, to) = day_span(day(YESTERDAY), Berlin, 240);
        assert_eq!((from.to_rfc3339(), to.to_rfc3339()), ("2026-12-22T03:00:00+00:00".into(), "2026-12-23T03:00:00+00:00".into()));
        let (from, to) = day_span(day("2026-10-24"), Berlin, 240);
        assert_eq!((to - from).num_hours(), 25);
    }
}
