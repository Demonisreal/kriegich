use std::cmp::Reverse;

use chrono::{DateTime, Datelike, Days, NaiveDate, NaiveDateTime, TimeDelta, Timelike, Utc};
use chrono_tz::Tz;

use crate::repeat::weekday_bit;
use crate::{clock, to_utc};

const GAP_MIN: u16 = 3;
const GAP_MAX: u16 = 60;
const SERIES_SPAN_MIN: u16 = 2 * 60;
const RING_MIN: i64 = 30;

/// `time_min` zählt ab lokaler Mitternacht, `weekdays` wie bei `Repeat::Weekdays`. `count` über 1 ist eine Reihe.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Alarm {
    pub id: String,
    pub target_id: String,
    pub time_min: u16,
    pub weekdays: u8,
    pub escape_min: u16,
    pub count: u16,
    pub gap_min: u16,
    pub on: bool,
    /// Extra-Wecker: klingelt nur an diesem Kalendertag, die Wochentage zählen dann nicht.
    pub only: Option<NaiveDate>,
}

impl Alarm {
    fn rings_on(&self, date: NaiveDate) -> bool {
        self.only.map_or_else(|| self.weekdays & weekday_bit(date.weekday()) != 0, |day| day == date)
    }

    fn lasts(&self) -> TimeDelta {
        TimeDelta::minutes(i64::from(self.count - 1) * i64::from(self.gap_min) + RING_MIN)
    }
}

/// Eine Reihe ist ein Klingeltermin, `at` ihre erste Weckzeit. Die weiteren folgen in echten Minuten.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Slot {
    pub alarm_id: String,
    pub target_id: String,
    pub at: DateTime<Utc>,
    pub escape_min: u16,
    pub count: u16,
    pub gap_min: u16,
}

/// Abstand 3 bis 60 Minuten, von der ersten bis zur letzten Weckzeit höchstens zwei Stunden.
pub fn series_fits(count: u16, gap_min: u16) -> bool {
    clamp_series(count, gap_min) == (count, gap_min)
}

/// Nächste erlaubte Anzahl und Abstand, damit ein Wecker mit falschen Werten trotzdem klingelt.
pub fn clamp_series(count: u16, gap_min: u16) -> (u16, u16) {
    let gap_min = gap_min.clamp(GAP_MIN, GAP_MAX);
    (count.clamp(1, SERIES_SPAN_MIN / gap_min + 1), gap_min)
}

/// Die ersten `max` Termine nach `from` in `days` lokalen Tagen, je Minute und Art einer: höhere Anzahl, dann wer vorn steht.
pub fn next_slots(alarms: &[Alarm], from: DateTime<Utc>, tz: Tz, days: u32, max: u32) -> Vec<Slot> {
    let today = from.with_timezone(&tz).date_naive();
    let mut slots: Vec<(bool, Slot)> = today
        .iter_days()
        .take(days as usize)
        .flat_map(|date| {
            alarms.iter().filter(move |a| a.on && a.rings_on(date)).map(move |a| {
                let slot = Slot {
                    alarm_id: a.id.clone(),
                    target_id: a.target_id.clone(),
                    at: to_utc(tz, date.and_time(clock(a.time_min))),
                    escape_min: a.escape_min,
                    count: a.count,
                    gap_min: a.gap_min,
                };
                (a.only.is_some(), slot)
            })
        })
        .filter(|(_, s)| s.at > from)
        .collect();
    // sort_by_key ist stabil, also bleibt bei gleicher Anzahl die Reihenfolge aus `alarms`
    slots.sort_by_key(|(extra, s)| (s.at, *extra, Reverse(s.count)));
    slots.dedup_by_key(|(extra, s)| (s.at, *extra));
    slots.truncate(max as usize);
    slots.into_iter().map(|(_, s)| s).collect()
}

/// Ein Termin, dessen Gegenstand feststeht: schon vorbei oder in der Sperrfrist.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pick {
    pub at: DateTime<Utc>,
    pub target_id: String,
}

