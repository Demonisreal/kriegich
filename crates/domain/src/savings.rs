use std::cmp::Reverse;
use std::collections::HashMap;

use chrono::{Datelike, Days, NaiveDate, NaiveDateTime};

use crate::money::{BALANCE_MAX_AGE, Balance, Due, Flow, Item, MoneyInput, Spend, SPEND_DAYS, dues, not_booked, outlook};

pub const STAND_DAYS: i64 = 120;
pub const ONCE_CENTS: i64 = 10_000;

const SHORT_DAYS: i64 = 7;
const KNOWN_DAYS: i64 = 28;
const HOLD_DAYS: usize = 92;
const SEARCH_DAYS: usize = 365;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavingsInput {
    pub money: MoneyInput,
    pub bought: Vec<String>,
    pub steps: Vec<Step>,
    pub daily: i64,
    pub keep: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Wish {
    pub id: String,
    pub cents: i64,
    pub pot: i64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Way {
    Account,
    Other,
    Purchase { payment: Option<Spend> },
    Transfer { to: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Step {
    pub id: String,
    pub wish: String,
    pub at: NaiveDateTime,
    pub cents: i64,
    pub way: Way,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum When {
    Now,
    From { day: NaiveDate, because: Option<Due> },
    Unseen,
    NoBalance,
    OldBalance,
    NoIncome,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MonthPart {
    Start,
    Middle,
    End,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Afterwards {
    Enough,
    Tight { until: NaiveDate },
    Short { on: NaiveDate, because: Option<Due> },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Moved {
    pub wish: String,
    pub from: When,
    pub to: When,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Buying {
    FromPot,
    FromAccount(BuyToday),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BuyToday {
    pub left: i64,
    pub left_after: i64,
    pub lowest: i64,
    pub afterwards: Afterwards,
    pub moved: Vec<Moved>,
}

struct Course {
    today: NaiveDate,
    free: Vec<i128>,
    costs: Vec<(i64, Due)>,
}

fn to_cents(sum: i128) -> i64 {
    sum.clamp(i64::MIN.into(), i64::MAX.into()) as i64
}

fn rounded(cents: i128, days: i128) -> i64 {
    to_cents((cents + days / 2).div_euclid(days))
}

pub fn month_part(day: NaiveDate) -> MonthPart {
    match day.day() {
        ..=10 => MonthPart::Start,
        11..=20 => MonthPart::Middle,
        _ => MonthPart::End,
    }
}

pub fn per_day(month_cents: i64) -> i64 {
    rounded(i128::from(month_cents) * 10_000, 304_375)
}

fn signed(item: &Item) -> i128 {
    match item.flow {
        Flow::Cost => -i128::from(item.cents),
        Flow::Income => item.cents.into(),
    }
}

fn booked_after(stand: &Balance, item: &Item, to: NaiveDate) -> Vec<NaiveDate> {
    let mine = |due: &&Due| due.item == item.id;
    let mut days = stand.at.date().succ_opt().map_or(vec![], |from| dues(item, from, to));
    days.retain(|day| !stand.early.iter().filter(mine).any(|due| due.day == *day));
    days.extend(stand.open.iter().filter(mine).map(|due| due.day));
    days.sort();
    days.dedup();
    days
}

fn for_wish(spend: &Spend, bought: &[String], steps: &[Step]) -> bool {
    let paid = |step: &Step| matches!(&step.way, Way::Purchase { payment: Some(p) } if p.id == spend.id);
    bought.contains(&spend.id) || steps.iter().any(paid)
}

fn everyday(a: &Balance, b: &Balance, items: &[Item], single: &[Spend]) -> i128 {
    let booked: i128 = items
        .iter()
        .map(|it| {
            let mut days = booked_after(a, it, b.at.date());
            days.retain(|day| !b.open.iter().any(|due| due.item == it.id && due.day == *day));
            let early = b.early.iter().filter(|due| due.item == it.id && !a.early.contains(due)).count();
            signed(it) * (days.len() + early) as i128
        })
        .sum();
    let single: i128 =
        single.iter().filter(|s| not_booked(s, a) && !not_booked(s, b)).map(|s| i128::from(s.cents)).sum();
    i128::from(a.cents) + booked - single - i128::from(b.cents)
}

fn settled(steps: &[Step]) -> (Vec<i64>, HashMap<&str, i128>) {
    let mut order: Vec<usize> = (0..steps.len()).collect();
    order.sort_by_key(|i| {
        let step = &steps[*i];
        let rank = match step.way {
            Way::Transfer { .. } => 1,
            _ if step.cents > 0 => 0,
            _ => 2,
        };
        (step.at.date(), rank, step.at, &step.id)
    });
    let mut moved = vec![0; steps.len()];
    let mut pots: HashMap<&str, i128> = HashMap::new();
    for i in order {
        let step = &steps[i];
        let wanted = match &step.way {
            Way::Account | Way::Other => step.cents,
            Way::Purchase { payment } => payment.as_ref().map_or(0, |p| step.cents.clamp(-p.cents.max(0), 0)),
            Way::Transfer { .. } => step.cents.min(0),
        };
        let pot = pots.entry(&step.wish).or_default();
        let cents = i128::from(wanted).max(-*pot);
        *pot += cents;
        moved[i] = to_cents(cents);
        if let Way::Transfer { to } = &step.way {
            *pots.entry(to).or_default() -= cents;
        }
    }
    (moved, pots)
}

pub fn pot(steps: &[Step], wish: &str) -> i64 {
    settled(steps).1.get(wish).map_or(0, |cents| to_cents(*cents))
}

pub fn pots(steps: &[Step]) -> Vec<(String, i64)> {
    let mut full: Vec<(String, i64)> = settled(steps)
        .1
        .into_iter()
        .filter(|(_, cents)| *cents > 0)
        .map(|(wish, cents)| (wish.to_string(), to_cents(cents)))
        .collect();
    full.sort();
    full
}

pub fn pot_moves(steps: &[Step]) -> Vec<Spend> {
    steps
        .iter()
        .zip(settled(steps).0)
        .filter_map(|(step, cents)| {
            let (id, at) = match &step.way {
                Way::Account => (&step.id, step.at),
                Way::Purchase { payment } => payment.as_ref().map(|p| (&p.id, p.at))?,
                Way::Other | Way::Transfer { .. } => return None,
            };
            Some(Spend { id: id.clone(), at, cents })
        })
        .collect()
}

pub fn stand_to_ask(stands: &[Balance], day: NaiveDate) -> Option<usize> {
    let latest = |on: &dyn Fn(NaiveDate) -> bool| {
        let fits = stands.iter().enumerate().filter(|(_, s)| on(s.at.date()));
        fits.max_by_key(|(_, s)| s.at).map(|(at, _)| at)
    };
    let last = latest(&|_| true)?;
    if (0..=SPEND_DAYS).contains(&(stands[last].at.date() - day).num_days()) {
        return Some(last);
    }
    latest(&|on| on == day)
}

pub fn daily(
    stands: &[Balance],
    items: &[Item],
    spends: &[Spend],
    bought: &[String],
    steps: &[Step],
    today: NaiveDate,
) -> Option<i64> {
    let mut stands: Vec<&Balance> =
        stands.iter().filter(|s| (0..=STAND_DAYS).contains(&(today - s.at.date()).num_days())).collect();
    stands.sort_by_key(|s| s.at);
    let mut single = pot_moves(steps);
    single.extend(spends.iter().filter(|s| for_wish(s, bought, steps)).cloned());
    let (first, later) = stands.split_first()?;
    let mut a = first;
    let mut spans: Vec<(i128, i128)> = Vec::new();
    for b in later {
        let days = (b.at.date() - a.at.date()).num_days();
        if days < SHORT_DAYS {
            continue;
        }
        let cents = everyday(a, b, items, &single);
        if cents >= 0 {
            spans.push((cents, days.into()));
        }
        a = b;
    }
    let days: i128 = spans.iter().map(|(_, days)| days).sum();
    if spans.len() < 2 || days < KNOWN_DAYS.into() {
        return None;
    }
    let mean = rounded(spans.iter().map(|(cents, _)| cents).sum(), days);
    spans.sort_by(|a, b| (a.0 * b.1).cmp(&(b.0 * a.1)));
    let mut seen = 0;
    let (cents, span) = spans.into_iter().find(|(_, span)| {
        seen += span;
        3 * seen >= 2 * days
    })?;
    Some(mean.max(rounded(cents, span)))
}

fn course(input: &SavingsInput) -> Result<Course, When> {
    let MoneyInput { today, balance, items, spends, .. } = &input.money;
    let stand = balance.as_ref().ok_or(When::NoBalance)?;
    let age = (*today - stand.at.date()).num_days();
    if age > BALANCE_MAX_AGE {
        return Err(When::OldBalance);
    }
    let to = today.checked_add_days(Days::new((SEARCH_DAYS + HOLD_DAYS - 1) as u64)).unwrap_or(NaiveDate::MAX);
    let mut moves = vec![0; SEARCH_DAYS + HOLD_DAYS];
    let mut costs = Vec::new();
    for it in items {
        for day in booked_after(stand, it, to) {
            moves[(day - *today).num_days().max(0) as usize] += signed(it);
            if it.flow == Flow::Cost && day >= *today {
                costs.push((it.cents, Due { day, item: it.id.clone() }));
            }
        }
    }
    costs.sort_by(|a, b| (Reverse(a.0), &a.1).cmp(&(Reverse(b.0), &b.1)));

    let daily = i128::from(input.daily);
    let (single, other): (Vec<&Spend>, Vec<&Spend>) = spends
        .iter()
        .filter(|s| not_booked(s, stand))
        .partition(|s| {
            s.cents > ONCE_CENTS
                || for_wish(s, &input.bought, &input.steps)
                || stand.open_spends.contains(&s.id)
        });
    let sum = |spends: Vec<&Spend>| spends.iter().map(|s| i128::from(s.cents)).sum::<i128>();
    let moves_to_pot = pot_moves(&input.steps);
    let to_pot = sum(moves_to_pot.iter().filter(|s| not_booked(s, stand)).collect());
    let (mut on_account, other) = (i128::from(stand.cents) - sum(single) - to_pot, sum(other));
    let free = (i128::from(age)..)
        .zip(moves)
        .map(|(days, booked)| {
            on_account += booked;
            on_account - other.max(daily * days)
        })
        .collect();
    Ok(Course { today: *today, free, costs })
}

impl Course {
    fn day(&self, at: usize) -> NaiveDate {
        self.today.checked_add_days(Days::new(at as u64)).unwrap_or(NaiveDate::MAX)
    }

    fn less(&self, cents: i64) -> Course {
        let free = self.free.iter().map(|f| f - i128::from(cents)).collect();
        Course { today: self.today, free, costs: self.costs.clone() }
    }

    fn blame(&self, end: usize, solved: impl Fn(&[i128]) -> bool) -> Option<Due> {
        let hit = self.costs.iter().find(|(cents, due)| {
            let from = (due.day - self.today).num_days() as usize;
            let without = |(at, f): (usize, &i128)| if at < from { *f } else { f + i128::from(*cents) };
            from < end && solved(&self.free.iter().enumerate().map(without).collect::<Vec<_>>())
        })?;
        Some(hit.1.clone())
    }

    fn when(&self, need: i128) -> When {
        match first_day(&self.free, need) {
            None => When::Unseen,
            Some(0) => When::Now,
            Some(at) => When::From {
                day: self.day(at),
                because: self.blame(at, |free| first_day(free, need).is_some_and(|sooner| sooner < at)),
            },
        }
    }
}

fn first_day(free: &[i128], need: i128) -> Option<usize> {
    let mut held = 0;
    let last = free.iter().position(|f| {
        held = if *f >= need { held + 1 } else { 0 };
        held == HOLD_DAYS
    })?;
    Some(last + 1 - HOLD_DAYS)
}

fn open(wish: &Wish) -> i64 {
    wish.cents.saturating_sub(wish.pot).max(0)
}

fn earning(input: &SavingsInput) -> bool {
    let today = input.money.today;
    input.money.items.iter().any(|it| it.flow == Flow::Income && it.end.is_none_or(|end| end >= today))
}

fn known(input: &SavingsInput) -> Result<Course, When> {
    course(input).and_then(|c| if earning(input) { Ok(c) } else { Err(When::NoIncome) })
}

fn whens(known: &Result<Course, When>, wishes: &[Wish], keep: i64) -> Vec<When> {
    let mut need = i128::from(keep);
    wishes
        .iter()
        .map(|w| {
            need += i128::from(open(w));
            match known {
                _ if open(w) == 0 => When::Now,
                Ok(course) => course.when(need),
                Err(missing) => missing.clone(),
            }
        })
        .collect()
}

pub fn affordable(input: &SavingsInput, wishes: &[Wish]) -> Vec<When> {
    whens(&known(input), wishes, input.keep)
}

fn reads_same(a: &When, b: &When) -> bool {
    let shown = |day: &NaiveDate| (day.year(), day.month(), month_part(*day));
    match (a, b) {
        (When::From { day: a, .. }, When::From { day: b, .. }) => shown(a) == shown(b),
        _ => a == b,
    }
}

pub fn buy_today(input: &SavingsInput, wishes: &[Wish], wish: &str) -> Option<Buying> {
    let at = wishes.iter().position(|w| w.id == wish)?;
    let price = open(&wishes[at]);
    if price == 0 {
        return Some(Buying::FromPot);
    }
    let now = known(input).ok()?;
    let mut money = input.money.clone();
    money.spends.extend(pot_moves(&input.steps));
    let left = outlook(&money).left?;
    let after = now.less(price);

    let near = &after.free[..HOLD_DAYS];
    let (on, lowest) = near.iter().enumerate().min_by_key(|(_, free)| **free)?;
    let afterwards = if *lowest < 0 {
        let because = after.blame(on + 1, |free| free[..HOLD_DAYS].iter().all(|f| *f >= 0));
        Afterwards::Short { on: after.day(on), because }
    } else {
        near.iter()
            .rposition(|free| *free < input.keep.into())
            .map_or(Afterwards::Enough, |last| Afterwards::Tight { until: after.day(last) })
    };

    let (lowest, left_after) = (to_cents(*lowest), left.saturating_sub(price));
    let mut others = wishes.to_vec();
    others.remove(at);
    let mut before = whens(&Ok(now), wishes, input.keep);
    before.remove(at);
    let moved = others
        .iter()
        .zip(before.into_iter().zip(whens(&Ok(after), &others, input.keep)))
        .filter(|(_, (from, to))| !reads_same(from, to))
        .map(|(w, (from, to))| Moved { wish: w.id.clone(), from, to })
        .collect();
    Some(Buying::FromAccount(BuyToday { left, left_after, lowest, afterwards, moved }))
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

    /// id, wish, at, cents, way
    type StepRow = (String, String, String, i64, String);

    /// id, cents, pot
    type WishRow = (String, i64, i64);

    #[derive(Default, Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Stand {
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
    struct DailyArgs {
        today: String,
        stands: Vec<Stand>,
        items: Vec<ItemRow>,
        spends: Vec<SpendRow>,
        bought: Vec<String>,
        #[serde(default)]
        steps: Vec<StepRow>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Args {
        today: String,
        start_day: u32,
        balance: Option<Stand>,
        items: Vec<ItemRow>,
        spends: Vec<SpendRow>,
        #[serde(default)]
        bought: Vec<String>,
        #[serde(default)]
        steps: Vec<StepRow>,
        daily: i64,
        keep: i64,
        #[serde(default)]
        wishes: Vec<WishRow>,
        #[serde(default)]
        buy: String,
        #[serde(default)]
        days: Vec<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PotArgs {
        spends: Vec<SpendRow>,
        steps: Vec<StepRow>,
        #[serde(default)]
        wishes: Vec<String>,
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

    fn balance(stand: &Stand) -> Balance {
        let dues = |rows: &[(String, String)]| {
            rows.iter().map(|(d, item)| Due { day: day(d), item: item.clone() }).collect()
        };
        Balance {
            at: at(&stand.at),
            cents: stand.cents,
            open: dues(&stand.open),
            open_spends: stand.open_spends.clone(),
            done_spends: stand.done_spends.clone(),
            early: dues(&stand.early),
        }
    }

    fn wishes(rows: &[WishRow]) -> Vec<Wish> {
        rows.iter().map(|(id, cents, pot)| Wish { id: id.clone(), cents: *cents, pot: *pot }).collect()
    }

    fn steps(rows: &[StepRow], spends: &[Spend]) -> Vec<Step> {
        rows.iter()
            .map(|(id, wish, when, cents, way)| Step {
                id: id.clone(),
                wish: wish.clone(),
                at: at(when),
                cents: *cents,
                way: match way.as_str() {
                    "account" => Way::Account,
                    "other" => Way::Other,
                    linked => match linked.split_once(':').unwrap() {
                        ("purchase", id) => {
                            Way::Purchase { payment: spends.iter().find(|s| s.id == id).cloned() }
                        }
                        ("transfer", to) => Way::Transfer { to: to.into() },
                        other => panic!("kein Weg: {other:?}"),
                    },
                },
            })
            .collect()
    }

    fn left(input: &SavingsInput) -> Option<i64> {
        let spends = [&input.money.spends[..], &pot_moves(&input.steps)].concat();
        outlook(&MoneyInput { spends, ..input.money.clone() }).left
    }

    fn input(a: &Args) -> SavingsInput {
        SavingsInput {
            money: MoneyInput {
                today: day(&a.today),
                start_day: a.start_day,
                balance: a.balance.as_ref().map(balance),
                items: items(&a.items),
                spends: spends(&a.spends),
            },
            bought: a.bought.clone(),
            steps: steps(&a.steps, &spends(&a.spends)),
            daily: a.daily,
            keep: a.keep,
        }
    }

    fn due_shown(due: &Option<Due>) -> Value {
        due.as_ref().map_or(Value::Null, |due| json!([due.day.to_string(), due.item]))
    }

    fn when_shown(when: &When) -> Value {
        match when {
            When::Now => json!("now"),
            When::From { day, because } => json!({ "from": day.to_string(), "because": due_shown(because) }),
            When::Unseen => json!("unseen"),
            When::NoBalance => json!("no_balance"),
            When::OldBalance => json!("old_balance"),
            When::NoIncome => json!("no_income"),
        }
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "daily" => {
                let a: DailyArgs = take(args);
                let stands: Vec<Balance> = a.stands.iter().map(balance).collect();
                let paid = spends(&a.spends);
                json!(daily(&stands, &items(&a.items), &paid, &a.bought, &steps(&a.steps, &paid), day(&a.today)))
            }
            "per_day" => take::<Vec<i64>>(args["cents"].clone()).into_iter().map(per_day).collect(),
            "month_part" => take::<Vec<String>>(args["days"].clone())
                .iter()
                .map(|d| match month_part(day(d)) {
                    MonthPart::Start => "start",
                    MonthPart::Middle => "middle",
                    MonthPart::End => "end",
                })
                .collect(),
            "free" => {
                let a: Args = take(args);
                let Ok(course) = course(&input(&a)) else { panic!("kein Verlauf") };
                let at = |d: &String| (day(d) - course.today).num_days() as usize;
                a.days.iter().map(|d| to_cents(course.free[at(d)])).collect()
            }
            "pot" => {
                let a: PotArgs = take(args);
                let steps = steps(&a.steps, &spends(&a.spends));
                a.wishes.iter().map(|wish| pot(&steps, wish)).collect()
            }
            "pots" => {
                let a: PotArgs = take(args);
                json!(pots(&steps(&a.steps, &spends(&a.spends))))
            }
            "stand_to_ask" => {
                let stands: Vec<Stand> = take(args["stands"].clone());
                let stands: Vec<Balance> = stands.iter().map(balance).collect();
                take::<Vec<String>>(args["days"].clone()).iter().map(|d| json!(stand_to_ask(&stands, day(d)))).collect()
            }
            "left" => json!(left(&input(&take(args)))),
            "affordable" => {
                let a: Args = take(args);
                affordable(&input(&a), &wishes(&a.wishes)).iter().map(when_shown).collect()
            }
            "buy_today" => {
                let a: Args = take(args);
                let buy = match buy_today(&input(&a), &wishes(&a.wishes), &a.buy) {
                    None => return Value::Null,
                    Some(Buying::FromPot) => return json!("from_pot"),
                    Some(Buying::FromAccount(buy)) => buy,
                };
                let afterwards = match &buy.afterwards {
                    Afterwards::Enough => json!("enough"),
                    Afterwards::Tight { until } => json!({ "tight": until.to_string() }),
                    Afterwards::Short { on, because } => {
                        json!({ "short": on.to_string(), "because": due_shown(because) })
                    }
                };
                let moved: Vec<Value> =
                    buy.moved.iter().map(|m| json!([m.wish, when_shown(&m.from), when_shown(&m.to)])).collect();
                json!({
                    "left": buy.left,
                    "left_after": buy.left_after,
                    "lowest": buy.lowest,
                    "afterwards": afterwards,
                    "moved": moved,
                })
            }
            other => panic!("kein Aufruf: {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/savings");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 95);

        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, args, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_eq!(run(&call, args), expect, "{name} ({fall})");
        }
    }

    fn example(insured: bool) -> SavingsInput {
        let item = |id: &str, flow, cents, every_months, anchor| Item {
            id: id.into(),
            flow,
            cents,
            every_months,
            anchor: day(anchor),
            end: None,
        };
        let mut items = vec![
            item("gehalt", Flow::Income, 200_000, 1, "2026-10-31"),
            item("miete", Flow::Cost, 60_000, 1, "2026-10-01"),
            item("garage", Flow::Cost, 12_000, 1, "2026-10-01"),
            item("strom", Flow::Cost, 7_800, 1, "2026-10-28"),
            item("handy", Flow::Cost, 1_499, 1, "2026-10-23"),
        ];
        if insured {
            items.push(item("auto", Flow::Cost, 62_000, 12, "2026-01-01"));
        }
        let stand = Stand { at: "2026-12-20T12:00".into(), cents: 64_000, ..Default::default() };
        SavingsInput {
            money: MoneyInput {
                today: day("2026-12-22"),
                start_day: 31,
                balance: Some(balance(&stand)),
                items,
                spends: spends(&[("gestern".into(), "2026-12-21T12:00".into(), 2_340)]),
            },
            bought: vec![],
            steps: vec![],
            daily: 2_500,
            keep: 10_000,
        }
    }

    fn wish(cents: i64) -> Vec<Wish> {
        wishes(&[("w".into(), cents, 0)])
    }

    // wie weit weg, ohne Zeitpunkt am weitesten
    fn wait(input: &SavingsInput, cents: i64) -> i64 {
        match affordable(input, &wish(cents)).remove(0) {
            When::Now => 0,
            When::From { day, .. } => (day - input.money.today).num_days(),
            When::Unseen => i64::MAX,
            other => panic!("{other:?}"),
        }
    }

    #[test]
    fn mehr_macht_es_nie_frueher() {
        for (insured, single) in [(false, 13_000), (true, 13_000), (false, 9_000), (true, 9_000)] {
            let mut example = example(insured);
            example.money.spends.push(Spend { id: "markt".into(), at: at("2026-12-21T13:00"), cents: single });
            for daily in (900..=7_000).step_by(100) {
                for keep in [0, 5_000, 10_000, 20_000] {
                    let mut before = 0;
                    for cents in (0..=300_000).step_by(30_000) {
                        let now = SavingsInput { daily, keep, ..example.clone() };
                        let waiting = wait(&now, cents);
                        assert!(waiting >= before, "Preis {cents}, {daily} am Tag, Rest {keep}");
                        assert!(wait(&SavingsInput { daily: daily + 100, ..now.clone() }, cents) >= waiting);
                        assert!(wait(&SavingsInput { keep: keep + 3_000, ..now }, cents) >= waiting);
                        before = waiting;
                    }
                }
            }
        }
    }

    #[test]
    fn nach_dem_eintragen_wie_vorher_gesagt() {
        for insured in [false, true] {
            for price in [500, 6_000, 15_000, 25_000, 60_000] {
                for pot in [0, 400, 5_000, 90_000] {
                    let mut input = example(insured);
                    let saved = ("e".into(), "w".into(), "2026-12-01T12:00".into(), pot, "account".into());
                    input.steps = steps(std::slice::from_ref(&saved), &[]);
                    let said = buy_today(&input, &wishes(&[("w".into(), price, pot)]), "w").unwrap();
                    let before = (left(&input), course(&input).ok().unwrap().free);

                    input.money.spends.push(Spend { id: "kauf".into(), at: at("2026-12-22T18:00"), cents: price });
                    input.bought.push("kauf".into());
                    let share = -price.min(pot);
                    input.steps = steps(
                        &[saved, ("s".into(), "w".into(), "2026-12-22T18:00".into(), share, "purchase:kauf".into())],
                        &input.money.spends,
                    );
                    let free = course(&input).ok().unwrap().free;
                    match said {
                        Buying::FromPot => assert_eq!((left(&input), free), before, "{price} aus {pot}"),
                        Buying::FromAccount(said) => {
                            assert_eq!(Some(said.left), before.0);
                            assert_eq!(Some(said.left_after), left(&input), "{price} mit {pot}");
                            assert_eq!(free[..HOLD_DAYS].iter().min(), Some(&said.lowest.into()), "{price} mit {pot}");
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn zuruecklegen_zaehlt_vor_und_nach_dem_stand_gleich() {
        for insured in [false, true] {
            for cents in [-3_000, 100, 2_000, 9_000] {
                let free = |stand_at: &str, stand_cents: i64| {
                    let mut input = example(insured);
                    input.steps = steps(
                        &[
                            ("e".into(), "w".into(), "2026-12-01T12:00".into(), 3_000, "account".into()),
                            ("s".into(), "w".into(), "2026-12-22T10:00".into(), cents, "account".into()),
                        ],
                        &[],
                    );
                    let stand = input.money.balance.as_mut().unwrap();
                    (stand.at, stand.cents) = (at(stand_at), stand_cents);
                    (left(&input), course(&input).ok().unwrap().free)
                };
                assert_eq!(free("2026-12-22T09:00", 60_000), free("2026-12-22T11:00", 60_000 - cents), "{cents}");
            }
        }
    }

    #[test]
    fn zuruecklegen_verschiebt_den_wunsch_selbst_nicht() {
        for insured in [false, true] {
            for price in (10_000..=250_000).step_by(20_000) {
                let mut input = example(insured);
                let before = affordable(&input, &wish(price));
                let saved = ("s".into(), "w".into(), "2026-12-22T10:00".into(), 9_000, "account".into());
                input.steps = steps(&[saved], &[]);
                assert_eq!(affordable(&input, &wishes(&[("w".into(), price, 9_000)])), before, "{price}");
            }
        }
    }

    fn random(seed: &mut u64, below: i64) -> i64 {
        *seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
        ((*seed >> 33) % below as u64) as i64
    }

    #[derive(Default, Clone)]
    struct Diary {
        bank: i64,
        pots: [i64; 3],
        gone: i64,
        brought: i64,
        spends: Vec<Spend>,
        bought: Vec<String>,
        steps: Vec<StepRow>,
        stands: Vec<Balance>,
    }

    impl Diary {
        fn all_steps(&self) -> Vec<Step> {
            steps(&self.steps, &self.spends)
        }

        fn step(&mut self, wish: usize, id: &str, now: NaiveDateTime, cents: i64, way: &str) {
            let at = now.format("%Y-%m-%dT%H:%M").to_string();
            self.steps.push((id.into(), wish.to_string(), at, cents, way.into()));
        }

        fn share(&self, spend: &str) -> Option<(usize, i64)> {
            let way = format!("purchase:{spend}");
            let paid = self.spends.iter().find(|s| s.id == spend)?.cents;
            self.steps.iter().find(|row| row.4 == way).map(|row| (row.1.parse().unwrap(), paid.min(-row.3)))
        }

        // ob irgendwann mehr herausging, als drin war
        fn overdrawn(&self) -> bool {
            let mut rows: Vec<&StepRow> = self.steps.iter().collect();
            rows.sort_by_key(|row| &row.2);
            let mut pots = [0; 3];
            rows.into_iter().any(|(_, wish, _, cents, way)| {
                let wish: usize = wish.parse().unwrap();
                let moved = match way.split_once(':') {
                    Some(("purchase", id)) => {
                        -self.spends.iter().find(|s| s.id == id).map_or(0, |s| s.cents.min(-cents))
                    }
                    Some((_, to)) => {
                        pots[to.parse::<usize>().unwrap()] -= cents;
                        *cents
                    }
                    None => *cents,
                };
                pots[wish] += moved;
                pots[wish] < 0
            })
        }

        fn holds(&self, told: &str) {
            let steps = self.all_steps();
            let pots: Vec<i64> = ["0", "1", "2"].iter().map(|wish| pot(&steps, wish)).collect();
            assert!(pots.iter().all(|pot| *pot >= 0), "{pots:?}, {told}");
            let other = |sign: i64| -> i64 {
                self.steps.iter().filter(|row| row.4 == "other" && row.3 * sign > 0).map(|row| row.3).sum()
            };
            let from_account: i64 = pot_moves(&steps).iter().map(|s| s.cents).sum();
            let cash = pots.iter().sum::<i64>() - from_account;
            assert!((other(1) + other(-1)..=other(1)).contains(&cash), "aus nichts oder weg: {cash}, {told}");
        }

        fn follow(&mut self, now: NaiveDateTime, start: i64) {
            let steps = self.all_steps();
            self.pots = ["0", "1", "2"].map(|wish| pot(&steps, wish));
            self.bank = left(&self.input(now)).unwrap();
            self.gone = start + self.brought - self.bank - self.pots.iter().sum::<i64>();
        }

        fn input(&self, now: NaiveDateTime) -> SavingsInput {
            SavingsInput {
                money: MoneyInput {
                    today: now.date(),
                    start_day: 31,
                    balance: self.stands.last().cloned(),
                    items: vec![],
                    spends: self.spends.clone(),
                },
                bought: self.bought.clone(),
                steps: self.all_steps(),
                daily: 0,
                keep: 0,
            }
        }

        fn stand(&mut self, now: NaiveDateTime, seed: &mut u64) {
            let moves = pot_moves(&self.all_steps());
            let mut stand = Balance {
                at: now,
                cents: self.bank,
                open: vec![],
                open_spends: vec![],
                done_spends: vec![],
                early: vec![],
            };
            let last = self.stands.last().cloned();
            let mut ids: Vec<&String> = self.spends.iter().chain(&moves).map(|s| &s.id).collect();
            ids.sort();
            ids.dedup();
            for id in ids {
                let parts: Vec<&Spend> = self.spends.iter().chain(&moves).filter(|s| s.id == *id).collect();
                if last.as_ref().is_some_and(|last| !not_booked(parts[0], last)) {
                    if parts[0].at > now {
                        stand.done_spends.push(id.clone());
                    }
                } else if random(seed, 4) == 0 {
                    stand.open_spends.push(id.clone());
                    stand.cents += parts.iter().map(|s| s.cents).sum::<i64>();
                } else if parts[0].at > now {
                    stand.done_spends.push(id.clone());
                }
            }
            self.stands.push(stand);
        }

        fn check_span(&self, told: &str) {
            let [.., a, b] = &self.stands[..] else { return };
            let steps = self.all_steps();
            let mut single = pot_moves(&steps);
            single.extend(self.spends.iter().filter(|s| for_wish(s, &self.bought, &steps)).cloned());
            let plain: i64 = self
                .spends
                .iter()
                .filter(|s| !for_wish(s, &self.bought, &steps) && not_booked(s, a) && !not_booked(s, b))
                .map(|s| s.cents)
                .sum();
            assert_eq!(everyday(a, b, &[], &single), plain.into(), "Alltag, {told}");
        }

        fn check(&self, now: NaiveDateTime, start: i64, told: &str) {
            for (wish, truth) in self.pots.iter().enumerate() {
                assert_eq!(pot(&self.all_steps(), &wish.to_string()), *truth, "Topf {wish}, {told}");
            }
            assert_eq!(self.bank + self.pots.iter().sum::<i64>() + self.gone, start + self.brought, "{told}");
            let input = self.input(now);
            assert_eq!(left(&input), Some(self.bank), "Übrig, {told}");
            assert_eq!(course(&input).ok().unwrap().free[0], self.bank.into(), "frei, {told}");
        }
    }

    #[test]
    fn konto_topf_und_ausgaben_gehen_60_tage_lang_auf() {
        for start_seed in 0..30 {
            let mut seed = start_seed;
            let start = 200_000;
            let mut d = Diary { bank: start, ..Default::default() };
            let mut now = at("2026-11-01T06:00");
            d.stand(now, &mut seed);
            let mut told = String::new();
            for n in 0..240 {
                now += chrono::TimeDelta::hours(if n % 4 == 3 { 12 } else { 4 });
                let id = format!("n{n}");
                let wish = random(&mut seed, 3) as usize;
                let cents = 100 + random(&mut seed, 14_000);
                let part = cents.min(d.pots[wish]);
                let paid = random(&mut seed, d.spends.len().max(1) as i64) as usize;
                let last = d.stands.last().unwrap().clone();
                let what = random(&mut seed, if n < 120 { 11 } else { 15 });
                let before = d.clone();
                match what {
                    0 => d.stand(now, &mut seed),
                    1 => {
                        d.spends.push(Spend { id: id.clone(), at: now, cents });
                        (d.bank, d.gone) = (d.bank - cents, d.gone + cents);
                    }
                    2 => {
                        d.step(wish, &id, now, cents, "account");
                        d.bank -= cents;
                        d.pots[wish] += cents;
                    }
                    3 => {
                        d.step(wish, &id, now, cents, "other");
                        d.brought += cents;
                        d.pots[wish] += cents;
                    }
                    4 => {
                        d.step(wish, &id, now, -part, "account");
                        d.bank += part;
                        d.pots[wish] -= part;
                    }
                    5 => {
                        d.step(wish, &id, now, -part, "other");
                        d.gone += part;
                        d.pots[wish] -= part;
                    }
                    6 => {
                        d.step(wish, &id, now, -part, &format!("transfer:{}", (wish + 1) % 3));
                        d.pots[wish] -= part;
                        d.pots[(wish + 1) % 3] += part;
                    }
                    7 => {
                        d.spends.push(Spend { id: id.clone(), at: now, cents });
                        d.step(wish, &format!("{id}t"), now, -part, &format!("purchase:{id}"));
                        if cents % 2 == 0 {
                            d.bought.push(id.clone());
                        }
                        d.bank -= cents - part;
                        d.pots[wish] -= part;
                        d.gone += cents;
                    }
                    8 if paid < d.spends.len() && not_booked(&d.spends[paid], &last) => {
                        let old = d.spends[paid].clone();
                        let was = d.share(&old.id);
                        let bon = Spend { id: id.clone(), at: old.at.date().and_hms_opt(23, 59, 0).unwrap(), cents };
                        d.spends[paid] = bon;
                        for row in &mut d.steps {
                            if row.4 == format!("purchase:{}", old.id) {
                                row.4 = format!("purchase:{id}");
                            }
                        }
                        for known in &mut d.bought {
                            if *known == old.id {
                                *known = id.clone();
                            }
                        }
                        d.stands.last_mut().unwrap().open_spends.push(id.clone());
                        let (mut then, mut share) = (0, 0);
                        if let Some((wish, was)) = was {
                            (then, share) = (was, d.share(&id).unwrap().1);
                            d.pots[wish] += then - share;
                        }
                        d.bank += (old.cents - then) - (cents - share);
                        d.gone += cents - old.cents;
                        if n < 120 && d.overdrawn() {
                            d = before.clone();
                        }
                    }
                    9 if paid < d.spends.len() => {
                        let old = d.spends[paid].clone();
                        let share = d.share(&old.id);
                        d.spends.remove(paid);
                        if not_booked(&old, &last) {
                            if let Some((wish, share)) = share {
                                d.pots[wish] += share;
                            }
                            d.bank += old.cents - share.map_or(0, |(_, share)| share);
                            d.gone -= old.cents;
                        } else if let Some((_, share)) = share {
                            let gone = format!("purchase:{}", old.id);
                            for row in d.steps.iter_mut().filter(|row| row.4 == gone) {
                                (row.3, row.4) = (-share, "other".into());
                            }
                        }
                    }
                    10 => {
                        d.bank -= cents;
                        d.pots[wish] += cents;
                        d.stand(now, &mut seed);
                        now += chrono::TimeDelta::hours(1);
                        d.step(wish, &id, now, cents, "account");
                        d.stands.last_mut().unwrap().done_spends.push(id.clone());
                        now -= chrono::TimeDelta::hours(1);
                    }
                    11 if paid < d.spends.len() => d.spends[paid].cents = cents,
                    12 | 14 => {
                        let put_in: Vec<usize> = (0..d.steps.len()).filter(|i| d.steps[*i].3 > 0).collect();
                        if !put_in.is_empty() {
                            let one = put_in[random(&mut seed, put_in.len() as i64) as usize];
                            if what == 12 {
                                d.steps.remove(one);
                            } else {
                                d.steps[one].3 = cents;
                            }
                        }
                    }
                    13 if paid < d.spends.len() => {
                        d.spends.remove(paid);
                    }
                    _ => {}
                }
                told += &format!(" {what}");
                d.holds(&format!("Lauf {start_seed}:{told}"));
                if what > 10 || before.overdrawn() || d.overdrawn() {
                    d.follow(now, start);
                }
                if matches!(what, 0 | 10) {
                    d.check_span(&told);
                }
                if n % 100 == 99 {
                    d.stand(now + chrono::TimeDelta::minutes(90), &mut seed);
                }
                d.check(now, start, &format!("Lauf {start_seed}:{told}"));
            }
        }
    }

    #[test]
    fn riesige_betraege_ohne_absturz() {
        for cents in [i64::MIN, 0, i64::MAX] {
            let mut input = example(true);
            input.money.balance.as_mut().unwrap().cents = cents;
            for it in &mut input.money.items {
                it.cents = i64::MAX;
            }
            input.money.spends[0].cents = cents;
            (input.daily, input.keep) = (i64::MAX, i64::MAX);
            let wishes = wishes(&[("w".into(), i64::MAX, i64::MIN), ("x".into(), i64::MAX, 1)]);
            let step = |cents, way| Step {
                id: "topf".into(),
                wish: "w".into(),
                at: at("2026-12-21T12:00"),
                cents,
                way,
            };
            let payment = Some(input.money.spends[0].clone());
            input.steps = vec![
                step(i64::MIN, Way::Account),
                step(cents, Way::Other),
                step(i64::MAX, Way::Account),
                step(cents, Way::Purchase { payment }),
                step(cents, Way::Transfer { to: "x".into() }),
            ];
            pot(&input.steps, "w");
            affordable(&input, &wishes);
            buy_today(&input, &wishes, "w");
            per_day(cents);

            let stand = |at: &str, cents| balance(&Stand { at: at.into(), cents, ..Default::default() });
            let stands = [
                stand("2026-10-01T12:00", i64::MAX),
                stand("2026-11-01T12:00", cents),
                stand("2026-12-01T12:00", i64::MIN),
            ];
            daily(&stands, &input.money.items, &input.money.spends, &[], &input.steps, input.money.today);
        }
        let mut late = example(false);
        late.money.today = NaiveDate::MAX;
        late.money.balance.as_mut().unwrap().at = NaiveDate::MAX.and_time(chrono::NaiveTime::MIN);
        affordable(&late, &wish(100));
        buy_today(&late, &wish(100), "w");
    }
}
