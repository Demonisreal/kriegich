use chrono::{DateTime, Days, NaiveDate, NaiveTime, Utc};
use chrono_tz::Tz;

use crate::meds::{
    Intake, MedFacts, OnFrom, Plan, WAKE_SLOT, area_on, known_at, last_count, open_slots, own_plan, pieces_at,
    pieces_left, single, slots_on,
};
use crate::stats::DoseChangeFact;
use crate::weather::Feel;
use crate::{clock, local_day, to_utc};

const ROUNDING: f32 = 1e-3;
const MEDS_DAYS: i64 = 10;
const ORDERED_DAYS: i64 = 4;
const PACK_MIN: u16 = 17 * 60;
const LEAVE_MIN: u16 = 12 * 60;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Supply {
    Enough,
    /// `left_at_start` unter null: es reicht nicht bis zur Abreise. `open` wie bei `Recount`, nicht eingerechnet.
    /// `dose_changed`: Haken tragen eine andere Stückzahl, als an ihrem Tag galt, die Zahlen können falsch sein.
    Missing { left_at_start: f32, before: u32, trip: u32, open: u32, dose_changed: bool },
    /// Reicht nur laut Haken. `open` sind Einnahmen ohne Haken seit der Zählung, bei null änderte sich die Dosis.
    Recount { open: u32 },
    NotCounted,
    NoTimes,
    AsNeeded,
    AreaOff,
}

/// `pieces` ist bis zur Abfahrt Mikas Zahl, falls es eine gibt, sonst `need`; ohne Rechnung ist `times` null.
#[derive(Debug, Clone, PartialEq)]
pub struct MedPack {
    pub med_id: String,
    pub pieces: Option<u32>,
    pub need: Option<u32>,
    pub per_intake: f32,
    /// der Tag mit den meisten Stück, wenn sie je Zeit verschieden sind, sonst leer
    pub plan: Plan,
    pub times: u8,
    pub supply: Supply,
    /// Seit der Zählung gilt eine andere Stärke, der gezählte Bestand sagt dann nichts.
    pub new_strength: bool,
}

#[derive(Debug, Clone, Copy)]
pub struct PackAsk<'a> {
    pub med: &'a MedFacts,
    pub switches: &'a [OnFrom],
    pub dose_changes: &'a [DoseChangeFact],
    /// Wann zuletzt eine Änderung von einer anderen Stärke als der heutigen eingetragen wurde.
    pub strength_since: Option<DateTime<Utc>>,
    pub as_needed: bool,
    pub own: Option<u32>,
    pub start: NaiveDate,
    pub end: NaiveDate,
    pub spare: u16,
    pub leave_min: Option<u16>,
    pub now: DateTime<Utc>,
    pub tz: Tz,
    pub today: NaiveDate,
    pub day_start_min: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ClothCount {
    pub underwear: u16,
    pub tops: u16,
    pub bottoms: u16,
    pub layers: u16,
    pub wash: bool,
}

/// Das Dringendste zuerst.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum MedHint {
    Short,
    Count,
    Times,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct JourneyRow {
    pub days: u32,
    pub pack: bool,
    pub meds: Option<MedHint>,
}

/// `ordered` heißt, die Aufgabe „Rezept holen“ ist noch offen.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MedStand {
    pub supply: Supply,
    pub ordered: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct JourneyAsk {
    pub now: DateTime<Utc>,
    pub tz: Tz,
    pub day_start: NaiveTime,
    pub start: NaiveDate,
    pub leave_min: Option<u16>,
    pub open: bool,
    pub meds: Vec<MedStand>,
}

struct Need {
    per_intake: f32,
    plan: Plan,
    times: u8,
    before: f32,
    trip: f32,
}

/// Leer, sobald an einem Tag bis zum Ende der Reserve keine Einnahmezeit steht oder die Stückzahl fehlt.
fn need(ask: &PackAsk) -> Option<Need> {
    let PackAsk { med, dose_changes, today, .. } = *ask;
    let first = ask.start.max(today);
    let trip_days = (ask.end - first).num_days() as usize + 1 + usize::from(ask.spare);
    let days_before = (first - today).num_days() as usize;

    // in f64, damit viele Zehntel sich nicht zu einer Tablette mehr aufaddieren
    let pieces = |day: NaiveDate, slots: &[u16]| -> Option<f64> {
        let each = slots.iter().map(|s| pieces_at(med, dose_changes, day, *s));
        each.map(|n| (n > 0.0).then_some(f64::from(n))).sum()
    };
    let per_day = |day| match slots_on(med, day) {
        _ if day < med.start => Some(0.0),
        [] => None,
        slots => pieces(day, slots),
    };
    let daily: Vec<f64> = today.iter_days().take(days_before + trip_days).map(per_day).collect::<Option<_>>()?;
    // ändert sich die Zahl unterwegs, gilt die höchste, damit nie zu wenig eingepackt wird
    let most = daily.iter().copied().fold(0.0, f64::max);
    let fullest = today + Days::new(daily.iter().position(|n| *n > 0.0 && *n == most)? as u64);

    let open_today = open_slots(med, today, ask.day_start_min);
    let left_today = pieces(today, &open_today)?;
    let (before, trip) = if days_before == 0 {
        (0.0, left_today + (trip_days - 1) as f64 * most)
    } else {
        // wer nachts vor der Tagesgrenze losfährt, nimmt die Nachtdosis des Tages davor unterwegs
        let eve = first - Days::new(1);
        let last_slots = if eve == today { &open_today[..] } else { slots_on(med, eve) };
        let on_the_way = ask.leave_min.unwrap_or(LEAVE_MIN)..ask.day_start_min;
        let night: Vec<u16> =
            last_slots.iter().copied().filter(|s| eve >= med.start && on_the_way.contains(s)).collect();
        let night = pieces(eve, &night)?;
        (left_today + daily[1..days_before].iter().sum::<f64>() - night, trip_days as f64 * most + night)
    };
    let mut plan = own_plan(med, fullest);
    plan.sort_unstable_by_key(|(s, _)| (*s != WAKE_SLOT, *s < ask.day_start_min, *s));
    let each = single(&plan);
    Some(Need {
        per_intake: each.unwrap_or(med.per_intake),
        plan: if each.is_some() { vec![] } else { plan },
        times: slots_on(med, fullest).len().try_into().ok()?,
        before: before as f32,
        trip: trip as f32,
    })
}

