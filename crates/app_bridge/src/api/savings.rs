use chrono::{NaiveDate, NaiveDateTime};
use domain::{money, savings};

use crate::api::money::{MoneyDue, MoneyFact, MoneyInput, MoneySpend, MoneyStand};
use crate::api::money::{from_due, to_input, to_item, to_spend, to_stand};
use crate::api::tasks::parse_day;

pub enum SaveWay {
    Account,
    Other,
    Purchase,
    Transfer,
}

pub struct SaveStep {
    pub id: String,
    pub wish: String,
    pub at: String,
    pub cents: i64,
    pub way: SaveWay,
    pub payment: Option<MoneySpend>,
    pub to: Option<String>,
}

pub struct SaveWish {
    pub id: String,
    pub cents: i64,
    pub pot: i64,
}

pub struct SaveInput {
    pub money: MoneyInput,
    pub bought: Vec<String>,
    pub steps: Vec<SaveStep>,
    pub daily: i64,
    pub keep: i64,
}

pub struct SavePot {
    pub wish: String,
    pub cents: i64,
}

#[derive(Debug, PartialEq)]
pub enum MonthPart {
    Start,
    Middle,
    End,
}

pub struct AboutDay {
    pub day: String,
    pub part: MonthPart,
}

#[derive(Debug, PartialEq)]
pub enum SaveWhenKind {
    Now,
    From,
    Unseen,
    NoBalance,
    OldBalance,
    NoIncome,
}

pub struct SaveWhen {
    pub kind: SaveWhenKind,
    pub from: Option<AboutDay>,
    pub because: Option<MoneyDue>,
}

#[derive(Debug, PartialEq)]
pub enum SaveAfterKind {
    Enough,
    Tight,
    Short,
}

pub struct SaveAfter {
    pub kind: SaveAfterKind,
    pub day: Option<AboutDay>,
    pub because: Option<MoneyDue>,
}

pub struct SaveMoved {
    pub wish: String,
    pub before: SaveWhen,
    pub after: SaveWhen,
}

pub struct SaveToday {
    pub left_euros: i64,
    pub left_after_euros: i64,
    pub lowest_euros: i64,
    pub afterwards: SaveAfter,
    pub moved: Vec<SaveMoved>,
}

pub struct SaveBuy {
    pub account: Option<SaveToday>,
}

fn to_step(step: SaveStep) -> Result<savings::Step, String> {
    let way = match step.way {
        SaveWay::Account => savings::Way::Account,
        SaveWay::Other => savings::Way::Other,
        SaveWay::Purchase => savings::Way::Purchase { payment: step.payment.map(to_spend).transpose()? },
        SaveWay::Transfer => {
            savings::Way::Transfer { to: step.to.ok_or_else(|| format!("umgelegt ohne Ziel: {}", step.id))? }
        }
    };
    let at = step.at.parse().map_err(|_| format!("kein Zeitpunkt: {}", step.at))?;
    Ok(savings::Step { id: step.id, wish: step.wish, at, cents: step.cents, way })
}

fn to_steps(steps: Vec<SaveStep>) -> Result<Vec<savings::Step>, String> {
    steps.into_iter().map(to_step).collect()
}

fn to_savings(input: SaveInput) -> Result<savings::SavingsInput, String> {
    Ok(savings::SavingsInput {
        money: to_input(input.money)?,
        bought: input.bought,
        steps: to_steps(input.steps)?,
        daily: input.daily,
        keep: input.keep,
    })
}

fn to_wishes(wishes: Vec<SaveWish>) -> Vec<savings::Wish> {
    wishes.into_iter().map(|w| savings::Wish { id: w.id, cents: w.cents, pot: w.pot }).collect()
}

fn to_stands(stands: Vec<MoneyStand>) -> Result<Vec<money::Balance>, String> {
    stands.into_iter().map(to_stand).collect()
}

fn local(at: NaiveDateTime) -> String {
    at.format("%Y-%m-%dT%H:%M:%S%.f").to_string()
}

fn about(day: NaiveDate) -> AboutDay {
    let part = match savings::month_part(day) {
        savings::MonthPart::Start => MonthPart::Start,
        savings::MonthPart::Middle => MonthPart::Middle,
        savings::MonthPart::End => MonthPart::End,
    };
    AboutDay { day: day.to_string(), part }
}

