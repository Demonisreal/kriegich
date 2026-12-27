use std::iter;
use std::ops::RangeInclusive;

use chrono::{DateTime, NaiveDate, TimeDelta, Utc};

use crate::stats::DoseChangeFact;

/// Einnahmezeit „nach dem Aufwachen“, keine echte Minute. Kommt vor allen Uhrzeiten des Tages.
pub const WAKE_SLOT: u16 = 24 * 60;
/// Weiter weg gilt eine neue Zeit nicht als die alte.
const SAME_INTAKE_MIN: u16 = 3 * 60;
/// Wann „nach dem Aufwachen“ dieselbe Einnahme wie eine Uhrzeit sein kann.
const MORNING: RangeInclusive<u16> = 4 * 60..=12 * 60;
const ONE_DAY: TimeDelta = TimeDelta::hours(24);
const ROUNDING: f32 = 1e-3;

/// `pieces` in der Reihenfolge von `slots_min`, leer heißt überall die einheitliche Zahl.
#[derive(Debug, Clone, PartialEq)]
pub struct SlotsFrom {
    pub from: NaiveDate,
    pub slots_min: Vec<u16>,
    pub pieces: Vec<f32>,
}

/// Je Einnahmezeit die Stück.
pub type Plan = Vec<(u16, f32)>;

/// `day` ist der App-Tag, `slot_min` die Einnahmezeit, zu der die Einnahme gehört.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Intake {
    pub day: NaiveDate,
    pub slot_min: u16,
    pub amount: f32,
    pub taken_at: DateTime<Utc>,
    /// Anfang und Ende des App-Tags, nur bei Nachgetragenem ohne bekannte Uhrzeit. `taken_at` ist dann ein Rechenwert.
    pub span: Option<(DateTime<Utc>, DateTime<Utc>)>,
}

impl Intake {
    fn earliest(&self) -> DateTime<Utc> {
        self.span.map_or(self.taken_at, |(from, _)| from)
    }

    fn latest(&self) -> DateTime<Utc> {
        self.span.map_or(self.taken_at, |(_, to)| to)
    }