fn whole(pieces: f32) -> u32 {
    // gegen Rundungsfehler, sonst wird aus 3 Stück 4
    (pieces - ROUNDING).ceil() as u32
}

fn supply(left_at_start: f32, pieces: u32) -> Supply {
    let trip = whole(pieces as f32 - left_at_start.max(0.0));
    if trip == 0 {
        return Supply::Enough;
    }
    Supply::Missing { left_at_start, before: whole(-left_at_start), trip, open: 0, dose_changed: false }
}

/// Zeiten vor heute, die nach der letzten Zählung lagen und keinen Haken haben, auch bei ausgeschaltetem Bereich.
fn unticked(ask: &PackAsk, counted_at: DateTime<Utc>) -> Vec<u16> {
    let day_start = clock(ask.day_start_min);
    let after_count = |day: NaiveDate, slot_min: u16| {
        // ohne Uhrzeit ist offen, ob vor oder nach der Zählung genommen wurde
        slot_min == WAKE_SLOT || {
            let on = if slot_min < ask.day_start_min { day + Days::new(1) } else { day };
            to_utc(ask.tz, on.and_time(clock(slot_min))) >= counted_at
        }
    };
    let first = local_day(counted_at, ask.tz, day_start).max(ask.med.start);
    let days = first.iter_days().take_while(|day| *day < ask.today);
    days.flat_map(|day| {
        open_slots(ask.med, day, ask.day_start_min).into_iter().filter(move |s| after_count(day, *s))
    })
    .collect()
}

/// Womit ein Haken von diesem Tag nicht zur Dosis passt, die damals galt; über null fehlen Stück.
fn off_dose(ask: &PackAsk, t: &Intake) -> f32 {
    known_at(ask.med, ask.dose_changes, t.day, t.slot_min).map_or(0.0, |n| n - t.amount)
}

/// Was seit der Zählung höchstens über die Haken hinaus genommen wurde: offene Einnahmen und zu kleine Stückzahlen.
fn unseen(ask: &PackAsk, counted_at: DateTime<Utc>, open: &[u16]) -> f32 {
    let PackAsk { med, dose_changes, today, .. } = *ask;
    let counted_day = local_day(counted_at, ask.tz, clock(ask.day_start_min));
    let since = || counted_day.iter_days().take_while(|day| *day <= today);
    let most = |slot_min| since().filter_map(|day| known_at(med, dose_changes, day, slot_min)).fold(0.0, f32::max);
    let mut open = open.to_vec();
    open.sort_unstable();
    let missed: f64 = open.chunk_by(|a, b| a == b).map(|same| same.len() as f64 * f64::from(most(same[0]))).sum();
    // gilt die neue Dosis erst ab heute, kann der Haken von heute noch die alte gewesen sein
    let changed_today = ask.dose_changes.iter().any(|c| c.med_id == med.id && c.day == today);
    // eine rückwirkend erhöhte Dosis lässt die alten Haken zu klein
    let ticked = med.intakes.iter().filter(|t| t.taken_at > counted_at && (t.day < today || !changed_today));
    missed as f32 + ticked.map(|t| off_dose(ask, t).max(0.0)).sum::<f32>()
}

/// Ohne Uhrzeit weiß die App nicht, wann es losgeht, dann gilt Mika bis zum Ende des Reisetags als da.
fn gone(start: NaiveDate, leave_min: Option<u16>, now: DateTime<Utc>, tz: Tz, today: NaiveDate) -> bool {
    leave_min.map_or(today > start, |min| now >= to_utc(tz, start.and_time(clock(min))))
}

