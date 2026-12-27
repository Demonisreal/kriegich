use domain::signs;

use crate::api::motivation::to_days;
use crate::api::stats::{self, StatsInput};
use crate::api::tasks::parse_day;

pub enum SignKind {
    Own,
    Left,
    Anxious,
    DriveLow,
    MoodLow,
    SleepShort,
    SleepLong,
    Elevated,
    Silent,
}

/// `bound` in Minuten Schlaf, Stufe 1 bis 5 oder Angst 0 bis 10. Zeichen aus einem ausgeschalteten Bereich nicht mitgeben.
pub struct SignRule {
    pub id: String,
    pub kind: SignKind,
    pub bound: Option<u32>,
    pub days: u32,
    pub from_day: String,
}

/// Antwort im Abend-Check, ohne gespeicherten Abend-Check gibt es keine.
pub struct SignAsked {
    pub sign_id: String,
    pub day: String,
    pub yes: bool,
}

/// `traces` sind alle Tage mit einem Eintrag, die Tage der kleineren Ansicht stehen in `stats.small`.
pub struct SignInput {
    pub stats: StatsInput,
    pub traces: Vec<String>,
    pub asked: Vec<SignAsked>,
    pub signs: Vec<SignRule>,
}

pub enum NoticeKind {
    High,
    Together,
    Silent,
}

/// `ids` nach Treffern sortiert, `days` nur bei `Silent`.
pub struct SignNotice {
    pub kind: NoticeKind,
    pub ids: Vec<String>,
    pub days: Option<u32>,
}

/// `count` fehlt, solange ein Zeichen aus `thin` zu wenig Einträge hat.
pub struct SignTries {
    pub count: Option<u32>,
    pub thin: Vec<String>,
}

struct Facts {
    stats: domain::stats::StatsInput,
    traces: Vec<chrono::NaiveDate>,
    asked: Vec<signs::SignDay>,
    rules: Vec<signs::Sign>,
}

impl Facts {
    fn new(input: SignInput) -> Result<Self, String> {
        Ok(Facts {
            stats: stats::to_input(input.stats)?,
            traces: to_days(&input.traces)?,
            asked: input
                .asked
                .into_iter()
                .map(|a| Ok(signs::SignDay { day: parse_day(&a.day)?, sign_id: a.sign_id, yes: a.yes }))
                .collect::<Result<_, String>>()?,
            rules: input
                .signs
                .into_iter()
                .map(|s| {
                    Ok(signs::Sign {
                        from: parse_day(&s.from_day)?,
                        id: s.id,
                        kind: match s.kind {
                            SignKind::Own => signs::SignKind::Own,
                            SignKind::Left => signs::SignKind::Left,
                            SignKind::Anxious => signs::SignKind::Anxious,
                            SignKind::DriveLow => signs::SignKind::DriveLow,
                            SignKind::MoodLow => signs::SignKind::MoodLow,
                            SignKind::SleepShort => signs::SignKind::SleepShort,
                            SignKind::SleepLong => signs::SignKind::SleepLong,
                            SignKind::Elevated => signs::SignKind::Elevated,
                            SignKind::Silent => signs::SignKind::Silent,
                        },
                        bound: s.bound,
                        days: s.days,
                    })
                })
                .collect::<Result<_, String>>()?,
        })
    }

    fn input(&self) -> signs::SignInput<'_> {
        signs::SignInput {
            stats: &self.stats,
            traces: &self.traces,
            own: &self.asked,
            small: &self.stats.small,
            signs: &self.rules,
        }
    }
}

/// `answered` ist der Tag der letzten Antwort, `answered_high` der letzten Antwort auf „Aufgedreht“.
pub fn sign_notice(
    input: SignInput,
    need: u32,
    rest: u32,
    answered: Option<String>,
    answered_high: Option<String>,
) -> Result<Option<SignNotice>, String> {
    let last = signs::Answered {
        any: answered.as_deref().map(parse_day).transpose()?,
        high: answered_high.as_deref().map(parse_day).transpose()?,
    };
    Ok(signs::notice(&Facts::new(input)?.input(), need, rest, last).map(|n| match n {
        signs::Notice::High(hit) => SignNotice { kind: NoticeKind::High, ids: vec![hit.id], days: None },
        signs::Notice::Together(hits) => {
            SignNotice { kind: NoticeKind::Together, ids: hits.into_iter().map(|h| h.id).collect(), days: None }
        }
        signs::Notice::Silent { id, days } => {
            SignNotice { kind: NoticeKind::Silent, ids: vec![id], days: Some(days) }
        }
    }))
}

