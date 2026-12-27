use chrono::{DateTime, NaiveDate, Utc};
use domain::{meds, motivation};
use flutter_rust_bridge::frb;

use crate::api::stats::{to_dose_change, DoseChangeFact};
use crate::api::tasks::{to_aways, to_repeat, Away, RepeatRule};

pub struct DoneDay {
    pub day: String,
    pub with_proof: bool,
}

pub struct RuleFrom {
    pub from_day: String,
    pub rule: RepeatRule,
}

/// `rules` beginnt bei `start_day`, `deleted_day` ist der lokale Tag des Löschens.
pub struct TaskFacts {
    pub rules: Vec<RuleFrom>,
    pub start_day: String,
    pub deleted_day: Option<String>,
    pub done: Vec<DoneDay>,
    pub aways: Vec<Away>,
}

pub struct GoalFrom {
    pub from_day: String,
    pub goal: u32,
}

/// Ziel nur für `day`, geht vor der Ziel-Historie.
pub struct GoalDay {
    pub day: String,
    pub goal: u32,
}

pub struct AutoFrom {
    pub from_day: String,
    pub enabled: bool,
}

/// `Rest` nimmt ein Token, sonst die freie Pause. `Pause` nimmt nur die freie Pause. `Quiet` macht den Tag nur stumm.
pub enum EventKind {
    Rescue,
    Rest,
    Pause,
    Quiet,
}

/// `seq` aus der Sortierung nach (created_at, id), stornierte Ereignisse nicht mitgeben.
pub struct MotivationEvent {
    pub kind: EventKind,
    pub for_day: String,
    pub on_day: String,
    pub seq: u32,
}

/// `pieces` in der Reihenfolge von `slots_min`, leer heißt überall die einheitliche Zahl.
pub struct SlotsFrom {
    pub from_day: String,
    pub slots_min: Vec<u16>,
    pub pieces: Vec<f32>,
}

/// `day` ist der App-Tag, `slot_min` die Einnahmezeit, zu der die Einnahme gehört.
pub struct Intake {
    pub day: String,
    pub slot_min: u16,
    pub amount: f32,
    pub taken_at_ms: i64,
    /// Anfang und Ende des App-Tags, nur bei Nachgetragenem ohne bekannte Uhrzeit
    pub span_ms: Option<(i64, i64)>,
}

pub struct Count {
    pub amount: f32,
    pub counted_at_ms: i64,
}

/// `slots` beginnt bei `start_day`, `deleted_day` ist der Absetztag, `restart_of` der wieder aufgenommene Eintrag.
pub struct MedFacts {
    pub id: String,
    pub start_day: String,
    pub deleted_day: Option<String>,
    pub slots: Vec<SlotsFrom>,
    pub intakes: Vec<Intake>,
    pub counts: Vec<Count>,
    /// nur die dieses Eintrags; fehlen sie, hält `med_pack` alte Haken für richtig
    pub dose_changes: Vec<DoseChangeFact>,
    /// wann zuletzt eine Änderung von einer anderen Stärke als der heutigen eingetragen wurde
    pub strength_since_ms: Option<i64>,
    pub per_intake: f32,
    pub warn_days: u16,
    pub restart_of: Option<String>,
    pub as_needed: bool,
    /// Mikas eigene Grenze in Stück, leer heißt keine
    pub max_in_24h: Option<f32>,
}

/// An und Aus des Funktionsbereichs Medikamente.
pub struct OnFrom {
    pub from_day: String,
    pub enabled: bool,
}

/// `first_day` ist der früheste `from_day` der Ziele, `small` sind die Tage der kleineren Ansicht.
#[frb]
pub struct MotivationInput {
    pub first_day: String,
    pub today: String,
    pub tasks: Vec<TaskFacts>,
    pub goals: Vec<GoalFrom>,
    pub goal_days: Vec<GoalDay>,
    pub auto: Vec<AutoFrom>,
    pub events: Vec<MotivationEvent>,
    pub meds: Vec<MedFacts>,
    pub meds_on: Vec<OnFrom>,
    #[frb(default = "const []")]
    pub small: Vec<String>,
}

pub enum DayStatus {
    Free,
    Reached,
    Rest,
    Pause,
    Rescued,
    Missed,
    Open,
}

/// `until` ist der letzte Tag, an dem `day` noch gerettet werden kann.
pub struct Rescuable {
    pub day: String,
    pub until: String,
}

