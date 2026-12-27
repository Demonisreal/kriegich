use chrono::{NaiveDate, NaiveDateTime};
use domain::money;

use crate::api::tasks::parse_day;

#[derive(Clone, Copy)]
pub enum MoneyFlow {
    Cost,
    Income,
}

#[derive(Clone, Copy)]
pub enum NoticeUnit {
    Days,
    Weeks,
    Months,
}

/// Alle Tage sind Kalendertage, nicht App-Tage. `anchor` ist ein bekannter Buchungstag, `end` der letzte.
pub struct MoneyFact {
    pub id: String,
    pub flow: MoneyFlow,
    pub cents: i64,
    pub every_months: u32,
    pub anchor: String,
    pub end: Option<String>,
}

/// `at` in Ortszeit ohne Zone, `2026-12-20T12:00:00`. Bei einem Pfandbon sind `cents` negativ.
pub struct MoneySpend {
    pub id: String,
    pub at: String,
    pub cents: i64,
}

pub struct MoneyDue {
    pub item: String,
    pub day: String,
}

pub struct MoneyStand {
    pub at: String,
    pub cents: i64,
    pub open: Vec<MoneyDue>,
    pub open_spends: Vec<String>,
    pub done_spends: Vec<String>,
    pub early: Vec<MoneyDue>,
}

/// `start_day` 1 bis 28, 31 heißt „am letzten Tag“.
pub struct MoneyInput {
    pub today: String,
    pub start_day: u32,
    pub stand: Option<MoneyStand>,
    pub items: Vec<MoneyFact>,
    pub spends: Vec<MoneySpend>,
}

/// `euros` fehlt ohne Stand oder bei einem zu alten. `counted` sind die Ausgaben, die nicht im Stand stecken.
pub struct MoneyOutlook {
    pub to: String,
    pub euros: Option<i64>,
    pub coming: Vec<MoneyDue>,
    pub counted: Vec<String>,
}

pub struct MoneyAsk {
    pub recent: Vec<MoneyDue>,
    pub early: Vec<MoneyDue>,
    pub spends: Vec<String>,
}

pub struct ContractFact {
    pub term_end: Option<String>,
    pub notice_count: Option<u32>,
    pub notice_unit: Option<NoticeUnit>,
    pub renew_months: Option<u32>,
    pub end: Option<String>,
    pub keep_until: Option<String>,
}

pub enum CancelKind {
    Until,
    AnyTime,
    Ending,
    Ended,
}

/// `by` nur bei `Until`, `renews_until` fehlt dort, wenn es danach monatlich weitergeht. `Ended` hat kein `ends`.
pub struct CancelInfo {
    pub kind: CancelKind,
    pub by: Option<String>,
    pub ends: Option<String>,
    pub renews_until: Option<String>,
    pub hint: bool,
}

fn parse_at(at: &str) -> Result<NaiveDateTime, String> {
    at.parse().map_err(|_| format!("kein Zeitpunkt: {at}"))
}

fn to_flow(flow: MoneyFlow) -> money::Flow {
    match flow {
        MoneyFlow::Cost => money::Flow::Cost,
        MoneyFlow::Income => money::Flow::Income,
    }
}

pub(crate) fn to_item(fact: &MoneyFact) -> Result<money::Item, String> {
    Ok(money::Item {
        id: fact.id.clone(),
        flow: to_flow(fact.flow),
        cents: fact.cents,
        every_months: fact.every_months,
        anchor: parse_day(&fact.anchor)?,
        end: fact.end.as_deref().map(parse_day).transpose()?,
    })
}

pub(crate) fn to_spend(spend: MoneySpend) -> Result<money::Spend, String> {
    Ok(money::Spend { at: parse_at(&spend.at)?, id: spend.id, cents: spend.cents })
}