/// Wie oft der Hinweis in den letzten 90 Tagen gekommen wäre.
pub fn sign_tries(input: SignInput, need: u32, rest: u32) -> Result<SignTries, String> {
    let tries = signs::tries(&Facts::new(input)?.input(), need, rest);
    Ok(SignTries { count: tries.count, thin: tries.thin })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::stats::{ElevatedFact, MoodDay};

    // heute ist der 22., Antrieb 1 vom 18. bis 21.
    fn input() -> SignInput {
        let mut stats = stats::tests::input();
        stats.today = "2026-12-22".into();
        stats.moods = (18..22)
            .map(|d| MoodDay { day: format!("2026-12-{d}"), mood: None, drive: Some(1), word: None })
            .collect();
        SignInput {
            traces: stats.moods.iter().map(|m| m.day.clone()).collect(),
            stats,
            asked: vec![],
            signs: vec![rule("antrieb", SignKind::DriveLow, Some(2), 4)],
        }
    }

    fn rule(id: &str, kind: SignKind, bound: Option<u32>, days: u32) -> SignRule {
        SignRule { id: id.into(), kind, bound, days, from_day: "2026-12-07".into() }
    }

    fn ids(shown: Option<SignNotice>) -> Vec<String> {
        shown.map_or(vec![], |n| n.ids)
    }

    #[test]
    fn antrieb_an_vier_tagen_bis_zur_antwort() {
        let shown = sign_notice(input(), 2, 14, None, None).unwrap().unwrap();
        assert!(matches!(shown.kind, NoticeKind::Together));
        assert_eq!((shown.ids, shown.days), (vec!["antrieb".into()], None));
        assert_eq!(ids(sign_notice(input(), 2, 14, Some("2026-12-22".into()), None).unwrap()), [""; 0]);
    }

    #[test]
    fn aufgedreht_ruht_nur_nach_eigener_antwort() {
        let high = || {
            let mut inp = input();
            inp.stats.elevated =
                (20..22).map(|d| ElevatedFact { day: format!("2026-12-{d}"), yes: true }).collect();
            inp.signs.push(rule("hoch", SignKind::Elevated, None, 2));
            inp
        };
        let day = || Some("2026-12-22".to_string());
        assert_eq!(ids(sign_notice(high(), 1, 14, day(), None).unwrap()), ["hoch"]);
        assert_eq!(ids(sign_notice(high(), 1, 14, day(), day()).unwrap()), [""; 0]);
    }

    #[test]
    fn eigenes_zeichen_nur_mit_antwort() {
        let own = |days: std::ops::Range<u32>| {
            let mut inp = input();
            inp.signs = vec![rule("rückzug", SignKind::Own, None, 4)];
            inp.asked = days
                .map(|d| SignAsked { sign_id: "rückzug".into(), day: format!("2026-12-{d}"), yes: true })
                .collect();
            ids(sign_notice(inp, 1, 14, None, None).unwrap())
        };
        assert_eq!(own(19..22), [""; 0]);
        assert_eq!(own(18..22), ["rückzug"]);
    }

    #[test]
    fn tage_der_kleineren_ansicht_sind_nicht_liegen_geblieben() {
        let left = |small: &[&str]| {
            let mut inp = input();
            inp.signs = vec![rule("liegt", SignKind::Left, None, 4)];
            inp.stats.small = small.iter().map(|d| d.to_string()).collect();
            ids(sign_notice(inp, 1, 14, None, None).unwrap())
        };
        assert_eq!(left(&[]), ["liegt"]);
        assert_eq!(left(&["2026-12-19"]), [""; 0]);
    }

    #[test]
    fn leere_tage_und_probe() {
        let mut inp = input();
        inp.traces = vec!["2026-12-16".into()];
        inp.signs = vec![rule("leer", SignKind::Silent, None, 5)];
        let shown = sign_notice(inp, 2, 14, None, None).unwrap().unwrap();
        assert!(matches!(shown.kind, NoticeKind::Silent));
        assert_eq!(shown.days, Some(5));

        let tries = sign_tries(input(), 2, 14).unwrap();
        assert_eq!((tries.count, tries.thin), (None, vec!["antrieb".to_string()]));
        let mut broken = input();
        broken.signs[0].from_day = "gestern".into();
        assert_eq!(sign_tries(broken, 2, 14).err(), Some("kein Datum: gestern".into()));
    }
}
