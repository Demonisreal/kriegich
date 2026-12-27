use chrono_tz::Tz;
use domain::trip;

use crate::api::motivation::at;
use crate::api::tag::zone_and_start;
use crate::api::wake::{WakeSlot, from_slots};

/// `at_ms` ist der Termin, die vier Dauern in Minuten zählen von dort rückwärts.
pub struct TripFact {
    pub id: String,
    pub at_ms: i64,
    pub way: u16,
    pub ready: u16,
    pub breakfast: u16,
    pub buffer: u16,
}

/// `pack_ms` ist 19:30 am Abend vor `start_ms`.
pub struct TripSteps {
    pub start_ms: i64,
    pub breakfast_ms: Option<i64>,
    pub leave_ms: i64,
    pub pack_ms: i64,
    pub from_bed: bool,
}

/// `late` heißt, der erste Wecker klingelt erst nach `start_ms`.
pub struct TripRing {
    pub at_ms: i64,
    pub late: bool,
}

/// Ein Wecker genau zu `start_ms`, `day` ist sein Kalendertag.
pub struct TripExtra {
    pub day: String,
    pub time_min: u16,
    pub too_close: bool,
}

pub struct NextTrip {
    pub id: String,
    pub leave_ms: i64,
    pub tomorrow: bool,
}

pub(crate) fn to_trip(t: TripFact) -> Result<trip::Trip, String> {
    Ok(trip::Trip { id: t.id, at: at(t.at_ms)?, way: t.way, ready: t.ready, breakfast: t.breakfast, buffer: t.buffer })
}

