use chrono::{Datelike, Days, Months, NaiveDate};

use crate::money::{Item, dues};

/// Gradtagszahlen und Haushaltsprofil H0, Zehntelpromille vom Jahr je Monat
const HEATING: [i128; 12] = [1700, 1500, 1300, 800, 400, 130, 135, 135, 300, 800, 1200, 1600];
const POWER: [i128; 12] = [1059, 929, 951, 825, 760, 672, 666, 681, 712, 824, 897, 1024];

/// teilbar durch 28, 29, 30 und 31, so bekommt jeder Tag eine ganze Zahl
const MONTH: i128 = 377_580;
const YEAR: i128 = 10_000 * MONTH * 365;
const PROMILLE: i128 = YEAR / 1000;

const WINDOW: i64 = 365;
const OLD_DAYS: i64 = 120;
const OLD_AFTER_YEAR: i64 = 400;
const FULL_YEAR: i64 = 330;
const ODD_DAYS: i64 = 400;
const GAP_DAYS: i64 = 62;
const FIT_CENTS: i64 = 3000;

const PER_MONTH: Need = Need { days: 60, heating: 400 * PROMILLE };
const VERDICT: Need = Need { days: 180, heating: 700 * PROMILLE };
const BASIS: Need = Need { days: 180, heating: YEAR };
const SECTION: Need = Need { days: 28, heating: 80 * PROMILLE };

