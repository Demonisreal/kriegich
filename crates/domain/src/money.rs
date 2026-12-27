use std::collections::BTreeSet;

use chrono::{Datelike, Days, Months, NaiveDate, NaiveDateTime, TimeDelta};

pub const BALANCE_MAX_AGE: i64 = 31;
pub const CANCEL_HINT_DAYS: i64 = 28;
pub const CANCEL_PING_DAYS: [i64; 2] = [14, 3];
pub const RECENT_DAYS: i64 = 5;
pub const EARLY_DAYS: i64 = 4;
pub const SPEND_DAYS: i64 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Flow {
    Cost,
    Income,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    pub id: String,
    pub flow: Flow,
    pub cents: i64,
    pub every_months: u32,
    pub anchor: NaiveDate,
    pub end: Option<NaiveDate>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Spend {
    pub id: String,
    pub at: NaiveDateTime,
    pub cents: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Due {
    pub day: NaiveDate,
    pub item: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ask {
    pub recent: Vec<Due>,
    pub early: Vec<Due>,
    pub spends: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Balance {
    pub at: NaiveDateTime,
    pub cents: i64,
    pub open: Vec<Due>,
    pub open_spends: Vec<String>,
    pub done_spends: Vec<String>,
    pub early: Vec<Due>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MoneyInput {
    pub today: NaiveDate,
    pub start_day: u32,
    pub balance: Option<Balance>,
    pub items: Vec<Item>,
    pub spends: Vec<Spend>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Outlook {
    pub to: NaiveDate,
    pub left: Option<i64>,
    pub coming: Vec<Due>,
    pub spent: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoticeUnit {
    Days,
    Weeks,
    Months,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Notice {
    pub count: u32,
    pub unit: NoticeUnit,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Contract {
    pub term_end: Option<NaiveDate>,
    pub notice: Option<Notice>,
    pub renew_months: Option<u32>,
    pub end: Option<NaiveDate>,
    pub keep_until: Option<NaiveDate>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum After {
    Renews { until: NaiveDate },
    Monthly,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cancel {
    Until { by: NaiveDate, ends: NaiveDate, after: After, hint: bool },
    AnyTime { ends: NaiveDate },
    Ending { on: NaiveDate },
    Ended,
}

fn shift(day: NaiveDate, days: i64) -> NaiveDate {
    day.checked_add_signed(TimeDelta::days(days)).unwrap_or(day)
}

fn nth(first: NaiveDate, every_months: u32, k: u32) -> Option<NaiveDate> {
    first.checked_add_months(Months::new(every_months.checked_mul(k)?))
}

pub fn period_end(today: NaiveDate, start_day: u32) -> NaiveDate {
    NaiveDate::from_ymd_opt(today.year() - 1, 12, start_day.clamp(1, 31))
        .and_then(|start| (1..=13).filter_map(|k| nth(start, 1, k)).find(|next| *next > today))
        .map_or(today, |next| shift(next, -1))
}

pub fn dues(item: &Item, from: NaiveDate, to: NaiveDate) -> Vec<NaiveDate> {
    let last = item.end.map_or(to, |end| end.min(to));
    (0..)
        .map_while(|k| nth(item.anchor, item.every_months.max(1), k))
        .take_while(|day| *day <= last)
        .filter(|day| *day >= from)
        .collect()
}

fn month_end(day: NaiveDate) -> Option<NaiveDate> {
    day.with_day(1)?.checked_add_months(Months::new(1))?.pred_opt()
}

/// Anker für „am letzten Tag“: vom 30.11. aus käme sonst nie wieder ein 31.
pub fn end_anchor(due: NaiveDate, every_months: u32) -> NaiveDate {
    let every = every_months.max(1);
    (0..=48 / every)
        .rev()
        .filter_map(|k| month_end(due.checked_sub_months(Months::new(k * every))?))
        .max_by_key(|end| end.day())
        .unwrap_or(due)
}

fn dues_of<'a>(items: impl IntoIterator<Item = &'a Item>, from: NaiveDate, to: NaiveDate) -> Vec<Due> {
    let mut found: Vec<Due> = items
        .into_iter()
        .flat_map(|it| dues(it, from, to).into_iter().map(|day| Due { day, item: it.id.clone() }))
        .collect();
    found.sort();
    found
}

pub fn ask(items: &[Item], spends: &[Spend], day: NaiveDate) -> Ask {
    let paid = shift(day, -SPEND_DAYS)..=day;
    Ask {
        recent: dues_of(items, shift(day, -RECENT_DAYS), day),
        early: dues_of(items.iter().filter(|it| it.flow == Flow::Income), shift(day, 1), shift(day, EARLY_DAYS)),
        spends: spends.iter().filter(|s| paid.contains(&s.at.date())).map(|s| s.id.clone()).collect(),
    }
}

fn to_cents(sum: i128) -> i64 {
    sum.clamp(i64::MIN.into(), i64::MAX.into()) as i64
}

pub fn not_booked(spend: &Spend, stand: &Balance) -> bool {
    !stand.done_spends.contains(&spend.id) && (spend.at > stand.at || stand.open_spends.contains(&spend.id))
}

pub fn outlook(input: &MoneyInput) -> Outlook {
    let MoneyInput { today, start_day, balance, items, spends } = input;
    let Some(stand) = balance.as_ref().filter(|b| (*today - b.at.date()).num_days() <= BALANCE_MAX_AGE) else {
        let to = period_end(*today, *start_day);
        return Outlook { to, left: None, coming: dues_of(items, *today, to), spent: 0 };
    };
    let latest = stand.early.iter().map(|due| due.day).fold(*today, NaiveDate::max);
    let to = period_end(latest, *start_day);

    let mut coming = dues_of(items, shift(stand.at.date(), 1), to);
    coming.retain(|due| !stand.early.contains(due));
    coming.extend(stand.open.iter().filter(|due| items.iter().any(|it| it.id == due.item)).cloned());
    coming.sort();
    coming.dedup();

    let booked: i128 = items
        .iter()
        .map(|it| {
            let times = coming.iter().filter(|due| due.item == it.id).count() as i128;
            match it.flow {
                Flow::Cost => -times * i128::from(it.cents),
                Flow::Income => times * i128::from(it.cents),
            }
        })
        .sum();
    let spent: i128 = spends
        .iter()
        .filter(|s| not_booked(s, stand))
        .map(|s| i128::from(s.cents))
        .sum();
    Outlook { to, left: Some(to_cents(i128::from(stand.cents) + booked - spent)), coming, spent: to_cents(spent) }
}

pub fn whole_euros(cents: i64) -> i64 {
    cents.div_euclid(100)
}

fn last_day(ends: NaiveDate, notice: Notice) -> Option<NaiveDate> {
    match notice.unit {
        NoticeUnit::Days => ends.checked_sub_days(Days::new(notice.count.into())),
        NoticeUnit::Weeks => ends.checked_sub_days(Days::new(u64::from(notice.count) * 7)),
        NoticeUnit::Months => ends.checked_sub_months(Months::new(notice.count)),
    }
}

fn earliest_end(arrived: NaiveDate, notice: Notice) -> Option<NaiveDate> {
    match notice.unit {
        NoticeUnit::Days => arrived.checked_add_days(Days::new(notice.count.into())),
        NoticeUnit::Weeks => arrived.checked_add_days(Days::new(u64::from(notice.count) * 7)),
        NoticeUnit::Months => arrived.checked_add_months(Months::new(notice.count)),
    }
}

pub fn cancel(contract: &Contract, today: NaiveDate) -> Option<Cancel> {
    let term_end = contract.term_end?;
    if let Some(on) = contract.end {
        return Some(if on < today { Cancel::Ended } else { Cancel::Ending { on } });
    }
    let (notice, renew) = (contract.notice?, contract.renew_months?);
    let hint = |by: NaiveDate| (by - today).num_days() <= CANCEL_HINT_DAYS && contract.keep_until != Some(by);

    if renew == 0 {
        let by = last_day(term_end, notice)?;
        if by >= today {
            return Some(Cancel::Until { by, ends: term_end, after: After::Monthly, hint: hint(by) });
        }
        let earliest = earliest_end(today, notice)?;
        let ends = (0..).map_while(|k| nth(term_end, 1, k)).find(|ends| *ends >= earliest)?;
        return Some(Cancel::AnyTime { ends });
    }
    let mut terms = (0..).map_while(|k| nth(term_end, renew, k));
    let (ends, by) =
        terms.by_ref().map_while(|ends| Some((ends, last_day(ends, notice)?))).find(|(_, by)| *by >= today)?;
    let until = terms.next()?;
    Some(Cancel::Until { by, ends, after: After::Renews { until }, hint: hint(by) })
}

pub fn cancel_pings(last_days: &[NaiveDate], silent: impl Fn(NaiveDate) -> bool) -> BTreeSet<NaiveDate> {
    let [first, second] = CANCEL_PING_DAYS;
    last_days
        .iter()
        .flat_map(|by| {
            let moved = (second + 1..=first).rev().map(|n| shift(*by, -n)).find(|day| !silent(*day));
            moved.into_iter().chain([shift(*by, -second)])
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde::de::DeserializeOwned;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        call: String,
        args: Value,
        expect: Value,
    }

    /// id, flow, cents, every_months, anchor, end
    type ItemRow = (String, String, i64, u32, String, Option<String>);

    /// id, at, cents
    type SpendRow = (String, String, i64);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct DuesArgs {
        anchor: String,
        every_months: u32,
        end: Option<String>,
        from: String,
        to: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct AskArgs {
        day: String,
        items: Vec<ItemRow>,
        spends: Vec<SpendRow>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct OutlookArgs {
        today: String,
        start_day: u32,
        balance: Option<CaseBalance>,
        items: Vec<ItemRow>,
        spends: Vec<SpendRow>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseBalance {
        at: String,
        cents: i64,
        /// day, item
        #[serde(default)]
        open: Vec<(String, String)>,
        #[serde(default)]
        open_spends: Vec<String>,
        #[serde(default)]
        done_spends: Vec<String>,
        #[serde(default)]
        early: Vec<(String, String)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CancelArgs {
        today: String,
        term_end: Option<String>,
        notice: Option<(u32, String)>,
        renew_months: Option<u32>,
        end: Option<String>,
        keep_until: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PingArgs {
        last_days: Vec<String>,
        silent: Vec<String>,
    }

    fn take<T: DeserializeOwned>(args: Value) -> T {
        serde_json::from_value(args).unwrap()
    }

    fn at(s: &str) -> NaiveDateTime {
        NaiveDateTime::parse_from_str(s, "%Y-%m-%dT%H:%M").unwrap_or_else(|_| panic!("keine Zeit: {s}"))
    }

    fn items(rows: &[ItemRow]) -> Vec<Item> {
        rows.iter()
            .map(|(id, flow, cents, every_months, anchor, end)| Item {
                id: id.clone(),
                flow: match flow.as_str() {
                    "cost" => Flow::Cost,
                    "income" => Flow::Income,
                    other => panic!("keine Richtung: {other}"),
                },
                cents: *cents,
                every_months: *every_months,
                anchor: day(anchor),
                end: end.as_deref().map(day),
            })
            .collect()
    }

    fn spends(rows: &[SpendRow]) -> Vec<Spend> {
        rows.iter().map(|(id, when, cents)| Spend { id: id.clone(), at: at(when), cents: *cents }).collect()
    }

    fn due_list(rows: &[(String, String)]) -> Vec<Due> {
        rows.iter().map(|(d, item)| Due { day: day(d), item: item.clone() }).collect()
    }

    fn shown(dues: &[Due]) -> Vec<(String, &str)> {
        dues.iter().map(|d| (d.day.to_string(), d.item.as_str())).collect()
    }

    fn contract(a: &CancelArgs) -> Contract {
        Contract {
            term_end: a.term_end.as_deref().map(day),
            notice: a.notice.as_ref().map(|(count, unit)| Notice {
                count: *count,
                unit: match unit.as_str() {
                    "days" => NoticeUnit::Days,
                    "weeks" => NoticeUnit::Weeks,
                    "months" => NoticeUnit::Months,
                    other => panic!("keine Einheit: {other}"),
                },
            }),
            renew_months: a.renew_months,
            end: a.end.as_deref().map(day),
            keep_until: a.keep_until.as_deref().map(day),
        }
    }

    fn cancel_shown(cancel: Option<Cancel>) -> Value {
        match cancel {
            None => Value::Null,
            Some(Cancel::Until { by, ends, after, hint }) => {
                let until = match after {
                    After::Renews { until } => json!(until.to_string()),
                    After::Monthly => json!("monthly"),
                };
                json!({ "by": by.to_string(), "ends": ends.to_string(), "after": until, "hint": hint })
            }
            Some(Cancel::AnyTime { ends }) => json!({ "any_time": ends.to_string() }),
            Some(Cancel::Ending { on }) => json!({ "ending": on.to_string() }),
            Some(Cancel::Ended) => json!("ended"),
        }
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "period_end" => take::<Vec<(String, u32)>>(args["rows"].clone())
                .iter()
                .map(|(today, start_day)| period_end(day(today), *start_day).to_string())
                .collect(),
            "dues" => {
                let a: DuesArgs = take(args);
                let item = Item {
                    id: "x".into(),
                    flow: Flow::Cost,
                    cents: 100,
                    every_months: a.every_months,
                    anchor: day(&a.anchor),
                    end: a.end.as_deref().map(day),
                };
                dues(&item, day(&a.from), day(&a.to)).iter().map(|d| d.to_string()).collect()
            }
            "ask" => {
                let a: AskArgs = take(args);
                let ask = ask(&items(&a.items), &spends(&a.spends), day(&a.day));
                json!({ "recent": shown(&ask.recent), "early": shown(&ask.early), "spends": ask.spends })
            }
            "outlook" => {
                let a: OutlookArgs = take(args);
                let o = outlook(&MoneyInput {
                    today: day(&a.today),
                    start_day: a.start_day,
                    balance: a.balance.map(|b| Balance {
                        at: at(&b.at),
                        cents: b.cents,
                        open: due_list(&b.open),
                        open_spends: b.open_spends,
                        done_spends: b.done_spends,
                        early: due_list(&b.early),
                    }),
                    items: items(&a.items),
                    spends: spends(&a.spends),
                });
                json!({ "to": o.to.to_string(), "left": o.left, "coming": shown(&o.coming), "spent": o.spent })
            }
            "whole_euros" => take::<Vec<i64>>(args["cents"].clone()).into_iter().map(whole_euros).collect(),
            "cancel" => {
                let a: CancelArgs = take(args);
                cancel_shown(cancel(&contract(&a), day(&a.today)))
            }
            "cancel_pings" => {
                let a: PingArgs = take(args);
                let last_days: Vec<NaiveDate> = a.last_days.iter().map(|d| day(d)).collect();
                let silent: Vec<NaiveDate> = a.silent.iter().map(|d| day(d)).collect();
                cancel_pings(&last_days, |d| silent.contains(&d)).iter().map(|d| d.to_string()).collect()
            }
            other => panic!("kein Aufruf: {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/money");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 108);

        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, args, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_eq!(run(&call, args), expect, "{name} ({fall})");
        }
    }

    fn studio(term_end: &str, count: u32, unit: NoticeUnit, renew: u32) -> Contract {
        Contract {
            term_end: Some(day(term_end)),
            notice: Some(Notice { count, unit }),
            renew_months: Some(renew),
            end: None,
            keep_until: None,
        }
    }

    #[test]
    fn am_letzten_tag_bleibt_der_letzte_tag() {
        for (due, every, anchor) in [
            ("2026-12-31", 1, "2026-12-31"),
            ("2026-11-30", 1, "2026-10-31"),
            ("2027-02-28", 1, "2027-01-31"),
            ("2027-02-28", 3, "2026-08-31"),
            ("2027-02-28", 12, "2024-02-29"),
            ("2026-11-30", 12, "2026-11-30"),
        ] {
            let found = end_anchor(day(due), every);
            assert_eq!(found, day(anchor), "{due} alle {every}");
            let item = Item { id: "a".into(), flow: Flow::Cost, cents: 1, every_months: every, anchor: found, end: None };
            let to = shift(day(due), 5 * 366);
            assert!(dues(&item, day(due), to).iter().all(|d| Some(*d) == month_end(*d)), "{due} alle {every}");
            assert_eq!(dues(&item, day(due), to)[0], day(due));
        }
    }

    #[test]
    fn letzter_tag_ist_nie_vorbei_und_nie_zu_spaet() {
        for term_end in ["2027-01-31", "2027-02-28", "2028-02-29", "2027-04-30", "2027-08-15"] {
            for (count, unit) in [
                (0, NoticeUnit::Days),
                (14, NoticeUnit::Days),
                (6, NoticeUnit::Weeks),
                (1, NoticeUnit::Months),
                (3, NoticeUnit::Months),
            ] {
                for renew in [1, 3, 12, 24] {
                    let studio = studio(term_end, count, unit, renew);
                    let mut before = None;
                    for today in day("2026-12-01").iter_days().take(4 * 366) {
                        let got = cancel(&studio, today);
                        let Some(Cancel::Until { by, ends, after: After::Renews { until }, hint }) = got else {
                            panic!("{studio:?} am {today}: {got:?}");
                        };
                        // vom letzten Tag aus vorwärts gezählt muss die Frist noch passen
                        let arrives = match unit {
                            NoticeUnit::Days => by + Days::new(count.into()),
                            NoticeUnit::Weeks => by + Days::new(7 * u64::from(count)),
                            NoticeUnit::Months => by + Months::new(count),
                        };
                        assert!(today <= by && by <= ends && arrives <= ends && ends < until, "{studio:?} am {today}");
                        assert_eq!(hint, (by - today).num_days() <= CANCEL_HINT_DAYS);
                        // die nächste Laufzeit gilt erst, wenn der letzte Tag vorbei ist
                        if let Some((by_before, until_before)) = before.filter(|(b, _)| *b != by) {
                            assert_eq!(today.pred_opt().unwrap(), by_before);
                            assert_eq!(ends, until_before);
                        }
                        before = Some((by, until));
                    }
                }
            }
        }
    }

    #[test]
    fn kaputte_eingaben_ohne_absturz() {
        let days = [NaiveDate::MIN, day("0001-01-01"), day("2027-01-31"), day("9999-12-31"), NaiveDate::MAX];
        for today in days {
            for start_day in [0, 1, 31, u32::MAX] {
                period_end(today, start_day);
            }
            cancel_pings(&[today], |_| true);
            for term_end in days {
                for unit in [NoticeUnit::Days, NoticeUnit::Weeks, NoticeUnit::Months] {
                    for (count, renew) in [(0, 0), (1, 1), (1, u32::MAX), (u32::MAX, 0), (u32::MAX, 12)] {
                        let mut studio = studio("2027-01-31", count, unit, renew);
                        studio.term_end = Some(term_end);
                        cancel(&studio, today);
                    }
                }
                for every_months in [12, u32::MAX] {
                    let rent = Item {
                        id: "miete".into(),
                        flow: Flow::Cost,
                        cents: i64::MIN,
                        every_months,
                        anchor: term_end,
                        end: None,
                    };
                    ask(std::slice::from_ref(&rent), &[], today);
                    let balance = Balance {
                        at: today.and_time(chrono::NaiveTime::MIN),
                        cents: i64::MIN,
                        open: vec![],
                        open_spends: vec![],
                        done_spends: vec![],
                        early: vec![],
                    };
                    let input =
                        MoneyInput { today, start_day: 31, balance: Some(balance), items: vec![rent], spends: vec![] };
                    outlook(&input);
                }
            }
        }
        assert_eq!(cancel(&studio("2027-01-31", u32::MAX, NoticeUnit::Months, 12), day("2026-12-22")), None);
        assert_eq!(cancel(&studio("2027-01-31", 1, NoticeUnit::Months, u32::MAX), day("2026-12-22")), None);
    }
}