pub(crate) fn from_steps(steps: &trip::Steps, tz: Tz) -> TripSteps {
    TripSteps {
        start_ms: steps.start.timestamp_millis(),
        breakfast_ms: steps.breakfast.map(|b| b.timestamp_millis()),
        leave_ms: steps.leave.timestamp_millis(),
        pack_ms: trip::pack_at(steps, tz).timestamp_millis(),
        from_bed: steps.from_bed,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn trip_steps(trip: TripFact, time_zone: String) -> Result<TripSteps, String> {
    let (tz, _) = zone_and_start(&time_zone, 0)?;
    Ok(from_steps(&trip::steps(&to_trip(trip)?, tz), tz))
}

/// `slots` aus `wake_next_slots`, leer heißt: kein Wecker bis zum Losgehen.
#[flutter_rust_bridge::frb(sync)]
pub fn trip_ring(trip: TripFact, slots: Vec<WakeSlot>, time_zone: String) -> Result<Option<TripRing>, String> {
    let (tz, _) = zone_and_start(&time_zone, 0)?;
    Ok(match trip::wake_fit(&trip::steps(&to_trip(trip)?, tz), &from_slots(slots)?) {
        trip::WakeFit::None => None,
        trip::WakeFit::Fits(ring) => Some(TripRing { at_ms: ring.timestamp_millis(), late: false }),
        trip::WakeFit::Late(ring) => Some(TripRing { at_ms: ring.timestamp_millis(), late: true }),
    })
}

/// Null, wenn ein Weg nicht mit dem Aufstehen beginnt, schon läuft oder mehr als sieben Tage weg ist.
#[flutter_rust_bridge::frb(sync)]
pub fn trip_extra(trip: TripFact, now_ms: i64, time_zone: String) -> Result<Option<TripExtra>, String> {
    let (tz, _) = zone_and_start(&time_zone, 0)?;
    Ok(trip::extra(&trip::steps(&to_trip(trip)?, tz), at(now_ms)?, tz)
        .map(|x| TripExtra { day: x.day.to_string(), time_min: x.time_min, too_close: x.too_close }))
}

/// Der Weg für die Zeile auf „Heute“, ab 18:00 am Vorabend bis zum Losgehen.
#[flutter_rust_bridge::frb(sync)]
pub fn next_trip(
    trips: Vec<TripFact>,
    now_ms: i64,
    time_zone: String,
    day_start_min: u32,
) -> Result<Option<NextTrip>, String> {
    let (tz, start) = zone_and_start(&time_zone, day_start_min)?;
    let trips = trips.into_iter().map(to_trip).collect::<Result<Vec<_>, _>>()?;
    Ok(trip::trip_row(&trips, at(now_ms)?, tz, start)
        .map(|r| NextTrip { id: r.id, leave_ms: r.leave.timestamp_millis(), tomorrow: r.tomorrow }))
}

#[cfg(test)]
mod tests {
    use super::*;

    const MIN: i64 = 60_000;
    // 2026-12-08 10:00 in Berlin
    const TEN: i64 = 1_796_720_400_000;

    fn dentist() -> TripFact {
        TripFact { id: "z".into(), at_ms: TEN, way: 25, ready: 45, breakfast: 20, buffer: 10 }
    }

    fn berlin() -> String {
        "Europe/Berlin".into()
    }

    fn ring(min_before: i64) -> WakeSlot {
        WakeSlot {
            alarm_id: "w".into(),
            target_id: "t".into(),
            at_ms: TEN - min_before * MIN,
            escape_min: 5,
            count: 1,
            gap_min: 5,
        }
    }

    #[test]
    fn rueckwaerts_vom_termin() {
        let s = trip_steps(dentist(), berlin()).unwrap();
        assert_eq!((s.start_ms, s.breakfast_ms), (TEN - 100 * MIN, Some(TEN - 55 * MIN)));
        assert_eq!((s.leave_ms, s.from_bed), (TEN - 35 * MIN, true));
        // 19:30 am 7. Dezember
        assert_eq!(s.pack_ms, TEN - (14 * 60 + 30) * MIN);
        let plain = trip_steps(TripFact { breakfast: 0, ..dentist() }, berlin()).unwrap();
        assert_eq!((plain.start_ms, plain.breakfast_ms), (TEN - 80 * MIN, None));
    }

    #[test]
    fn wecker_davor_danach_und_keiner() {
        let fit = |slots| trip_ring(dentist(), slots, berlin()).unwrap().map(|r| (r.at_ms, r.late));
        assert_eq!(fit(vec![]), None);
        assert_eq!(fit(vec![ring(100)]), Some((TEN - 100 * MIN, false)));
        assert_eq!(fit(vec![ring(99)]), Some((TEN - 99 * MIN, true)));
    }

    #[test]
    fn extra_wecker_zum_aufstehen() {
        let extra = |now| trip_extra(dentist(), now, berlin()).unwrap().map(|x| (x.day, x.time_min, x.too_close));
        let start = TEN - 100 * MIN;
        assert_eq!(extra(start - 12 * 60 * MIN), Some(("2026-12-08".into(), 500, false)));
        assert_eq!(extra(start - MIN), Some(("2026-12-08".into(), 500, true)));
        assert_eq!(extra(start), None);
    }

    #[test]
    fn zeile_am_vorabend_und_am_tag() {
        let row = |now| next_trip(vec![dentist()], now, berlin(), 240).unwrap().map(|r| (r.id, r.leave_ms, r.tomorrow));
        let leave = TEN - 35 * MIN;
        assert_eq!(row(TEN - 16 * 60 * MIN), Some(("z".into(), leave, true)));
        assert_eq!(row(TEN - 16 * 60 * MIN - 1), None);
        assert_eq!(row(leave - 1), Some(("z".into(), leave, false)));
        assert_eq!(row(leave), None);
    }

    #[test]
    fn fehler_kommen_als_text_an() {
        assert_eq!(trip_steps(dentist(), "Mond/Krater".into()).err().unwrap(), "unbekannte Zeitzone: Mond/Krater");
        let never = TripFact { at_ms: i64::MAX, ..dentist() };
        assert_eq!(trip_steps(never, berlin()).err().unwrap(), format!("ungültige Zeit: {}", i64::MAX));
    }
}