/// `Tomorrow`: heute gab es schon ein Token, das nächste kommt morgen früh.
pub enum NextToken {
    Points,
    Tomorrow,
    StockFull,
}

pub struct Standing {
    pub streak: u32,
    pub total: u32,
    pub tokens: u8,
    pub points: u8,
    pub points_per_token: u8,
    pub stock_max: u8,
    pub next_token: NextToken,
    pub goal_today: u32,
    pub done_today: u32,
    pub today: DayStatus,
    pub yesterday: Option<DayStatus>,
    pub rescuable: Vec<Rescuable>,
    pub pause_free: bool,
    pub pause_free_tomorrow: bool,
    pub rest_today: bool,
    pub quiet_today: bool,
    /// höchste erreichte Grenze von 30, 100 und 365 Tagen GESAMT
    pub milestone: Option<u32>,
}

pub struct Stock {
    pub left: f32,
    pub days_left: u32,
    pub low: bool,
}

/// `last_ms` ist die letzte Einnahme, `pieces` die Summe der 24 Stunden davor. Leer heißt nie „in Ordnung“.
pub struct AsNeeded {
    pub last_ms: Option<i64>,
    /// statt `last_ms`, wenn die letzte keine bekannte Uhrzeit hat
    pub last_day: Option<String>,
    /// leer, wenn bei einer Einnahme die Stückzahl fehlt
    pub pieces: Option<f32>,
    /// leer, wenn keine Grenze eingetragen oder eine Stückzahl unbekannt ist
    pub reached: Option<bool>,
}

pub(crate) fn parse_day(s: &str) -> Result<NaiveDate, String> {
    s.parse().map_err(|_| format!("ungültiger Tag: {s}"))
}

pub(crate) fn at(ms: i64) -> Result<DateTime<Utc>, String> {
    DateTime::from_timestamp_millis(ms).ok_or_else(|| format!("ungültige Zeit: {ms}"))
}

pub(crate) fn minute(min: u16) -> Result<u16, String> {
    (min < 24 * 60).then_some(min).ok_or_else(|| format!("Minute außerhalb 0–1439: {min}"))
}

// „nach dem Aufwachen“ ist keine echte Minute
pub(crate) fn slot(min: u16) -> Result<u16, String> {
    if min == meds::WAKE_SLOT { Ok(min) } else { minute(min) }
}

pub(crate) fn to_facts(t: &TaskFacts) -> Result<motivation::TaskFacts, String> {
    Ok(motivation::TaskFacts {
        rules: t
            .rules
            .iter()
            .map(|r| Ok(motivation::RuleFrom { from_day: parse_day(&r.from_day)?, rule: to_repeat(&r.rule)? }))
            .collect::<Result<_, String>>()?,
        start_day: parse_day(&t.start_day)?,
        deleted_day: t.deleted_day.as_deref().map(parse_day).transpose()?,
        done: t
            .done
            .iter()
            .map(|dd| Ok(motivation::DoneDay { day: parse_day(&dd.day)?, with_proof: dd.with_proof }))
            .collect::<Result<_, String>>()?,
        aways: to_aways(&t.aways)?,
    })
}

pub(crate) fn to_goal(g: &GoalFrom) -> Result<motivation::GoalFrom, String> {
    Ok(motivation::GoalFrom { from_day: parse_day(&g.from_day)?, goal: g.goal })
}

pub(crate) fn to_goal_day(g: &GoalDay) -> Result<motivation::GoalDay, String> {
    Ok(motivation::GoalDay { day: parse_day(&g.day)?, goal: g.goal })
}

pub(crate) fn to_auto(a: &AutoFrom) -> Result<motivation::AutoFrom, String> {
    Ok(motivation::AutoFrom { from_day: parse_day(&a.from_day)?, enabled: a.enabled })
}

pub(crate) fn to_event(e: &MotivationEvent) -> Result<motivation::MotivationEvent, String> {
    Ok(motivation::MotivationEvent {
        kind: match e.kind {
            EventKind::Rescue => motivation::EventKind::Rescue,
            EventKind::Rest => motivation::EventKind::Rest,
            EventKind::Pause => motivation::EventKind::Pause,
            EventKind::Quiet => motivation::EventKind::Quiet,
        },
        for_day: parse_day(&e.for_day)?,
        on_day: parse_day(&e.on_day)?,
        seq: e.seq,
    })
}

