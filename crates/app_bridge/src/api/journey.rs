use domain::{journey, weather};
use flutter_rust_bridge::frb;

use crate::api::motivation::{at, minute, to_med, to_on, MedFacts, OnFrom};
use crate::api::stats::to_dose_change;
use crate::api::tag::zone_and_start;
use crate::api::tasks::parse_day;
use crate::api::weather::Feel;

/// Reihenfolge wie in den Regeln, die Zahlen dazu stehen in `Supply`.
pub enum SupplyKind {
    Enough,
    Missing,
    Recount,
    NotCounted,
    NoTimes,
    AsNeeded,
    AreaOff,
}

/// Nur bei `Missing` gefüllt, `open` auch bei `Recount`. `left_at_start` unter null: es reicht nicht bis zur Abreise.
pub struct Supply {
    pub kind: SupplyKind,
    pub left_at_start: f32,
    pub before: u32,
    pub trip: u32,
    /// Einnahmen seit der Zählung ohne Haken, nicht eingerechnet
    pub open: u32,
    pub dose_changed: bool,
}

#[frb]
pub struct MedPack {
    pub med_id: String,
    pub pieces: Option<u32>,
    pub need: Option<u32>,
    pub per_intake: f32,
    /// Stück je Zeit am Tag mit den meisten, leer heißt überall `per_intake`
    #[frb(default = "const []")]
    pub plan: Vec<(u16, f32)>,
    pub times: u8,
    pub supply: Supply,
    /// Seit der Zählung gilt eine andere Stärke, nachzählen heißt dann nur die neue.
    pub new_strength: bool,
}

/// `own` ist die eigene Stückzahl, `today` der App-Tag. Ob bei Bedarf und welche Dosis wann galt, steht in `med`.
pub struct PackAsk {
    pub med: MedFacts,
    pub switches: Vec<OnFrom>,
    pub own: Option<u32>,
    pub start_day: String,
    pub end_day: String,
    pub spare: u16,
    pub leave_min: Option<u16>,
    pub now_ms: i64,
    pub time_zone: String,
    pub today: String,
    pub day_start_min: u16,
}

pub struct ClothCount {
    pub underwear: u16,
    pub tops: u16,
    pub bottoms: u16,
    pub layers: u16,
    pub wash: bool,
}

pub enum MedHint {
    Short,
    Count,
    Times,
}

/// `days` bis zur Abreise, `pack` heißt, auf der Packliste ist noch etwas offen.
pub struct JourneyRow {
    pub days: u32,
    pub pack: bool,
    pub meds: Option<MedHint>,
}

/// `ordered` heißt, die Aufgabe „Rezept holen“ ist noch offen.
pub struct MedStand {
    pub supply: Supply,
    pub ordered: bool,
}

pub struct JourneyAsk {
    pub now_ms: i64,
    pub time_zone: String,
    pub day_start_min: u16,
    pub start_day: String,
    pub leave_min: Option<u16>,
    pub open: bool,
    pub meds: Vec<MedStand>,
}

fn supply(s: journey::Supply) -> Supply {
    let bare = |kind| Supply { kind, left_at_start: 0.0, before: 0, trip: 0, open: 0, dose_changed: false };
    match s {
        journey::Supply::Enough => bare(SupplyKind::Enough),
        journey::Supply::Missing { left_at_start, before, trip, open, dose_changed } => {
            Supply { kind: SupplyKind::Missing, left_at_start, before, trip, open, dose_changed }
        }
        journey::Supply::Recount { open } => Supply { open, ..bare(SupplyKind::Recount) },
        journey::Supply::NotCounted => bare(SupplyKind::NotCounted),
        journey::Supply::NoTimes => bare(SupplyKind::NoTimes),
        journey::Supply::AsNeeded => bare(SupplyKind::AsNeeded),
        journey::Supply::AreaOff => bare(SupplyKind::AreaOff),
    }
}

fn to_supply(s: &Supply) -> journey::Supply {
    let Supply { left_at_start, before, trip, open, dose_changed, .. } = *s;
    match s.kind {
        SupplyKind::Enough => journey::Supply::Enough,
        SupplyKind::Missing => journey::Supply::Missing { left_at_start, before, trip, open, dose_changed },
        SupplyKind::Recount => journey::Supply::Recount { open },
        SupplyKind::NotCounted => journey::Supply::NotCounted,
        SupplyKind::NoTimes => journey::Supply::NoTimes,
        SupplyKind::AsNeeded => journey::Supply::AsNeeded,
        SupplyKind::AreaOff => journey::Supply::AreaOff,
    }
}

const MAX_DAYS: i64 = 1000;
const MAX_SPARE: u16 = 14;
const MAX_OWN: u32 = 9999;