/// Leer, wenn das Mittel abgesetzt oder die Reise vorbei ist. Gerechnet wird täglich, die Zahl ist eher zu hoch.
pub fn med_pack(ask: &PackAsk) -> Option<MedPack> {
    let PackAsk { med, today, .. } = *ask;
    if med.deleted_day.is_some_and(|del| del <= today) || ask.end < ask.start.max(today) {
        return None;
    }
    // unterwegs ist ein Teil davon schon genommen, die Zahl von zu Hause passt dann nicht mehr
    let own = ask.own.filter(|_| !gone(ask.start, ask.leave_min, ask.now, ask.tz, today));
    // was heute abgehakt ist, muss auch vom Bestand abgehen, selbst wenn `now` ein paar Sekunden alt ist
    let now = med.intakes.iter().filter(|t| t.day == today).map(|t| t.taken_at).fold(ask.now, DateTime::max);
    let count = last_count(med, now);
    // nicht nach dem Tag der Änderung, die lässt sich rückwirkend eintragen
    let new_strength = ask.strength_since.zip(count).is_some_and(|(since, count)| since > count.counted_at);
    let pack = |pieces, need: Option<Need>, supply| {
        let supply = match supply {
            Supply::Enough if new_strength => Supply::Recount { open: 0 },
            Supply::Missing { left_at_start, before, trip, open, dose_changed } => {
                Supply::Missing { left_at_start, before, trip, open, dose_changed: dose_changed || new_strength }
            }
            supply => supply,
        };
        let count = need.as_ref().map(|n| whole(n.trip));
        let Need { per_intake, plan, times, .. } =
            need.unwrap_or(Need { per_intake: med.per_intake, plan: vec![], times: 0, before: 0.0, trip: 0.0 });
        Some(MedPack { med_id: med.id.clone(), pieces, need: count, per_intake, plan, times, supply, new_strength })
    };
    if !area_on(ask.switches, today) {
        return pack(own, None, Supply::AreaOff);
    }
    let left = pieces_left(med, now);
    if ask.as_needed {
        let compared = own.zip(left).map(|(own, left)| supply(left.max(0.0), own));
        return pack(own, None, compared.unwrap_or(Supply::AsNeeded));
    }
    let Some(plenty) = need(ask) else { return pack(own, None, Supply::NoTimes) };

    let (need, before) = (whole(plenty.trip), plenty.before);
    let own = own.map(|own| {
        if today < ask.start {
            return own;
        }
        let taken: f32 = med.intakes.iter().filter(|t| t.day == today).map(|t| t.amount).sum();
        ((own as f32 - taken + ROUNDING).floor() as u32).max(need)
    });
    let pieces = own.unwrap_or(need);
    let (Some(left), Some(count)) = (left, count) else {
        return pack(Some(pieces), Some(plenty), Supply::NotCounted);
    };
    let enough = |left: f32| supply(left.max(0.0) - before, pieces.max(need));
    let missed = unticked(ask, count.counted_at);
    let open = missed.len() as u32;
    let supply = match enough(left) {
        Supply::Missing { left_at_start, before, trip, .. } => {
            let mut ticked = med.intakes.iter().filter(|t| t.taken_at > count.counted_at && t.day < today);
            let dose_changed = ticked.any(|t| off_dose(ask, t) != 0.0);
            Supply::Missing { left_at_start, before, trip, open, dose_changed }
        }
        _ if new_strength || enough(left - unseen(ask, count.counted_at, &missed)) != Supply::Enough => {
            Supply::Recount { open }
        }
        supply => supply,
    };
    pack(Some(pieces), Some(plenty), supply)
}

pub fn cloth_count(start: NaiveDate, end: NaiveDate, feel: Option<Feel>) -> ClothCount {
    let days = (end - start).num_days().max(0) + 1;
    let most = |count: i64, limit: i64| count.min(limit) as u16;
    ClothCount {
        underwear: most(days + 1, 8),
        tops: most(days, 7),
        bottoms: most(1 + days / 3, 3),
        layers: if feel == Some(Feel::Warm) { 1 } else { most(1 + days / 4, 2) },
        wash: days >= 8,
    }
}