pub(crate) fn to_intake(t: &Intake) -> Result<meds::Intake, String> {
    Ok(meds::Intake {
        day: parse_day(&t.day)?,
        slot_min: slot(t.slot_min)?,
        amount: t.amount,
        taken_at: at(t.taken_at_ms)?,
        span: t.span_ms.map(|(from, to)| Ok::<_, String>((at(from)?, at(to)?))).transpose()?,
    })
}

pub(crate) fn to_med(m: &MedFacts) -> Result<meds::MedFacts, String> {
    Ok(meds::MedFacts {
        id: m.id.clone(),
        start: parse_day(&m.start_day)?,
        deleted_day: m.deleted_day.as_deref().map(parse_day).transpose()?,
        slots: m
            .slots
            .iter()
            .map(|s| {
                Ok(meds::SlotsFrom {
                    from: parse_day(&s.from_day)?,
                    slots_min: s.slots_min.iter().map(|&min| slot(min)).collect::<Result<_, _>>()?,
                    pieces: s.pieces.clone(),
                })
            })
            .collect::<Result<_, String>>()?,
        intakes: m.intakes.iter().map(to_intake).collect::<Result<_, _>>()?,
        counts: m
            .counts
            .iter()
            .map(|c| Ok(meds::Count { amount: c.amount, counted_at: at(c.counted_at_ms)? }))
            .collect::<Result<_, String>>()?,
        per_intake: m.per_intake,
        warn_days: m.warn_days,
        restart_of: m.restart_of.clone(),
        as_needed: m.as_needed,
        max_in_24h: m.max_in_24h,
    })
}

pub(crate) fn to_days(days: &[String]) -> Result<Vec<NaiveDate>, String> {
    days.iter().map(|d| parse_day(d)).collect()
}

pub(crate) fn to_on(o: &OnFrom) -> Result<meds::OnFrom, String> {
    Ok(meds::OnFrom { from: parse_day(&o.from_day)?, on: o.enabled })
}

pub(crate) fn day_status(st: motivation::DayStatus) -> DayStatus {
    match st {
        motivation::DayStatus::Free => DayStatus::Free,
        motivation::DayStatus::Reached => DayStatus::Reached,
        motivation::DayStatus::Rest => DayStatus::Rest,
        motivation::DayStatus::Pause => DayStatus::Pause,
        motivation::DayStatus::Rescued => DayStatus::Rescued,
        motivation::DayStatus::Missed => DayStatus::Missed,
        motivation::DayStatus::Open => DayStatus::Open,
    }
}

fn to_input(input: &MotivationInput) -> Result<motivation::MotivationInput, String> {
    Ok(motivation::MotivationInput {
        first_day: parse_day(&input.first_day)?,
        today: parse_day(&input.today)?,
        tasks: input.tasks.iter().map(to_facts).collect::<Result<_, _>>()?,
        goals: input.goals.iter().map(to_goal).collect::<Result<_, _>>()?,
        goal_days: input.goal_days.iter().map(to_goal_day).collect::<Result<_, _>>()?,
        auto: input.auto.iter().map(to_auto).collect::<Result<_, _>>()?,
        events: input.events.iter().map(to_event).collect::<Result<_, _>>()?,
        meds: input.meds.iter().map(to_med).collect::<Result<_, _>>()?,
        meds_on: input.meds_on.iter().map(to_on).collect::<Result<_, _>>()?,
        small: to_days(&input.small)?,
    })
}

/// Je Tag ab `first_day` bis `today` ein Eintrag, wie `standing` sie am Ende sieht.
pub fn day_statuses(input: MotivationInput) -> Result<Vec<DayStatus>, String> {
    Ok(motivation::day_statuses(&to_input(&input)?).into_iter().map(day_status).collect())
}