/// Gibt den Terminen der Wecker in `shuffled` je einen aus `targets`, nie den vom Termin davor, solange es zwei gibt.
/// Ab vier pausieren so viele der letzten, dass noch zwei zur Wahl stehen.
pub fn shuffle(
    mut slots: Vec<Slot>,
    shuffled: &[String],
    targets: &[String],
    known: &[Pick],
    silent: &[Slot],
    tz: Tz,
) -> Vec<Slot> {
    let mut rang = known.to_vec();
    rang.sort_by_key(|p| p.at);
    for i in 0..slots.len() {
        let at = slots[i].at;
        if let Some(p) = known.iter().find(|p| p.at == at) {
            slots[i].target_id = p.target_id.clone();
            continue;
        }
        if shuffled.contains(&slots[i].alarm_id) {
            let mut rest: Vec<&String> = vec![];
            for p in rang.iter().rev().filter(|p| p.at < at) {
                if rest.len() == targets.len().saturating_sub(2).max(1) {
                    break;
                }
                if targets.contains(&p.target_id) && !rest.contains(&&p.target_id) {
                    rest.push(&p.target_id);
                }
            }
            if rest.is_empty() {
                // ohne Verlauf gilt der gespeicherte Gegenstand als der letzte
                rest.push(&slots[i].target_id);
            }
            let after = slots.get(i + 1).filter(|s| !shuffled.contains(&s.alarm_id)).map(|s| &s.target_id);
            let local = at.with_timezone(&tz).naive_local();
            if let Some(t) = roll(targets, &rest, after, &slots[i].alarm_id, local) {
                slots[i].target_id = t.clone();
            }
        }
        if !silent.iter().any(|s| s.at == at && s.alarm_id == slots[i].alarm_id) {
            let place = rang.partition_point(|p| p.at < at);
            rang.insert(place, Pick { at, target_id: slots[i].target_id.clone() });
        }
    }
    slots
}

/// Der höchste Wurf gewinnt, darum ist die Reihenfolge in `targets` egal.
fn roll<'a>(
    targets: &'a [String],
    rest: &[&String],
    after: Option<&String>,
    alarm_id: &str,
    local: NaiveDateTime,
) -> Option<&'a String> {
    let mut left: Vec<_> = targets.iter().filter(|t| !rest.contains(t)).collect();
    if left.is_empty() {
        left = targets.iter().collect();
    }
    if left.len() > 1 {
        left.retain(|t| Some(*t) != after);
    }
    left.into_iter().max_by_key(|t| (dice(alarm_id, local, t), *t))
}

/// FNV-1a mit Nachmischen. Der Hasher aus `std` darf sich mit jeder Rust-Version ändern, dann spränge der Plan um.
fn dice(alarm_id: &str, local: NaiveDateTime, target_id: &str) -> u64 {
    let day = local.num_days_from_ce().to_le_bytes();
    let minute = (local.num_seconds_from_midnight() / 60).to_le_bytes();
    let seed = alarm_id.bytes().chain(day).chain(minute).chain(target_id.bytes());
    let mut h = seed.fold(0xcbf2_9ce4_8422_2325_u64, |h, b| (h ^ u64::from(b)).wrapping_mul(0x100_0000_01b3));
    h = (h ^ (h >> 33)).wrapping_mul(0xff51_afd7_ed55_8ccd);
    h ^ (h >> 33)
}

/// Fängt `b` an, während `a` läuft? Pausen und die 30 Minuten der letzten Weckzeit zählen mit.
fn runs_into(a: &Alarm, b: &Alarm) -> bool {
    // neun Tage, damit auch Sonntagnacht in den Montag reicht; ohne Extra-Wecker ist jede Woche gleich
    let from = a.only.or(b.only).unwrap_or_default() - Days::new(1);
    let starts = |alarm: &Alarm| {
        let time = clock(alarm.time_min);
        from.iter_days().take(9).filter(|d| alarm.rings_on(*d)).map(|d| d.and_time(time)).collect::<Vec<_>>()
    };
    let begins = starts(b);
    starts(a).iter().any(|s| begins.iter().any(|t| s <= t && *t - *s < a.lasts()))
}

