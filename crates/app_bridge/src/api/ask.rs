use domain::ask::search::{self, Row};
use domain::ask::sums::{self, BillLine, Trace};
use domain::ask::{self, Name, Read, Topic, Want};
use domain::purchases::GroceryKind;

use crate::api::motivation::at;
use crate::api::receipt::{LineKind, to_line_kind};
use crate::api::tag::zone_and_start;
use crate::api::tasks::parse_day;

#[derive(Debug, PartialEq)]
pub enum AskWant {
    Last,
    Next,
    Count,
    Sum,
    Stock,
    Average,
    List,
    LongAgo,
    Taken,
    Since,
    Whereabouts,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum AskTopic {
    Barber,
    Tasks,
    TaskNotes,
    Rooms,
    Bath,
    Meals,
    MealPlan,
    Recipes,
    Calories,
    Stash,
    Shopping,
    Purchases,
    Prices,
    FoodMoney,
    Spending,
    Shops,
    Money,
    Meds,
    DoseChanges,
    SideEffects,
    Appointments,
    Checkups,
    Shots,
    Labs,
    Diagnoses,
    Sleep,
    SleepPlan,
    Anxiety,
    Mood,
    Weight,
    Symptoms,
    Consumption,
    Forms,
    Therapy,
    Situations,
    DiaryCard,
    Signs,
    SafetyPlan,
    Wardrobe,
    Laundry,
    Plants,
    Gifts,
    Birthdays,
    Journeys,
    Leaving,
    Map,
    Alarms,
    Visits,
    Watched,
    Wishes,
    Ideas,
    Activities,
    Learn,
    WeekPlan,
    Month,
    History,
    Settings,
}

/// Ein Wort aus dem eigenen Bestand. `delicate` auch dann, wenn nur der Name heikel ist, etwa bei einer Aufgabe.
#[derive(Clone)]
pub struct AskName {
    pub text: String,
    pub topic: AskTopic,
    pub ids: Vec<String>,
    pub delicate: bool,
}

#[derive(Debug, PartialEq)]
pub struct AskSpan {
    pub from: String,
    pub to: String,
}

/// `said` steht in der Frage, `meant` ist gelesen.
#[derive(Debug, PartialEq)]
pub struct Misread {
    pub said: String,
    pub meant: String,
}

pub struct Asked {
    pub want: AskWant,
    pub topic: AskTopic,
    pub names: Vec<AskName>,
    pub span: Option<AskSpan>,
    pub misread: Vec<Misread>,
    pub negated: bool,
    pub compared: bool,
    pub delicate: bool,
}

#[derive(Debug, PartialEq)]
pub enum AskRead {
    Sure,
    Pick,
    Search,
    NoAdvice,
    OnlyLooks,
    Off,
    Help,
}

/// `hint` heißt: die Hilfe-Karte über die Antwort, egal was `read` sagt.
pub struct AskReply {
    pub read: AskRead,
    pub hint: bool,
    pub asks: Vec<Asked>,
    pub topic: Option<AskTopic>,
    pub words: Vec<String>,
    pub left: Option<String>,
    pub delicate: bool,
}

pub struct AskRow {
    pub topic: AskTopic,
    pub day: Option<String>,
    pub text: String,
}

/// `start` und `end` zählen wie in Dart in UTF-16.
#[derive(Debug, PartialEq)]
pub struct AskHit {
    pub row: u32,
    pub start: u32,
    pub end: u32,
}

/// `appt_ms` nur bei einem Termin.
pub struct AskTrace {
    pub day: String,
    pub appt_ms: Option<i64>,
}

/// Plätze in der gefragten Liste, `past` der jüngste zuerst.
pub struct AskTurns {
    pub past: Vec<u32>,
    pub next: Option<u32>,
}

/// `food` ist null ohne Zuordnung und falsch bei Haushaltssachen.
pub struct AskBillLine {
    pub position: u32,
    pub kind: LineKind,
    pub food: Option<bool>,
    pub cents: i64,
    pub for_line: Option<u32>,
}

pub struct AskExpense {
    pub what: String,
    pub cents: i64,
}

#[derive(Debug, PartialEq)]
pub struct AskFoodSpent {
    pub cents: i64,
    pub receipts: u32,
    pub expenses: u32,
    pub unsorted: i64,
}

pub fn ask_read(
    text: String,
    now_ms: i64,
    time_zone: String,
    day_start_min: u16,
    names: Vec<AskName>,
    on: Vec<AskTopic>,
) -> Result<AskReply, String> {
    let (tz, _) = zone_and_start(&time_zone, day_start_min.into())?;
    let names: Vec<Name> = names.into_iter().map(to_name).collect();
    let on: Vec<Topic> = on.into_iter().map(to_topic).collect();
    let ask::Reply { read, hint } = ask::read(&text, at(now_ms)?, tz, day_start_min, &names, &on);
    let bare = |read| AskReply { read, hint, asks: vec![], topic: None, words: vec![], left: None, delicate: false };
    Ok(match read {
        Read::Sure(ask) => AskReply { asks: vec![from_ask(ask)], ..bare(AskRead::Sure) },
        Read::Pick(asks) => AskReply { asks: asks.into_iter().map(from_ask).collect(), ..bare(AskRead::Pick) },
        Read::Search { words, left, delicate } => AskReply { words, left, delicate, ..bare(AskRead::Search) },
        Read::NoAdvice(ask) => AskReply { asks: ask.into_iter().map(from_ask).collect(), ..bare(AskRead::NoAdvice) },
        Read::OnlyLooks(topic) => AskReply { topic: topic.map(from_topic), ..bare(AskRead::OnlyLooks) },
        Read::Off(topic) => AskReply { topic: Some(from_topic(topic)), ..bare(AskRead::Off) },
        Read::Help => bare(AskRead::Help),
    })
}

/// Muster für `LIKE`. Sie treffen eher zu viel, `ask_hits` sortiert aus.
#[flutter_rust_bridge::frb(sync)]
pub fn ask_patterns(word: String) -> Vec<String> {
    search::patterns(&word)
}

pub fn ask_hits(rows: Vec<AskRow>, words: Vec<String>) -> Result<Vec<AskHit>, String> {
    let rows = rows
        .into_iter()
        .map(|r| Ok(Row { topic: to_topic(r.topic), day: r.day.as_deref().map(parse_day).transpose()?, text: r.text }))
        .collect::<Result<Vec<_>, String>>()?;
    let hits = search::hits(&rows, &words).into_iter();
    Ok(hits.map(|h| AskHit { row: h.row as u32, start: h.utf16.start as u32, end: h.utf16.end as u32 }).collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn ask_last_and_next(traces: Vec<AskTrace>, today: String, now_ms: i64) -> Result<AskTurns, String> {
    let traces = traces
        .iter()
        .map(|t| Ok(Trace { day: parse_day(&t.day)?, appt_at: t.appt_ms.map(at).transpose()? }))
        .collect::<Result<Vec<_>, String>>()?;
    let (past, next) = sums::last_and_next(&traces, parse_day(&today)?, at(now_ms)?);
    Ok(AskTurns { past: past.into_iter().map(|i| i as u32).collect(), next: next.map(|i| i as u32) })
}

/// Null, wenn die Zahl der Tage dort nicht stehen soll.
#[flutter_rust_bridge::frb(sync)]
pub fn ask_days_ago(topic: AskTopic, day: String, today: String) -> Result<Option<u32>, String> {
    Ok(sums::days_ago(to_topic(topic), parse_day(&day)?, parse_day(&today)?))
}

#[flutter_rust_bridge::frb(sync)]
pub fn ask_food_spent(bills: Vec<Vec<AskBillLine>>, expenses: Vec<AskExpense>) -> AskFoodSpent {
    let line = |l: AskBillLine| BillLine {
        position: l.position as usize,
        kind: to_line_kind(l.kind),
        grocery: l.food.map(|food| if food { GroceryKind::Food } else { GroceryKind::Household }),
        cents: l.cents,
        for_line: l.for_line.map(|at| at as usize),
    };
    let bills: Vec<Vec<BillLine>> = bills.into_iter().map(|b| b.into_iter().map(line).collect()).collect();
    let expenses: Vec<(String, i64)> = expenses.into_iter().map(|e| (e.what, e.cents)).collect();
    let spent = sums::food_spent(&bills, &expenses);
    AskFoodSpent { cents: spent.cents, receipts: spent.receipts, expenses: spent.expenses, unsorted: spent.unsorted }
}

/// Kaufmännisch gerundet, `whole_euros` rundet ab.
#[flutter_rust_bridge::frb(sync)]
pub fn ask_about_euros(cents: i64) -> i64 {
    sums::about_euros(cents)
}

#[flutter_rust_bridge::frb(sync)]
pub fn ask_delicate(topic: AskTopic) -> bool {
    to_topic(topic).delicate()
}

fn to_name(name: AskName) -> Name {
    Name { text: name.text, topic: to_topic(name.topic), ids: name.ids, delicate: name.delicate }
}

fn from_ask(ask: ask::Ask) -> Asked {
    let delicate = ask.delicate();
    let name = |n: Name| AskName { text: n.text, topic: from_topic(n.topic), ids: n.ids, delicate: n.delicate };
    Asked {
        want: from_want(ask.want),
        topic: from_topic(ask.topic),
        names: ask.names.into_iter().map(name).collect(),
        span: ask.span.map(|s| AskSpan { from: s.from.to_string(), to: s.to.to_string() }),
        misread: ask.misread.into_iter().map(|(said, meant)| Misread { said, meant }).collect(),
        negated: ask.negated,
        compared: ask.compared,
        delicate,
    }
}

fn from_want(want: Want) -> AskWant {
    match want {
        Want::Last => AskWant::Last,
        Want::Next => AskWant::Next,
        Want::Count => AskWant::Count,
        Want::Sum => AskWant::Sum,
        Want::Stock => AskWant::Stock,
        Want::Average => AskWant::Average,
        Want::List => AskWant::List,
        Want::LongAgo => AskWant::LongAgo,
        Want::Taken => AskWant::Taken,
        Want::Since => AskWant::Since,
        Want::Whereabouts => AskWant::Whereabouts,
    }
}

macro_rules! topics {
    ($($topic:ident)*) => {
        fn to_topic(topic: AskTopic) -> Topic {
            match topic { $(AskTopic::$topic => Topic::$topic,)* }
        }

        fn from_topic(topic: Topic) -> AskTopic {
            match topic { $(Topic::$topic => AskTopic::$topic,)* }
        }

        #[cfg(test)]
        const ALL: &[AskTopic] = &[$(AskTopic::$topic),*];
    };
}

topics! {
    Barber Tasks TaskNotes Rooms Bath Meals MealPlan Recipes Calories Stash Shopping Purchases Prices FoodMoney
    Spending Shops Money Meds DoseChanges SideEffects Appointments Checkups Shots Labs Diagnoses Sleep SleepPlan
    Anxiety Mood Weight Symptoms Consumption Forms Therapy Situations DiaryCard Signs SafetyPlan Wardrobe Laundry
    Plants Gifts Birthdays Journeys Leaving Map Alarms Visits Watched Wishes Ideas Activities Learn WeekPlan Month
    History Settings
}

#[cfg(test)]
mod tests {
    use super::*;

    // Freitag, 25.12.2026, 12:00 in Berlin
    const NOON: i64 = 1_798_196_400_000;

    fn asked(text: &str, on: &[AskTopic]) -> AskReply {
        let name = |topic, text: &str, delicate| AskName { text: text.into(), topic, ids: vec!["1".into()], delicate };
        let names = vec![
            name(AskTopic::Meals, "Lasagne", false),
            name(AskTopic::Meals, "Reis", false),
            name(AskTopic::Purchases, "Reis", false),
            name(AskTopic::Meds, "Candesartan", true),
        ];
        ask_read(text.into(), NOON, "Europe/Berlin".into(), 240, names, on.to_vec()).unwrap()
    }

    #[test]
    fn sicher_mit_name_zeitraum_und_tippfehler() {
        let mut reply = asked("Wann hatte ich zuletzt Lasange?", ALL);
        assert_eq!((reply.read, reply.hint), (AskRead::Sure, false));
        let ask = reply.asks.remove(0);
        assert_eq!((ask.want, ask.topic, ask.delicate), (AskWant::Last, AskTopic::Meals, false));
        assert_eq!((&*ask.names[0].text, &*ask.names[0].ids[0]), ("Lasagne", "1"));
        assert_eq!(ask.misread, [Misread { said: "Lasange".into(), meant: "Lasagne".into() }]);

        let ask = asked("Was habe ich letzte Woche geschafft?", ALL).asks.remove(0);
        assert_eq!(ask.span, Some(AskSpan { from: "2026-12-14".into(), to: "2026-12-20".into() }));
    }

    #[test]
    fn jede_art_kommt_an() {
        let kind = |text: &str| asked(text, ALL).read;
        assert_eq!(kind("Wann hatte ich zuletzt Reis?"), AskRead::Sure);
        assert_eq!(kind("zuletzt Reis"), AskRead::Pick);
        assert_eq!(kind("Kreide"), AskRead::Search);
        assert_eq!(kind("Setz Milch auf die Liste"), AskRead::OnlyLooks);
        assert_eq!(asked("Setz Milch auf die Liste", ALL).topic, Some(AskTopic::Shopping));
        let off = asked("Was habe ich diesen Monat ausgegeben?", &[AskTopic::Tasks]);
        assert_eq!((off.read, off.topic), (AskRead::Off, Some(AskTopic::Spending)));
        assert!(ask_read("x".into(), NOON, "Nirgends".into(), 240, vec![], vec![]).is_err());
    }

    #[test]
    fn hilfe_und_hinweis_gehen_nie_verloren() {
        let help = asked("ich will nicht mehr leben", ALL);
        assert_eq!((help.read, help.hint), (AskRead::Help, false));
        let advice = asked("Soll ich mehr Candesartan nehmen?", ALL);
        assert_eq!((advice.read, advice.hint, advice.asks.len()), (AskRead::NoAdvice, true, 1));
        assert!(advice.asks[0].delicate);
        assert!(asked("Ich kann nicht mehr schlafen", ALL).hint);
        assert_eq!(asked("Habe ich alle Tabletten genommen?", ALL).read, AskRead::Sure);
        assert!(asked("Habe ich alle Tabletten genommen?", ALL).hint);
    }

    #[test]
    fn jeder_bereich_hin_und_zurueck() {
        for topic in ALL {
            assert_eq!(from_topic(to_topic(*topic)), *topic);
        }
        assert!(ask_delicate(AskTopic::Meds) && !ask_delicate(AskTopic::Meals));
    }

    #[test]
    fn stellen_summen_und_tage() {
        let row = |day: &str, text: &str| AskRow { topic: AskTopic::Meals, day: Some(day.into()), text: text.into() };
        let hits = ask_hits(vec![row("2026-12-01", "Kreis"), row("2026-12-08", "🍕 mit Öl")], vec!["öl".into()]);
        assert_eq!(hits.unwrap(), [AskHit { row: 1, start: 7, end: 9 }]);
        assert!(ask_hits(vec![row("gestern", "Öl")], vec!["öl".into()]).is_err());

        let line = |food, cents| AskBillLine { position: 0, kind: LineKind::Goods, food, cents, for_line: None };
        let bills = vec![vec![line(Some(true), 500), line(Some(false), 300), line(None, 120)]];
        let spent = ask_food_spent(bills, vec![AskExpense { what: "Döner".into(), cents: 700 }]);
        assert_eq!(spent, AskFoodSpent { cents: 1_200, receipts: 1, expenses: 1, unsorted: 120 });

        let trace = |day: &str, appt_ms| AskTrace { day: day.into(), appt_ms };
        let turns = vec![
            trace("2026-10-22", None),
            trace("2026-12-24", Some(NOON - 86_400_000)),
            trace("2026-12-26", Some(NOON + 86_400_000)),
        ];
        let turns = ask_last_and_next(turns, "2026-12-25".into(), NOON).unwrap();
        assert_eq!((turns.past, turns.next), (vec![1, 0], Some(2)));
        assert_eq!(ask_days_ago(AskTopic::Meals, "2026-12-08".into(), "2026-12-25".into()), Ok(Some(17)));
        assert_eq!(ask_days_ago(AskTopic::Tasks, "2026-12-08".into(), "2026-12-25".into()), Ok(None));
    }
}
