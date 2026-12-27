use chrono::{DateTime, Days, NaiveDate, NaiveTime, TimeDelta, Timelike, Utc};
use chrono_tz::Tz;

use crate::{clock, local_day, to_utc, wake};

const BED_UNTIL_HOUR: u32 = 10;
const RING_BEFORE: TimeDelta = TimeDelta::hours(4);
const EXTRA_AHEAD: TimeDelta = TimeDelta::days(7);
const ROW_MIN: u16 = 18 * 60;
const PACK_MIN: u16 = 19 * 60 + 30;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Trip {
    pub id: String,
    pub at: DateTime<Utc>,
    pub way: u16,
    pub ready: u16,
    pub breakfast: u16,
    pub buffer: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Steps {
    pub start: DateTime<Utc>,
    pub breakfast: Option<DateTime<Utc>>,
    pub leave: DateTime<Utc>,
    pub from_bed: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WakeFit {
    None,
    Fits(DateTime<Utc>),
    Late(DateTime<Utc>),
}

/// Ein Wecker genau zum Aufstehen, `day` ist der Kalendertag, an dem er klingelt.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Extra {
    pub day: NaiveDate,
    pub time_min: u16,
    pub too_close: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TripRow {
    pub id: String,
    pub leave: DateTime<Utc>,
    pub tomorrow: bool,
}

pub fn steps(trip: &Trip, tz: Tz) -> Steps {
    let before = |at: DateTime<Utc>, min: u16| at - TimeDelta::minutes(min.into());
    let leave = before(before(trip.at, trip.buffer), trip.way);
    let breakfast = before(leave, trip.breakfast);
    let start = before(breakfast, trip.ready);
    Steps {
        start,
        breakfast: (trip.breakfast > 0).then_some(breakfast),
        leave,
        from_bed: start.with_timezone(&tz).hour() < BED_UNTIL_HOUR,
    }
}

pub fn wake_fit(steps: &Steps, slots: &[wake::Slot]) -> WakeFit {
    let rings = slots.iter().map(|s| s.at);
    match rings.filter(|at| steps.start - RING_BEFORE <= *at && *at < steps.leave).min() {
        None => WakeFit::None,
        Some(at) if at <= steps.start => WakeFit::Fits(at),
        Some(at) => WakeFit::Late(at),
    }
}

/// Nur für das Aufstehen am Morgen und höchstens sieben Tage vorher, so weit reicht auch der Satz zum Wecker.
pub fn extra(steps: &Steps, now: DateTime<Utc>, tz: Tz) -> Option<Extra> {
    if !steps.from_bed || steps.start <= now || steps.start - now > EXTRA_AHEAD {
        return None;
    }
    let local = steps.start.with_timezone(&tz);
    let (day, time_min) = (local.date_naive(), (local.hour() * 60 + local.minute()) as u16);
    // in der doppelten Stunde klingelt er schon beim ersten Mal
    let rings = to_utc(tz, day.and_time(clock(time_min)));
    Some(Extra { day, time_min, too_close: rings - now <= TimeDelta::minutes(1) })
}

fn evening_before(steps: &Steps, tz: Tz, min: u16) -> DateTime<Utc> {
    let eve = steps.start.with_timezone(&tz).date_naive() - Days::new(1);
    to_utc(tz, eve.and_time(clock(min)))
}

pub fn pack_at(steps: &Steps, tz: Tz) -> DateTime<Utc> {
    evening_before(steps, tz, PACK_MIN)
}

pub fn trip_row(trips: &[Trip], now: DateTime<Utc>, tz: Tz, day_start: NaiveTime) -> Option<TripRow> {
    let (leave, id) = trips
        .iter()
        .map(|t| (steps(t, tz), &t.id))
        .filter(|(s, _)| now < s.leave && evening_before(s, tz, ROW_MIN) <= now)
        .map(|(s, id)| (s.leave, id))
        .min()?;
    let tomorrow = local_day(leave, tz, day_start) > local_day(now, tz, day_start);
    Some(TripRow { id: id.clone(), leave, tomorrow })
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(default = "berlin")]
        tz: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        Steps(CaseTrip),
        WakeFit(FitArgs),
        PackAt(CaseTrip),
        TripRow(RowArgs),
        Extra(ExtraArgs),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseTrip {
        #[serde(default)]
        id: String,
        at: String,
        way: u16,
        ready: u16,
        breakfast: u16,
        buffer: u16,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct FitArgs {
        trip: CaseTrip,
        slots: Vec<CaseSlot>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseSlot {
        at: String,
        #[serde(default = "once")]
        count: u16,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct RowArgs {
        now: String,
        trips: Vec<CaseTrip>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ExtraArgs {
        now: String,
        trip: CaseTrip,
    }

    fn berlin() -> String {
        BERLIN.name().into()
    }

    fn once() -> u16 {
        1
    }

    fn at(s: &str) -> DateTime<Utc> {
        s.parse().unwrap_or_else(|_| panic!("keine Zeit: {s}"))
    }

    impl CaseTrip {
        fn to_trip(&self) -> Trip {
            Trip {
                id: self.id.clone(),
                at: at(&self.at),
                way: self.way,
                ready: self.ready,
                breakfast: self.breakfast,
                buffer: self.buffer,
            }
        }
    }

    fn slot(at: DateTime<Utc>, count: u16) -> wake::Slot {
        wake::Slot { alarm_id: "w".into(), target_id: "t".into(), at, escape_min: 5, count, gap_min: 10 }
    }

    fn run(call: Call, tz: Tz) -> Value {
        let shown = |at: DateTime<Utc>| at.with_timezone(&tz).to_rfc3339();
        match call {
            Call::Steps(t) => {
                let s = steps(&t.to_trip(), tz);
                json!({
                    "start": shown(s.start),
                    "breakfast": s.breakfast.map(shown),
                    "leave": shown(s.leave),
                    "from_bed": s.from_bed,
                })
            }
            Call::WakeFit(a) => {
                let slots: Vec<wake::Slot> = a.slots.iter().map(|s| slot(at(&s.at), s.count)).collect();
                match wake_fit(&steps(&a.trip.to_trip(), tz), &slots) {
                    WakeFit::None => Value::Null,
                    WakeFit::Fits(ring) => json!({ "fits": shown(ring) }),
                    WakeFit::Late(ring) => json!({ "late": shown(ring) }),
                }
            }
            Call::PackAt(t) => shown(pack_at(&steps(&t.to_trip(), tz), tz)).into(),
            Call::Extra(a) => extra(&steps(&a.trip.to_trip(), tz), at(&a.now), tz)
                .map(|x| json!({ "day": x.day.to_string(), "time_min": x.time_min, "too_close": x.too_close }))
                .into(),
            Call::TripRow(a) => {
                let trips: Vec<Trip> = a.trips.iter().map(CaseTrip::to_trip).collect();
                trip_row(&trips, at(&a.now), tz, clock(4 * 60))
                    .map(|r| json!({ "id": r.id, "leave": shown(r.leave), "tomorrow": r.tomorrow }))
                    .into()
            }
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/trip");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 62);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, tz, call, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(call, tz.parse().unwrap());
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    fn trip(id: &str, from: &str) -> Trip {
        Trip { id: id.into(), at: at(from), way: 25, ready: 45, breakfast: 20, buffer: 10 }
    }

    #[test]
    fn reihenfolge_der_eingabe_ist_egal() {
        let now = at("2026-12-22T19:00:00+01:00");
        let trips = [
            trip("b", "2026-12-23T10:00:00+01:00"),
            trip("a", "2026-12-23T10:00:00+01:00"),
            trip("c", "2026-12-23T12:00:00+01:00"),
        ];
        let turned: Vec<Trip> = trips.iter().rev().cloned().collect();
        let row = trip_row(&trips, now, BERLIN, clock(4 * 60)).unwrap();
        assert_eq!(row.id, "a");
        assert_eq!(trip_row(&turned, now, BERLIN, clock(4 * 60)), Some(row));
    }

    #[test]
    fn riesige_minuten_und_ferne_jahre_ohne_absturz() {
        for from in ["0001-01-01T00:00:00Z", "2028-02-29T00:00:00Z", "9999-12-31T23:59:59Z"] {
            let most = u16::MAX;
            let far = Trip { id: "x".into(), at: at(from), way: most, ready: most, breakfast: most, buffer: most };
            let got = steps(&far, BERLIN);
            assert_eq!((far.at - got.start).num_minutes(), 4 * i64::from(most));
            assert!(pack_at(&got, BERLIN) < got.start);
            assert_eq!(wake_fit(&got, &[]), WakeFit::None);
            trip_row(&[far], at("2026-12-22T12:00:00Z"), BERLIN, clock(4 * 60));
        }
    }

    #[test]
    fn zeile_ist_ab_achtzehn_uhr_bis_zum_losgehen_durchgehend_da() {
        let trips = [trip("a", "2027-01-01T10:00:00+01:00")];
        let from = at("2026-12-31T00:00:00+01:00");
        let seen: Vec<DateTime<Utc>> = (0..48 * 60)
            .map(|m| from + TimeDelta::minutes(m))
            .filter(|now| trip_row(&trips, *now, BERLIN, clock(4 * 60)).is_some())
            .collect();
        assert_eq!(seen[0], at("2026-12-31T18:00:00+01:00"));
        assert_eq!(*seen.last().unwrap(), at("2027-01-01T09:24:00+01:00"));
        assert_eq!(seen.len(), 15 * 60 + 25);
    }
}
