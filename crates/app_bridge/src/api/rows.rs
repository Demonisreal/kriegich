use domain::rows;

pub enum RowKind {
    Deadline,
    Comeback,
    Session,
    Journey,
    JourneyShort,
    Night,
    FullDay,
    AskEarly,
    Ask,
    Check,
    Week,
    Signs,
    Gift,
    FoodReady,
    FoodToCook,
    Form,
    Checkup,
    Car,
    Booklet,
    Plant,
    Sky,
    Cabinet,
    Idea,
}

/// `days` bis zum letzten Tag bei `Deadline` und `Car` (leer nach dem Ablauf), bis zur Abreise bei `Journey` und `JourneyShort`.
pub struct RowCandidate {
    pub kind: RowKind,
    pub days: Option<u32>,
}

/// Platz der Frage in `candidates`, die auf „Heute“ dasteht.
#[flutter_rust_bridge::frb(sync)]
pub fn quiet_row(candidates: Vec<RowCandidate>, day_is_quiet: bool, back_today: bool) -> Option<u32> {
    let kinds: Vec<_> = candidates
        .iter()
        .map(|c| match c.kind {
            RowKind::Deadline => rows::RowKind::Deadline { days: c.days.unwrap_or(0) },
            RowKind::Comeback => rows::RowKind::Comeback,
            RowKind::Session => rows::RowKind::Session,
            RowKind::Journey => rows::RowKind::Journey { days: c.days.unwrap_or(0), short: false },
            RowKind::JourneyShort => rows::RowKind::Journey { days: c.days.unwrap_or(0), short: true },
            RowKind::Night => rows::RowKind::Night,
            RowKind::FullDay => rows::RowKind::FullDay,
            RowKind::AskEarly => rows::RowKind::Ask { early: true },
            RowKind::Ask => rows::RowKind::Ask { early: false },
            RowKind::Check => rows::RowKind::Check,
            RowKind::Week => rows::RowKind::Week,
            RowKind::Signs => rows::RowKind::Signs,
            RowKind::Gift => rows::RowKind::Gift,
            RowKind::FoodReady => rows::RowKind::Food { cooking: false },
            RowKind::FoodToCook => rows::RowKind::Food { cooking: true },
            RowKind::Form => rows::RowKind::Form,
            RowKind::Checkup => rows::RowKind::Checkup,
            RowKind::Car => rows::RowKind::Car { days: c.days },
            RowKind::Booklet => rows::RowKind::Booklet,
            RowKind::Plant => rows::RowKind::Plant,
            RowKind::Sky => rows::RowKind::Sky,
            RowKind::Cabinet => rows::RowKind::Cabinet,
            RowKind::Idea => rows::RowKind::Idea,
        })
        .collect();
    let shown = rows::quiet_row(&kinds, day_is_quiet, back_today)?;
    kinds.iter().position(|k| *k == shown).map(|at| at as u32)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(kind: RowKind) -> RowCandidate {
        RowCandidate { kind, days: None }
    }

    #[test]
    fn der_platz_der_frage_kommt_zurueck() {
        let asked = || vec![row(RowKind::FoodToCook), row(RowKind::Check), row(RowKind::FoodReady)];
        assert_eq!(quiet_row(asked(), false, false), Some(1));
        assert_eq!(quiet_row(asked(), true, false), Some(2));
        assert_eq!(quiet_row(vec![], false, false), None);
    }

    #[test]
    fn frist_rueckt_nach_tagen() {
        let due = |days| vec![row(RowKind::Night), RowCandidate { kind: RowKind::Deadline, days: Some(days) }];
        assert_eq!(quiet_row(due(7), false, false), Some(1));
        assert_eq!(quiet_row(due(8), false, false), Some(0));
    }

    #[test]
    fn reise_rueckt_nach_tagen() {
        let away = |days| RowCandidate { kind: RowKind::Journey, days: Some(days) };
        assert_eq!(quiet_row(vec![away(5), away(2), row(RowKind::FullDay)], false, false), Some(1));
        assert_eq!(quiet_row(vec![away(2)], true, false), None);
        assert_eq!(quiet_row(vec![row(RowKind::FoodReady), away(1)], true, false), Some(1));
        let short = |days| RowCandidate { kind: RowKind::JourneyShort, days: Some(days) };
        assert_eq!(quiet_row(vec![away(2), short(4)], true, false), Some(1));
        assert_eq!(quiet_row(vec![short(5)], true, false), None);
    }
}