    /// Ob sie in die 24 Stunden bis `end` fällt, ohne bekannte Uhrzeit schon, wenn sie es könnte.
    pub fn in_day_until(&self, end: DateTime<Utc>) -> bool {
        self.earliest() <= end && end - self.latest() < ONE_DAY
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Count {
    pub amount: f32,
    pub counted_at: DateTime<Utc>,
}

/// `slots` beginnt bei `start`, ab `deleted_day` (Absetztag) ist das Medikament nicht mehr fällig.
#[derive(Debug, Clone, PartialEq)]
pub struct MedFacts {
    pub id: String,
    pub start: NaiveDate,
    pub deleted_day: Option<NaiveDate>,
    pub slots: Vec<SlotsFrom>,
    pub intakes: Vec<Intake>,
    pub counts: Vec<Count>,
    pub per_intake: f32,
    pub warn_days: u16,
    /// der abgesetzte Eintrag, den dieser wieder aufnimmt
    pub restart_of: Option<String>,
    pub as_needed: bool,
    pub max_in_24h: Option<f32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OnFrom {
    pub from: NaiveDate,
    pub on: bool,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Stock {
    pub left: f32,
    pub days_left: u32,
    pub low: bool,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct AsNeeded {
    pub last: Option<DateTime<Utc>>,
    /// statt `last`, wenn die letzte keine bekannte Uhrzeit hat
    pub last_day: Option<NaiveDate>,
    /// leer, wenn bei einer Einnahme die Stückzahl fehlt
    pub pieces: Option<f32>,
    /// leer heißt nicht „in Ordnung“: keine Grenze eingetragen oder nicht zu entscheiden
    pub reached: Option<bool>,
}

pub(crate) fn area_on(switches: &[OnFrom], day: NaiveDate) -> bool {
    switches.iter().filter(|s| s.from <= day).max_by_key(|s| s.from).is_some_and(|s| s.on)
}

fn row_on(med: &MedFacts, day: NaiveDate) -> Option<&SlotsFrom> {
    med.slots.iter().filter(|s| s.from <= day).max_by_key(|s| s.from)
}

pub(crate) fn slots_on(med: &MedFacts, day: NaiveDate) -> &[u16] {
    row_on(med, day).map_or(&[], |s| &s.slots_min)
}

/// Eigene Stückzahlen, die an `day` gelten; leer bei einer einheitlichen, auch wenn die Liste nicht stimmt.
pub(crate) fn own_plan(med: &MedFacts, day: NaiveDate) -> Plan {
    let whole = |row: &&SlotsFrom| {
        row.pieces.len() == row.slots_min.len() && row.pieces.iter().all(|n| *n > 0.0 && n.is_finite())
    };
    let row = row_on(med, day).filter(whole);
    row.map_or(vec![], |row| row.slots_min.iter().copied().zip(row.pieces.iter().copied()).collect())
}

fn piece(plan: &[(u16, f32)], slot_min: u16) -> Option<f32> {
    plan.iter().find(|(s, _)| *s == slot_min).map(|(_, n)| *n)
}

pub(crate) fn pieces_on(med: &MedFacts, changes: &[DoseChangeFact], day: NaiveDate) -> f32 {
    let later = changes.iter().filter(|c| c.med_id == med.id && c.day > day);
    later.min_by_key(|c| c.day).map_or(med.per_intake, |c| c.from_pieces)
}

/// Leer, wenn an `day` eigene Stückzahlen gelten, aber keine für diese Zeit, etwa nach dem Verschieben.
pub(crate) fn known_at(med: &MedFacts, changes: &[DoseChangeFact], day: NaiveDate, slot_min: u16) -> Option<f32> {
    match &own_plan(med, day)[..] {
        [] => Some(pieces_on(med, changes, day)),
        plan => piece(plan, slot_min),
    }
}

/// Wie viele Stück eine Einnahme an `day` hat.
pub fn pieces_at(med: &MedFacts, changes: &[DoseChangeFact], day: NaiveDate, slot_min: u16) -> f32 {
    known_at(med, changes, day, slot_min).unwrap_or_else(|| pieces_on(med, changes, day))
}

/// Die eine Zahl, wenn alle Zeiten gleich viele haben.
pub(crate) fn single(plan: &[(u16, f32)]) -> Option<f32> {
    let (_, first) = plan.first()?;
    plan.iter().all(|(_, n)| n == first).then_some(*first)
}

fn in_order(plan: &[(u16, f32)], day_start_min: u16) -> Plan {
    let mut plan = plan.to_vec();
    plan.sort_unstable_by_key(|(s, _)| in_day(*s, day_start_min));
    plan
}

/// Ob es dieselbe Dosis ist. Verschieben ändert sie nicht, und bei anderer Anzahl zählen nur gemeinsame Zeiten.
pub fn same_pieces(old: &[(u16, f32)], new: &[(u16, f32)], day_start_min: u16) -> bool {
    if let (Some(old), Some(new)) = (single(old), single(new)) {
        return old == new;
    }
    if old.len() == new.len() {
        let pairs = in_order(old, day_start_min).into_iter().zip(in_order(new, day_start_min));
        return pairs.into_iter().all(|((_, old), (_, new))| old == new);
    }
    let shared: Vec<_> = old.iter().filter_map(|(s, n)| Some((*n, piece(new, *s)?))).collect();
    !shared.is_empty() && shared.iter().all(|(old, new)| old == new)
}

/// Die Stückzahlen aus `plan` für andere Zeiten: dieselbe Zeit, sonst der Reihe nach, sonst die größte.
pub fn pieces_for(slots: &[u16], plan: &[(u16, f32)], day_start_min: u16) -> Vec<f32> {
    let plan = in_order(plan, day_start_min);
    let mut ahead = slots.to_vec();
    ahead.sort_unstable_by_key(|&s| in_day(s, day_start_min));
    let most = plan.iter().map(|(_, n)| *n).fold(0.0, f32::max);
    let nth = |slot| ahead.iter().position(|s| *s == slot).filter(|_| slots.len() == plan.len());
    slots.iter().map(|&s| piece(&plan, s).or_else(|| nth(s).map(|i| plan[i].1)).unwrap_or(most)).collect()
}

pub(crate) fn due_on(med: &MedFacts, switches: &[OnFrom], day: NaiveDate) -> bool {
    med.start <= day
        && med.deleted_day.is_none_or(|del| del > day)
        && area_on(switches, day)
        && !slots_on(med, day).is_empty()
}

/// Nur falsch angelegt oder aus Versehen wieder aufgenommen.
fn never_ran(med: &MedFacts) -> bool {
    med.deleted_day.is_some_and(|del| del <= med.start) && med.intakes.is_empty()
}

/// Wie `all_chains` ohne Glieder, die nie liefen; war die Wurzel so eins, ist das nächste Glied die Wurzel.
pub(crate) fn chains(meds: &[MedFacts]) -> Vec<Vec<&MedFacts>> {
    let mut chains = all_chains(meds);
    for chain in &mut chains {
        chain.retain(|m| !never_ran(m));
    }
    chains.retain(|chain| !chain.is_empty());
    chains
}

/// Je Kette von der Wurzel bis zum neuesten Glied, in der Reihenfolge der Wurzeln.
pub(crate) fn all_chains(meds: &[MedFacts]) -> Vec<Vec<&MedFacts>> {
    let next = |m: &&MedFacts| meds.iter().find(|n| n.restart_of.as_ref() == Some(&m.id));
    meds.iter()
        .filter(|m| m.restart_of.is_none())
        .map(|root| iter::successors(Some(root), next).collect())
        .collect()
}

/// Der Absetztag zählt nur mit, wenn an ihm noch genommen wurde.
pub(crate) fn last_day(med: &MedFacts) -> Option<NaiveDate> {
    let del = med.deleted_day?;
    if med.intakes.iter().any(|t| t.day == del) { Some(del) } else { del.pred_opt() }
}

fn taken(med: &MedFacts, day: NaiveDate, slot_min: u16) -> bool {
    med.intakes.iter().any(|t| t.day == day && t.slot_min == slot_min)
}

fn in_day(slot: u16, day_start_min: u16) -> (bool, bool, u16) {
    (slot != WAKE_SLOT, slot < day_start_min, slot)
}

/// Verschobene Zeiten als (alt, neu), der Reihe nach. Fallen andere als gleich viele weg, wie dazukommen, ist es unklar.
fn moved_slots(old: &[u16], new: &[u16], day_start_min: u16) -> Vec<(u16, u16)> {
    let missing = |from: &[u16], other: &[u16]| {
        let mut gone: Vec<u16> = from.iter().copied().filter(|s| !other.contains(s)).collect();
        gone.sort_unstable_by_key(|&s| in_day(s, day_start_min));
        gone
    };
    let (dropped, added) = (missing(old, new), missing(new, old));
    if dropped.len() == added.len() { dropped.into_iter().zip(added).collect() } else { vec![] }
}

/// Minuten zwischen zwei Zeiten eines App-Tags, wenn sie dieselbe Einnahme sein können.
fn apart(a: u16, b: u16, day_start_min: u16) -> Option<u16> {
    if a == WAKE_SLOT || b == WAKE_SLOT {
        return in_morning(a.min(b), day_start_min).then_some(0);
    }
    let since = |min: u16| (min + 24 * 60 - day_start_min) % (24 * 60);
    Some(since(a).abs_diff(since(b))).filter(|min| *min <= SAME_INTAKE_MIN)
}

fn in_morning(min: u16, day_start_min: u16) -> bool {
    min >= day_start_min && MORNING.contains(&min)
}

fn nearest(at: u16, slots: &[u16], day_start_min: u16) -> Option<u16> {
    slots.iter().filter_map(|&s| Some((apart(at, s, day_start_min)?, s))).min().map(|(_, s)| s)
}

/// Welche Einnahme von heute wohin umzieht, als (alt, neu). `taken`: Einnahmezeit und echte Uhrzeit, die früheste zuerst.
pub fn follow_slots(old: &[u16], new: &[u16], taken: &[(u16, u16)], day_start_min: u16) -> Vec<(u16, u16)> {
    let is_taken = |slot: &u16| taken.iter().any(|(s, _)| s == slot);
    let mut free: Vec<u16> = new.iter().copied().filter(|s| !old.contains(s) && !is_taken(s)).collect();
    let mut moves = moved_slots(old, new, day_start_min);
    moves.retain(|(from, to)| is_taken(from) && free.contains(to));
    free.retain(|s| !moves.iter().any(|(_, to)| to == s));
    for &(slot, at) in taken {
        if new.contains(&slot) || moves.iter().any(|(from, _)| *from == slot) {
            continue;
        }
        let near = |min| nearest(min, &free, day_start_min);
        // vormittags nach dem Aufwachen genommen ist die erste Einnahme, auch wenn eine spätere näher liegt
        let first = slot == WAKE_SLOT && in_morning(at, day_start_min);
        if let Some(to) = near(if first { slot } else { at }).or_else(|| near(slot)) {
            free.retain(|s| *s != to);
            moves.push((slot, to));
        }
    }
    moves
}

/// Sortiert nach App-Tag, nach dem Aufwachen zuerst, 00:30 nach 22:00.
pub fn open_slots(med: &MedFacts, day: NaiveDate, day_start_min: u16) -> Vec<u16> {
    let mut slots = slots_on(med, day).to_vec();
    slots.sort_unstable_by_key(|&s| in_day(s, day_start_min));
    let stray = med.intakes.iter().filter(|t| t.day == day && !slots.contains(&t.slot_min)).count();
    // am Tag einer Änderung ist schon umgezogen, was zu einer neuen Zeit gehört
    let followed = row_on(med, day).is_some_and(|row| row.from == day);
    slots.into_iter().filter(|s| !taken(med, day, *s)).skip(if followed { 0 } else { stray }).collect()
}

/// Umstellen auf feste Zeiten: je heutiger Einnahme die Zeit, die sie abdeckt, `None` lässt sie beim alten Eintrag.
/// `taken` in der Reihenfolge der Einnahmen, mit der Einnahmezeit, wenn sie zu einem Eintrag mit festen Zeiten gehört.
pub fn cover_slots(taken: &[Option<u16>], slots: &[u16], at_min: u16, day_start_min: u16) -> Vec<Option<u16>> {
    let mut covers: Vec<Option<u16>> = Vec::with_capacity(taken.len());
    for own in taken {
        // eine vorgezogene Abenddosis bleibt genommen
        covers.push(own.filter(|s| slots.contains(s) && !covers.contains(&Some(*s))));
    }
    let mut past: Vec<u16> = slots
        .iter()
        .copied()
        .filter(|&s| in_day(s, day_start_min) <= in_day(at_min, day_start_min) && !covers.contains(&Some(s)))
        .collect();
    past.sort_unstable_by_key(|&s| in_day(s, day_start_min));
    let mut past = past.into_iter();
    for cover in covers.iter_mut().filter(|c| c.is_none()) {
        *cover = past.next();
    }
    covers
}

/// Wie `due_on`, aber am Tag des Absetzens oder Abschaltens zählt eine schon vollständige Einnahme noch.
pub(crate) fn done_on(med: &MedFacts, switches: &[OnFrom], day: NaiveDate) -> bool {
    let yesterday = day.pred_opt().unwrap();
    med.start <= day
        && med.deleted_day.is_none_or(|del| del >= day)
        // wer heute genommen hat, hatte den Bereich an, auch wenn ein Aus von heute das An überschrieben hat
        && (area_on(switches, day) || area_on(switches, yesterday) || med.intakes.iter().any(|t| t.day == day))
        && !slots_on(med, day).is_empty()
        // ob etwas offen ist, hängt nicht an der Reihenfolge, also reicht Tagesgrenze 0
        && open_slots(med, day, 0).is_empty()
}

pub(crate) fn last_count(med: &MedFacts, now: DateTime<Utc>) -> Option<&Count> {
    med.counts.iter().filter(|c| c.counted_at <= now).max_by_key(|c| c.counted_at)
}

/// Medikamente, deren Einnahmen an `day` vollständig sind. Am selben Tag umgestellt ist es immer noch eins.
pub(crate) fn done_count(meds: &[MedFacts], switches: &[OnFrom], day: NaiveDate) -> usize {
    let done: Vec<&MedFacts> = meds.iter().filter(|m| done_on(m, switches, day)).collect();
    let before = |m: &MedFacts| meds.iter().find(|b| m.restart_of.as_ref() == Some(&b.id));
    done.iter()
        .filter(|m| !iter::successors(before(m), |m| before(m)).any(|b| done.iter().any(|d| d.id == b.id)))
        .count()
}

fn since_count(med: &MedFacts, now: DateTime<Utc>) -> Option<(f32, bool)> {
    let last = last_count(med, now)?;
    let (used, unknown) =
        add_up(med.intakes.iter().filter(|t| t.taken_at > last.counted_at && t.taken_at <= now).map(|t| t.amount));
    Some((last.amount - used, unknown))
}

/// Ohne Zählung oder ohne Einnahmezeit bis heute ist der Bestand unbekannt. `today` ist der App-Tag.
pub fn stock(med: &MedFacts, now: DateTime<Utc>, today: NaiveDate) -> Option<Stock> {
    let (left, _) = since_count(med, now)?;
    // eine Dosis-Änderung liegt nie nach heute, darum reicht hier die heutige Zahl
    let per_day: f32 = slots_on(med, today).iter().map(|s| pieces_at(med, &[], today, *s)).sum();
    if per_day <= 0.0 {
        return None;
    }
    // gegen Rundungsfehler, sonst wird aus 3 Tagen 2,9999
    let days_left = (left / per_day + ROUNDING).floor() as u32;
    Some(Stock { left, days_left, low: days_left <= u32::from(med.warn_days) })
}

pub fn pieces_left(med: &MedFacts, now: DateTime<Utc>) -> Option<f32> {
    let (left, unknown) = since_count(med, now)?;
    (!unknown).then_some(left)
}

fn chain_of<'m>(meds: &'m [MedFacts], med_id: &str) -> Option<Vec<&'m MedFacts>> {
    all_chains(meds).into_iter().find(|chain| chain.iter().any(|m| m.id == med_id))
}

fn day_until(chain: &[&MedFacts], end: DateTime<Utc>) -> impl Iterator<Item = f32> {
    chain
        .iter()
        .flat_map(|m| &m.intakes)
        .filter(move |t| t.in_day_until(end))
        .map(|t| t.amount)
}

fn add_up(amounts: impl Iterator<Item = f32>) -> (f32, bool) {
    amounts.fold((0.0, false), |(sum, unknown), amount| {
        if amount > 0.0 { (sum + amount, unknown) } else { (sum, true) }
    })
}

pub fn as_needed(meds: &[MedFacts], med_id: &str, at: DateTime<Utc>) -> Option<AsNeeded> {
    let chain = chain_of(meds, med_id)?;
    let (sum, unknown) = add_up(day_until(&chain, at));
    let reached = chain.last()?.max_in_24h.map(|max| sum + ROUNDING >= max);
    let newest = chain.iter().flat_map(|m| &m.intakes).filter(|t| t.earliest() <= at).max_by_key(|t| t.latest());
    Some(AsNeeded {
        last: newest.filter(|t| t.span.is_none()).map(|t| t.taken_at),
        last_day: newest.filter(|t| t.span.is_some()).map(|t| t.day),
        pieces: (!unknown).then_some(sum),
        reached: reached.filter(|yes| *yes || !unknown),
    })
}

pub fn as_needed_over(meds: &[MedFacts], med_id: &str, at: DateTime<Utc>, amount: f32) -> Option<bool> {
    let chain = chain_of(meds, med_id)?;
    let max = chain.last()?.max_in_24h?;
    let later = chain.iter().flat_map(|m| &m.intakes).map(|t| t.earliest()).filter(|t| at < *t && *t - at < ONE_DAY);
    let windows: Vec<(f32, bool)> =
        iter::once(at).chain(later).map(|end| add_up(day_until(&chain, end).chain([amount]))).collect();
    let over = windows.iter().any(|(sum, _)| *sum > max + ROUNDING);
    (over || !windows.iter().any(|(_, unknown)| *unknown)).then_some(over)
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use chrono::TimeZone;
    use serde::Deserialize;

    use super::*;

    fn day(s: &str) -> NaiveDate {
        s.parse().unwrap()
    }

    fn at(d: u32, h: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 12, d, h, 0, 0).unwrap()
    }

    fn med(slots: &[u16], per_intake: f32) -> MedFacts {
        MedFacts {
            id: "m".into(),
            start: day("2026-12-01"),
            deleted_day: None,
            slots: vec![SlotsFrom { from: day("2026-12-01"), slots_min: slots.to_vec(), pieces: vec![] }],
            intakes: vec![],
            counts: vec![],
            per_intake,
            warn_days: 7,
            restart_of: None,
            as_needed: false,
            max_in_24h: None,
        }
    }

    #[test]
    fn nach_dem_aufwachen_steht_vorn() {
        let mut m = med(&[480, WAKE_SLOT, 30], 1.0);
        let d = day("2026-12-06");
        assert_eq!(open_slots(&m, d, 240), [WAKE_SLOT, 480, 30]);
        // eine Einnahme zu einer gelöschten Uhrzeit deckt die erste ab
        m.intakes.push(Intake { day: d, slot_min: 600, amount: 1.0, taken_at: at(6, 10), span: None });
        assert_eq!(open_slots(&m, d, 240), [480, 30]);
    }

    fn take(m: &mut MedFacts, d: u32, h: u32) {
        let amount = m.per_intake;
        m.intakes.push(Intake { day: at(d, h).date_naive(), slot_min: 8 * 60, amount, taken_at: at(d, h), span: None });
    }

    #[test]
    fn tablette_und_bestand() {
        // vor drei Tagen 12 gezählt, seitdem 3 genommen, heute die vierte
        let mut m = med(&[480], 1.0);
        m.counts.push(Count { amount: 12.0, counted_at: at(5, 18) });
        for d in 6..=9 {
            take(&mut m, d, 8);
        }
        assert_eq!(stock(&m, at(9, 9), at(9, 9).date_naive()), Some(Stock { left: 8.0, days_left: 8, low: false }));
        m.intakes.pop();
        assert_eq!(stock(&m, at(9, 9), at(9, 9).date_naive()).unwrap().left, 9.0);
    }

    #[test]
    fn einnahmen_vor_der_zaehlung_zaehlen_nicht() {
        let mut m = med(&[480], 1.0);
        take(&mut m, 4, 8);
        take(&mut m, 5, 8);
        m.counts.push(Count { amount: 20.0, counted_at: at(5, 8) });
        assert_eq!(stock(&m, at(5, 12), at(5, 12).date_naive()).unwrap().left, 20.0);
    }

    #[test]
    fn neue_packung_gilt_ab_ihrer_zaehlung() {
        let mut m = med(&[480], 1.0);
        m.counts.push(Count { amount: 30.0, counted_at: at(6, 18) });
        m.counts.push(Count { amount: 2.0, counted_at: at(1, 18) });
        take(&mut m, 7, 8);
        assert_eq!(stock(&m, at(7, 12), at(7, 12).date_naive()).unwrap().left, 29.0);
    }

    #[test]
    fn zaehlung_und_einnahme_nach_jetzt_zaehlen_nicht() {
        let mut m = med(&[480], 1.0);
        m.counts.push(Count { amount: 10.0, counted_at: at(5, 18) });
        m.counts.push(Count { amount: 40.0, counted_at: at(9, 18) });
        take(&mut m, 9, 8);
        take(&mut m, 10, 8);
        assert_eq!(stock(&m, at(9, 12), at(9, 12).date_naive()).unwrap().left, 9.0);
    }

    #[test]
    fn halbe_tabletten_zweimal_am_tag() {
        let mut m = med(&[480, 1200], 0.5);
        m.counts.push(Count { amount: 10.0, counted_at: at(5, 18) });
        take(&mut m, 6, 8);
        // 9,5 Stück bei 1 Stück pro Tag
        assert_eq!(stock(&m, at(6, 12), at(6, 12).date_naive()), Some(Stock { left: 9.5, days_left: 9, low: false }));
    }

    #[test]
    fn knapp_heisst_hoechstens_n_tage() {
        let mut m = med(&[480, 1200], 1.0);
        m.counts.push(Count { amount: 16.0, counted_at: at(5, 18) });
        assert!(!stock(&m, at(6, 12), at(6, 12).date_naive()).unwrap().low);
        take(&mut m, 6, 8);
        // 15 Stück reichen 7 Tage, abgerundet
        assert_eq!(stock(&m, at(6, 12), at(6, 12).date_naive()), Some(Stock { left: 15.0, days_left: 7, low: true }));
    }

    #[test]
    fn mehr_genommen_als_gezaehlt() {
        let mut m = med(&[480], 1.0);
        m.counts.push(Count { amount: 1.0, counted_at: at(5, 18) });
        take(&mut m, 6, 8);
        take(&mut m, 7, 8);
        assert_eq!(stock(&m, at(7, 12), at(7, 12).date_naive()), Some(Stock { left: -1.0, days_left: 0, low: true }));
    }

    #[test]
    fn ohne_zaehlung_kein_bestand() {
        let mut m = med(&[480], 1.0);
        take(&mut m, 6, 8);
        assert_eq!(stock(&m, at(6, 12), at(6, 12).date_naive()), None);
    }

    #[test]
    fn geaenderte_einnahmezeiten_zaehlen_ab_ihrem_tag() {
        let mut m = med(&[480], 1.0);
        m.slots.push(SlotsFrom { from: day("2026-12-06"), slots_min: vec![480, 1200], pieces: vec![] });
        m.counts.push(Count { amount: 10.0, counted_at: at(5, 6) });
        assert_eq!(stock(&m, at(5, 12), at(5, 12).date_naive()).unwrap().days_left, 10);
        assert_eq!(stock(&m, at(6, 12), at(6, 12).date_naive()).unwrap().days_left, 5);
    }

    #[test]
    fn ohne_einnahmezeit_kein_bestand() {
        let mut m = med(&[], 1.0);
        m.counts.push(Count { amount: 10.0, counted_at: at(5, 6) });
        assert_eq!(stock(&m, at(5, 12), at(5, 12).date_naive()), None);
    }

    #[test]
    fn zehntel_tabletten_runden_nicht_ab() {
        let mut m = med(&[480, 840, 1200], 0.1);
        m.counts.push(Count { amount: 0.9, counted_at: at(5, 6) });
        assert_eq!(stock(&m, at(5, 12), at(5, 12).date_naive()).unwrap().days_left, 3);
    }

    /// 08:00 und 20:00 mit eigener Zahl, die einheitliche ist 1
    fn split(morning: f32, evening: f32) -> MedFacts {
        let mut m = med(&[480, 1200], 1.0);
        m.slots[0].pieces = vec![morning, evening];
        m
    }

    #[test]
    fn bestand_mit_verschiedenen_stueckzahlen() {
        let d = day("2026-12-06");
        let days = |morning: f32, evening: f32, amount: f32| {
            let mut m = split(morning, evening);
            m.counts.push(Count { amount, counted_at: at(5, 18) });
            let s = stock(&m, at(6, 12), d).unwrap();
            assert_eq!(s.left, amount);
            (s.days_left, s.low)
        };
        assert_eq!(days(1.0, 2.0, 30.0), (10, false));
        assert_eq!(days(1.0, 2.0, 29.0), (9, false));
        assert_eq!(days(1.0, 2.0, 7.0), (2, true));
        assert_eq!(days(0.5, 1.0, 10.0), (6, true));
        assert_eq!(days(1.0, 2.0, 23.0), (7, true));
        assert_eq!(days(1.0, 2.0, 24.0), (8, false));
        // 08:00 gestrichen, die Restzahl steht nur in der Zeile
        let mut m = med(&[1200], 1.0);
        m.slots[0].pieces = vec![2.0];
        m.counts.push(Count { amount: 30.0, counted_at: at(5, 18) });
        assert_eq!(stock(&m, at(6, 12), d).unwrap().days_left, 15);
    }

    fn raised(d: &str, from_pieces: f32) -> DoseChangeFact {
        DoseChangeFact {
            id: d.into(),
            med_id: "m".into(),
            day: day(d),
            from_dose: String::new(),
            from_pieces,
            from_plan: vec![],
        }
    }

    #[test]
    fn stueckzahl_vor_an_und_nach_einer_aenderung() {
        let mut m = med(&[480, 1200], 1.0);
        let row = SlotsFrom { from: day("2026-12-15"), slots_min: vec![480, 1200], pieces: vec![1.0, 2.0] };
        m.slots.push(row.clone());
        let changes = [raised("2026-12-15", 1.0)];
        let on = |m: &MedFacts, d: &str| [480, 1200].map(|slot| pieces_at(m, &changes, day(d), slot));
        assert_eq!(on(&m, "2026-12-14"), [1.0, 1.0]);
        assert_eq!(on(&m, "2026-12-15"), [1.0, 2.0]);
        assert_eq!(on(&m, "2026-12-23"), [1.0, 2.0]);
        // wieder überall 2, der erste Abschnitt behält seine Zahl
        m.per_intake = 2.0;
        m.slots.push(SlotsFrom { from: day("2026-12-20"), pieces: vec![], ..row });
        let changes = [raised("2026-12-20", 1.0), raised("2026-12-15", 1.0)];
        let on = |d: &str| [480, 1200].map(|slot| pieces_at(&m, &changes, day(d), slot));
        assert_eq!((on("2026-12-14"), on("2026-12-19"), on("2026-12-20")), ([1.0; 2], [1.0, 2.0], [2.0; 2]));
    }

    #[test]
    fn kaputte_stueckzahlen_gelten_als_eine() {
        let d = day("2026-12-06");
        for pieces in [vec![], vec![2.0], vec![2.0, 0.0], vec![-1.0, 2.0], vec![f32::NAN, 2.0], vec![2.0; 3]] {
            let mut m = med(&[480, 1200], 1.0);
            m.slots[0].pieces = pieces.clone();
            assert_eq!([480, 1200].map(|slot| pieces_at(&m, &[], d, slot)), [1.0, 1.0], "{pieces:?}");
        }
    }

    #[test]
    fn verschieben_ist_keine_andere_dosis() {
        let both = |a: (u16, f32), b: (u16, f32)| vec![a, b];
        let plan = both((480, 1.0), (1200, 2.0));
        let same = |new: &[(u16, f32)]| same_pieces(&plan, new, 240);
        assert!(same(&both((480, 1.0), (1260, 2.0))));
        // die Nachtdosis bleibt die letzte des Tages
        assert!(same(&both((30, 2.0), (480, 1.0))));
        assert!(!same(&both((480, 2.0), (1200, 1.0))));
        assert!(!same(&both((480, 1.0), (1200, 1.0))));
        // bei anderer Anzahl zählen nur gemeinsame Zeiten
        assert!(same(&[(1200, 2.0)]));
        assert!(!same(&[(1200, 1.0)]));
        assert!(!same(&[(720, 3.0)]));
        assert!(same(&[(480, 1.0), (840, 3.0), (1200, 2.0)]));
        // überall gleich viele: die Zeiten sind egal, wie bisher
        assert!(same_pieces(&[(480, 1.0), (1200, 1.0)], &[(720, 1.0)], 240));
        assert!(!same_pieces(&[(480, 1.0), (1200, 1.0)], &[(720, 2.0)], 240));
        assert!(!same_pieces(&[(480, 1.0), (1200, 1.0)], &plan, 240));
    }

    #[test]
    fn neue_zahlen_auf_alte_zeiten() {
        let plan = [(480, 1.0), (1260, 2.0)];
        assert_eq!(pieces_for(&[480, 1260], &plan, 240), [1.0, 2.0]);
        assert_eq!(pieces_for(&[480, 1200], &plan, 240), [1.0, 2.0]);
        assert_eq!(pieces_for(&[1200, 480], &plan, 240), [2.0, 1.0]);
        assert_eq!(pieces_for(&[30, 480], &plan, 240), [2.0, 1.0]);
        // andere Anzahl: unbekannte Zeiten nehmen die größte Zahl
        assert_eq!(pieces_for(&[720], &plan, 240), [2.0]);
        assert_eq!(pieces_for(&[480, 720, 1200], &plan, 240), [1.0, 2.0, 2.0]);
    }

    #[test]
    fn verschobene_einnahmezeit_nach_der_einnahme() {
        let mut m = med(&[480, 1200], 1.0);
        take(&mut m, 6, 8);
        m.slots.push(SlotsFrom { from: day("2026-12-06"), slots_min: vec![1200, 540], pieces: vec![] });
        m.intakes[0].slot_min = 540;
        let d = day("2026-12-06");
        assert_eq!(open_slots(&m, d, 240), vec![1200]);
        assert!(!done_on(&m, &[OnFrom { from: d, on: true }], d));
        m.intakes.push(Intake { day: d, slot_min: 1200, amount: 1.0, taken_at: at(6, 20), span: None });
        assert!(open_slots(&m, d, 240).is_empty());
        assert!(done_on(&m, &[OnFrom { from: d, on: true }], d));
    }

    #[test]
    fn am_tag_der_aenderung_zaehlt_nur_was_umgezogen_ist() {
        let d = day("2026-12-28");
        // gestern galten 08:00 und 20:00, heute wurde 08:00 genommen und danach auf `new` geändert
        let open = |new: &[u16]| {
            let mut m = med(&[480, 1200], 1.0);
            m.intakes.push(Intake { day: d, slot_min: 480, ..taken_at(at(28, 8), 1.0) });
            m.slots.push(SlotsFrom { from: d, slots_min: new.to_vec(), pieces: vec![] });
            open_slots(&m, d, 240)
        };
        assert_eq!(open(&[1200]), [1200]);
        assert_eq!(open(&[420, 480, 1200]), [420, 1200]);
        // erst 14:00 dazu, dann 08:00 gestrichen, und umgekehrt mit 22:00
        assert_eq!(open(&[840, 1200]), [840, 1200]);
        assert_eq!(open(&[1200, 1320]), [1200, 1320]);
    }

    #[test]
    fn einnahmen_ziehen_nach_ihrer_echten_uhrzeit_um() {
        let hung = |old: &[u16], new: &[u16], taken: &[(u16, u16)]| follow_slots(old, new, taken, 240);
        // nach dem Aufwachen um 07:30 genommen und umgekehrt
        assert_eq!(hung(&[WAKE_SLOT], &[480, 1200], &[(WAKE_SLOT, 450)]), [(WAKE_SLOT, 480)]);
        assert_eq!(hung(&[480], &[WAKE_SLOT, 1200], &[(480, 485)]), [(480, WAKE_SLOT)]);
        // lange geschlafen: die Dosis vom Morgen ist trotzdem genommen
        assert_eq!(hung(&[WAKE_SLOT], &[480, 1200], &[(WAKE_SLOT, 690)]), [(WAKE_SLOT, 480)]);
        assert_eq!(hung(&[1200], &[WAKE_SLOT, 840], &[(1200, 1205)]), []);
        // 08:00 erst um 13:00 genommen, dann stünde 14:00 eine Stunde danach wieder an
        assert_eq!(hung(&[480], &[840, 1260], &[(480, 780)]), [(480, 840)]);
        assert_eq!(hung(&[480], &[840, 1260], &[(480, 480)]), []);
        // die echte Uhrzeit geht vor
        assert_eq!(hung(&[480], &[540, 840, 1260], &[(480, 780)]), [(480, 840)]);
        // jede neue Zeit nur einmal, verschobene Paare zuerst
        assert_eq!(hung(&[480, 540], &[600, 1200, 1260], &[(480, 480), (540, 540)]), [(480, 600)]);
        assert_eq!(hung(&[480, 1200], &[480, 1260], &[(1200, 1200)]), [(1200, 1260)]);
        // vorher schon gestrichen, jetzt kommt 09:00 dazu
        assert_eq!(hung(&[1200], &[540, 1200], &[(480, 480), (1200, 1200)]), [(480, 540)]);
        assert_eq!(hung(&[480, 1200], &[1200], &[(480, 480)]), []);
        assert_eq!(hung(&[1410], &[720, 30], &[(1410, 10)]), [(1410, 30)]);
        assert_eq!(hung(&[480, 1200], &[540, 1260], &[(480, 480)]), [(480, 540)]);
        assert_eq!(hung(&[480, 1200], &[540, 1260], &[(1200, 1200)]), [(1200, 1260)]);
        assert_eq!(hung(&[480, 1200], &[480, 840, 1200], &[(480, 480)]), []);
        // 05:00 ist der Anfang des App-Tags, 02:30 sein Ende
        assert_eq!(hung(&[300], &[150, 840], &[(300, 300)]), []);
        // nach dem Aufwachen zählt die früheste Zeit am Vormittag, erst mittags genommen die nähere
        assert_eq!(hung(&[WAKE_SLOT], &[480, 660], &[(WAKE_SLOT, 630)]), [(WAKE_SLOT, 480)]);
        assert_eq!(hung(&[WAKE_SLOT], &[480, 840], &[(WAKE_SLOT, 780)]), [(WAKE_SLOT, 840)]);
    }

    #[test]
    fn heute_abgesetzt_oder_abgeschaltet_zaehlt_noch() {
        let d = day("2026-12-06");
        let mut m = med(&[480], 1.0);
        take(&mut m, 6, 8);
        let on = [OnFrom { from: day("2026-12-01"), on: true }];
        let off_today = [on[0], OnFrom { from: d, on: false }];
        // an und aus am selben Tag: die Zeile für heute sagt nur noch aus
        let on_off_today = [OnFrom { from: d, on: false }];
        assert!(done_on(&m, &off_today, d));
        assert!(done_on(&m, &on_off_today, d));
        assert!(!done_on(&med(&[480], 1.0), &on_off_today, d));
        m.deleted_day = Some(d);
        assert!(done_on(&m, &on, d));
        m.deleted_day = Some(day("2026-12-05"));
        assert!(!done_on(&m, &on, d));
    }

    #[test]
    fn einnahme_nach_mitternacht_gehoert_ans_ende_des_app_tags() {
        let d = day("2026-12-06");
        let mut m = med(&[30, 480], 1.0);
        assert_eq!(open_slots(&m, d, 240), vec![480, 30]);
        m.intakes.push(Intake { day: d, slot_min: 480, amount: 1.0, taken_at: at(6, 8), span: None });
        assert_eq!(open_slots(&m, d, 240), vec![30]);
        // seit gestern 09:00: die Einnahme um 08:00 deckt 09:00, nicht die Nachtdosis
        m.slots.push(SlotsFrom { from: day("2026-12-05"), slots_min: vec![30, 540], pieces: vec![] });
        assert_eq!(open_slots(&m, d, 240), vec![30]);
        assert_eq!(open_slots(&m, d, 0), vec![540]);
    }

    #[test]
    fn umstellen_deckt_nur_was_schon_vorbei_ist() {
        let eight = 8 * 60;
        let ten = 10 * 60;
        let two = 14 * 60;
        let nine_pm = 21 * 60;
        let cover = |taken: &[Option<u16>], slots: &[u16], at| cover_slots(taken, slots, at, 240);
        // um 10:00 genommen, umgestellt um 10:05: 21:00 bleibt offen
        assert_eq!(cover(&[None], &[nine_pm], ten + 5), [None]);
        assert_eq!(cover(&[None], &[eight, nine_pm], ten + 5), [Some(eight)]);
        // zwei Einnahmen, nur eine Zeit vorbei
        assert_eq!(cover(&[None, None], &[nine_pm, eight], ten + 5), [Some(eight), None]);
        assert_eq!(cover(&[None, None], &[eight, two, nine_pm], 15 * 60), [Some(eight), Some(two)]);
        // genau zur Einnahmezeit umgestellt: nicht noch einmal anbieten
        assert_eq!(cover(&[None], &[nine_pm], nine_pm), [Some(nine_pm)]);
        assert_eq!(cover(&[None], &[nine_pm], nine_pm - 1), [None]);
        assert_eq!(cover(&[None], &[WAKE_SLOT, nine_pm], ten), [Some(WAKE_SLOT)]);
        assert_eq!(cover(&[], &[eight], ten), []);
    }

    #[test]
    fn umstellen_nach_mitternacht_rechnet_im_app_tag() {
        // 00:30 gehört ans Ende des Tages, um 22:00 ist es noch nicht vorbei
        assert_eq!(cover_slots(&[None], &[30], 22 * 60, 240), [None]);
        assert_eq!(cover_slots(&[None], &[30], 60, 240), [Some(30)]);
        assert_eq!(cover_slots(&[None], &[480], 60, 240), [Some(480)]);
    }

    #[test]
    fn umstellen_laesst_feste_einnahmen_bei_ihrer_zeit() {
        let (eight, two, eight_pm) = (480, 840, 1200);
        // 08:00 ausgelassen, 14:00 genommen
        assert_eq!(cover_slots(&[Some(two)], &[eight, two], 15 * 60, 240), [Some(two)]);
        // die Abenddosis um 18:00 vorgezogen, danach hin und zurück gestellt
        assert_eq!(cover_slots(&[Some(eight_pm)], &[eight, eight_pm], 18 * 60, 240), [Some(eight_pm)]);
        assert_eq!(cover_slots(&[Some(eight_pm)], &[eight, 21 * 60], 18 * 60, 240), [Some(eight)]);
        // die feste kommt später, ihre Zeit nimmt ihr keine andere weg
        assert_eq!(cover_slots(&[None, Some(eight)], &[eight, two], 15 * 60, 240), [Some(two), Some(eight)]);
        assert_eq!(cover_slots(&[Some(eight), Some(eight)], &[eight, two], 9 * 60, 240), [Some(eight), None]);
    }

    #[test]
    fn nach_dem_umstellen_sind_genau_die_uebrigen_zeiten_offen() {
        let d = day("2026-12-06");
        let slots = [480, 840, 1200];
        let mut m = med(&slots, 1.0);
        for slot in cover_slots(&[None, None], &slots, 15 * 60, 240).into_iter().flatten() {
            m.intakes.push(Intake { day: d, slot_min: slot, amount: 1.0, taken_at: at(6, 10), span: None });
        }
        assert_eq!(open_slots(&m, d, 240), [1200]);
    }

    #[test]
    fn bereich_ohne_eintrag_ist_aus() {
        let d = day("2026-12-06");
        assert!(!area_on(&[], d));
        let switches = [OnFrom { from: day("2026-12-01"), on: true }, OnFrom { from: d, on: false }];
        assert!(area_on(&switches, day("2026-12-05")));
        assert!(!area_on(&switches, d));
    }

    /// Zeiten in den Fixtures tragen ihren Abstand zu UTC, sonst wäre 02:30 im Oktober zweideutig.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        meds: Vec<CaseMed>,
        med: String,
        now: String,
        add: Option<(String, f32)>,
        expect: Expect,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseMed {
        id: String,
        restart_of: Option<String>,
        deleted_day: Option<String>,
        max_in_24h: Option<f32>,
        #[serde(default)]
        slots: Vec<u16>,
        intakes: Vec<(String, f32)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Expect {
        as_needed: Option<ExpectNeeded>,
        over: Option<bool>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ExpectNeeded {
        last: Option<String>,
        pieces: Option<f32>,
        reached: Option<bool>,
    }

    fn utc(s: &str) -> DateTime<Utc> {
        DateTime::parse_from_str(s, "%Y-%m-%dT%H:%M%:z").unwrap_or_else(|_| panic!("keine Zeit: {s}")).to_utc()
    }

    fn taken_at(at: DateTime<Utc>, amount: f32) -> Intake {
        Intake { day: at.date_naive(), slot_min: 0, amount, taken_at: at, span: None }
    }

    impl CaseMed {
        fn facts(&self) -> MedFacts {
            MedFacts {
                id: self.id.clone(),
                restart_of: self.restart_of.clone(),
                deleted_day: self.deleted_day.as_deref().map(day),
                max_in_24h: self.max_in_24h,
                intakes: self.intakes.iter().map(|(at, amount)| taken_at(utc(at), *amount)).collect(),
                ..med(&self.slots, 1.0)
            }
        }
    }

    #[test]
    fn bei_bedarf_alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/as_needed");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 32);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let meds: Vec<MedFacts> = case.meds.iter().map(CaseMed::facts).collect();
            let fall = format!("{name} ({})", case.fall);
            let want = case.expect.as_needed.map(|w| AsNeeded {
                last: w.last.as_deref().map(utc),
                last_day: None,
                pieces: w.pieces,
                reached: w.reached,
            });
            let have = as_needed(&meds, &case.med, utc(&case.now));
            if have != want {
                fails.push(format!("{fall}: {have:?}, erwartet {want:?}"));
            }
            if let Some((at, amount)) = &case.add {
                let over = as_needed_over(&meds, &case.med, utc(at), *amount);
                if over != case.expect.over {
                    fails.push(format!("{fall}: darüber {over:?}, erwartet {:?}", case.expect.over));
                }
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    fn by_need(max_in_24h: f32) -> MedFacts {
        MedFacts { max_in_24h: Some(max_in_24h), ..med(&[], 1.0) }
    }

    #[test]
    fn zurueckgenommene_einnahme_zaehlt_nicht() {
        let mut m = by_need(2.0);
        m.intakes = vec![taken_at(at(6, 8), 1.0), taken_at(at(6, 10), 1.0)];
        let card = |m: &MedFacts| as_needed(std::slice::from_ref(m), "m", at(6, 12)).unwrap();
        assert_eq!(card(&m), AsNeeded { last: Some(at(6, 10)), last_day: None, pieces: Some(2.0), reached: Some(true) });
        m.intakes.pop();
        assert_eq!(card(&m), AsNeeded { last: Some(at(6, 8)), last_day: None, pieces: Some(1.0), reached: Some(false) });
        assert_eq!(as_needed_over(&[m], "m", at(6, 12), 1.0), Some(false));
    }

    #[test]
    fn einnahmezeit_und_app_tag_sind_egal() {
        let mut m = by_need(3.0);
        m.intakes = vec![
            Intake { slot_min: 23 * 60, ..taken_at(at(6, 8), 1.0) },
            Intake { day: day("2026-12-01"), slot_min: 1, ..taken_at(at(6, 10), 1.0) },
        ];
        let card = as_needed(&[m], "m", at(6, 12)).unwrap();
        assert_eq!(card, AsNeeded { last: Some(at(6, 10)), last_day: None, pieces: Some(2.0), reached: Some(false) });
    }

    #[test]
    fn unlesbare_stueckzahl_ist_keine_angabe() {
        for amount in [f32::NAN, -1.0, 0.0] {
            let mut m = by_need(3.0);
            assert_eq!(as_needed_over(std::slice::from_ref(&m), "m", at(6, 12), amount), None, "{amount}");
            m.intakes = vec![taken_at(at(6, 8), 2.0), taken_at(at(6, 10), amount)];
            let card = as_needed(&[m], "m", at(6, 12)).unwrap();
            assert_eq!(card, AsNeeded { last: Some(at(6, 10)), last_day: None, pieces: None, reached: None }, "{amount}");
        }
    }

    #[test]
    fn nichts_in_24_stunden_ist_null_ohne_minus() {
        let pieces = as_needed(&[by_need(3.0)], "m", at(6, 12)).unwrap().pieces.unwrap();
        assert_eq!(format!("{pieces:?}"), "0.0");
    }

    #[test]
    fn rundung_kippt_die_grenze_nicht() {
        for (step, times) in [(0.1, 7), (0.1, 9), (0.3, 3), (0.7, 3)] {
            let mut m = by_need((step * times as f64) as f32);
            m.intakes = vec![taken_at(at(6, 8), step as f32); times - 1];
            assert_eq!(as_needed_over(std::slice::from_ref(&m), "m", at(6, 9), step as f32), Some(false), "{step}");
            m.intakes.push(taken_at(at(6, 9), step as f32));
            assert_eq!(as_needed(&[m], "m", at(6, 9)).unwrap().reached, Some(true), "{step}");
        }
    }

    #[test]
    fn darueber_wie_jedes_fenster_einzeln_gezaehlt() {
        let half_hours = |n: u32| at(1, 0) + TimeDelta::minutes(30 * i64::from(n));
        let mut seed = 7u32;
        let mut pick = |below: u32| {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (seed >> 16) % below
        };
        let mut hits = [0; 2];
        for _ in 0..500 {
            let mut taken: Vec<(u32, u32)> = (0..pick(9)).map(|_| (pick(200), 1 + pick(4))).collect();
            let (new, halves, max) = (pick(200), 1 + pick(4), 1 + pick(12));
            let mut m = by_need(max as f32 / 2.0);
            m.intakes = taken.iter().map(|(n, h)| taken_at(half_hours(*n), *h as f32 / 2.0)).collect();
            taken.push((new, halves));
            let window = |end: u32| taken.iter().filter(|(n, _)| *n <= end && end < n + 48).map(|(_, h)| h).sum::<u32>();
            let want = (new..new + 48).any(|end| window(end) > max);
            hits[usize::from(want)] += 1;
            assert_eq!(as_needed_over(&[m], "m", half_hours(new), halves as f32 / 2.0), Some(want), "{taken:?} {max}");
        }
        assert!(hits.iter().all(|n| *n > 100), "{hits:?}");
    }

    /// Nachgetragen für den App-Tag `d`, der um 04:00 beginnt; geplant war 20:00.
    fn late(d: u32, amount: f32) -> Intake {
        Intake { day: at(d, 0).date_naive(), slot_min: 1200, amount, taken_at: at(d, 20), span: Some((at(d, 4), at(d + 1, 4))) }
    }

    #[test]
    fn nachgetragene_zaehlt_solange_ihr_tag_die_24_stunden_beruehrt() {
        let mut m = by_need(2.0);
        m.intakes = vec![late(5, 2.0)];
        let sum = |now| as_needed(std::slice::from_ref(&m), "m", now).unwrap().pieces;
        assert_eq!(sum(at(5, 3)), Some(0.0));
        assert_eq!(sum(at(5, 4)), Some(2.0));
        // die geplante Zeit wäre am 6. um 20:00 schon raus
        assert_eq!(sum(at(6, 21)), Some(2.0));
        assert_eq!(sum(at(7, 4) - TimeDelta::minutes(1)), Some(2.0));
        assert_eq!(sum(at(7, 4)), Some(0.0));

        let over = |now, amount| as_needed_over(std::slice::from_ref(&m), "m", now, amount);
        assert_eq!(over(at(7, 3), 0.5), Some(true));
        assert_eq!(over(at(7, 4), 0.5), Some(false));
        // für vorgestern eingetragen: ihr Fenster reicht in den Tag hinein, geplant wäre sie erst danach
        assert_eq!(over(at(4, 5), 0.5), Some(true));
        assert_eq!(over(at(4, 4), 0.5), Some(false));
    }

    #[test]
    fn nachgetragene_ohne_uhrzeit_nennt_nur_den_tag() {
        let mut m = by_need(9.0);
        m.intakes = vec![taken_at(at(5, 21), 1.0), late(5, 1.0)];
        let last = |m: &MedFacts, now| as_needed(std::slice::from_ref(m), "m", now).map(|a| (a.last, a.last_day)).unwrap();
        assert_eq!(last(&m, at(6, 8)), (None, Some(day("2026-12-05"))));
        m.intakes.push(taken_at(at(6, 7), 1.0));
        assert_eq!(last(&m, at(6, 8)), (Some(at(6, 7)), None));
        m.intakes.remove(1);
        assert_eq!(last(&m, at(6, 6)), (Some(at(5, 21)), None));
    }

    #[test]
    fn mit_spannen_nie_weniger_als_mit_irgendeiner_uhrzeit() {
        let mut seed = 11u32;
        let mut pick = |below: u32| {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (seed >> 16) % below
        };
        for _ in 0..2000 {
            let mut unsure = by_need(1.0 + pick(5) as f32);
            let mut real = unsure.clone();
            for d in 2..6 {
                let from = at(d, 4);
                let hour = from + TimeDelta::minutes(i64::from(pick(24 * 60)));
                let amount = 0.5 + pick(4) as f32 / 2.0;
                let untimed = pick(2) == 0;
                real.intakes.push(taken_at(hour, amount));
                unsure.intakes.push(if untimed { late(d, amount) } else { taken_at(hour, amount) });
            }
            let now = at(2, 0) + TimeDelta::minutes(i64::from(pick(6 * 24 * 60)));
            let sum = |m: &MedFacts| as_needed(std::slice::from_ref(m), "m", now).unwrap().pieces.unwrap();
            assert!(sum(&unsure) >= sum(&real), "{now}");
            let over = |m: &MedFacts| as_needed_over(std::slice::from_ref(m), "m", now, 1.0).unwrap();
            assert!(over(&unsure) || !over(&real), "{now} {unsure:?}");
        }
    }

    #[test]
    fn nachgetragene_und_bestand() {
        // Abenddosis 20:00 mit 2, gezählt am selben Tag um 18:00 oder erst am nächsten Morgen
        let mut m = med(&[1200], 2.0);
        m.intakes = vec![late(5, 2.0)];
        let left = |m: &MedFacts| stock(m, at(6, 8), day("2026-12-06")).unwrap().left;
        m.counts = vec![Count { amount: 20.0, counted_at: at(5, 18) }];
        assert_eq!(left(&m), 18.0);
        m.counts = vec![Count { amount: 20.0, counted_at: at(6, 7) }];
        assert_eq!(left(&m), 20.0);
    }

    #[test]
    fn restmenge_ohne_einnahmezeiten() {
        let mut m = med(&[], 1.0);
        assert_eq!(pieces_left(&m, at(6, 12)), None);
        m.counts.push(Count { amount: 10.0, counted_at: at(5, 18) });
        m.intakes = vec![taken_at(at(5, 8), 1.0), taken_at(at(6, 8), 2.5), taken_at(at(6, 20), 1.0)];
        assert_eq!(pieces_left(&m, at(6, 12)), Some(7.5));
        assert_eq!(stock(&m, at(6, 12), day("2026-12-06")), None);
        m.intakes.push(taken_at(at(6, 9), 0.0));
        assert_eq!(pieces_left(&m, at(6, 12)), None);
    }

    #[test]
    fn leere_einnahmezeiten_nie_faellig_und_nie_erledigt() {
        let d = day("2026-12-06");
        let on = [OnFrom { from: day("2026-12-01"), on: true }];
        for slots in [vec![], vec![SlotsFrom { from: day("2026-12-01"), slots_min: vec![], pieces: vec![] }]] {
            let mut m = MedFacts { slots, ..med(&[], 1.0) };
            m.intakes.push(taken_at(at(6, 8), 1.0));
            assert!(!due_on(&m, &on, d));
            assert!(!done_on(&m, &on, d));
            assert!(open_slots(&m, d, 240).is_empty());
        }
    }
}
