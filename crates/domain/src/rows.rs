/// Alle Fragen, die auf „Heute“ stehen können.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RowKind {
    Deadline { days: u32 },
    Comeback,
    Session,
    /// `days` bis zur Abreise, 0 am Reisetag; `short`: es fehlen Tabletten
    Journey { days: u32, short: bool },
    Night,
    FullDay,
    /// `early`: der Termin beginnt vor zwölf
    Ask { early: bool },
    Check,
    Week,
    Signs,
    Gift,
    Food { cooking: bool },
    Form,
    Checkup,
    /// `days` bis zum letzten Tag der Plakette, leer nach dem Ablauf
    Car { days: Option<u32> },
    Booklet,
    Plant,
    Sky,
    Cabinet,
    Idea,
}

const SOON_DAYS: u32 = 7;
const QUIET_DAYS: u32 = 3;
const QUIET_JOURNEY_DAYS: u32 = 1;
// ein Rezept braucht länger als einen Tag
const QUIET_SHORT_DAYS: u32 = 4;

fn rank(kind: RowKind) -> u8 {
    match kind {
        RowKind::Deadline { days } | RowKind::Car { days: Some(days) } if days <= SOON_DAYS => 1,
        RowKind::Comeback => 2,
        RowKind::Ask { early: true } => 3,
        RowKind::Night => 4,
        RowKind::Ask { early: false } => 5,
        RowKind::Check => 6,
        RowKind::Session => 7,
        RowKind::Journey { .. } => 8,
        RowKind::FullDay => 9,
        RowKind::Week => 10,
        RowKind::Signs => 11,
        RowKind::Deadline { .. } => 12,
        RowKind::Gift => 13,
        RowKind::Food { .. } => 14,
        RowKind::Form => 15,
        RowKind::Checkup => 16,
        RowKind::Car { .. } => 17,
        RowKind::Booklet => 18,
        RowKind::Plant => 19,
        RowKind::Sky => 20,
        RowKind::Cabinet => 21,
        RowKind::Idea => 22,
    }
}