pub fn standing(input: MotivationInput) -> Result<Standing, String> {
    let st = motivation::standing(&to_input(&input)?);
    Ok(Standing {
        streak: st.streak,
        total: st.total,
        tokens: st.tokens,
        points: st.points,
        points_per_token: motivation::POINTS_PER_TOKEN,
        stock_max: motivation::STOCK_MAX,
        next_token: match st.next_token {
            motivation::NextToken::Points => NextToken::Points,
            motivation::NextToken::Tomorrow => NextToken::Tomorrow,
            motivation::NextToken::StockFull => NextToken::StockFull,
        },
        goal_today: st.goal_today,
        done_today: st.done_today,
        today: day_status(st.today),
        yesterday: st.yesterday.map(day_status),
        rescuable: st
            .rescuable
            .iter()
            .map(|r| Rescuable { day: r.day.to_string(), until: r.until.to_string() })
            .collect(),
        pause_free: st.pause_free,
        pause_free_tomorrow: st.pause_free_tomorrow,
        rest_today: st.rest_today,
        quiet_today: st.quiet_today,
        milestone: st.milestone,
    })
}

/// Ohne Zählung bis `now_ms` ist der Bestand unbekannt. `day` ist der App-Tag.
pub fn stock(med: MedFacts, now_ms: i64, day: String) -> Result<Option<Stock>, String> {
    Ok(meds::stock(&to_med(&med)?, at(now_ms)?, parse_day(&day)?)
        .map(|s| Stock { left: s.left, days_left: s.days_left, low: s.low }))
}

/// Wie viele Stück eine Einnahme an `day` hat, auch an vergangenen Tagen.
#[flutter_rust_bridge::frb(sync)]
pub fn pieces_at(med: MedFacts, day: String, slot_min: u16) -> Result<f32, String> {
    let changes = med.dose_changes.iter().map(to_dose_change).collect::<Result<Vec<_>, _>>()?;
    Ok(meds::pieces_at(&to_med(&med)?, &changes, parse_day(&day)?, slot(slot_min)?))
}

/// Ob zwei Pläne dieselbe Dosis sind. Verschobene Zeiten ändern sie nicht.
#[flutter_rust_bridge::frb(sync)]
pub fn same_pieces(old: Vec<(u16, f32)>, new: Vec<(u16, f32)>, day_start_min: u16) -> Result<bool, String> {
    Ok(meds::same_pieces(&old, &new, minute(day_start_min)?))
}

/// Die Stückzahlen aus `plan` für andere Zeiten, in deren Reihenfolge.
#[flutter_rust_bridge::frb(sync)]
pub fn pieces_for(slots: Vec<u16>, plan: Vec<(u16, f32)>, day_start_min: u16) -> Result<Vec<f32>, String> {
    Ok(meds::pieces_for(&slots, &plan, minute(day_start_min)?))
}

/// In der Reihenfolge des App-Tags, die erste ist die nächste Einnahme.
#[flutter_rust_bridge::frb(sync)]
pub fn open_slots(med: MedFacts, day: String, day_start_min: u16) -> Result<Vec<u16>, String> {
    Ok(meds::open_slots(&to_med(&med)?, parse_day(&day)?, minute(day_start_min)?))
}

/// Welche Einnahme von heute wohin umzieht, als (alt, neu). `taken`: Einnahmezeit und echte Uhrzeit, die früheste zuerst.
#[flutter_rust_bridge::frb(sync)]
pub fn follow_slots(
    old: Vec<u16>,
    new: Vec<u16>,
    taken: Vec<(u16, u16)>,
    day_start_min: u16,
) -> Result<Vec<(u16, u16)>, String> {
    Ok(meds::follow_slots(&old, &new, &taken, minute(day_start_min)?))
}

/// Umstellen auf feste Zeiten: je heutiger Einnahme die Zeit, die sie abdeckt. Leer bleibt sie beim alten Eintrag.
#[flutter_rust_bridge::frb(sync)]
pub fn cover_slots(
    taken: Vec<Option<u16>>,
    slots: Vec<u16>,
    at_min: u16,
    day_start_min: u16,
) -> Result<Vec<Option<u16>>, String> {
    Ok(meds::cover_slots(&taken, &slots, minute(at_min)?, minute(day_start_min)?))
}

/// `meds` samt abgesetzten Einträgen, sonst fehlen Einnahmen in der Summe. Leer, wenn es `med_id` nicht gibt.
pub fn as_needed(meds: Vec<MedFacts>, med_id: String, now_ms: i64) -> Result<Option<AsNeeded>, String> {
    let meds = meds.iter().map(to_med).collect::<Result<Vec<_>, _>>()?;
    Ok(meds::as_needed(&meds, &med_id, at(now_ms)?).map(|a| AsNeeded {
        last_ms: a.last.map(|t| t.timestamp_millis()),
        last_day: a.last_day.map(|d| d.to_string()),
        pieces: a.pieces,
        reached: a.reached,
    }))
}