struct Need {
    days: i64,
    heating: i128,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Power,
    Gas,
    Water,
    Heat,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Purpose {
    Daily,
    Heating,
    /// Heizen und Warmwasser
    Both,
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Unit {
    Kwh,
    Mwh,
    M3,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mark {
    Read,
    /// vom Versorger geschätzt, zählt nur als Anfang einer Abrechnung
    Guessed,
    /// erster Stand eines neuen Zählers
    Fresh,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Meter {
    pub kind: Kind,
    pub purpose: Purpose,
    pub unit: Unit,
}

/// Tausendstel der Einheit; `low` ist das zweite Zählwerk (NT)
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Reading {
    pub day: NaiveDate,
    pub high: i64,
    pub low: Option<i64>,
    pub mark: Mark,
}

/// Preise in Tausendstel Cent, `base` in Cent im Jahr, Brennwert in Tausendsteln, `state` in Zehntausendsteln
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rate {
    pub from: NaiveDate,
    pub high: i64,
    pub low: Option<i64>,
    pub base: i64,
    pub heat_value: Option<i64>,
    pub state: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Metered {
    pub meter: Meter,
    pub readings: Vec<Reading>,
    pub rates: Vec<Rate>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Deal {
    pub start: NaiveDate,
    /// letzter Tag, ohne ihn ein Jahr
    pub end: Option<NaiveDate>,
    /// 1 bis 12, in dem Monat wird nichts abgebucht
    pub free_month: Option<u32>,
    /// ab wann welcher Abschlag galt, in Cent
    pub advances: Vec<(NaiveDate, i64)>,
}

/// Verbrauch vom Stand an `from` bis zum Stand an `to`
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Stretch {
    pub from: NaiveDate,
    pub to: NaiveDate,
    pub high: i64,
    pub low: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Stretches {
    pub parts: Vec<Stretch>,
    /// Tage der Stände, die nicht zu den anderen passen
    pub odd: Vec<NaiveDate>,
}

/// Verbrauch in einem Jahr
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Usual {
    pub high: i64,
    pub low: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Quiet {
    NoReading,
    Odd(NaiveDate),
    /// ab `ready` reicht ein neuer Stand, ohne Tag reicht er heute
    Early { ready: Option<NaiveDate> },
    Old(NaiveDate),
    NoPrice,
    /// der erste Preis gilt erst ab hier
    LatePrice(NaiveDate),
    NoHeatValue,
    Gap(NaiveDate, NaiveDate),
    GuessedStart,
    AskAdvance { cents: i64 },
    PeriodOver(NaiveDate),
    /// der letzte Tag liegt nicht nach dem ersten
    EndFirst(NaiveDate),
    /// der Abschlag endete schon, bevor die Abrechnung anfing
    Cancelled(NaiveDate),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Fits,
    Short(i64),
    Left(i64),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Settled {
    pub end: NaiveDate,
    pub cost: i64,
    pub paid: i64,
    pub count: usize,
    pub verdict: Verdict,
}

/// `now` und `expected` je Tag in Tausendsteln, beide Zählwerke zusammen
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Change {
    pub since: NaiveDate,
    pub less: bool,
    pub now: i64,
    pub expected: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Doubt {
    /// kleiner als dieser frühere Stand
    Below(Reading),
    /// größer als dieser spätere Stand
    Above(Reading),
    TooMuch { per_day: i64, usual: i64 },
}

impl Meter {
    fn heats(&self) -> bool {
        matches!(self.purpose, Purpose::Heating | Purpose::Both)
    }
}

/// „8.950“ nach 8.950,6 ist derselbe Stand, nur ohne die roten Stellen
fn holds(from: i64, to: i64) -> bool {
    from <= to || from / 1000 * 1000 == to
}

impl Reading {
    fn fits_before(&self, later: &Reading) -> bool {
        let low = self.low.zip(later.low).is_none_or(|(from, to)| holds(from, to));
        holds(self.high, later.high) && self.low.is_some() == later.low.is_some() && low
    }

    /// ohne die roten Stellen gelten die vom Stand davor
    fn after(&self, before: &Reading) -> Reading {
        Reading { high: self.high.max(before.high), low: self.low.max(before.low), ..*self }
    }

    fn until(&self, later: &Reading) -> Stretch {
        Stretch {
            from: self.day,
            to: later.day,
            high: later.high.saturating_sub(self.high),
            low: self.low.zip(later.low).map(|(a, b)| b.saturating_sub(a)),
        }
    }
}

impl Stretch {
    fn days(&self) -> i64 {
        (self.to - self.from).num_days()
    }

    fn total(&self) -> i128 {
        i128::from(self.high) + i128::from(self.low.unwrap_or(0))
    }
}

fn rounded(top: i128, bottom: i128) -> i64 {
    (top + bottom / 2).div_euclid(bottom).clamp(i64::MIN.into(), i64::MAX.into()) as i64
}

fn days_later(day: NaiveDate, days: u64) -> NaiveDate {
    day.checked_add_days(Days::new(days)).unwrap_or(day)
}

fn along(curve: &[i128; 12], day: NaiveDate) -> i128 {
    let month = day.month0() as usize;
    let per_day = curve[month] * (MONTH / i128::from(day.num_days_in_month()));
    let gone = curve[..month].iter().sum::<i128>() * MONTH + per_day * i128::from(day.day0());
    i128::from(day.year()) * YEAR + gone * 365
}

/// Anteil am Jahr von `from` bis vor `to`, ein ganzes Jahr ist `YEAR`
fn share(meter: &Meter, from: NaiveDate, to: NaiveDate) -> i128 {
    let even = i128::from((to - from).num_days()) * 10_000 * MONTH;
    let season = |curve| along(curve, to) - along(curve, from);
    match (meter.purpose, meter.kind) {
        (Purpose::Heating, _) => season(&HEATING),
        // ein Fünftel fürs Warmwasser ist gesetzt
        (Purpose::Both, _) => (season(&HEATING) * 4 + even) / 5,
        (Purpose::Daily, Kind::Power) => season(&POWER),
        _ => even,
    }
}

fn enough(meter: &Meter, days: i64, share: i128, need: &Need) -> bool {
    match meter.purpose {
        Purpose::Daily => days >= need.days,
        Purpose::Heating | Purpose::Both => share >= need.heating,
        Purpose::Unknown => days >= need.days.max(FULL_YEAR),
    }
}

/// wie `believable` in `car.rs`, nur darf ein Zähler auch stehen bleiben
fn climbing(run: &[Reading]) -> Vec<bool> {
    let mut chain = vec![1; run.len()];
    for i in (0..run.len()).rev() {
        let next = (i + 1..run.len()).filter(|j| run[i].fits_before(&run[*j])).map(|j| chain[j]).max();
        chain[i] = 1 + next.unwrap_or(0);
    }
    let mut left = chain.iter().copied().max().unwrap_or(0);
    let mut fits = vec![false; run.len()];
    let mut at = chain.iter().position(|long| *long == left);
    while let Some(i) = at {
        fits[i] = true;
        left -= 1;
        at = (i + 1..run.len())
            .filter(|j| chain[*j] == left && run[i].fits_before(&run[*j]))
            .min_by_key(|j| (run[*j].high, run[*j].low));
    }
    fits
}

/// je Zähler die Stände, die zusammenpassen, dazu die Tage der übrigen
fn runs(readings: &[Reading]) -> (Vec<Vec<Reading>>, Vec<NaiveDate>) {
    let fresh = |r: &Reading| r.mark == Mark::Fresh;
    let mut real: Vec<Reading> = readings.iter().filter(|r| r.mark != Mark::Guessed).copied().collect();
    // der Endstand des alten Zählers steht am selben Tag vor dem ersten des neuen
    real.sort_by_key(|r| (r.day, fresh(r)));
    // am selben Tag gilt der zuletzt eingetragene
    real.reverse();
    real.dedup_by_key(|r| (r.day, fresh(r)));
    real.reverse();

    let mut odd = Vec::new();
    let kept = real
        .chunk_by(|a, b| !fresh(b) && a.low.is_some() == b.low.is_some())
        .map(|run| {
            let fits = climbing(run);
            odd.extend(run.iter().zip(&fits).filter(|(_, fits)| !**fits).map(|(r, _)| r.day));
            run.iter().zip(fits).filter(|(_, fits)| *fits).map(|(r, _)| *r).collect()
        })
        .collect();
    (kept, odd)
}

fn parts(runs: &[Vec<Reading>]) -> Vec<Stretch> {
    let mut parts = Vec::new();
    for run in runs {
        let mut stands = run.iter().copied();
        let Some(mut at) = stands.next() else { continue };
        for next in stands {
            let next = next.after(&at);
            parts.push(at.until(&next));
            at = next;
        }
    }
    parts
}

/// `readings` in der Reihenfolge, in der sie eingetragen wurden
pub fn stretches(readings: &[Reading]) -> Stretches {
    let (runs, odd) = runs(readings);
    Stretches { parts: parts(&runs), odd }
}

fn covered(meter: &Meter, parts: &[Stretch], until: NaiveDate) -> (i64, i128) {
    parts
        .iter()
        .filter(|p| (until - p.to).num_days() < WINDOW)
        .fold((0, 0), |(days, sum), p| (days + p.days(), sum + share(meter, p.from, p.to)))
}

fn yearly(meter: &Meter, readings: &[Reading], today: NaiveDate, need: &Need) -> Result<Usual, Quiet> {
    let (runs, odd) = runs(readings);
    let last = runs.last().and_then(|run| run.last()).ok_or(Quiet::NoReading)?.day;
    if let Some(day) = odd.into_iter().rev().find(|day| (today - *day).num_days() <= ODD_DAYS) {
        return Err(Quiet::Odd(day));
    }
    let parts = parts(&runs);
    let newest = parts.last().map_or(last, |p| p.to);
    let (days, sum) = covered(meter, &parts, newest);
    if !enough(meter, days, sum, need) {
        let first = days_later(last, 1).max(today);
        let ready = (0..=2 * WINDOW as u64).map(|n| days_later(first, n)).find(|day| {
            let (days, sum) = covered(meter, &parts, *day);
            enough(meter, days + (*day - last).num_days(), sum + share(meter, last, *day), need)
        });
        return Err(Quiet::Early { ready: ready.filter(|day| *day > today) });
    }
    let rests = if days >= FULL_YEAR { OLD_AFTER_YEAR } else { OLD_DAYS };
    if (today - last).num_days() > rests {
        return Err(Quiet::Old(last));
    }
    let window: Vec<&Stretch> = parts.iter().filter(|p| (newest - p.to).num_days() < WINDOW).collect();
    let year = |amount: i128| rounded(amount * YEAR, sum);
    let low: Vec<i128> = window.iter().filter_map(|p| p.low).map(i128::from).collect();
    Ok(Usual {
        high: year(window.iter().map(|p| i128::from(p.high)).sum()),
        low: (!low.is_empty()).then(|| year(low.iter().sum())),
    })
}

pub fn usual(meter: &Meter, readings: &[Reading], today: NaiveDate) -> Result<Usual, Quiet> {
    yearly(meter, readings, today, &PER_MONTH)
}

/// „Stimmt das so?“, ein Kubikmeter Gas hat etwa 10 kWh
pub fn unlikely_gas(heat_value: i64, state: Option<i64>) -> bool {
    !(7_000..=13_000).contains(&rounded(i128::from(heat_value) * i128::from(state.unwrap_or(10_000)), 10_000))
}

fn rate_on(rates: &[Rate], day: NaiveDate) -> Result<&Rate, Quiet> {
    let known = rates.iter().filter(|r| r.from <= day).max_by_key(|r| r.from);
    known.ok_or_else(|| rates.iter().map(|r| r.from).min().map_or(Quiet::NoPrice, Quiet::LatePrice))
}

fn kwh(meter: &Meter, rates: &[Rate], day: NaiveDate, amount: i64) -> Result<i64, Quiet> {
    match (meter.kind, meter.unit) {
        (Kind::Gas, _) => {
            let known = rates.iter().filter(|r| r.heat_value.is_some());
            // ein neuer Preis kommt ohne Brennwert, der steht erst auf der nächsten Rechnung
            let (heat_value, state) = known
                .clone()
                .filter(|r| r.from <= day)
                .max_by_key(|r| r.from)
                .or_else(|| known.min_by_key(|r| r.from))
                .and_then(|r| r.heat_value.map(|heat| (heat, r.state.unwrap_or(10_000))))
                .ok_or(Quiet::NoHeatValue)?;
            let norm = rounded(i128::from(amount) * i128::from(heat_value), 1000);
            Ok(rounded(i128::from(norm) * i128::from(state), 10_000))
        }
        (Kind::Heat, Unit::M3) => Err(Quiet::NoPrice),
        (_, Unit::Mwh) => Ok(amount.saturating_mul(1000)),
        _ => Ok(amount),
    }
}

/// Tausendstel Cent ohne Grundpreis
fn price(meter: &Meter, rates: &[Rate], day: NaiveDate, used: Usual) -> Result<i128, Quiet> {
    let rate = rate_on(rates, day)?;
    let of = |amount: i64, cents: i64| Ok(i128::from(kwh(meter, rates, day, amount)?) * i128::from(cents) / 1000);
    // viele Zähler haben zwei Zählwerke, aber nur einen Preis
    Ok(of(used.high, rate.high)? + of(used.low.unwrap_or(0), rate.low.unwrap_or(rate.high))?)
}

/// Cent, gerundet auf 5 €, unter 10 € auf 1 €
pub fn per_month(meter: &Meter, readings: &[Reading], rates: &[Rate], today: NaiveDate) -> Result<i64, Quiet> {
    let used = usual(meter, readings, today)?;
    let base = i128::from(rate_on(rates, today)?.base) * 1000;
    let cents = rounded(price(meter, rates, today, used)? + base, 12_000);
    let step = if cents < 1000 { 100 } else { 500 };
    Ok(rounded(cents.into(), step.into()).saturating_mul(step))
}

/// mit einem geschätzten Anfang rechnet der Versorger von dort bis zum nächsten echten Stand
fn billed(start: NaiveDate, readings: &[Reading]) -> Result<Vec<Stretch>, Quiet> {
    let (runs, _) = runs(readings);
    let mut parts = parts(&runs);
    if let Some(guess) = readings.iter().rfind(|r| r.mark == Mark::Guessed && r.day == start) {
        let fresh = |r: &Reading| r.mark == Mark::Fresh;
        let later = || runs.iter().flatten().filter(|r| r.day > start || (r.day == start && fresh(r)));
        if let Some(next) = later().take_while(|r| !fresh(r)).find(|r| guess.fits_before(r)) {
            parts.retain(|p| p.from >= next.day);
            parts.insert(0, guess.until(&next.after(guess)));
        } else {
            // zum alten Zähler kommt nach dem Tausch kein Stand mehr dazu, bis dahin fehlt der Verbrauch
            let swap = later().find(|r| fresh(r)).ok_or(Quiet::GuessedStart)?;
            parts.retain(|p| p.from >= swap.day);
        }
    }
    let mut at = start;
    let last = runs.last().and_then(|run| run.last()).map(|r| (r.day, r.day));
    for (from, to) in parts.iter().map(|p| (p.from, p.to)).chain(last) {
        if (from - at).num_days() > GAP_DAYS {
            return Err(Quiet::Gap(at, from));
        }
        at = at.max(to);
    }
    Ok(parts)
}

/// Tausendstel Cent von `start` bis vor `stop`
fn cost(metered: &Metered, start: NaiveDate, stop: NaiveDate, today: NaiveDate) -> Result<i128, Quiet> {
    let Metered { meter, readings, rates } = metered;
    let usual = yearly(meter, readings, today, &VERDICT)?;
    let parts = billed(start, readings)?;
    let mut cuts: Vec<NaiveDate> = parts.iter().flat_map(|p| [p.from, p.to]).collect();
    cuts.extend(rates.iter().map(|r| r.from));
    cuts.retain(|day| start < *day && *day < stop);
    cuts.extend([start, stop]);
    cuts.sort();
    cuts.dedup();

    let mut sum = 0;
    for cut in cuts.windows(2) {
        let (from, to) = (cut[0], cut[1]);
        let mine = share(meter, from, to);
        let used = match parts.iter().find(|p| p.from <= from && from < p.to) {
            Some(p) => {
                let whole = share(meter, p.from, p.to);
                let of = |amount: i64| rounded(i128::from(amount) * mine, whole);
                Usual { high: of(p.high), low: p.low.map(of) }
            }
            None => {
                let of = |amount: i64| rounded(i128::from(amount) * mine, YEAR);
                Usual { high: of(usual.high), low: usual.low.map(of) }
            }
        };
        let base = i128::from(rate_on(rates, from)?.base) * i128::from((to - from).num_days()) * 1000 / 365;
        sum += price(meter, rates, from, used)? + base;
    }
    Ok(sum)
}

/// „Geld“ setzt den Anker oft auf das nächste Mal, die Abschläge davor zählen trotzdem
fn bookings(item: &Item, deal: &Deal, end: NaiveDate) -> Vec<NaiveDate> {
    let mut item = item.clone();
    while item.anchor > deal.start {
        // vier Jahre, dann bleibt auch ein 29. Februar einer
        let Some(earlier) = item.anchor.checked_sub_months(Months::new(48)) else { break };
        item.anchor = earlier;
    }
    dues(&item, deal.start, end).into_iter().filter(|day| Some(day.month()) != deal.free_month).collect()
}

/// letzter Tag der Abrechnung; mit der Kündigung in „Geld“ endet auch sie
pub fn last_day(start: NaiveDate, own: Option<NaiveDate>, cancelled: Option<NaiveDate>) -> NaiveDate {
    let year = start.checked_add_months(Months::new(12)).and_then(|day| day.pred_opt());
    let end = own.or(year).unwrap_or(start);
    cancelled.filter(|day| *day > start).map_or(end, |day| day.min(end))
}

/// Schweigt ein Zähler, kommt seine Stelle in `meters` mit.
pub fn settle(
    deal: &Deal,
    meters: &[Metered],
    item: &Item,
    today: NaiveDate,
) -> Result<Settled, (Option<usize>, Quiet)> {
    let end = last_day(deal.start, deal.end, item.end);
    if end <= deal.start {
        return Err((None, Quiet::EndFirst(end)));
    }
    if let Some(day) = item.end.filter(|day| *day <= deal.start) {
        return Err((None, Quiet::Cancelled(day)));
    }
    if today > end {
        return Err((None, Quiet::PeriodOver(end)));
    }
    let mut advances = deal.advances.clone();
    advances.sort_by_key(|(from, _)| *from);
    if advances.last().is_none_or(|(_, cents)| *cents != item.cents) {
        return Err((None, Quiet::AskAdvance { cents: item.cents }));
    }

    let mut sum = 0;
    for (i, metered) in meters.iter().enumerate() {
        sum += cost(metered, deal.start, days_later(end, 1), today).map_err(|quiet| (Some(i), quiet))?;
    }
    let cost = rounded(sum, 1000);
    let booked = bookings(item, deal, end);
    let paid = booked.iter().fold(0, |sum: i64, day| {
        let valid = advances.iter().rfind(|(from, _)| from <= day).unwrap_or(&advances[0]);
        sum.saturating_add(valid.1)
    });

    let apart = cost.saturating_sub(paid);
    let tens = rounded(apart.unsigned_abs().into(), 1000).saturating_mul(1000);
    let verdict = match apart {
        _ if apart.unsigned_abs() < FIT_CENTS.max(cost / 10).unsigned_abs() => Verdict::Fits,
        1.. => Verdict::Short(tens),
        _ => Verdict::Left(tens),
    };
    Ok(Settled { end, cost, paid, count: booked.len(), verdict })
}

#[derive(Default)]
struct Section {
    from: NaiveDate,
    days: i64,
    share: i128,
    used: i128,
}

/// zu kurze Abschnitte zusammengelegt; was am Ende noch zu kurz ist, wartet auf den nächsten Stand
fn sections(meter: &Meter, parts: &[Stretch]) -> Vec<Section> {
    let mut done = Vec::new();
    let mut open: Option<Section> = None;
    for p in parts {
        let mut now = open.take().unwrap_or(Section { from: p.from, ..Section::default() });
        now.days += p.days();
        now.share += share(meter, p.from, p.to);
        now.used += p.total();
        if enough(meter, now.days, now.share, &SECTION) {
            done.push(now);
        } else {
            open = Some(now);
        }
    }
    done
}

fn total(sections: &[Section]) -> (i64, i128, i128) {
    sections.iter().fold((0, 0, 0), |(days, share, used), s| (days + s.days, share + s.share, used + s.used))
}

/// ab welchem Abschnitt alle in dieselbe Richtung abweichen, und ob es weniger ist
fn turn(meter: &Meter, sections: &[Section]) -> Option<(usize, bool)> {
    let far = if meter.heats() { 30 } else { 20 };
    (1..sections.len().saturating_sub(1)).find_map(|i| {
        let (days, share, used) = total(&sections[..i]);
        if used == 0 || !enough(meter, days, share, &BASIS) {
            return None;
        }
        let mut rest = sections[i..].iter().map(|s| (s.used * share * 100, used * s.share));
        if rest.clone().all(|(now, before)| now >= before * (100 + far)) {
            Some((i, false))
        } else {
            rest.all(|(now, before)| now <= before * (100 - far)).then_some((i, true))
        }
    })
}

/// `fine` ist der Tag, an dem „Ist gut so“ angetippt wurde
pub fn changed(meter: &Meter, readings: &[Reading], fine: Option<NaiveDate>, today: NaiveDate) -> Option<Change> {
    usual(meter, readings, today).ok()?;
    let parts = stretches(readings).parts;
    if meter.purpose == Purpose::Unknown || (today - parts.last()?.to).num_days() > OLD_DAYS {
        return None;
    }
    let mut sections = sections(meter, &parts);
    while let Some((i, less)) = turn(meter, &sections) {
        let since = sections[i].from;
        // Bestätigtes und lang Vergangenes ist das neue „sonst“
        if fine.is_some_and(|day| since <= day) || (today - since).num_days() > WINDOW {
            sections.drain(..i);
            continue;
        }
        let (_, share, used) = total(&sections[..i]);
        let (days, later, now) = total(&sections[i..]);
        let expected = rounded(used * later, share * i128::from(days));
        return Some(Change { since, less, now: rounded(now, days.into()), expected });
    }
    None
}

/// `readings` ohne den Stand, der gerade geändert wird
pub fn doubt(meter: &Meter, readings: &[Reading], new: &Reading) -> Option<Doubt> {
    if new.mark != Mark::Read {
        return None;
    }
    let (runs, _) = runs(readings);
    let known: Vec<&Reading> = runs.iter().flatten().filter(|r| r.low.is_some() == new.low.is_some()).collect();
    let before = known.iter().rfind(|r| r.day < new.day);
    let after = known.iter().find(|r| r.day > new.day).filter(|r| r.mark != Mark::Fresh);
    if let Some(before) = before.filter(|r| !r.fits_before(new)) {
        return Some(Doubt::Below(**before));
    }
    if let Some(after) = after.filter(|r| !new.fits_before(r)) {
        return Some(Doubt::Above(**after));
    }

    let step = before.map(|r| r.until(&new.after(r)))?;
    // zum letzten Stand gerechnet, sonst wäre er nach ein paar Monaten zu alt für die Rückfrage
    let year = usual(meter, readings, known.last()?.day).ok()?;
    let year = i128::from(year.high) + i128::from(year.low.unwrap_or(0));
    let mine = share(meter, step.from, step.to);
    let days = i128::from(step.days());
    (year > 0 && step.total() * YEAR > year * mine * 4)
        .then(|| Doubt::TooMuch { per_day: rounded(step.total(), days), usual: rounded(year * mine, YEAR * days) })
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde::de::DeserializeOwned;
    use serde_json::{Value, json};

    use super::*;
    use crate::money::Flow;
    use crate::motivation::tests::day;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        call: String,
        args: Value,
        expect: Value,
    }

    /// kind, purpose, unit
    type MeterRow = (String, String, String);

    /// day, high, low, mark; Stände in ganzen Einheiten
    type ReadingRow = (String, f64, Option<f64>, String);

    /// from, high, low, base, heat_value, state
    type RateRow = (String, i64, Option<i64>, i64, Option<i64>, Option<i64>);

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct MeterArgs {
        today: Option<String>,
        meter: MeterRow,
        #[serde(default)]
        readings: Vec<ReadingRow>,
        #[serde(default)]
        rates: Vec<RateRow>,
        fine: Option<String>,
        new: Option<ReadingRow>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct SettleArgs {
        today: String,
        start: String,
        end: Option<String>,
        free_month: Option<u32>,
        advances: Vec<(String, i64)>,
        /// cents, every_months, anchor, end
        item: (i64, u32, String, Option<String>),
        /// meter, readings, rates
        meters: Vec<(MeterRow, Vec<ReadingRow>, Vec<RateRow>)>,
    }

    fn take<T: DeserializeOwned>(args: Value) -> T {
        serde_json::from_value(args).unwrap()
    }

    fn meter((kind, purpose, unit): &MeterRow) -> Meter {
        Meter {
            kind: match kind.as_str() {
                "power" => Kind::Power,
                "gas" => Kind::Gas,
                "water" => Kind::Water,
                "heat" => Kind::Heat,
                other => panic!("keine Art: {other}"),
            },
            purpose: match purpose.as_str() {
                "daily" => Purpose::Daily,
                "heating" => Purpose::Heating,
                "both" => Purpose::Both,
                "unknown" => Purpose::Unknown,
                other => panic!("kein Zweck: {other}"),
            },
            unit: match unit.as_str() {
                "kwh" => Unit::Kwh,
                "mwh" => Unit::Mwh,
                "m3" => Unit::M3,
                other => panic!("keine Einheit: {other}"),
            },
        }
    }

    fn reading((on, high, low, mark): &ReadingRow) -> Reading {
        let milli = |units: f64| (units * 1000.0).round() as i64;
        Reading {
            day: day(on),
            high: milli(*high),
            low: low.map(milli),
            mark: match mark.as_str() {
                "read" => Mark::Read,
                "guessed" => Mark::Guessed,
                "fresh" => Mark::Fresh,
                other => panic!("kein Stand: {other}"),
            },
        }
    }

    fn rate((from, high, low, base, heat_value, state): &RateRow) -> Rate {
        Rate { from: day(from), high: *high, low: *low, base: *base, heat_value: *heat_value, state: *state }
    }

    fn quiet(quiet: Quiet) -> Value {
        match quiet {
            Quiet::NoReading => json!("no_reading"),
            Quiet::Odd(day) => json!({ "odd": day.to_string() }),
            Quiet::Early { ready } => json!({ "early": ready.map(|d| d.to_string()) }),
            Quiet::Old(day) => json!({ "old": day.to_string() }),
            Quiet::NoPrice => json!("no_price"),
            Quiet::LatePrice(day) => json!({ "late_price": day.to_string() }),
            Quiet::NoHeatValue => json!("no_heat_value"),
            Quiet::Gap(from, to) => json!({ "gap": [from.to_string(), to.to_string()] }),
            Quiet::GuessedStart => json!("guessed_start"),
            Quiet::AskAdvance { cents } => json!({ "ask_advance": cents }),
            Quiet::PeriodOver(day) => json!({ "period_over": day.to_string() }),
            Quiet::EndFirst(day) => json!({ "end_first": day.to_string() }),
            Quiet::Cancelled(day) => json!({ "cancelled": day.to_string() }),
        }
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "share" => take::<Vec<(MeterRow, String, String)>>(args["rows"].clone())
                .iter()
                .map(|(m, from, to)| json!(rounded(share(&meter(m), day(from), day(to)), PROMILLE)))
                .collect(),
            "unlikely_gas" => take::<Vec<(i64, Option<i64>)>>(args["rows"].clone())
                .into_iter()
                .map(|(heat_value, state)| json!(unlikely_gas(heat_value, state)))
                .collect(),
            "settle" => {
                let a: SettleArgs = take(args);
                let deal = Deal {
                    start: day(&a.start),
                    end: a.end.as_deref().map(day),
                    free_month: a.free_month,
                    advances: a.advances.iter().map(|(from, cents)| (day(from), *cents)).collect(),
                };
                let (cents, every_months, anchor, end) = a.item;
                let item = Item {
                    id: "abschlag".into(),
                    flow: Flow::Cost,
                    cents,
                    every_months,
                    anchor: day(&anchor),
                    end: end.as_deref().map(day),
                };
                let meters: Vec<Metered> = a
                    .meters
                    .iter()
                    .map(|(m, readings, rates)| Metered {
                        meter: meter(m),
                        readings: readings.iter().map(reading).collect(),
                        rates: rates.iter().map(rate).collect(),
                    })
                    .collect();
                match settle(&deal, &meters, &item, day(&a.today)) {
                    Err((at, why)) => json!({ "meter": at, "quiet": quiet(why) }),
                    Ok(s) => json!({
                        "end": s.end.to_string(),
                        "cost": s.cost,
                        "paid": s.paid,
                        "count": s.count,
                        "verdict": match s.verdict {
                            Verdict::Fits => json!("fits"),
                            Verdict::Short(cents) => json!({ "short": cents }),
                            Verdict::Left(cents) => json!({ "left": cents }),
                        },
                    }),
                }
            }
            _ => {
                let a: MeterArgs = take(args);
                let meter = meter(&a.meter);
                let readings: Vec<Reading> = a.readings.iter().map(reading).collect();
                let rates: Vec<Rate> = a.rates.iter().map(rate).collect();
                let today = || day(a.today.as_deref().unwrap());
                match call {
                    "stretches" => {
                        let Stretches { parts, odd } = stretches(&readings);
                        json!({
                            "parts": parts
                                .iter()
                                .map(|p| json!([p.from.to_string(), p.to.to_string(), p.high, p.low]))
                                .collect::<Vec<_>>(),
                            "odd": odd.iter().map(|d| d.to_string()).collect::<Vec<_>>(),
                        })
                    }
                    "usual" => usual(&meter, &readings, today()).map_or_else(quiet, |u| json!([u.high, u.low])),
                    "per_month" => {
                        per_month(&meter, &readings, &rates, today()).map_or_else(quiet, |cents| json!(cents))
                    }
                    "changed" => match changed(&meter, &readings, a.fine.as_deref().map(day), today()) {
                        None => Value::Null,
                        Some(Change { since, less, now, expected }) => {
                            json!({ "since": since.to_string(), "less": less, "now": now, "expected": expected })
                        }
                    },
                    "doubt" => match doubt(&meter, &readings, &reading(&a.new.unwrap())) {
                        None => Value::Null,
                        Some(Doubt::Below(r)) => json!({ "below": [r.day.to_string(), r.high, r.low] }),
                        Some(Doubt::Above(r)) => json!({ "above": [r.day.to_string(), r.high, r.low] }),
                        Some(Doubt::TooMuch { per_day, usual }) => json!({ "too_much": [per_day, usual] }),
                    },
                    other => panic!("kein Aufruf: {other}"),
                }
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/energy");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 122);

        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, args, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_eq!(run(&call, args), expect, "{name} ({fall})");
        }
    }

    const PURPOSES: [Purpose; 4] = [Purpose::Daily, Purpose::Heating, Purpose::Both, Purpose::Unknown];

    fn power(purpose: Purpose) -> Meter {
        Meter { kind: Kind::Power, purpose, unit: Unit::Kwh }
    }

    fn read(on: &str, units: i64) -> Reading {
        Reading { day: day(on), high: units * 1000, low: None, mark: Mark::Read }
    }

    #[test]
    fn jedes_jahr_ist_ganz_und_haelften_ergeben_es() {
        for purpose in PURPOSES {
            let meter = power(purpose);
            for start in ["2025-01-01", "2026-03-01", "2026-10-17"].map(day) {
                let end = start.checked_add_months(Months::new(12)).unwrap();
                assert_eq!(share(&meter, start, end), YEAR, "{purpose:?} {start}");
                for n in 0..=365 {
                    let mid = days_later(start, n);
                    assert_eq!(share(&meter, start, mid) + share(&meter, mid, end), YEAR, "{purpose:?} {mid}");
                }
            }
            // im Schaltjahr wiegt nur der gleichmäßige Teil einen Tag mehr
            let extra = share(&meter, day("2028-01-01"), day("2029-01-01")) - YEAR;
            let expected = match purpose {
                Purpose::Unknown => YEAR / 365,
                Purpose::Both => YEAR / 365 / 5,
                _ => 0,
            };
            assert_eq!(extra, expected, "{purpose:?}");
        }
    }

    #[test]
    fn stand_genau_auf_der_linie_aendert_nichts() {
        let meter = power(Purpose::Unknown);
        let year = [read("2025-03-01", 0), read("2026-03-01", 3650)];
        for n in 1..365 {
            let mid = Reading { day: days_later(year[0].day, n), high: n as i64 * 10_000, ..year[0] };
            for order in [[year[0], mid, year[1]], [year[1], mid, year[0]]] {
                assert_eq!(usual(&meter, &order, day("2026-03-01")), Ok(Usual { high: 3_650_000, low: None }), "{n}");
            }
        }
    }

    #[test]
    fn heizen_schweigt_unter_400_promille() {
        let meter = power(Purpose::Heating);
        for start in ["2026-01-01", "2026-05-01", "2026-10-01"].map(|d| read(d, 0)) {
            let mut before = None;
            for n in 1..=365 {
                let next = Reading { day: days_later(start.day, n), high: 1_000_000, ..start };
                let said = usual(&meter, &[start, next], next.day);
                assert_eq!(said.is_ok(), share(&meter, start.day, next.day) >= 400 * PROMILLE, "{}", next.day);
                if said.is_ok() && before.is_none() {
                    let alone = usual(&meter, &[start], start.day);
                    assert_eq!(alone, Err(Quiet::Early { ready: Some(next.day) }));
                    before = Some(next.day);
                }
            }
            assert!(before.is_some());
        }
    }

    #[test]
    fn wo_der_anker_steht_ist_egal() {
        let readings = vec![read("2025-03-01", 41_200), read("2026-03-01", 43_400)];
        let from = day("2025-03-01");
        let price = Rate { from, high: 34_500, low: None, base: 15_000, heat_value: None, state: None };
        let meters = [Metered { meter: power(Purpose::Daily), readings, rates: vec![price] }];
        let start = day("2026-03-01");
        let deal = Deal { start, end: None, free_month: None, advances: vec![(start, 7500)] };
        for every_months in [1, 3, 6, 12] {
            let anchor = day("2026-03-15");
            let mut item = Item { id: "a".into(), flow: Flow::Cost, cents: 7500, every_months, anchor, end: None };
            let first = settle(&deal, &meters, &item, day("2026-04-01")).unwrap();
            assert_eq!(first.count as u32, 12 / every_months);
            for _ in 0..40 {
                item.anchor = item.anchor.checked_add_months(Months::new(every_months)).unwrap();
                assert_eq!(settle(&deal, &meters, &item, day("2026-04-01")), Ok(first), "{}", item.anchor);
            }
        }
    }

    #[test]
    fn riesige_zahlen_ohne_absturz() {
        let days = ["2025-01-01", "2025-06-01", "2026-01-01", "2026-06-01", "2026-12-31"].map(day);
        let ends = [NaiveDate::MIN, days[2], NaiveDate::MAX];
        for kind in [Kind::Power, Kind::Gas, Kind::Water, Kind::Heat] {
            for purpose in PURPOSES {
                for unit in [Unit::Kwh, Unit::Mwh, Unit::M3] {
                    let meter = Meter { kind, purpose, unit };
                    for n in [i64::MIN, -1, 0, i64::MAX] {
                        let up = |i: usize| if i < 2 { i64::MIN } else { n };
                        let readings: Vec<Reading> = days
                            .iter()
                            .enumerate()
                            .map(|(i, d)| Reading { day: *d, high: up(i), low: Some(up(i)), mark: Mark::Read })
                            .collect();
                        let (from, some) = (days[0], Some(n));
                        let rates = vec![Rate { from, high: n, low: some, base: n, heat_value: some, state: some }];
                        let _ = per_month(&meter, &readings, &rates, days[4]);
                        changed(&meter, &readings, None, days[4]);
                        doubt(&meter, &readings[..4], &readings[4]);
                        let item = Item {
                            id: "a".into(),
                            flow: Flow::Cost,
                            cents: n,
                            every_months: 0,
                            anchor: days[1],
                            end: None,
                        };
                        let advances = vec![(days[4], n)];
                        let deal = Deal { start: days[2], end: None, free_month: Some(99), advances };
                        let _ = settle(&deal, &[Metered { meter, readings, rates }], &item, days[4]);
                    }
                    let edge = ends.map(|day| Reading { day, high: 5, low: None, mark: Mark::Read });
                    for today in ends {
                        let _ = usual(&meter, &edge, today);
                        let _ = usual(&meter, &edge[2..], today);
                        changed(&meter, &edge, Some(today), today);
                        doubt(&meter, &edge[..2], &edge[2]);
                    }
                }
            }
        }
    }
}