/// Leer, wenn das Mittel abgesetzt oder die Reise vorbei ist.
#[flutter_rust_bridge::frb(sync)]
pub fn med_pack(ask: PackAsk) -> Result<Option<MedPack>, String> {
    let (tz, _) = zone_and_start(&ask.time_zone, ask.day_start_min.into())?;
    let (start, end, today) = (parse_day(&ask.start_day)?, parse_day(&ask.end_day)?, parse_day(&ask.today)?);
    // gerechnet wird jeder Tag einzeln, ein kaputtes Datum fräße sonst den Speicher
    if (end - start.min(today)).num_days() > MAX_DAYS {
        return Err(format!("Reise über {MAX_DAYS} Tage"));
    }
    if ask.spare > MAX_SPARE {
        return Err(format!("Reserve außerhalb 0–{MAX_SPARE}: {}", ask.spare));
    }
    if let Some(own) = ask.own.filter(|own| *own > MAX_OWN) {
        return Err(format!("Stückzahl außerhalb 0–{MAX_OWN}: {own}"));
    }
    let pack = journey::med_pack(&journey::PackAsk {
        med: &to_med(&ask.med)?,
        switches: &ask.switches.iter().map(to_on).collect::<Result<Vec<_>, _>>()?,
        dose_changes: &ask.med.dose_changes.iter().map(to_dose_change).collect::<Result<Vec<_>, _>>()?,
        strength_since: ask.med.strength_since_ms.map(at).transpose()?,
        as_needed: ask.med.as_needed,
        own: ask.own,
        start,
        end,
        spare: ask.spare,
        leave_min: ask.leave_min.map(minute).transpose()?,
        now: at(ask.now_ms)?,
        tz,
        today,
        day_start_min: ask.day_start_min,
    });
    Ok(pack.map(|p| MedPack {
        med_id: p.med_id,
        pieces: p.pieces,
        need: p.need,
        per_intake: p.per_intake,
        plan: p.plan,
        times: p.times,
        supply: supply(p.supply),
        new_strength: p.new_strength,
    }))
}

#[flutter_rust_bridge::frb(sync)]
pub fn cloth_count(start_day: String, end_day: String, feel: Option<Feel>) -> Result<ClothCount, String> {
    let feel = feel.map(|f| match f {
        Feel::Cold => weather::Feel::Cold,
        Feel::Cool => weather::Feel::Cool,
        Feel::Mild => weather::Feel::Mild,
        Feel::Warm => weather::Feel::Warm,
    });
    let c = journey::cloth_count(parse_day(&start_day)?, parse_day(&end_day)?, feel);
    Ok(ClothCount { underwear: c.underwear, tops: c.tops, bottoms: c.bottoms, layers: c.layers, wash: c.wash })
}

