use std::cmp::Reverse;

use chrono::{DateTime, NaiveDate, Utc};

use super::Topic;
use super::names::{among, tokens};
use super::words::{FOOD_SHOPS, FOOD_STEMS};
use crate::purchases::GroceryKind;
use crate::receipt::LineKind;

const AGO_DAYS: i64 = 30;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Trace {
    pub day: NaiveDate,
    pub appt_at: Option<DateTime<Utc>>,
}

pub fn last_and_next(traces: &[Trace], today: NaiveDate, now: DateTime<Utc>) -> (Vec<usize>, Option<usize>) {
    let (coming, mut past): (Vec<usize>, Vec<usize>) = (0..traces.len())
        .filter(|i| traces[*i].appt_at.is_some() || traces[*i].day <= today)
        .partition(|i| traces[*i].appt_at.is_some_and(|at| at > now));
    past.sort_by_key(|i| (Reverse(traces[*i].day), traces[*i].appt_at.is_some(), Reverse(traces[*i].appt_at)));
    (past, coming.into_iter().min_by_key(|i| traces[*i].appt_at))
}

pub fn days_ago(topic: Topic, day: NaiveDate, today: NaiveDate) -> Option<u32> {
    let light = matches!(
        topic,
        Topic::Meals | Topic::Watched | Topic::Journeys | Topic::Ideas | Topic::Wardrobe | Topic::Purchases
    );
    let days = (today - day).num_days();
    (light && (0..=AGO_DAYS).contains(&days)).then_some(days as u32)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BillLine {
    pub position: usize,
    pub kind: LineKind,
    pub grocery: Option<GroceryKind>,
    pub cents: i64,
    pub for_line: Option<usize>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct FoodSpent {
    pub cents: i64,
    pub receipts: u32,
    pub expenses: u32,
    pub unsorted: i64,
}

pub fn food_spent(bills: &[Vec<BillLine>], expenses: &[(String, i64)]) -> FoodSpent {
    let mut spent = FoodSpent::default();
    for bill in bills {
        let mut food = false;
        for line in bill {
            let owner = line.for_line.and_then(|at| bill.iter().find(|l| l.position == at));
            let grocery = match line.kind {
                LineKind::Deposit | LineKind::DepositReturn => continue,
                LineKind::Discount => line.grocery.or(owner.and_then(|l| l.grocery)),
                LineKind::Goods | LineKind::Other => line.grocery,
            };
            match grocery {
                Some(GroceryKind::Food) => {
                    spent.cents += line.cents;
                    food = true;
                }
                Some(GroceryKind::Household) => {}
                None => spent.unsorted += line.cents,
            }
        }
        spent.receipts += u32::from(food);
    }
    for (_, cents) in expenses.iter().filter(|(what, _)| is_food(what)) {
        spent.cents += cents;
        spent.expenses += 1;
    }
    spent.unsorted = spent.unsorted.max(0);
    spent
}

fn is_food(what: &str) -> bool {
    let stems: Vec<_> = FOOD_STEMS.split_whitespace().flat_map(tokens).collect();
    tokens(what).iter().any(|t| among(FOOD_SHOPS, &t.key) || stems.iter().any(|s| t.key.starts_with(&s.key)))
}

pub fn about_euros(cents: i64) -> i64 {
    (cents.abs() + 50) / 100 * cents.signum()
}

#[cfg(test)]
mod tests {
    use chrono_tz::Europe::Berlin;

    use super::*;
    use crate::motivation::tests::{day, local};

    fn line(position: usize, kind: LineKind, grocery: Option<GroceryKind>, cents: i64) -> BillLine {
        BillLine { position, kind, grocery, cents, for_line: None }
    }

    #[test]
    fn essen_im_november() {
        let food = Some(GroceryKind::Food);
        let bills = [
            vec![
                line(0, LineKind::Goods, food, 12_000),
                BillLine { for_line: Some(0), ..line(1, LineKind::Discount, None, -410) },
                line(2, LineKind::Deposit, None, 25),
                line(3, LineKind::Goods, Some(GroceryKind::Household), 499),
            ],
            vec![line(0, LineKind::Goods, food, 6_240), line(1, LineKind::Goods, None, 1_290)],
            vec![line(0, LineKind::DepositReturn, None, -300)],
        ];
        let expenses = [("Bäcker".into(), 850), ("Döner".into(), 700), ("Kino".into(), 1_200)];
        let spent = food_spent(&bills, &expenses);
        assert_eq!(spent, FoodSpent { cents: 19_380, receipts: 2, expenses: 2, unsorted: 1_290 });
        assert_eq!((about_euros(spent.cents), about_euros(spent.unsorted)), (194, 13));
    }

    #[test]
    fn essen_von_hand() {
        for what in ["Bäckerei", "Dönerbude", "cafe am Markt", "Pizzeria", "Wocheneinkauf Rewe", "mensa"] {
            assert!(is_food(what), "{what}");
        }
        for what in ["Kino", "Friseur", "Cafétisch", "Nettolohn", "Bus nach Kassel"] {
            assert!(!is_food(what), "{what}");
        }
    }

    #[test]
    fn kaufmaennisch_gerundet() {
        let cents = [0, 49, 50, 149, 150, 19_380, -50, -49];
        assert_eq!(cents.map(about_euros), [0, 0, 1, 1, 2, 194, -1, 0]);
    }

    #[test]
    fn tage_nur_bei_leichtem_und_bis_dreissig() {
        let today = day("2026-12-25");
        assert_eq!(days_ago(Topic::Meals, day("2026-12-08"), today), Some(17));
        assert_eq!(days_ago(Topic::Meals, day("2026-11-25"), today), Some(30));
        assert_eq!(days_ago(Topic::Meals, day("2026-11-24"), today), None);
        for topic in [Topic::Tasks, Topic::Rooms, Topic::Bath, Topic::Barber, Topic::Plants] {
            assert_eq!(days_ago(topic, day("2026-12-24"), today), None);
        }
    }

    #[test]
    fn geschehenes_vor_dem_termin_vom_selben_tag() {
        let appt = |at: &str| Trace { day: day(&at[..10]), appt_at: Some(local(Berlin, at)) };
        let done = |on: &str| Trace { day: day(on), appt_at: None };
        let traces = [
            appt("2026-10-22T10:00"),
            done("2026-10-22"),
            appt("2026-12-25T18:00"),
            appt("2027-01-08T09:00"),
            done("2026-08-01"),
            appt("2026-12-25T09:00"),
        ];
        let now = local(Berlin, "2026-12-25T12:00");
        assert_eq!(last_and_next(&traces, day("2026-12-25"), now), (vec![5, 1, 0, 4], Some(2)));
    }
}