/// Welche Frage dasteht; `back_today` heißt, der Wiedereinstieg ist heute schon beantwortet.
pub fn quiet_row(candidates: &[RowKind], day_is_quiet: bool, back_today: bool) -> Option<RowKind> {
    let fits = |kind: &RowKind| match *kind {
        RowKind::Deadline { days } | RowKind::Car { days: Some(days) } if day_is_quiet => days <= QUIET_DAYS,
        RowKind::Journey { days, short: true } if day_is_quiet => days <= QUIET_SHORT_DAYS,
        RowKind::Journey { days, .. } if day_is_quiet => days <= QUIET_JOURNEY_DAYS,
        RowKind::Food { cooking } if day_is_quiet => !cooking,
        _ if day_is_quiet => false,
        _ => !back_today || rank(*kind) == 1,
    };
    let earliest = |kind: &RowKind| match *kind {
        RowKind::Deadline { days } | RowKind::Journey { days, .. } | RowKind::Car { days: Some(days) } => days,
        _ => 0,
    };
    candidates.iter().copied().filter(fits).min_by_key(|kind| (rank(*kind), earliest(kind)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use RowKind::*;

    const RANKED: [RowKind; 22] = [
        Deadline { days: 7 },
        Comeback,
        Ask { early: true },
        Night,
        Ask { early: false },
        Check,
        Session,
        Journey { days: 10, short: false },
        FullDay,
        Week,
        Signs,
        Deadline { days: 8 },
        Gift,
        Food { cooking: true },
        Form,
        Checkup,
        Car { days: Some(8) },
        Booklet,
        Plant,
        Sky,
        Cabinet,
        Idea,
    ];

    fn away(days: u32) -> RowKind {
        Journey { days, short: false }
    }

    #[test]
    fn jeder_rang_geht_vor_dem_naechsten() {
        for pair in RANKED.windows(2) {
            assert_eq!(quiet_row(&[pair[1], pair[0]], false, false), Some(pair[0]));
            assert_eq!(quiet_row(pair, false, false), Some(pair[0]));
        }
        let mut upside_down = RANKED;
        upside_down.reverse();
        assert_eq!(quiet_row(&upside_down, false, false), Some(RANKED[0]));
    }

    #[test]
    fn ohne_kandidaten_steht_nichts_da() {
        for quiet in [false, true] {
            assert_eq!(quiet_row(&[], quiet, false), None);
        }
    }

    #[test]
    fn ohne_antwort_verdeckt_der_volle_tag_weder_termin_noch_abend() {
        assert_eq!(quiet_row(&[Night, FullDay, Ask { early: true }], false, false), Some(Ask { early: true }));
        assert_eq!(quiet_row(&[FullDay, Session, Check], false, false), Some(Check));
        assert_eq!(quiet_row(&[Food { cooking: false }, Check], false, false), Some(Check));
    }

    #[test]
    fn frist_mit_sieben_tagen_ganz_vorn_mit_acht_nach_den_zeichen() {
        assert_eq!(quiet_row(&[Session, Deadline { days: 7 }], false, false), Some(Deadline { days: 7 }));
        assert_eq!(quiet_row(&[Signs, Deadline { days: 8 }], false, false), Some(Signs));
        assert_eq!(quiet_row(&[Deadline { days: 5 }, Deadline { days: 2 }], false, false), Some(Deadline { days: 2 }));
    }

    #[test]
    fn ruhiger_tag_kennt_nur_frist_nahe_reise_und_essen_ohne_kochen() {
        let food = Food { cooking: false };
        assert_eq!(quiet_row(&[Deadline { days: 3 }, food], true, false), Some(Deadline { days: 3 }));
        assert_eq!(quiet_row(&[Deadline { days: 4 }, food], true, false), Some(food));
        assert_eq!(quiet_row(&[Deadline { days: 4 }], true, false), None);
        assert_eq!(quiet_row(&[Food { cooking: true }], true, false), None);
        for kind in RANKED.into_iter().filter(|k| !matches!(k, Deadline { .. })) {
            assert_eq!(quiet_row(&[kind], true, false), None);
        }
    }

    #[test]
    fn vorsorge_steht_zwischen_fragebogen_und_pflanzen_und_wartet_am_ruhigen_tag() {
        assert_eq!(quiet_row(&[Plant, Checkup, Form], false, false), Some(Form));
        assert_eq!(quiet_row(&[Plant, Checkup], false, false), Some(Checkup));
        assert_eq!(quiet_row(&[Checkup, Food { cooking: false }], true, false), Some(Food { cooking: false }));
        assert_eq!(quiet_row(&[Checkup], true, false), None);
        assert_eq!(quiet_row(&[Checkup], false, true), None);
    }

    #[test]
    fn plakette_rueckt_wie_eine_frist_vor_und_wartet_nach_dem_ablauf() {
        let car = |days| Car { days: Some(days) };
        let over = Car { days: None };
        assert_eq!(quiet_row(&[Comeback, car(7)], false, false), Some(car(7)));
        assert_eq!(quiet_row(&[Checkup, car(8)], false, false), Some(Checkup));
        assert_eq!(quiet_row(&[car(5), Deadline { days: 2 }], false, false), Some(Deadline { days: 2 }));
        assert_eq!(quiet_row(&[Deadline { days: 5 }, car(2)], false, false), Some(car(2)));
        assert_eq!(quiet_row(&[Checkup, over], false, false), Some(Checkup));
        assert_eq!(quiet_row(&[Booklet, over], false, false), Some(over));
        assert_eq!(quiet_row(&[car(3)], true, false), Some(car(3)));
        for late in [car(4), over] {
            assert_eq!(quiet_row(&[late], true, false), None);
        }
        assert_eq!(quiet_row(&[car(7)], false, true), Some(car(7)));
        assert_eq!(quiet_row(&[over], false, true), None);
    }

    #[test]
    fn am_ruhigen_tag_kommt_die_reise_erst_am_tag_davor() {
        let food = Food { cooking: false };
        assert_eq!(quiet_row(&[away(2)], true, false), None);
        for days in [0, 1] {
            assert_eq!(quiet_row(&[food, away(days)], true, false), Some(away(days)));
            assert_eq!(quiet_row(&[away(days), Deadline { days: 3 }], true, false), Some(Deadline { days: 3 }));
        }
        assert_eq!(quiet_row(&[food, away(2)], true, false), Some(food));
    }

    #[test]
    fn fehlende_tabletten_kommen_am_ruhigen_tag_ab_vier_tagen_vorher() {
        let short = |days| Journey { days, short: true };
        assert_eq!(quiet_row(&[short(5)], true, false), None);
        for days in 0..=4 {
            assert_eq!(quiet_row(&[Food { cooking: false }, short(days)], true, false), Some(short(days)));
        }
        assert_eq!(quiet_row(&[short(4), Deadline { days: 3 }], true, false), Some(Deadline { days: 3 }));
        // die frühere Reise ohne Mangel wartet und verdeckt ihn nicht
        assert_eq!(quiet_row(&[away(2), short(4)], true, false), Some(short(4)));
        assert_eq!(quiet_row(&[short(0)], false, true), None);
    }

    #[test]
    fn von_zwei_reisen_kommt_die_fruehere() {
        assert_eq!(quiet_row(&[away(4), away(1)], false, false), Some(away(1)));
        assert_eq!(quiet_row(&[FullDay, away(10), away(3)], false, false), Some(away(3)));
    }

    #[test]
    fn nach_dem_wiedereinstieg_kommt_nur_noch_die_nahe_frist() {
        assert_eq!(quiet_row(&[Night, Deadline { days: 7 }], false, true), Some(Deadline { days: 7 }));
        assert_eq!(quiet_row(&[Night, Deadline { days: 8 }, Food { cooking: false }], false, true), None);
        assert_eq!(quiet_row(&[away(0)], false, true), None);
        // geht danach doch nichts mehr, zählt der ruhige Tag
        assert_eq!(quiet_row(&[Food { cooking: false }], true, true), Some(Food { cooking: false }));
    }
}