/// Ob `amount` Stück um `at_ms` über der Grenze liegen. Leer trotz Grenze: eine Stückzahl fehlt.
pub fn as_needed_over(meds: Vec<MedFacts>, med_id: String, at_ms: i64, amount: f32) -> Result<Option<bool>, String> {
    let meds = meds.iter().map(to_med).collect::<Result<Vec<_>, _>>()?;
    Ok(meds::as_needed_over(&meds, &med_id, at(at_ms)?, amount))
}

/// Rest laut Zählung, nur dieser eine Eintrag, auch unter null.
pub fn pieces_left(med: MedFacts, now_ms: i64) -> Result<Option<f32>, String> {
    Ok(meds::pieces_left(&to_med(&med)?, at(now_ms)?))
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::api::tasks::RepeatKind;

    fn input(today: &str) -> MotivationInput {
        MotivationInput {
            first_day: "2026-12-07".into(),
            today: today.into(),
            tasks: vec![TaskFacts {
                rules: vec![RuleFrom {
                    from_day: "2026-12-07".into(),
                    rule: RepeatRule { kind: RepeatKind::Daily, weekdays: 0, per_week: 0, every_n: 0 },
                }],
                start_day: "2026-12-07".into(),
                deleted_day: None,
                done: vec![DoneDay { day: "2026-12-07".into(), with_proof: true }],
                aways: vec![],
            }],
            goals: vec![],
            goal_days: vec![],
            auto: vec![],
            events: vec![],
            meds: vec![],
            meds_on: vec![],
            small: vec![],
        }
    }

    #[test]
    fn tage_kommen_als_text_zurueck() {
        let st = standing(input("2026-12-09")).unwrap();
        assert_eq!(st.rescuable.len(), 1);
        assert_eq!((st.rescuable[0].day.as_str(), st.rescuable[0].until.as_str()), ("2026-12-08", "2026-12-10"));
        assert_eq!(st.points, 2);
    }

    pub(crate) fn med() -> MedFacts {
        MedFacts {
            id: "m".into(),
            start_day: "2026-12-07".into(),
            deleted_day: None,
            slots: vec![SlotsFrom { from_day: "2026-12-07".into(), slots_min: vec![8 * 60], pieces: vec![] }],
            // genommen 2026-12-08 07:00 in Berlin, gezählt einen Tag davor
            intakes: vec![Intake {
                day: "2026-12-08".into(),
                slot_min: 8 * 60,
                amount: 1.0,
                taken_at_ms: 1_796_709_600_000,
                span_ms: None,
            }],
            counts: vec![Count { amount: 10.0, counted_at_ms: 1_796_623_200_000 }],
            dose_changes: vec![],
            strength_since_ms: None,
            per_intake: 1.0,
            warn_days: 7,
            restart_of: None,
            as_needed: false,
            max_in_24h: None,
        }
    }

    #[test]
    fn medikament_ist_nur_mit_bereich_an_faellig() {
        let today = |on: Vec<OnFrom>| {
            let mut inp = input("2026-12-09");
            inp.tasks = vec![];
            inp.meds = vec![med()];
            inp.meds_on = on;
            standing(inp).unwrap().today
        };
        assert!(matches!(today(vec![]), DayStatus::Free));
        assert!(matches!(today(vec![OnFrom { from_day: "2026-12-07".into(), enabled: true }]), DayStatus::Open));
    }

    #[test]
    fn bestand_ab_der_zaehlung() {
        let st = stock(med(), 1_796_709_600_000, "2026-12-08".into()).unwrap().unwrap();
        assert_eq!((st.left, st.days_left, st.low), (9.0, 9, false));
        assert!(stock(med(), 1_796_600_000_000, "2026-12-07".into()).unwrap().is_none());
        assert_eq!(stock(med(), i64::MAX, "2026-12-08".into()).err().unwrap(), format!("ungültige Zeit: {}", i64::MAX));
    }

    #[test]
    fn eigene_stueckzahlen_kommen_an() {
        let split = || {
            let mut m = med();
            m.slots.push(SlotsFrom {
                from_day: "2026-12-08".into(),
                slots_min: vec![8 * 60, 20 * 60],
                pieces: vec![1.0, 2.0],
            });
            m.counts[0].amount = 31.0;
            m.dose_changes = vec![DoseChangeFact {
                id: "c".into(),
                med_id: "m".into(),
                day: "2026-12-08".into(),
                from_dose: String::new(),
                from_pieces: 0.5,
                from_plan: vec![],
            }];
            m
        };
        assert_eq!(pieces_at(split(), "2026-12-08".into(), 20 * 60).unwrap(), 2.0);
        assert_eq!(pieces_at(split(), "2026-12-07".into(), 8 * 60).unwrap(), 0.5);
        assert_eq!(stock(split(), 1_796_709_600_000, "2026-12-08".into()).unwrap().unwrap().days_left, 10);
        let plan = || vec![(8 * 60, 1.0), (20 * 60, 2.0)];
        assert!(same_pieces(plan(), vec![(8 * 60, 1.0), (21 * 60, 2.0)], 240).unwrap());
        assert_eq!(pieces_for(vec![21 * 60, 8 * 60], plan(), 240).unwrap(), [2.0, 1.0]);
    }

    #[test]
    fn offene_einnahmezeiten() {
        let twice = || {
            let mut m = med();
            m.slots[0].slots_min = vec![20 * 60, 8 * 60];
            m
        };
        assert_eq!(open_slots(twice(), "2026-12-08".into(), 240).unwrap(), vec![20 * 60]);
        assert_eq!(open_slots(twice(), "2026-12-09".into(), 240).unwrap(), vec![8 * 60, 20 * 60]);
        let mut wake = twice();
        wake.slots[0].slots_min.push(1440);
        assert_eq!(open_slots(wake, "2026-12-09".into(), 240).unwrap(), vec![1440, 8 * 60, 20 * 60]);
        let mut night = med();
        night.slots[0].slots_min = vec![30, 8 * 60];
        assert_eq!(open_slots(night, "2026-12-09".into(), 240).unwrap(), vec![8 * 60, 30]);
    }

    #[test]
    fn ziel_nur_fuer_diesen_tag() {
        let mut inp = input("2026-12-08");
        inp.goals = vec![GoalFrom { from_day: "2026-12-07".into(), goal: 3 }];
        inp.goal_days = vec![GoalDay { day: "2026-12-08".into(), goal: 1 }];
        assert_eq!(standing(inp).unwrap().goal_today, 1);
    }

    #[test]
    fn verschobene_aufgabe_laesst_den_tag_frei() {
        let mut inp = input("2026-12-09");
        inp.tasks[0].rules[0].rule.kind = RepeatKind::Once;
        inp.tasks[0].done.clear();
        inp.tasks[0].aways = vec![Away { from_day: "2026-12-09".into(), to_day: Some("2026-12-11".into()) }];
        assert!(matches!(standing(inp).unwrap().today, DayStatus::Free));
    }

    #[test]
    fn bei_bedarf_ueber_die_ganze_kette() {
        let now = 1_796_709_600_000;
        let chain = |max: Option<f32>| {
            let old = MedFacts { deleted_day: Some("2026-12-08".into()), ..med() };
            let new = MedFacts {
                id: "n".into(),
                start_day: "2026-12-08".into(),
                slots: vec![],
                intakes: vec![],
                restart_of: Some("m".into()),
                max_in_24h: max,
                ..med()
            };
            vec![old, new]
        };
        let card = as_needed(chain(Some(2.0)), "n".into(), now + 1).unwrap().unwrap();
        assert_eq!((card.last_ms, card.pieces, card.reached), (Some(now), Some(1.0), Some(false)));
        assert_eq!(as_needed_over(chain(Some(2.0)), "n".into(), now + 1, 1.0), Ok(Some(false)));
        assert_eq!(as_needed_over(chain(Some(2.0)), "n".into(), now + 1, 1.5), Ok(Some(true)));
        assert_eq!(as_needed_over(chain(None), "n".into(), now + 1, 1.0), Ok(None));
        assert!(as_needed(chain(None), "weg".into(), now).unwrap().is_none());
        assert_eq!(pieces_left(med(), now), Ok(Some(9.0)));
    }

    #[test]
    fn ungueltiger_tag() {
        assert_eq!(standing(input("2026-13-01")).err().unwrap(), "ungültiger Tag: 2026-13-01");
    }
}