fn to_dues(dues: Vec<MoneyDue>) -> Result<Vec<money::Due>, String> {
    dues.into_iter().map(|due| Ok(money::Due { day: parse_day(&due.day)?, item: due.item })).collect()
}

pub(crate) fn from_due(due: money::Due) -> MoneyDue {
    MoneyDue { day: due.day.to_string(), item: due.item }
}

fn from_dues(dues: Vec<money::Due>) -> Vec<MoneyDue> {
    dues.into_iter().map(from_due).collect()
}

pub(crate) fn to_stand(stand: MoneyStand) -> Result<money::Balance, String> {
    Ok(money::Balance {
        at: parse_at(&stand.at)?,
        cents: stand.cents,
        open: to_dues(stand.open)?,
        open_spends: stand.open_spends,
        done_spends: stand.done_spends,
        early: to_dues(stand.early)?,
    })
}

pub(crate) fn days(texts: &[String]) -> Result<Vec<NaiveDate>, String> {
    texts.iter().map(|d| parse_day(d)).collect()
}

pub(crate) fn to_input(input: MoneyInput) -> Result<money::MoneyInput, String> {
    Ok(money::MoneyInput {
        today: parse_day(&input.today)?,
        start_day: input.start_day,
        balance: input.stand.map(to_stand).transpose()?,
        items: input.items.iter().map(to_item).collect::<Result<_, _>>()?,
        spends: input.spends.into_iter().map(to_spend).collect::<Result<_, _>>()?,
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn money_outlook(input: MoneyInput) -> Result<MoneyOutlook, String> {
    let input = to_input(input)?;
    let counted = input.balance.iter().flat_map(|stand| {
        input.spends.iter().filter(|s| money::not_booked(s, stand)).map(|s| s.id.clone())
    });
    let counted = counted.collect();
    let seen = money::outlook(&input);
    Ok(MoneyOutlook {
        to: seen.to.to_string(),
        euros: seen.left.map(money::whole_euros),
        coming: from_dues(seen.coming),
        counted,
    })
}

/// Wonach beim Eintragen eines Stands an `day` gefragt wird.
#[flutter_rust_bridge::frb(sync)]
pub fn money_ask(items: Vec<MoneyFact>, spends: Vec<MoneySpend>, day: String) -> Result<MoneyAsk, String> {
    let items = items.iter().map(to_item).collect::<Result<Vec<_>, _>>()?;
    let spends = spends.into_iter().map(to_spend).collect::<Result<Vec<_>, _>>()?;
    let ask = money::ask(&items, &spends, parse_day(&day)?);
    Ok(MoneyAsk { recent: from_dues(ask.recent), early: from_dues(ask.early), spends: ask.spends })
}

/// Der erste Buchungstag ab `from`, höchstens ein Jahr voraus.
#[flutter_rust_bridge::frb(sync)]
pub fn money_next(item: MoneyFact, from: String) -> Result<Option<String>, String> {
    let from = parse_day(&from)?;
    let to = from + chrono::Days::new(366);
    Ok(money::dues(&to_item(&item)?, from, to).first().map(|day| day.to_string()))
}

/// Anker für einen Posten, der am letzten Tag des Monats von `due` das nächste Mal kommt.
#[flutter_rust_bridge::frb(sync)]
pub fn money_end_anchor(due: String, every_months: u32) -> Result<String, String> {
    Ok(money::end_anchor(parse_day(&due)?, every_months).to_string())
}

/// Leer, solange Laufzeitende, Frist oder Verlängerung fehlt.
#[flutter_rust_bridge::frb(sync)]
pub fn money_cancel(contract: ContractFact, today: String) -> Result<Option<CancelInfo>, String> {
    let day = |text: &Option<String>| text.as_deref().map(parse_day).transpose();
    let notice = contract.notice_count.zip(contract.notice_unit).map(|(count, unit)| money::Notice {
        count,
        unit: match unit {
            NoticeUnit::Days => money::NoticeUnit::Days,
            NoticeUnit::Weeks => money::NoticeUnit::Weeks,
            NoticeUnit::Months => money::NoticeUnit::Months,
        },
    });
    let contract = money::Contract {
        term_end: day(&contract.term_end)?,
        notice,
        renew_months: contract.renew_months,
        end: day(&contract.end)?,
        keep_until: day(&contract.keep_until)?,
    };
    let bare = |kind, ends: Option<NaiveDate>| CancelInfo {
        kind,
        by: None,
        ends: ends.map(|d| d.to_string()),
        renews_until: None,
        hint: false,
    };
    Ok(money::cancel(&contract, parse_day(&today)?).map(|cancel| match cancel {
        money::Cancel::Until { by, ends, after, hint } => CancelInfo {
            by: Some(by.to_string()),
            renews_until: match after {
                money::After::Renews { until } => Some(until.to_string()),
                money::After::Monthly => None,
            },
            hint,
            ..bare(CancelKind::Until, Some(ends))
        },
        money::Cancel::AnyTime { ends } => bare(CancelKind::AnyTime, Some(ends)),
        money::Cancel::Ending { on } => bare(CancelKind::Ending, Some(on)),
        money::Cancel::Ended => bare(CancelKind::Ended, None),
    }))
}

/// Tage, an denen an eine Frist erinnert wird. Mehrere Verträge am selben Tag ergeben einen.
#[flutter_rust_bridge::frb(sync)]
pub fn money_ping_days(last_days: Vec<String>, silent: Vec<String>) -> Result<Vec<String>, String> {
    let silent = days(&silent)?;
    let pings = money::cancel_pings(&days(&last_days)?, |day| silent.contains(&day));
    Ok(pings.into_iter().map(|day| day.to_string()).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fact(id: &str, flow: MoneyFlow, cents: i64, anchor: &str) -> MoneyFact {
        MoneyFact { id: id.into(), flow, cents, every_months: 1, anchor: anchor.into(), end: None }
    }

    fn spend(id: &str, at: &str, cents: i64) -> MoneySpend {
        MoneySpend { id: id.into(), at: at.into(), cents }
    }

    fn december() -> MoneyInput {
        MoneyInput {
            today: "2026-12-22".into(),
            start_day: 31,
            stand: Some(MoneyStand {
                at: "2026-12-20T12:00:00.000".into(),
                cents: 64_000,
                open: vec![],
                open_spends: vec![],
                done_spends: vec![],
                early: vec![],
            }),
            items: vec![
                fact("handy", MoneyFlow::Cost, 1_499, "2026-11-23"),
                fact("strom", MoneyFlow::Cost, 7_800, "2026-11-28"),
                fact("miete", MoneyFlow::Cost, 60_000, "2026-12-01"),
                fact("gehalt", MoneyFlow::Income, 200_000, "2026-10-31"),
            ],
            spends: vec![
                spend("einkauf", "2026-12-21T18:05:12.345678", 2_340),
                spend("kiosk", "2026-12-19T12:00:00", 1_200),
            ],
        }
    }

    fn shown(dues: &[MoneyDue]) -> Vec<(&str, &str)> {
        dues.iter().map(|due| (due.day.as_str(), due.item.as_str())).collect()
    }

    #[test]
    fn rest_bis_zum_gehalt() {
        let seen = money_outlook(december()).unwrap();
        assert_eq!((seen.to.as_str(), seen.euros), ("2026-12-30", Some(523)));
        assert_eq!(shown(&seen.coming), [("2026-12-23", "handy"), ("2026-12-28", "strom")]);
        assert_eq!(seen.counted, ["einkauf"]);
    }

    #[test]
    fn zu_alter_stand_gibt_keine_zahl_aber_die_ausgaben() {
        let mut input = december();
        input.today = "2027-01-21".into();
        let seen = money_outlook(input).unwrap();
        assert_eq!(seen.euros, None);
        assert_eq!(seen.counted, ["einkauf"]);
    }

    #[test]
    fn gefragt_wird_nach_gerade_und_gleich() {
        let ask = money_ask(december().items, december().spends, "2026-12-28".into()).unwrap();
        assert_eq!(shown(&ask.recent), [("2026-12-23", "handy"), ("2026-12-28", "strom")]);
        assert_eq!(shown(&ask.early), [("2026-12-31", "gehalt")]);
        assert!(ask.spends.is_empty());
    }

    #[test]
    fn naechster_tag_und_anker_am_monatsende() {
        let anchor = money_end_anchor("2027-02-28".into(), 1).unwrap();
        assert_eq!(anchor, "2027-01-31");
        let next = |from: &str| money_next(fact("a", MoneyFlow::Income, 1, &anchor), from.into()).unwrap();
        assert_eq!(next("2027-02-01").as_deref(), Some("2027-02-28"));
        assert_eq!(next("2027-03-01").as_deref(), Some("2027-03-31"));
        let mut over = fact("a", MoneyFlow::Cost, 1, "2026-01-05");
        over.end = Some("2026-06-30".into());
        assert_eq!(money_next(over, "2026-12-22".into()).unwrap(), None);
    }

    fn studio(count: Option<u32>, renew: Option<u32>) -> ContractFact {
        ContractFact {
            term_end: Some("2027-01-31".into()),
            notice_count: count,
            notice_unit: Some(NoticeUnit::Months),
            renew_months: renew,
            end: None,
            keep_until: None,
        }
    }

    #[test]
    fn frist_kommt_flach_an() {
        let info = |contract, today: &str| money_cancel(contract, today.into()).unwrap();
        let year = info(studio(Some(1), Some(12)), "2026-12-22").unwrap();
        assert!(matches!(year.kind, CancelKind::Until) && year.hint);
        assert_eq!(
            (year.by.as_deref(), year.ends.as_deref(), year.renews_until.as_deref()),
            (Some("2026-12-31"), Some("2027-01-31"), Some("2028-01-31"))
        );
        assert_eq!(info(studio(Some(1), Some(0)), "2026-12-22").unwrap().renews_until, None);
        let any = info(studio(Some(1), Some(0)), "2027-01-05").unwrap();
        assert!(matches!(any.kind, CancelKind::AnyTime));
        assert_eq!(any.ends.as_deref(), Some("2027-02-28"));
        assert!(info(studio(None, Some(12)), "2026-12-22").is_none());
        let mut kept = studio(Some(1), Some(12));
        kept.keep_until = Some("2026-12-31".into());
        assert!(!info(kept, "2026-12-22").unwrap().hint);
        let mut gone = studio(Some(1), Some(12));
        gone.end = Some("2027-01-31".into());
        assert!(matches!(info(gone, "2027-02-01").unwrap().kind, CancelKind::Ended));
    }

    #[test]
    fn erinnert_wird_vierzehn_und_drei_tage_vorher() {
        let pings = |last: &[&str], silent: &[&str]| {
            let texts = |days: &[&str]| days.iter().map(|d| d.to_string()).collect();
            money_ping_days(texts(last), texts(silent)).unwrap()
        };
        assert_eq!(pings(&["2026-12-31", "2026-12-31"], &[]), ["2026-12-17", "2026-12-28"]);
        assert_eq!(pings(&["2026-12-31"], &["2026-12-17", "2026-12-28"]), ["2026-12-18", "2026-12-28"]);
    }

    #[test]
    fn kaputtes_kommt_als_fehler_an() {
        let mut input = december();
        input.spends[0].at = "gestern".into();
        assert_eq!(money_outlook(input).err().unwrap(), "kein Zeitpunkt: gestern");
        assert_eq!(money_next(fact("a", MoneyFlow::Cost, 1, "bald"), "2026-12-22".into()).err().unwrap(), "kein Datum: bald");
    }
}