/// IDs der Wecker, die sich mit `id` überschneiden. Ausgeschaltete klingeln nicht und zählen nicht.
pub fn overlaps(alarms: &[Alarm], id: &str) -> Vec<String> {
    let Some(own) = alarms.iter().find(|a| a.id == id && a.on) else { return vec![] };
    alarms
        .iter()
        .filter(|a| a.id != id && a.on && (runs_into(own, a) || runs_into(a, own)))
        .map(|a| a.id.clone())
        .collect()
}

/// IDs der Extra-Wecker, deren letzte Weckzeit mehr als 30 Minuten her ist.
pub fn spent(alarms: &[Alarm], now: DateTime<Utc>, tz: Tz) -> Vec<String> {
    let over = |a: &Alarm| only_at(a, tz).is_some_and(|at| at + a.lasts() < now);
    alarms.iter().filter(|a| over(a)).map(|a| a.id.clone()).collect()
}

/// Klingelt der Extra-Wecker noch? In der letzten Minute davor ist es zu knapp.
pub fn in_time(alarm: &Alarm, now: DateTime<Utc>, tz: Tz) -> bool {
    only_at(alarm, tz).is_none_or(|at| at - now > TimeDelta::minutes(1))
}

fn only_at(alarm: &Alarm, tz: Tz) -> Option<DateTime<Utc>> {
    alarm.only.map(|day| to_utc(tz, day.and_time(clock(alarm.time_min))))
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use chrono::TimeZone;
    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::{day, local};

    const BERLIN: Tz = chrono_tz::Europe::Berlin;
    const DAILY: u8 = 0b111_1111;

    fn alarm(id: &str, time_min: u16, weekdays: u8) -> Alarm {
        Alarm {
            id: id.into(),
            target_id: format!("t-{id}"),
            time_min,
            weekdays,
            escape_min: 5,
            count: 1,
            gap_min: 5,
            on: true,
            only: None,
        }
    }

    fn halb7(id: &str) -> Alarm {
        alarm(id, 6 * 60 + 30, DAILY)
    }

    #[test]
    fn in_derselben_minute_steht_der_uebliche_vor_dem_extra_wecker() {
        let extra = Alarm { only: Some(day("2026-12-10")), count: 4, ..halb7("extra") };
        let usual = Alarm { count: 2, gap_min: 60, ..halb7("ueblich") };
        let second = Alarm { id: "zweiter".into(), count: 1, ..extra.clone() };
        for alarms in [[extra.clone(), second.clone(), usual.clone()], [usual, extra, second]] {
            let slots = next_slots(&alarms, local(BERLIN, "2026-12-09T20:00"), BERLIN, 2, 4000);
            assert_eq!(slots.iter().map(|s| s.alarm_id.as_str()).collect::<Vec<_>>(), ["ueblich", "extra"]);
        }
    }

    #[test]
    fn werktags_am_freitagabend_kommt_montag() {
        // 2026-12-11 ist ein Freitag
        let slots =
            next_slots(&[alarm("a", 6 * 60 + 30, 0b1_1111)], local(BERLIN, "2026-12-11T20:00"), BERLIN, 7, 4000);
        assert_eq!(slots.len(), 4);
        assert_eq!(slots[0].at, local(BERLIN, "2026-12-14T06:30"));
        let want = Slot {
            alarm_id: "a".into(),
            target_id: "t-a".into(),
            at: slots[0].at,
            escape_min: 5,
            count: 1,
            gap_min: 5,
        };
        assert_eq!(slots[0], want);
    }

    #[test]
    fn genau_jetzt_faellt_weg() {
        let slots = next_slots(&[halb7("a")], local(BERLIN, "2026-12-09T06:30"), BERLIN, 2, 4000);
        assert_eq!(slots.len(), 1);
        assert_eq!(slots[0].at, local(BERLIN, "2026-12-10T06:30"));
    }

    #[test]
    fn sommerzeit_luecke_klingelt_um_drei() {
        // 29.03.2026: 02:00 springt auf 03:00 MESZ = 01:00 UTC
        let slots = next_slots(&[alarm("a", 2 * 60 + 30, DAILY)], local(BERLIN, "2026-03-28T12:00"), BERLIN, 2, 4000);
        assert_eq!(slots.len(), 1);
        assert_eq!(slots[0].at, Utc.with_ymd_and_hms(2026, 3, 29, 1, 0, 0).unwrap());
    }

    #[test]
    fn doppelte_stunde_klingelt_beim_ersten_mal() {
        // 25.10.2026: 02:30 gibt es als MESZ (00:30 UTC) und als MEZ (01:30 UTC)
        let slots = next_slots(&[alarm("a", 2 * 60 + 30, DAILY)], local(BERLIN, "2026-10-24T12:00"), BERLIN, 2, 4000);
        assert_eq!(slots.len(), 1);
        assert_eq!(slots[0].at, Utc.with_ymd_and_hms(2026, 10, 25, 0, 30, 0).unwrap());
    }

    #[test]
    fn ausgeschaltet_klingelt_nicht() {
        let aus = Alarm { on: false, ..halb7("a") };
        assert!(next_slots(&[aus], local(BERLIN, "2026-12-09T05:00"), BERLIN, 365, 4000).is_empty());
    }

    #[test]
    fn ohne_wecker_leer() {
        assert!(next_slots(&[], local(BERLIN, "2026-12-09T05:00"), BERLIN, 365, 4000).is_empty());
    }

    #[test]
    fn ein_jahr_taeglich() {
        let slots = next_slots(&[halb7("a")], local(BERLIN, "2026-12-09T05:00"), BERLIN, 365, 4000);
        assert_eq!(slots.len(), 365);
        assert_eq!(slots[0].at, local(BERLIN, "2026-12-09T06:30"));
        assert_eq!(slots[364].at, local(BERLIN, "2027-12-08T06:30"));
        assert!(slots.windows(2).all(|w| w[0].at < w[1].at));
    }

    #[test]
    fn gleiche_minute_nur_einmal() {
        // die Reihenfolge in der Liste entscheidet, nicht die ID
        let slots = next_slots(&[halb7("b"), halb7("a")], local(BERLIN, "2026-12-09T05:00"), BERLIN, 1, 4000);
        assert_eq!(slots.len(), 1);
        assert_eq!(slots[0].alarm_id, "b");
    }

    fn series(id: &str, time_min: u16, count: u16, gap_min: u16, weekdays: u8) -> Alarm {
        Alarm { count, gap_min, ..alarm(id, time_min, weekdays) }
    }

    #[test]
    fn reihe_ist_ein_termin_je_tag() {
        let reihe = [series("a", 6 * 60 + 30, 4, 10, DAILY)];
        // um 06:32 ist die erste Weckzeit vorbei
        let slots = next_slots(&reihe, local(BERLIN, "2026-12-09T06:32"), BERLIN, 3, 4000);
        let at: Vec<_> = slots.iter().map(|s| (s.at, s.count, s.gap_min)).collect();
        assert_eq!(at, ["2026-12-10T06:30", "2026-12-11T06:30"].map(|t| (local(BERLIN, t), 4, 10)));
    }

    #[test]
    fn gleiche_minute_hoehere_anzahl_gewinnt() {
        // 2026-12-11 ist ein Freitag, die Reihe klingelt nur werktags
        let alarms = [halb7("alt"), series("reihe", 6 * 60 + 30, 4, 5, 0b1_1111)];
        let slots = next_slots(&alarms, local(BERLIN, "2026-12-11T05:00"), BERLIN, 4, 4000);
        let ids: Vec<&str> = slots.iter().map(|s| s.alarm_id.as_str()).collect();
        assert_eq!(ids, ["reihe", "alt", "alt", "reihe"]);

        let alarms = [series("b", 6 * 60 + 30, 4, 5, DAILY), series("a", 6 * 60 + 30, 4, 10, DAILY)];
        let slots = next_slots(&alarms, local(BERLIN, "2026-12-09T05:00"), BERLIN, 1, 4000);
        assert_eq!((slots.len(), slots[0].alarm_id.as_str()), (1, "b"));
    }

    #[test]
    fn deckel_nimmt_die_fruehesten() {
        // „doppelt“ und „x“ in derselben Minute zählen einmal
        let alarms = [alarm("spaet", 22 * 60, DAILY), halb7("doppelt"), halb7("x"), alarm("frueh", 5 * 60, DAILY)];
        let slots = next_slots(&alarms, local(BERLIN, "2026-12-09T06:00"), BERLIN, 30, 4);
        let ids: Vec<&str> = slots.iter().map(|s| s.alarm_id.as_str()).collect();
        assert_eq!(ids, ["doppelt", "spaet", "frueh", "doppelt"]);
    }

    #[test]
    fn hundert_wecker_reichen_vierzig_tage() {
        let daily = |n: u16| (0..n).map(|i| alarm(&format!("a{i}"), 6 * 60 + i, DAILY)).collect::<Vec<_>>();
        let from = local(BERLIN, "2026-12-09T05:00");
        let slots = next_slots(&daily(100), from, BERLIN, 365, 4000);
        assert_eq!(slots.len(), 4000);
        assert_eq!(slots[3999].at, local(BERLIN, "2027-01-17T07:39"));
        assert_eq!(next_slots(&daily(10), from, BERLIN, 365, 4000).len(), 3650);
    }

    #[test]
    fn ueberschneidung_auf_die_minute() {
        // die Reihe läuft bis 07:15, ein einzelner Wecker 30 Minuten
        let reihe = series("reihe", 6 * 60 + 30, 4, 5, DAILY);
        let times =
            [(6 * 60, false), (6 * 60 + 1, true), (6 * 60 + 30, true), (7 * 60 + 14, true), (7 * 60 + 15, false)];
        for (time, want) in times {
            let alarms = [reihe.clone(), alarm("b", time, DAILY)];
            assert_eq!(overlaps(&alarms, "reihe") == ["b"], want, "{time}");
            assert_eq!(overlaps(&alarms, "b") == ["reihe"], want, "{time}");
        }
    }

    #[test]
    fn ueberschneidung_von_sonntag_auf_montag() {
        // sonntags 23:50 bis 00:05, läuft bis 00:35
        let alarms = [
            series("sonntag", 23 * 60 + 50, 4, 5, 0b100_0000),
            alarm("montag", 10, 0b1),
            alarm("dienstag", 10, 0b10),
            alarm("sonntagfrueh", 10, 0b100_0000),
        ];
        assert_eq!(overlaps(&alarms, "sonntag"), ["montag"]);
        assert_eq!(overlaps(&alarms, "montag"), ["sonntag"]);
        assert!(overlaps(&alarms, "dienstag").is_empty());
    }

    #[test]
    fn ueberschneidung_nur_mit_eingeschalteten() {
        let alarms = [halb7("a"), Alarm { on: false, ..halb7("aus") }, halb7("c")];
        assert_eq!(overlaps(&alarms, "a"), ["c"]);
        assert!(overlaps(&alarms, "aus").is_empty());
        assert!(overlaps(&alarms, "fehlt").is_empty());
    }

    #[test]
    fn grenzen_der_reihe() {
        for (count, gap_min, want) in [
            (1, 5, true),
            (0, 5, false),
            (25, 5, true),
            (26, 5, false),
            (41, 3, true),
            (42, 3, false),
            (2, 2, false),
            (3, 60, true),
            (4, 60, false),
            (2, 61, false),
            (1, 0, false),
            // 119 Minuten passen, 126 nicht
            (18, 7, true),
            (19, 7, false),
            (u16::MAX, 5, false),
        ] {
            assert_eq!(series_fits(count, gap_min), want, "{count}-mal alle {gap_min}");
        }
    }

    #[test]
    fn reihe_wird_auf_die_grenzen_gekuerzt() {
        assert_eq!(clamp_series(4, 5), (4, 5));
        assert_eq!(clamp_series(26, 5), (25, 5));
        assert_eq!(clamp_series(0, 0), (1, 3));
        assert_eq!(clamp_series(u16::MAX, 2), (41, 3));
        assert_eq!(clamp_series(9, 61), (3, 60));
    }

    // IDs wie in der App: UUIDv7, vorn alle gleich
    fn things(n: usize) -> Vec<String> {
        (0..n).map(|i| format!("0197a1c0-0000-7000-8000-00000000000{i}")).collect()
    }

    fn plan(alarms: &[Alarm], from: &str, days: u32) -> Vec<Slot> {
        next_slots(alarms, local(BERLIN, from), BERLIN, days, 4000)
    }

    fn all(alarms: &[Alarm]) -> Vec<String> {
        alarms.iter().map(|a| a.id.clone()).collect()
    }

    fn rolled(slots: Vec<Slot>, shuffled: &[String], targets: &[String], known: &[Pick]) -> Vec<String> {
        shuffle(slots, shuffled, targets, known, &[], BERLIN).into_iter().map(|s| s.target_id).collect()
    }

    fn pick(at: &str, target_id: &str) -> Pick {
        Pick { at: local(BERLIN, at), target_id: target_id.into() }
    }

    #[test]
    fn ein_gegenstand_ist_es_jedes_mal() {
        let alarms = [halb7("a")];
        let got = rolled(plan(&alarms, "2026-12-09T05:00", 5), &all(&alarms), &things(1), &[]);
        assert_eq!(got, vec![things(1)[0].clone(); 5]);
    }

    #[test]
    fn ohne_brauchbaren_gegenstand_bleibt_der_gespeicherte() {
        let alarms = [halb7("a")];
        assert_eq!(rolled(plan(&alarms, "2026-12-09T05:00", 2), &all(&alarms), &[], &[]), ["t-a", "t-a"]);
    }

    #[test]
    fn fester_wecker_behaelt_seinen_gegenstand() {
        let got = rolled(plan(&[halb7("a")], "2026-12-09T05:00", 3), &[], &things(3), &[]);
        assert_eq!(got, ["t-a", "t-a", "t-a"]);
    }

    #[test]
    fn nie_zweimal_hintereinander_und_alle_kommen_dran() {
        // eine Reihe werktags und ein Wecker täglich
        let alarms = [series("reihe", 6 * 60 + 30, 4, 5, 0b1_1111), alarm("spaet", 9 * 60, DAILY)];
        for n in 2..=5 {
            let got = rolled(plan(&alarms, "2026-12-09T05:00", 365), &all(&alarms), &things(n), &[]);
            assert!(got.windows(2).all(|w| w[0] != w[1]), "{n}");
            let fair = got.len() / n;
            for t in things(n) {
                let often = got.iter().filter(|g| **g == t).count();
                assert!((fair * 7 / 10..=fair * 13 / 10).contains(&often), "{t}: {often} von {}", got.len());
            }
        }
    }

    #[test]
    fn der_wurf_bleibt_ueber_updates_gleich() {
        // ändert sich diese Folge, springt nach einem Update der nächste Wecker um
        let alarms = [halb7("0197a1c0-1111-7000-8000-000000000001")];
        let got = rolled(plan(&alarms, "2026-12-09T05:00", 8), &all(&alarms), &things(4), &[]);
        let last: String = got.iter().map(|t| t.chars().last().unwrap()).collect();
        assert_eq!(last, "21023021");
    }

    #[test]
    fn reihenfolge_wuerfelt_nicht_neu() {
        let alarms = [halb7("a")];
        let got = rolled(plan(&alarms, "2026-12-09T05:00", 60), &all(&alarms), &things(4), &[]);
        let mut back = things(4);
        back.reverse();
        assert_eq!(rolled(plan(&alarms, "2026-12-09T05:00", 60), &all(&alarms), &back, &[]), got);
    }

    #[test]
    fn umgestellt_wuerfelt_neu() {
        for n in 3..=5 {
            let first = |time| {
                let alarms = [alarm("a", time, DAILY)];
                rolled(plan(&alarms, "2026-12-09T05:00", 1), &all(&alarms), &things(n), &[]).remove(0)
            };
            let seen: std::collections::HashSet<_> = (0..12).map(|k| first(16 * 60 + 15 * k)).collect();
            // t-a ist hier kein Gegenstand, also kommen alle in Frage
            assert_eq!(seen.len(), n);
        }
    }

    #[test]
    fn mehrmals_am_selben_tag_kommen_alle_dran() {
        for n in 2..=6 {
            let mut known: Vec<Pick> = vec![];
            for k in 0..20 {
                let alarms = [alarm("a", 12 * 60 + 15 * k, DAILY)];
                let from = known.last().map_or(local(BERLIN, "2026-12-09T11:00"), |p| p.at);
                let slots = next_slots(&alarms, from, BERLIN, 1, 1);
                let got = shuffle(slots, &all(&alarms), &things(n), &known, &[], BERLIN).remove(0);
                known.push(Pick { at: got.at, target_id: got.target_id });
            }
            let ids: Vec<_> = known.iter().map(|p| &p.target_id).collect();
            assert!(things(n).iter().all(|t| ids.contains(&t)), "{n}: {ids:?}");
            // je Fenster nur Verschiedene: der letzte, ab vier auch die davor
            assert!(ids.windows(n.saturating_sub(2).max(1) + 1).all(|w| (1..w.len()).all(|i| !w[..i].contains(&w[i]))));
        }
    }

    #[test]
    fn taeglich_neu_geplant_springt_nichts_um() {
        let alarms = [series("reihe", 6 * 60 + 30, 4, 5, 0b1_1111), alarm("spaet", 9 * 60, DAILY)];
        let first = shuffle(plan(&alarms, "2026-12-09T05:00", 60), &all(&alarms), &things(5), &[], &[], BERLIN);
        for past in 0..40 {
            let from = first[past].at;
            let known: Vec<_> =
                first[..=past].iter().map(|s| Pick { at: s.at, target_id: s.target_id.clone() }).collect();
            let slots = next_slots(&alarms, from, BERLIN, 15, 4000);
            let again = shuffle(slots, &all(&alarms), &things(5), &known, &[], BERLIN);
            // der letzte Termin kennt seinen Nachfolger nicht, der ist im langen Plan aber nie fest
            assert_eq!(again, first[past + 1..past + 1 + again.len()], "{past}");
        }
    }

    #[test]
    fn der_termin_davor_zaehlt_auch_wenn_er_vorbei_ist() {
        let alarms = [halb7("a")];
        let two = things(2);
        for (i, t) in two.iter().enumerate() {
            let known = [pick("2026-12-07T06:30", "weg"), pick("2026-12-08T06:30", t)];
            assert_eq!(rolled(plan(&alarms, "2026-12-09T05:00", 1), &all(&alarms), &two, &known), [two[1 - i].clone()]);
        }
    }

    #[test]
    fn ohne_verlauf_kommt_zuerst_ein_anderer_als_der_gespeicherte() {
        // so ist es am ersten Morgen, nachdem aus einem festen Wecker ein zufälliger wurde
        let two = things(2);
        let alarms = [Alarm { target_id: two[1].clone(), ..halb7("a") }];
        assert_eq!(rolled(plan(&alarms, "2026-12-09T05:00", 2), &all(&alarms), &two, &[]), two);
    }

    #[test]
    fn feste_wecker_daneben_werden_gemieden() {
        let two = things(2);
        let fixed = |id: &str, time| Alarm { target_id: two[0].clone(), ..alarm(id, time, DAILY) };
        let alarms = [fixed("davor", 6 * 60), halb7("zufall"), fixed("danach", 8 * 60)];
        let got = rolled(plan(&alarms, "2026-12-09T05:00", 1), &["zufall".into()], &two, &[]);
        assert_eq!(got, [two[0].clone(), two[1].clone(), two[0].clone()]);
        // nur der danach ist fest: auch dann wiederholt sich nichts
        let alarms = [halb7("zufall"), fixed("danach", 8 * 60)];
        let got = rolled(plan(&alarms, "2026-12-09T05:00", 30), &["zufall".into()], &things(3), &[]);
        assert!(got.windows(2).all(|w| w[0] != w[1]));
        // zwischen zwei verschiedenen festen zählt der davor
        let alarms = [
            fixed("davor", 6 * 60),
            halb7("zufall"),
            Alarm { target_id: two[1].clone(), ..alarm("danach", 8 * 60, DAILY) },
        ];
        assert_eq!(rolled(plan(&alarms, "2026-12-09T05:00", 1), &["zufall".into()], &two, &[])[1], two[1]);
    }

    #[test]
    fn gesperrter_termin_behaelt_seinen_und_zaehlt_als_davor() {
        let alarms = [halb7("a")];
        let two = things(2);
        for (i, t) in two.iter().enumerate() {
            let known = [pick("2026-12-09T06:30", t)];
            let got = rolled(plan(&alarms, "2026-12-09T06:00", 2), &all(&alarms), &two, &known);
            assert_eq!(got, [t.clone(), two[1 - i].clone()]);
        }
        // auch ein Gegenstand, den es nicht mehr gibt
        let known = [pick("2026-12-09T06:30", "weg")];
        assert_eq!(rolled(plan(&alarms, "2026-12-09T06:00", 1), &all(&alarms), &two, &known), ["weg"]);
    }

    #[test]
    fn stummer_termin_zaehlt_nicht_als_davor() {
        let alarms = [halb7("a")];
        let two = things(2);
        for (i, t) in two.iter().enumerate() {
            let known = [pick("2026-12-08T06:30", t)];
            let slots = plan(&alarms, "2026-12-09T06:00", 2);
            let silent = [slots[0].clone()];
            let got = shuffle(slots, &all(&alarms), &two, &known, &silent, BERLIN);
            // gestern t, heute nichts, morgen der andere
            assert_eq!(got[1].target_id, two[1 - i]);
            let got = shuffle(plan(&alarms, "2026-12-09T06:00", 2), &all(&alarms), &two, &known, &[], BERLIN);
            assert_eq!(got.iter().map(|s| &s.target_id).collect::<Vec<_>>(), [&two[1 - i], t]);
        }
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(default = "berlin")]
        tz: String,
        now: String,
        alarms: Vec<CaseAlarm>,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        NextSlots { days: u32 },
        Overlaps { id: String },
        Spent,
        InTime,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseAlarm {
        id: String,
        at: String,
        #[serde(default = "daily")]
        weekdays: u8,
        #[serde(default = "once")]
        count: u16,
        #[serde(default = "yes")]
        on: bool,
        only: Option<String>,
    }

    fn berlin() -> String {
        BERLIN.name().into()
    }

    fn daily() -> u8 {
        DAILY
    }

    fn once() -> u16 {
        1
    }

    fn yes() -> bool {
        true
    }

    impl CaseAlarm {
        fn to_alarm(&self) -> Alarm {
            let (hour, min) = self.at.split_once(':').unwrap();
            let time = hour.parse::<u16>().unwrap() * 60 + min.parse::<u16>().unwrap();
            Alarm { on: self.on, only: self.only.as_deref().map(day), ..series(&self.id, time, self.count, 5, self.weekdays) }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/wake");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 33);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, tz, now, alarms, call, expect } =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let tz: Tz = tz.parse().unwrap();
            let now = now.parse().unwrap_or_else(|_| panic!("{name}: keine Zeit: {now}"));
            let alarms: Vec<Alarm> = alarms.iter().map(CaseAlarm::to_alarm).collect();
            let got = match call {
                Call::NextSlots { days } => next_slots(&alarms, now, tz, days, 4000)
                    .into_iter()
                    .map(|s| json!([s.alarm_id, s.at.with_timezone(&tz).to_rfc3339()]))
                    .collect(),
                Call::Overlaps { id } => json!(overlaps(&alarms, &id)),
                Call::Spent => json!(spent(&alarms, now, tz)),
                Call::InTime => alarms.iter().map(|a| in_time(a, now, tz)).collect(),
            };
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }
}
