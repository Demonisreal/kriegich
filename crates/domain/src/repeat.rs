use chrono::{Datelike, Days, NaiveDate, Weekday};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Repeat {
    Once,
    Daily,
    /// Bit 0 = Montag … Bit 6 = Sonntag
    Weekdays(u8),
    PerWeek(u8),
    /// gezählt ab dem letzten Erledigen, n zwischen 2 und 90
    EveryNDays(u16),
    /// bei Gelegenheit, nie fällig; ab n Tagen nach dem letzten Erledigen schlägt `household` sie wieder vor
    Loose(u16),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Due {
    Open,
    Done,
    NotToday,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DueInfo {
    pub due: Due,
    pub last_done: Option<NaiveDate>,
    /// nur bei `EveryNDays`
    pub next_day: Option<NaiveDate>,
}

pub(crate) fn same_iso_week(a: NaiveDate, b: NaiveDate) -> bool {
    a.iso_week() == b.iso_week()
}

pub(crate) fn weekday_bit(day: Weekday) -> u8 {
    1 << day.num_days_from_monday()
}

fn last_before(day: NaiveDate, done: &[NaiveDate]) -> Option<NaiveDate> {
    done.iter().filter(|d| **d < day).max().copied()
}

/// `done` sind die lokalen Tage, an denen die Aufgabe abgehakt wurde (ohne Rückgängig).
pub fn due_on(repeat: Repeat, start: NaiveDate, day: NaiveDate, done: &[NaiveDate]) -> Due {
    if day < start {
        return Due::NotToday;
    }
    let done_today = done.contains(&day);

    match repeat {
        // Einmalige Aufgaben bleiben liegen, bis sie erledigt sind, ohne als „überfällig“ zu mahnen
        Repeat::Once => match done.iter().min() {
            None => Due::Open,
            Some(first) if *first == day => Due::Done,
            Some(_) => Due::NotToday,
        },
        Repeat::Daily if done_today => Due::Done,
        Repeat::Daily => Due::Open,
        Repeat::Weekdays(mask) if mask & weekday_bit(day.weekday()) == 0 => Due::NotToday,
        Repeat::Weekdays(_) if done_today => Due::Done,
        Repeat::Weekdays(_) => Due::Open,
        Repeat::PerWeek(_) if done_today => Due::Done,
        Repeat::PerWeek(times) => {
            let this_week = done.iter().filter(|d| same_iso_week(**d, day) && **d < day).count();
            if this_week < usize::from(times) { Due::Open } else { Due::NotToday }
        }
        Repeat::EveryNDays(_) if done_today => Due::Done,
        // Nur Erledigungen vor dem Tag zählen, sonst würde spätes Abhaken vergangene Tage umschreiben
        Repeat::EveryNDays(n) => match last_before(day, done) {
            Some(last) if last + Days::new(n.into()) > day => Due::NotToday,
            _ => Due::Open,
        },
        Repeat::Loose(_) if done_today => Due::Done,
        Repeat::Loose(_) => Due::NotToday,
    }
}

/// `last_done` zählt bis einschließlich `day`, spätere Erledigungen bleiben außen vor.
pub fn due_info(repeat: Repeat, start: NaiveDate, day: NaiveDate, done: &[NaiveDate]) -> DueInfo {
    let last_done = done.iter().filter(|d| **d <= day).max().copied();
    let next_day = match repeat {
        Repeat::EveryNDays(n) => Some(last_done.map_or(start, |last| last + Days::new(n.into())).max(start).max(day)),
        _ => None,
    };
    DueInfo { due: due_on(repeat, start, day, done), last_done, next_day }
}

/// Zeitraum, in dem abgehakte Teilschritte stehen bleiben, als vergleichbarer Schlüssel.
pub fn step_period(repeat: Repeat, day: NaiveDate, done: &[NaiveDate]) -> String {
    match repeat {
        Repeat::Once => "immer".to_string(),
        // Bei n× pro Woche zählt jeder Durchgang einzeln, sonst blieben die Schritte nach dem ersten hängen
        Repeat::PerWeek(_) => {
            let wk = day.iso_week();
            let before = done.iter().filter(|d| same_iso_week(**d, day) && **d < day).count();
            format!("{}-W{:02}-{before}", wk.year(), wk.week())
        }
        Repeat::EveryNDays(_) | Repeat::Loose(_) => match last_before(day, done) {
            Some(last) => format!("seit-{last}"),
            None => "seit-start".to_string(),
        },
        Repeat::Daily | Repeat::Weekdays(_) => day.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn d(m: u32, day: u32) -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, m, day).unwrap()
    }

    // 2026-12-07 ist ein Montag
    const MO: u32 = 7;

    #[test]
    fn nicht_vor_dem_start() {
        assert_eq!(due_on(Repeat::Daily, d(12, 8), d(12, 7), &[]), Due::NotToday);
    }

    #[test]
    fn einmalig_bleibt_offen_bis_erledigt() {
        assert_eq!(due_on(Repeat::Once, d(12, 1), d(12, 8), &[]), Due::Open);
        assert_eq!(due_on(Repeat::Once, d(12, 1), d(12, 8), &[d(12, 8)]), Due::Done);
        assert_eq!(due_on(Repeat::Once, d(12, 1), d(12, 9), &[d(12, 8)]), Due::NotToday);
    }

    #[test]
    fn taeglich() {
        assert_eq!(due_on(Repeat::Daily, d(12, 1), d(12, 8), &[d(12, 7)]), Due::Open);
        assert_eq!(due_on(Repeat::Daily, d(12, 1), d(12, 8), &[d(12, 8)]), Due::Done);
    }

    #[test]
    fn wochentage() {
        let mo_do = weekday_bit(Weekday::Mon) | weekday_bit(Weekday::Thu);
        assert_eq!(due_on(Repeat::Weekdays(mo_do), d(12, 1), d(12, MO), &[]), Due::Open);
        assert_eq!(due_on(Repeat::Weekdays(mo_do), d(12, 1), d(12, MO + 1), &[]), Due::NotToday);
        assert_eq!(due_on(Repeat::Weekdays(mo_do), d(12, 1), d(12, MO + 3), &[d(12, MO + 3)]), Due::Done);
    }

    #[test]
    fn einmal_pro_woche_bleibt_bis_erledigt() {
        let wk = Repeat::PerWeek(1);
        assert_eq!(due_on(wk, d(12, 1), d(12, MO), &[]), Due::Open);
        assert_eq!(due_on(wk, d(12, 1), d(12, MO + 2), &[]), Due::Open);
        assert_eq!(due_on(wk, d(12, 1), d(12, MO + 2), &[d(12, MO + 2)]), Due::Done);
        assert_eq!(due_on(wk, d(12, 1), d(12, MO + 3), &[d(12, MO + 2)]), Due::NotToday);
    }

    #[test]
    fn neue_woche_setzt_zurueck() {
        // Sonntag erledigt, Montag drauf wieder offen
        assert_eq!(due_on(Repeat::PerWeek(1), d(12, 1), d(12, MO + 7), &[d(12, MO + 6)]), Due::Open);
    }

    #[test]
    fn zweimal_pro_woche() {
        let wk = Repeat::PerWeek(2);
        assert_eq!(due_on(wk, d(12, 1), d(12, MO + 3), &[d(12, MO)]), Due::Open);
        assert_eq!(due_on(wk, d(12, 1), d(12, MO + 3), &[d(12, MO), d(12, MO + 1)]), Due::NotToday);
    }

    #[test]
    fn teilschritte_halten_je_nach_regel() {
        let (mo, so) = (d(12, MO), d(12, MO + 6));
        assert_eq!(step_period(Repeat::Once, mo, &[]), step_period(Repeat::Once, so, &[mo]));
        assert_eq!(step_period(Repeat::PerWeek(1), mo, &[]), "2026-W50-0");
        assert_eq!(step_period(Repeat::PerWeek(1), so, &[]), "2026-W50-0");
        assert_ne!(step_period(Repeat::Daily, mo, &[]), step_period(Repeat::Daily, so, &[]));
    }

    #[test]
    fn mehrmals_pro_woche_neuer_durchgang() {
        let wk = Repeat::PerWeek(2);
        // am Tag des Abhakens bleibt der Schlüssel gleich, am nächsten Tag beginnt Durchgang 2
        assert_eq!(step_period(wk, d(12, MO), &[d(12, MO)]), step_period(wk, d(12, MO), &[]));
        assert_ne!(step_period(wk, d(12, MO + 1), &[d(12, MO)]), step_period(wk, d(12, MO), &[d(12, MO)]));
    }

    #[test]
    fn jahreswechsel_nach_iso_woche() {
        // 31.12.2026 ist ein Donnerstag und gehört zu 2026-W53
        assert_eq!(step_period(Repeat::PerWeek(2), d(12, 31), &[]), "2026-W53-0");
    }

    #[test]
    fn alle_n_tage_ab_letztem_erledigen() {
        let drei = Repeat::EveryNDays(3);
        assert_eq!(due_on(drei, d(12, 1), d(12, 2), &[d(12, 1)]), Due::NotToday);
        assert_eq!(due_on(drei, d(12, 1), d(12, 3), &[d(12, 1)]), Due::NotToday);
        assert_eq!(due_on(drei, d(12, 1), d(12, 4), &[d(12, 1)]), Due::Open);
        // einen Tag später erledigt, dann zählt das neue Datum und kein festes Raster
        assert_eq!(due_on(drei, d(12, 1), d(12, 5), &[d(12, 1), d(12, 5)]), Due::Done);
        assert_eq!(due_on(drei, d(12, 1), d(12, 7), &[d(12, 1), d(12, 5)]), Due::NotToday);
        assert_eq!(due_on(drei, d(12, 1), d(12, 8), &[d(12, 1), d(12, 5)]), Due::Open);
    }

    #[test]
    fn alle_n_tage_ohne_erledigen_ab_start_offen() {
        let sieben = Repeat::EveryNDays(7);
        assert_eq!(due_on(sieben, d(12, 3), d(12, 2), &[]), Due::NotToday);
        assert_eq!(due_on(sieben, d(12, 3), d(12, 3), &[]), Due::Open);
        assert_eq!(due_on(sieben, d(12, 3), d(12, 20), &[]), Due::Open);
    }

    #[test]
    fn alle_n_tage_spaetes_abhaken_aendert_vergangenheit_nicht() {
        let drei = Repeat::EveryNDays(3);
        let done = [d(12, 1), d(12, 6)];
        assert_eq!(due_on(drei, d(12, 1), d(12, 4), &done), Due::Open);
        assert_eq!(due_on(drei, d(12, 1), d(12, 5), &done), Due::Open);
        assert_eq!(due_on(drei, d(12, 1), d(12, 6), &done), Due::Done);
    }

    #[test]
    fn alle_n_tage_teilschritte_bis_zum_naechsten_erledigen() {
        let drei = Repeat::EveryNDays(3);
        assert_eq!(step_period(drei, d(12, 4), &[]), "seit-start");
        assert_eq!(step_period(drei, d(12, 4), &[d(12, 1)]), "seit-2026-12-01");
        // am Tag des Erledigens bleibt der Schlüssel, am Tag danach beginnt ein neuer
        assert_eq!(step_period(drei, d(12, 4), &[d(12, 1), d(12, 4)]), "seit-2026-12-01");
        assert_eq!(step_period(drei, d(12, 5), &[d(12, 1), d(12, 4)]), "seit-2026-12-04");
    }

    #[test]
    fn bei_gelegenheit_nie_offen() {
        let sieben = Repeat::Loose(7);
        assert_eq!(due_on(sieben, d(12, 1), d(12, 20), &[]), Due::NotToday);
        assert_eq!(due_on(sieben, d(12, 1), d(12, 20), &[d(12, 2)]), Due::NotToday);
        assert_eq!(due_on(sieben, d(12, 1), d(12, 3), &[d(12, 2), d(12, 3)]), Due::Done);
        // ohne nächsten Tag, sonst stünde irgendwo „in 3 Tagen“
        let info = due_info(sieben, d(12, 1), d(12, 5), &[d(12, 2)]);
        assert_eq!(info, DueInfo { due: Due::NotToday, last_done: Some(d(12, 2)), next_day: None });
    }

    #[test]
    fn bei_gelegenheit_teilschritte_nach_dem_abhaken_leer() {
        let sieben = Repeat::Loose(7);
        assert_eq!(step_period(sieben, d(12, 4), &[d(12, 4)]), step_period(sieben, d(12, 4), &[]));
        assert_eq!(step_period(sieben, d(12, 5), &[d(12, 4)]), "seit-2026-12-04");
    }

    #[test]
    fn due_info_bad_alle_sieben_tage() {
        let sieben = Repeat::EveryNDays(7);
        let done = [d(11, 30)];
        // Mittwoch nach dem Montag: nicht fällig, in 5 Tagen wieder
        let mi = due_info(sieben, d(11, 1), d(12, 2), &done);
        assert_eq!(mi, DueInfo { due: Due::NotToday, last_done: Some(d(11, 30)), next_day: Some(d(12, 7)) });
        // Dienstag eine Woche später: seit 8 Tagen offen, fällig ist heute
        let di = due_info(sieben, d(11, 1), d(12, 8), &done);
        assert_eq!(di, DueInfo { due: Due::Open, last_done: Some(d(11, 30)), next_day: Some(d(12, 8)) });
        let erledigt = due_info(sieben, d(11, 1), d(12, 8), &[d(11, 30), d(12, 8)]);
        assert_eq!(erledigt, DueInfo { due: Due::Done, last_done: Some(d(12, 8)), next_day: Some(d(12, 15)) });
    }

    #[test]
    fn due_info_ohne_erledigen_und_vor_dem_start() {
        let drei = Repeat::EveryNDays(3);
        let offen = due_info(drei, d(12, 3), d(12, 5), &[]);
        assert_eq!(offen, DueInfo { due: Due::Open, last_done: None, next_day: Some(d(12, 5)) });
        let vorher = due_info(drei, d(12, 3), d(12, 1), &[]);
        assert_eq!(vorher, DueInfo { due: Due::NotToday, last_done: None, next_day: Some(d(12, 3)) });
    }

    #[test]
    fn due_info_ignoriert_spaetere_erledigungen() {
        let info = due_info(Repeat::EveryNDays(3), d(12, 1), d(12, 4), &[d(12, 1), d(12, 6)]);
        assert_eq!(info, DueInfo { due: Due::Open, last_done: Some(d(12, 1)), next_day: Some(d(12, 4)) });
    }

    #[test]
    fn due_info_ohne_naechsten_tag_bei_anderen_regeln() {
        let info = due_info(Repeat::PerWeek(1), d(12, 1), d(12, MO + 2), &[d(12, MO)]);
        assert_eq!(info, DueInfo { due: Due::NotToday, last_done: Some(d(12, MO)), next_day: None });
        assert_eq!(due_info(Repeat::Daily, d(12, 1), d(12, MO), &[]).next_day, None);
    }
}