fn from_when(when: savings::When) -> SaveWhen {
    let bare = |kind| SaveWhen { kind, from: None, because: None };
    match when {
        savings::When::Now => bare(SaveWhenKind::Now),
        savings::When::From { day, because } => {
            SaveWhen { kind: SaveWhenKind::From, from: Some(about(day)), because: because.map(from_due) }
        }
        savings::When::Unseen => bare(SaveWhenKind::Unseen),
        savings::When::NoBalance => bare(SaveWhenKind::NoBalance),
        savings::When::OldBalance => bare(SaveWhenKind::OldBalance),
        savings::When::NoIncome => bare(SaveWhenKind::NoIncome),
    }
}

fn from_after(after: savings::Afterwards) -> SaveAfter {
    match after {
        savings::Afterwards::Enough => SaveAfter { kind: SaveAfterKind::Enough, day: None, because: None },
        savings::Afterwards::Tight { until } => {
            SaveAfter { kind: SaveAfterKind::Tight, day: Some(about(until)), because: None }
        }
        savings::Afterwards::Short { on, because } => {
            SaveAfter { kind: SaveAfterKind::Short, day: Some(about(on)), because: because.map(from_due) }
        }
    }
}

fn from_today(today: savings::BuyToday) -> SaveToday {
    SaveToday {
        left_euros: money::whole_euros(today.left),
        left_after_euros: money::whole_euros(today.left_after),
        lowest_euros: money::whole_euros(today.lowest),
        afterwards: from_after(today.afterwards),
        moved: today
            .moved
            .into_iter()
            .map(|m| SaveMoved { wish: m.wish, before: from_when(m.from), after: from_when(m.to) })
            .collect(),
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn save_pot(steps: Vec<SaveStep>, wish: String) -> Result<i64, String> {
    Ok(savings::pot(&to_steps(steps)?, &wish))
}

#[flutter_rust_bridge::frb(sync)]
pub fn save_pots(steps: Vec<SaveStep>) -> Result<Vec<SavePot>, String> {
    let pots = savings::pots(&to_steps(steps)?);
    Ok(pots.into_iter().map(|(wish, cents)| SavePot { wish, cents }).collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn save_moves(steps: Vec<SaveStep>) -> Result<Vec<MoneySpend>, String> {
    let moves = savings::pot_moves(&to_steps(steps)?);
    Ok(moves.into_iter().map(|m| MoneySpend { id: m.id, at: local(m.at), cents: m.cents }).collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn save_stand_to_ask(stands: Vec<MoneyStand>, day: String) -> Result<Option<u32>, String> {
    Ok(savings::stand_to_ask(&to_stands(stands)?, parse_day(&day)?).map(|i| i as u32))
}

#[flutter_rust_bridge::frb(sync)]
pub fn save_daily(
    stands: Vec<MoneyStand>,
    items: Vec<MoneyFact>,
    spends: Vec<MoneySpend>,
    bought: Vec<String>,
    steps: Vec<SaveStep>,
    today: String,
) -> Result<Option<i64>, String> {
    let items = items.iter().map(to_item).collect::<Result<Vec<_>, _>>()?;
    let spends = spends.into_iter().map(to_spend).collect::<Result<Vec<_>, _>>()?;
    Ok(savings::daily(&to_stands(stands)?, &items, &spends, &bought, &to_steps(steps)?, parse_day(&today)?))
}

#[flutter_rust_bridge::frb(sync)]
pub fn save_per_day(month_cents: i64) -> i64 {
    savings::per_day(month_cents)
}

#[flutter_rust_bridge::frb(sync)]
pub fn save_when(input: SaveInput, wishes: Vec<SaveWish>) -> Result<Vec<SaveWhen>, String> {
    Ok(savings::affordable(&to_savings(input)?, &to_wishes(wishes)).into_iter().map(from_when).collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn save_buy_today(input: SaveInput, wishes: Vec<SaveWish>, wish: String) -> Result<Option<SaveBuy>, String> {
    let buying = savings::buy_today(&to_savings(input)?, &to_wishes(wishes), &wish);
    Ok(buying.map(|buying| match buying {
        savings::Buying::FromPot => SaveBuy { account: None },
        savings::Buying::FromAccount(today) => SaveBuy { account: Some(from_today(today)) },
    }))
}