/// Leer heißt, auf „Heute“ steht zu dieser Reise nichts.
#[flutter_rust_bridge::frb(sync)]
pub fn journey_row(ask: JourneyAsk) -> Result<Option<JourneyRow>, String> {
    let (tz, day_start) = zone_and_start(&ask.time_zone, ask.day_start_min.into())?;
    let row = journey::journey_row(&journey::JourneyAsk {
        now: at(ask.now_ms)?,
        tz,
        day_start,
        start: parse_day(&ask.start_day)?,
        leave_min: ask.leave_min.map(minute).transpose()?,
        open: ask.open,
        meds: ask
            .meds
            .iter()
            .map(|m| journey::MedStand { supply: to_supply(&m.supply), ordered: m.ordered })
            .collect(),
    });
    Ok(row.map(|r| JourneyRow {
        days: r.days,
        pack: r.pack,
        meds: r.meds.map(|hint| match hint {
            journey::MedHint::Short => MedHint::Short,
            journey::MedHint::Count => MedHint::Count,
            journey::MedHint::Times => MedHint::Times,
        }),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::motivation::tests::med;
    use crate::api::motivation::Intake;
    use crate::api::stats::DoseChangeFact;

    // 2026-12-09 12:00 in Berlin; gezählt am 7. um 09:00, genommen am 8.
    const NOON: i64 = 1_796_814_000_000;

    fn ask(mut med: MedFacts) -> PackAsk {
        med.counts[0].counted_at_ms += 2 * 3_600_000;
        PackAsk {
            med,
            switches: vec![OnFrom { from_day: "2026-12-07".into(), enabled: true }],
            own: None,
            start_day: "2026-12-11".into(),
            end_day: "2026-12-13".into(),
            spare: 0,
            leave_min: None,
            now_ms: NOON,
            time_zone: "Europe/Berlin".into(),
            today: "2026-12-09".into(),
            day_start_min: 240,
        }
    }

    #[test]
    fn bestand_reicht_oder_fehlt() {
        let pack = med_pack(ask(med())).unwrap().unwrap();
        assert_eq!((pack.pieces, pack.need, pack.times), (Some(3), Some(3), 1));
        assert!(matches!(pack.supply.kind, SupplyKind::Enough));
        let mut long = ask(med());
        long.end_day = "2026-12-20".into();
        let s = med_pack(long).unwrap().unwrap().supply;
        assert!(matches!(s.kind, SupplyKind::Missing));
        assert_eq!((s.left_at_start, s.before, s.trip, s.open, s.dose_changed), (7.0, 0, 3, 0, false));
    }

    #[test]
    fn dosis_aenderung_am_mittel_kommt_in_der_rechnung_an() {
        // laut Haken 11 − 1 − 4 = 6, wirklich nur 5
        let mut m = med();
        m.per_intake = 2.0;
        m.counts[0].amount = 11.0;
        m.dose_changes = vec![DoseChangeFact {
            id: "c".into(),
            med_id: "m".into(),
            day: "2026-12-08".into(),
            from_dose: "50 mg".into(),
            from_pieces: 1.0,
            from_plan: vec![],
        }];
        let s = med_pack(ask(m)).unwrap().unwrap().supply;
        assert!(matches!(s.kind, SupplyKind::Recount));
        assert_eq!(s.open, 0);
    }

    #[test]
    fn andere_staerke_kommt_in_der_rechnung_an() {
        let mut m = med();
        m.strength_since_ms = Some(NOON - 3_600_000);
        let pack = med_pack(ask(m)).unwrap().unwrap();
        assert!(matches!(pack.supply.kind, SupplyKind::Recount));
        assert!(pack.new_strength);
    }

    #[test]
    fn bei_bedarf_kommt_vom_mittel_selbst() {
        let mut m = med();
        m.as_needed = true;
        let pack = med_pack(ask(m)).unwrap().unwrap();
        assert_eq!((pack.pieces, pack.need), (None, None));
        assert!(matches!(pack.supply.kind, SupplyKind::AsNeeded));
    }

    #[test]
    fn einnahme_ohne_stueckzahl_heisst_nicht_gezaehlt() {
        let mut m = med();
        m.intakes = vec![Intake { amount: 0.0, ..med().intakes.remove(0) }];
        assert!(matches!(med_pack(ask(m)).unwrap().unwrap().supply.kind, SupplyKind::NotCounted));
    }

    #[test]
    fn zeile_auf_heute() {
        let row = |open, s| {
            journey_row(JourneyAsk {
                now_ms: NOON,
                time_zone: "Europe/Berlin".into(),
                day_start_min: 240,
                start_day: "2026-12-11".into(),
                leave_min: None,
                open,
                meds: vec![MedStand { supply: supply(s), ordered: false }],
            })
            .unwrap()
        };
        let there = row(true, journey::Supply::Recount { open: 2 }).unwrap();
        assert_eq!((there.days, there.pack), (2, false));
        assert!(matches!(there.meds, Some(MedHint::Count)));
        assert!(row(true, journey::Supply::Enough).is_none());
    }

    #[test]
    fn kaputte_eingaben_kommen_als_fehler_an() {
        let mut late = ask(med());
        late.leave_min = Some(1440);
        assert_eq!(med_pack(late).err().unwrap(), "Minute außerhalb 0–1439: 1440");
        for (days, spare, own, error) in [
            ("2030-12-31", 0, None, "Reise über 1000 Tage"),
            ("+262142-12-31", 0, None, "Reise über 1000 Tage"),
            ("2026-12-13", 15, None, "Reserve außerhalb 0–14: 15"),
            // so kommt −1 aus Dart an
            ("2026-12-13", u16::MAX, None, "Reserve außerhalb 0–14: 65535"),
            ("2026-12-13", 0, Some(u32::MAX), "Stückzahl außerhalb 0–9999: 4294967295"),
        ] {
            let odd = PackAsk { end_day: days.into(), spare, own, ..ask(med()) };
            assert_eq!(med_pack(odd).err().as_deref(), Some(error), "{days}");
        }
        let long = PackAsk { start_day: "2024-01-01".into(), ..ask(med()) };
        assert_eq!(med_pack(long).err().unwrap(), "Reise über 1000 Tage");
        assert!(med_pack(PackAsk { spare: 14, own: Some(9999), ..ask(med()) }).is_ok());
        assert_eq!(cloth_count("morgen".into(), "2026-12-13".into(), None).err().unwrap(), "kein Datum: morgen");
    }
}