pub fn journey_row(ask: &JourneyAsk) -> Option<JourneyRow> {
    let today = local_day(ask.now, ask.tz, ask.day_start);
    let days = (ask.start - today).num_days();
    if days > MEDS_DAYS || gone(ask.start, ask.leave_min, ask.now, ask.tz, today) {
        return None;
    }
    let leave = to_utc(ask.tz, ask.start.and_time(clock(ask.leave_min.unwrap_or(LEAVE_MIN))));
    let eve = to_utc(ask.tz, (ask.start - Days::new(1)).and_time(clock(PACK_MIN)));
    let pack = ask.open && ask.now >= eve && ask.now < leave;
    let hints = ask.meds.iter().filter_map(|med| match med.supply {
        // die Aufgabe kann alt sein, ein paar Tage vorher hat meist noch eine Praxis offen
        Supply::Missing { .. } => (!med.ordered || days <= ORDERED_DAYS).then_some(MedHint::Short),
        Supply::NotCounted | Supply::Recount { .. } => Some(MedHint::Count),
        Supply::NoTimes => Some(MedHint::Times),
        Supply::Enough | Supply::AsNeeded | Supply::AreaOff => None,
    });
    let meds = hints.min();
    (pack || meds.is_some()).then_some(JourneyRow { days: days as u32, pack, meds })
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use chrono::{NaiveDateTime, TimeDelta};
    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::meds::{Count, SlotsFrom};

    const BERLIN: Tz = chrono_tz::Europe::Berlin;
    const FOUR: u16 = 4 * 60;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        MedPack(Box<PackArgs>),
        ClothCount(String, String, Option<String>),
        JourneyRow(RowArgs),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PackArgs {
        now: String,
        today: String,
        start: String,
        end: String,
        spare: u16,
        leave_min: Option<u16>,
        own: Option<u32>,
        #[serde(default)]
        as_needed: bool,
        #[serde(default = "always_on")]
        switches: Vec<(String, bool)>,
        #[serde(default)]
        dose_changes: Vec<(String, String, f32)>,
        #[serde(default)]
        strength_since: Option<String>,
        med: CaseMed,
    }

    /// Einnahme: App-Tag, Einnahmezeit, Stück, genommen um. Zählung: Stück, gezählt um.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseMed {
        id: String,
        start: String,
        deleted_day: Option<String>,
        restart_of: Option<String>,
        per_intake: f32,
        slots: Vec<(String, Vec<u16>)>,
        /// eigene Stückzahlen je Zeile aus `slots`, leer für eine einheitliche
        #[serde(default)]
        pieces: Vec<Vec<f32>>,
        #[serde(default)]
        intakes: Vec<(String, u16, f32, String)>,
        #[serde(default)]
        counts: Vec<(f32, String)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct RowArgs {
        now: String,
        start: String,
        leave_min: Option<u16>,
        open: bool,
        supplies: Vec<String>,
    }

    fn always_on() -> Vec<(String, bool)> {
        vec![("2026-01-01".into(), true)]
    }

    fn day(s: &str) -> NaiveDate {
        s.parse().unwrap_or_else(|_| panic!("kein Tag: {s}"))
    }

    fn at(s: &str) -> DateTime<Utc> {
        s.parse().unwrap_or_else(|_| panic!("keine Zeit: {s}"))
    }

    fn changed(med_id: &str, day: NaiveDate, from_pieces: f32) -> DoseChangeFact {
        DoseChangeFact {
            id: day.to_string(),
            med_id: med_id.into(),
            day,
            from_dose: "50 mg".into(),
            from_pieces,
            from_plan: vec![],
        }
    }

    impl CaseMed {
        fn facts(&self) -> MedFacts {
            MedFacts {
                id: self.id.clone(),
                start: day(&self.start),
                deleted_day: self.deleted_day.as_deref().map(day),
                slots: self
                    .slots
                    .iter()
                    .enumerate()
                    .map(|(i, (from, slots))| SlotsFrom {
                        from: day(from),
                        slots_min: slots.clone(),
                        pieces: self.pieces.get(i).cloned().unwrap_or_default(),
                    })
                    .collect(),
                intakes: self
                    .intakes
                    .iter()
                    .map(|(on, slot_min, amount, taken)| Intake {
                        day: day(on),
                        slot_min: *slot_min,
                        amount: *amount,
                        taken_at: at(taken),
                        span: None,
                    })
                    .collect(),
                counts: self
                    .counts
                    .iter()
                    .map(|(amount, counted)| Count { amount: *amount, counted_at: at(counted) })
                    .collect(),
                per_intake: self.per_intake,
                warn_days: 7,
                restart_of: self.restart_of.clone(),
                max_in_24h: None,
                as_needed: false,
            }
        }
    }

    fn supply(word: &str) -> Supply {
        match word {
            "enough" => Supply::Enough,
            "missing" => Supply::Missing { left_at_start: 4.0, before: 0, trip: 4, open: 0, dose_changed: false },
            "recount" => Supply::Recount { open: 2 },
            "not_counted" => Supply::NotCounted,
            "no_times" => Supply::NoTimes,
            "as_needed" => Supply::AsNeeded,
            "area_off" => Supply::AreaOff,
            other => panic!("unbekannt: {other}"),
        }
    }

    fn stand(word: &str) -> MedStand {
        let bare = word.strip_suffix("_ordered");
        MedStand { supply: supply(bare.unwrap_or(word)), ordered: bare.is_some() }
    }

    fn shown(pack: Option<MedPack>) -> Value {
        let Some(p) = pack else { return Value::Null };
        let supply = match p.supply {
            Supply::Enough => "enough".into(),
            Supply::Missing { left_at_start, before, trip, open, dose_changed } => {
                json!({ "missing": [left_at_start, before, trip, open, dose_changed] })
            }
            Supply::Recount { open } => json!({ "recount": open }),
            Supply::NotCounted => "not_counted".into(),
            Supply::NoTimes => "no_times".into(),
            Supply::AsNeeded => "as_needed".into(),
            Supply::AreaOff => "area_off".into(),
        };
        let mut pack = json!({ "pieces": p.pieces, "need": p.need, "times": p.times, "supply": supply });
        if p.new_strength {
            pack["new_strength"] = true.into();
        }
        if !p.plan.is_empty() {
            pack["plan"] = json!(p.plan);
        }
        pack
    }

    fn run(call: &Call) -> Value {
        match call {
            Call::MedPack(a) => {
                let mut med = a.med.facts();
                let mut switches: Vec<OnFrom> =
                    a.switches.iter().map(|(from, on)| OnFrom { from: day(from), on: *on }).collect();
                let mut dose_changes: Vec<DoseChangeFact> =
                    a.dose_changes.iter().map(|(med_id, from, pieces)| changed(med_id, day(from), *pieces)).collect();
                let pack = |med: &MedFacts, switches: &[OnFrom], dose_changes: &[DoseChangeFact]| {
                    med_pack(&PackAsk {
                        med,
                        switches,
                        dose_changes,
                        strength_since: a.strength_since.as_deref().map(at),
                        as_needed: a.as_needed,
                        own: a.own,
                        start: day(&a.start),
                        end: day(&a.end),
                        spare: a.spare,
                        leave_min: a.leave_min,
                        now: at(&a.now),
                        tz: BERLIN,
                        today: day(&a.today),
                        day_start_min: FOUR,
                    })
                };
                let got = pack(&med, &switches, &dose_changes);
                // die Datenbank verspricht keine Reihenfolge
                med.slots.reverse();
                med.intakes.reverse();
                med.counts.reverse();
                switches.reverse();
                dose_changes.reverse();
                assert_eq!(pack(&med, &switches, &dose_changes), got);
                if let Some(p) = &got {
                    assert_eq!((&p.med_id, p.per_intake), (&med.id, med.per_intake));
                }
                shown(got)
            }
            Call::ClothCount(start, end, feel) => {
                let feel = feel.as_deref().map(|word| match word {
                    "Cold" => Feel::Cold,
                    "Cool" => Feel::Cool,
                    "Mild" => Feel::Mild,
                    "Warm" => Feel::Warm,
                    other => panic!("unbekannt: {other}"),
                });
                let c = cloth_count(day(start), day(end), feel);
                json!([c.underwear, c.tops, c.bottoms, c.layers, c.wash])
            }
            Call::JourneyRow(a) => journey_row(&JourneyAsk {
                now: at(&a.now),
                tz: BERLIN,
                day_start: clock(FOUR),
                start: day(&a.start),
                leave_min: a.leave_min,
                open: a.open,
                meds: a.supplies.iter().map(|word| stand(word)).collect(),
            })
            .map(|r| json!({ "days": r.days, "pack": r.pack, "meds": r.meds.map(|hint| format!("{hint:?}")) }))
            .into(),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/journey");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 193);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(&call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "{} falsch\n{}", fails.len(), fails.join("\n"));
    }

    fn dice(mut seed: u32) -> impl FnMut(u32) -> u32 {
        move |below| {
            seed = seed.wrapping_mul(1_103_515_245).wrapping_add(12_345);
            (seed >> 16) % below
        }
    }

    struct Drawn {
        med: MedFacts,
        today: NaiveDate,
        now: DateTime<Utc>,
        start: NaiveDate,
        end: NaiveDate,
        leave_min: Option<u16>,
        spare: u16,
        own: Option<u32>,
        halves: i64,
        counted: NaiveDateTime,
        /// Bestand jetzt in halben Tabletten nach den Haken, von Hand mitgezählt
        stock: i64,
        ticked: Vec<Tick>,
        dose_changes: Vec<DoseChangeFact>,
        /// Erster Tag der heutigen Dosis und die halben Tabletten davor
        raised: (NaiveDate, i64),
    }

    struct Tick {
        on: NaiveDate,
        slot_min: u16,
        halves: i64,
        after_count: bool,
    }

    /// Ortszeit einer Einnahme, vor vier Uhr am Kalendertag danach; für „nach dem Aufwachen“ gibt es keine.
    fn moment(on: NaiveDate, slot_min: u16) -> Option<NaiveDateTime> {
        let night = TimeDelta::days(i64::from(slot_min < FOUR));
        (slot_min != WAKE_SLOT).then(|| (on + night).and_time(clock(slot_min)))
    }

    fn draw(pick: &mut impl FnMut(u32) -> u32) -> Drawn {
        const TIMES: [u16; 6] = [WAKE_SLOT, 30, 480, 720, 1080, 1320];
        let today = day(["2026-12-22", "2026-12-31", "2027-03-26", "2028-03-03"][pick(4) as usize]);
        let now = to_utc(BERLIN, today.and_time(clock(13 * 60)));
        let start = today + TimeDelta::days(i64::from(pick(12)) - 3);
        let end = start.max(today) + TimeDelta::days(pick(10).into());

        let mut slots_min = |least: u32| -> Vec<u16> {
            let mut left = TIMES.to_vec();
            (0..least + pick(4 - least)).map(|_| left.remove(pick(left.len() as u32) as usize)).collect()
        };
        let mut slots = vec![SlotsFrom { from: today - TimeDelta::days(30), slots_min: slots_min(1), pieces: vec![] }];
        let changes = [slots_min(1), slots_min(1), slots_min(1), slots_min(0)];
        let from = [-1 - i64::from(pick(6)), 0, pick(9).into(), 9 + i64::from(pick(9))];
        for (slots_min, from) in changes.into_iter().zip(from) {
            if pick(3) == 0 {
                slots.push(SlotsFrom { from: today + TimeDelta::days(from), slots_min, pieces: vec![] });
            }
        }
        let halves = 1 + i64::from(pick(4));
        let per_intake = halves as f32 / 2.0;

        let counted_on = today - TimeDelta::days(1 + i64::from(pick(8)));
        let counted = counted_on.and_time(clock(FOUR + 5 + pick(19 * 60) as u16));
        let amount = i64::from(pick(200));
        let mut med = MedFacts {
            id: "Mittel A".into(),
            start: today - TimeDelta::days(30),
            deleted_day: None,
            slots,
            intakes: vec![],
            counts: vec![Count { amount: amount as f32 / 2.0, counted_at: to_utc(BERLIN, counted) }],
            per_intake,
            warn_days: 7,
            restart_of: None,
            max_in_24h: None,
            as_needed: false,
        };
        let mut dose_changes = Vec::new();
        let (mut raised, mut noted) = ((med.start, halves), med.start);
        if pick(2) == 0 {
            let ago = pick(9);
            raised = (today - TimeDelta::days(ago.into()), 1 + i64::from(pick(4)));
            // oft erst Tage später eingetragen, bis dahin tragen die Haken die alte Stückzahl
            noted = raised.0 + TimeDelta::days(pick(ago + 1).into());
            dose_changes.push(changed("Mittel A", raised.0, raised.1 as f32 / 2.0));
        }
        let mut stock = amount;
        let mut ticked = Vec::new();
        let forgetful = pick(2) * pick(5);
        for on in counted.date().iter_days().take_while(|on| *on < today) {
            for slot_min in newest(&med, on).to_vec() {
                if pick(6) < forgetful {
                    continue;
                }
                let taken = moment(on, slot_min).unwrap_or_else(|| on.and_time(clock(7 * 60)));
                let tick = if on < noted { raised.1 } else { halves };
                if taken > counted {
                    stock -= tick;
                }
                ticked.push(Tick { on, slot_min, halves: tick, after_count: taken > counted });
                let amount = tick as f32 / 2.0;
                med.intakes.push(Intake { day: on, slot_min, amount, taken_at: to_utc(BERLIN, taken), span: None });
            }
        }
        for slot_min in TIMES.into_iter().take(pick(4) as usize) {
            // mittags geändert, der Haken vom Morgen trägt noch die alte Stückzahl
            let tick = if noted == today && pick(2) == 0 { raised.1 } else { halves };
            stock -= tick;
            ticked.push(Tick { on: today, slot_min, halves: tick, after_count: true });
            // einen Augenblick nach `now`, wenn die Seite noch mit der alten Uhrzeit rechnet
            let late = TimeDelta::seconds(i64::from(pick(120)) - 60);
            med.intakes.push(Intake { day: today, slot_min, amount: tick as f32 / 2.0, taken_at: now + late, span: None });
        }
        Drawn {
            med,
            today,
            now,
            start,
            end,
            leave_min: [None, Some(15), Some(60), Some(615), Some(1200)][pick(5) as usize],
            spare: pick(4) as u16,
            own: (pick(3) == 0).then(|| pick(40)),
            halves,
            counted,
            stock,
            ticked,
            dose_changes,
            raised,
        }
    }

    fn newest(med: &MedFacts, on: NaiveDate) -> &[u16] {
        let mut newest = &med.slots[0];
        for change in &med.slots {
            if change.from <= on && change.from >= newest.from {
                newest = change;
            }
        }
        &newest.slots_min
    }

    /// Zeiten ohne Haken an dem Tag, eine nach der anderen; leer heißt, es steht keine Zeit da.
    fn single(d: &Drawn, on: NaiveDate) -> Option<Vec<u16>> {
        let mut ahead = newest(&d.med, on).to_vec();
        if ahead.is_empty() {
            return None;
        }
        // wie auf „Heute“: nach dem Aufwachen zuerst, die Nachtdosis zuletzt
        ahead.sort_by_key(|s| if *s == WAKE_SLOT { 0 } else if *s < FOUR { 24 * 60 + s } else { *s });
        let plan = ahead.clone();
        let ticked: Vec<u16> = d.ticked.iter().filter(|tick| tick.on == on).map(|tick| tick.slot_min).collect();
        ahead.retain(|s| !ticked.contains(s));
        if d.med.slots.iter().all(|row| row.from != on) {
            let stray = ticked.iter().filter(|s| !plan.contains(s)).count();
            ahead.drain(..stray.min(ahead.len()));
        }
        Some(ahead)
    }

    #[test]
    fn nie_weniger_als_einzeln_gezaehlt() {
        let mut pick = dice(11);
        let mut hits = [0; 13];
        for round in 0..60_000 {
            let d = draw(&mut pick);
            let on = [OnFrom { from: day("2026-01-01"), on: true }];
            let ask = PackAsk {
                med: &d.med,
                switches: &on,
                dose_changes: &d.dose_changes,
                strength_since: None,
                as_needed: false,
                own: d.own,
                start: d.start,
                end: d.end,
                spare: d.spare,
                leave_min: d.leave_min,
                now: d.now,
                tz: BERLIN,
                today: d.today,
                day_start_min: FOUR,
            };
            let pack = med_pack(&ask).unwrap();
            let here = d.leave_min.map_or(d.today <= d.start, |min| {
                d.today.and_time(clock(13 * 60)) < d.start.and_time(clock(min))
            });
            let own = d.own.filter(|_| here).map(i64::from);

            let (mut home, mut away, mut forgotten, mut unknown) = (0, 0, 0, false);
            let leave = d.start.and_time(clock(d.leave_min.unwrap_or(12 * 60)));
            let mut on = d.counted.date();
            while on <= d.end + TimeDelta::days(d.spare.into()) {
                let slots = single(&d, on);
                if on >= d.today && slots.is_none() {
                    unknown = true;
                }
                for slot_min in slots.unwrap_or_default() {
                    let at = moment(on, slot_min);
                    if on < d.today {
                        forgotten += i64::from(at.is_none_or(|at| at >= d.counted));
                    } else if on < d.start && at.is_none_or(|at| at < leave) {
                        home += d.halves;
                    } else {
                        away += d.halves;
                    }
                }
                on = on.succ_opt().unwrap();
            }
            let fall = format!(
                "Runde {round}: {pack:?}, einzeln {home} und {away} halbe, da {} halbe, {forgotten} ohne Haken seit {}",
                d.stock, d.counted
            );

            if unknown {
                assert_eq!((pack.supply, pack.need, pack.times), (Supply::NoTimes, None, 0), "{fall}");
                assert_eq!(pack.pieces.map(i64::from), own, "{fall}");
                hits[0] += 1;
                continue;
            }
            let need = i64::from(pack.need.unwrap());
            let taken_today: i64 = d.ticked.iter().filter(|t| t.on == d.today).map(|t| t.halves).sum();
            let own = own.map(|own| match d.today < d.start {
                true => own,
                false => ((2 * own - taken_today).max(0) / 2).max(need),
            });
            assert_eq!(pack.pieces.map(i64::from), own.or(Some(need)), "{fall}");
            assert!(2 * need >= away, "{fall}");
            if d.med.slots.iter().all(|s| s.from <= d.today) {
                assert!(2 * need - away < 2, "ohne Änderung genau aufgerundet, {fall}");
                hits[1] += 1;
            }
            let packed = 2 * need.max(own.unwrap_or(0));
            let left = d.stock.max(0) - home;
            let mut careful = d.stock;
            let mut dose_differs = false;
            for tick in d.ticked.iter().filter(|t| t.after_count) {
                let dose = if tick.on < d.raised.0 { d.raised.1 } else { d.halves };
                if tick.on < d.today || d.raised.0 < d.today {
                    careful -= (dose - tick.halves).max(0);
                }
                dose_differs |= tick.on < d.today && dose != tick.halves;
            }
            let most = if d.raised.0 > d.counted.date() { d.halves.max(d.raised.1) } else { d.halves };
            let careful = (careful - forgotten * most).max(0) - home;
            match pack.supply {
                Supply::Enough => {
                    assert!(careful >= packed && careful >= away, "{fall}");
                    hits[if forgotten > 0 { 2 } else { 3 }] += 1;
                }
                Supply::Recount { open } => {
                    assert_eq!(i64::from(open), forgotten, "{fall}");
                    assert!(left >= packed && careful < packed, "{fall}");
                    hits[if open > 0 { 4 } else { 9 }] += 1;
                }
                Supply::Missing { left_at_start, before, trip, open, dose_changed } => {
                    assert!(left < packed && i64::from(open) == forgotten, "{fall}");
                    assert_eq!(dose_changed, dose_differs, "{fall}");
                    hits[12] += i32::from(dose_changed);
                    assert_eq!(left_at_start * 2.0, left as f32, "{fall}");
                    let (before, trip) = (2 * i64::from(before), 2 * i64::from(trip));
                    assert!(before >= -left && before + left.min(0) < 2, "{fall}");
                    assert!(trip >= packed - left.max(0) && trip - (packed - left.max(0)) < 2, "{fall}");
                    hits[if before > 0 { 5 } else { 6 }] += 1;
                }
                other => panic!("{other:?}, {fall}"),
            }
            if let Some(own) = own {
                hits[if own < need { 7 } else { 8 }] += 1;
                hits[if d.today < d.start { 10 } else { 11 }] += 1;
            }
        }
        assert!(hits.iter().all(|n| *n > 100), "{hits:?}");
    }

    #[test]
    fn verschiedene_stueckzahlen_einzeln_gezaehlt() {
        // halbe Tabletten je Zeit, eine verschobene Zeit bringt die Zahl der neuen mit
        let halves = |slot_min: u16| match slot_min {
            WAKE_SLOT => 1,
            30 => 5,
            480 => 2,
            720 => 3,
            1080 => 4,
            _ => 6,
        };
        let mut pick = dice(17);
        let mut hits = [0; 4];
        for round in 0..20_000 {
            let mut d = draw(&mut pick);
            for row in &mut d.med.slots {
                row.pieces = row.slots_min.iter().map(|s| halves(*s) as f32 / 2.0).collect();
            }
            for t in &mut d.med.intakes {
                t.amount = halves(t.slot_min) as f32 / 2.0;
            }
            let on = [OnFrom { from: day("2026-01-01"), on: true }];
            let pack = med_pack(&PackAsk {
                med: &d.med,
                switches: &on,
                dose_changes: &[],
                strength_since: None,
                as_needed: false,
                own: None,
                start: d.start,
                end: d.end,
                spare: d.spare,
                leave_min: d.leave_min,
                now: d.now,
                tz: BERLIN,
                today: d.today,
                day_start_min: FOUR,
            })
            .unwrap();
            let Some(need) = pack.need else { continue };
            let leave = d.start.and_time(clock(d.leave_min.unwrap_or(12 * 60)));
            let (mut home, mut away, mut forgotten) = (0, 0, 0);
            let last = d.end + TimeDelta::days(d.spare.into());
            for on in d.counted.date().iter_days().take_while(|on| *on <= last) {
                for slot_min in single(&d, on).unwrap_or_default() {
                    let at = moment(on, slot_min);
                    if on >= d.today {
                        let there = on < d.start && at.is_none_or(|at| at < leave);
                        *(if there { &mut home } else { &mut away }) += halves(slot_min);
                    } else if at.is_none_or(|at| at >= d.counted) {
                        forgotten += halves(slot_min);
                    }
                }
            }
            let used: i64 = d.ticked.iter().filter(|t| t.after_count).map(|t| halves(t.slot_min)).sum();
            let stock = (d.med.counts[0].amount * 2.0) as i64 - used;
            let packed = 2 * i64::from(need);
            let fall = format!("Runde {round}: {pack:?}, {home} und {away}, da {stock}, {forgotten} ohne Haken");
            assert!(packed >= away, "{fall}");
            if d.med.slots.iter().all(|s| s.from <= d.today) {
                assert!(packed - away < 2, "{fall}");
            }
            let (left, careful) = (stock.max(0) - home, (stock - forgotten).max(0) - home);
            match pack.supply {
                Supply::Enough => assert!(careful >= packed, "{fall}"),
                Supply::Recount { .. } => assert!(left >= packed && careful < packed, "{fall}"),
                Supply::Missing { left_at_start, dose_changed, .. } => {
                    assert!(left < packed && !dose_changed, "{fall}");
                    assert_eq!(left_at_start * 2.0, left as f32, "{fall}");
                }
                other => panic!("{other:?}, {fall}"),
            }
            hits[match pack.supply {
                Supply::Enough => 0,
                Supply::Recount { .. } => 1,
                _ => 2,
            }] += 1;
            hits[3] += i32::from(!pack.plan.is_empty());
        }
        assert!(hits.iter().all(|n| *n > 100), "{hits:?}");
    }

    #[test]
    fn eine_gestrichene_zeit_laesst_die_restzahl_stehen() {
        // aus 08:00 1, 20:00 2 wurde nur 20:00, die einheitliche Zahl blieb 1
        let row = SlotsFrom { from: day("2026-12-01"), slots_min: vec![1200], pieces: vec![2.0] };
        let med = MedFacts {
            id: String::new(),
            start: day("2026-12-01"),
            deleted_day: None,
            slots: vec![row],
            intakes: vec![],
            counts: vec![],
            per_intake: 1.0,
            warn_days: 7,
            restart_of: None,
            max_in_24h: None,
            as_needed: false,
        };
        let pack = med_pack(&PackAsk {
            med: &med,
            switches: &[OnFrom { from: day("2026-12-01"), on: true }],
            dose_changes: &[],
            strength_since: None,
            as_needed: false,
            own: None,
            start: day("2026-12-25"),
            end: day("2026-12-27"),
            spare: 0,
            leave_min: None,
            now: at("2026-12-22T12:00:00Z"),
            tz: BERLIN,
            today: day("2026-12-22"),
            day_start_min: FOUR,
        })
        .unwrap();
        assert_eq!((pack.need, pack.per_intake, pack.times, pack.plan), (Some(6), 2.0, 1, vec![]));
    }

    #[test]
    fn unsinnige_werte_ohne_absturz() {
        let edges = [NaiveDate::MIN, day("2026-12-22"), day("2126-12-31")];
        let on = [OnFrom { from: NaiveDate::MIN, on: true }];
        for (start, end) in edges.iter().flat_map(|s| edges.map(|e| (*s, e))) {
            cloth_count(start, end, None);
            for per_intake in [f32::NAN, -1.0, 0.0, 0.5] {
                let med = MedFacts {
                    id: String::new(),
                    start: day("2026-12-01"),
                    deleted_day: None,
                    slots: vec![SlotsFrom { from: day("2026-12-01"), slots_min: vec![480], pieces: vec![] }],
                    intakes: vec![],
                    counts: vec![],
                    per_intake,
                    warn_days: 7,
                    restart_of: None,
                    max_in_24h: None,
                    as_needed: false,
                };
                let ask = PackAsk {
                    med: &med,
                    switches: &on,
                    dose_changes: &[],
                    strength_since: None,
                    as_needed: false,
                    own: None,
                    start,
                    end,
                    spare: u16::MAX,
                    leave_min: None,
                    now: at("2026-12-22T12:00:00Z"),
                    tz: BERLIN,
                    today: day("2026-12-22"),
                    day_start_min: FOUR,
                };
                let Some(pack) = med_pack(&ask) else { continue };
                assert_eq!(pack.pieces.is_some(), per_intake > 0.0, "{per_intake}, {start} bis {end}");
            }
        }
    }

    #[test]
    fn ohne_uhrzeit_enden_liste_und_tabletten_verschieden() {
        let ask = |now: &str| JourneyAsk {
            now: at(now),
            tz: BERLIN,
            day_start: clock(FOUR),
            start: day("2026-12-28"),
            leave_min: None,
            open: true,
            meds: vec![stand("recount")],
        };
        let row = |now: &str| journey_row(&ask(now)).map(|r| (r.pack, r.meds));
        assert_eq!(row("2026-12-28T11:59:00+01:00"), Some((true, Some(MedHint::Count))));
        assert_eq!(row("2026-12-28T12:00:00+01:00"), Some((false, Some(MedHint::Count))));
        assert_eq!(row("2026-12-29T03:59:00+01:00"), Some((false, Some(MedHint::Count))));
        assert_eq!(row("2026-12-29T04:00:00+01:00"), None);
    }

    #[test]
    fn zeile_kommt_und_geht_nur_einmal() {
        let from = at("2026-12-17T00:00:00+01:00");
        let seen = |open: bool, med: &str| -> Vec<DateTime<Utc>> {
            let mut ask = JourneyAsk {
                now: from,
                tz: BERLIN,
                day_start: clock(FOUR),
                start: day("2026-12-28"),
                leave_min: Some(10 * 60 + 15),
                open,
                meds: vec![stand(med)],
            };
            let mut there = Vec::new();
            for min in 0..13 * 24 * 60 {
                ask.now = from + TimeDelta::minutes(min);
                if journey_row(&ask).is_some() {
                    there.push(ask.now);
                }
            }
            there
        };
        let last = at("2026-12-28T10:14:00+01:00");
        for (rows, first) in [
            (seen(false, "not_counted"), at("2026-12-18T04:00:00+01:00")),
            (seen(true, "enough"), at("2026-12-27T17:00:00+01:00")),
            (seen(false, "missing_ordered"), at("2026-12-24T04:00:00+01:00")),
        ] {
            assert_eq!((rows[0], *rows.last().unwrap()), (first, last));
            assert_eq!(rows.len() as i64, (last - first).num_minutes() + 1);
        }
    }
}
