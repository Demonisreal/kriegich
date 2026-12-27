use std::collections::BTreeMap;
use std::collections::btree_map::Entry;
use std::mem::replace;

use chrono::{DateTime, Days, NaiveDate, NaiveTime, TimeDelta, Timelike, Utc};
use chrono_tz::Tz;

use crate::{local_day, to_utc};

const BACK_DAYS: u64 = 30;
const EVERY: TimeDelta = TimeDelta::hours(1);
const EVERY_MISSING: TimeDelta = TimeDelta::minutes(10);
const PAUSE: TimeDelta = TimeDelta::hours(2);
const NAP_UNDER: TimeDelta = TimeDelta::hours(3);
const NAP_HOURS: std::ops::Range<u32> = 10..20;
const EVENING_HOUR: u32 = 18;
// der späteste Teil beginnt vor 20:00 und dauert keine drei Stunden
const EVENING_OVER: u32 = 23;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WatchSession {
    pub start: DateTime<Utc>,
    pub end: DateTime<Utc>,
    /// Ob die Quelle Schlafphasen mitliefert.
    pub staged: bool,
    pub awake: Vec<(DateTime<Utc>, DateTime<Utc>)>,
}

impl WatchSession {
    fn len(&self) -> TimeDelta {
        self.end - self.start
    }

    fn awake(&self) -> TimeDelta {
        self.awake.iter().map(|&(from, to)| (to.min(self.end) - from.max(self.start)).max(TimeDelta::zero())).sum()
    }

    fn overlaps(&self, other: &WatchSession) -> bool {
        self.start < other.end && other.start < self.end
    }

    fn is_nap(&self, tz: Tz) -> bool {
        day_nap(self.start, self.end, tz)
    }
}

/// Auf ganze Minuten, `minutes` ist genau die Zeit im Bett ohne `awake_min`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WatchNight {
    pub day: NaiveDate,
    pub bed_at: DateTime<Utc>,
    pub up_at: DateTime<Utc>,
    pub minutes: u32,
    pub awake_min: u32,
    /// Die einzelnen Sitzungen, falls es mehrere sind.
    pub parts: Vec<WatchNap>,
}

/// Schlaf neben der Nacht seines Tages, `minutes` ohne die Wachzeiten.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WatchNap {
    pub day: NaiveDate,
    pub start: DateTime<Utc>,
    pub end: DateTime<Utc>,
    pub minutes: u32,
    /// Liegt in einer Pause der Nacht, die dort als wach zählt.
    pub in_pause: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WatchSleep {
    pub nights: Vec<WatchNight>,
    pub naps: Vec<WatchNap>,
}

/// `today_known`: die Nacht von heute ist schon da. Liegt `last` in der Zukunft, wurde die Uhr gestellt.
pub fn watch_due(now: DateTime<Utc>, last: Option<DateTime<Utc>>, today_known: bool) -> bool {
    let every = if today_known { EVERY } else { EVERY_MISSING };
    last.is_none_or(|at| at > now || now - at >= every)
}

/// Ab wann gelesen wird und welcher Tag davon der erste ist, der ganz im Fenster liegt.
pub fn watch_window(
    now: DateTime<Utc>,
    tz: Tz,
    day_start: NaiveTime,
) -> (DateTime<Utc>, NaiveDate) {
    // immer ganz, Samsung Health reicht ältere Nächte manchmal erst Tage später nach
    let first = local_day(now, tz, day_start) - Days::new(BACK_DAYS - 2);
    let from = to_utc(tz, (first - Days::new(1)).and_time(day_start));
    // ältere Einträge gibt Health Connect ohne Zusatzrecht nicht her
    (from.max(now - TimeDelta::days(BACK_DAYS as i64)), first)
}

/// Höchstens eine Nacht je App-Tag, ab `first` und bis zum App-Tag von `now`. Aller übrige Schlaf sind Nickerchen.
pub fn watch_sleep(
    sessions: &[WatchSession],
    tz: Tz,
    day_start: NaiveTime,
    first: NaiveDate,
    now: DateTime<Utc>,
) -> WatchSleep {
    let today = local_day(now, tz, day_start);
    let at_night = blocks(one_source(sessions, |s| !s.is_nap(tz)));
    let in_night = |s: &WatchSession| at_night.iter().any(|b| s.start < b[b.len() - 1].end && b[0].start < s.end);
    let asleep = |s: &WatchSession| at_night.iter().flatten().any(|part| part.overlaps(s));
    let (in_pause, alone): (Vec<_>, Vec<_>) =
        one_source(sessions, |s| s.is_nap(tz) && !asleep(s)).into_iter().partition(|s| in_night(s));
    // getrennt, sonst zöge ein Schlaf vor 18:00 den danach auf den falschen Tag
    let (evening, by_day): (Vec<_>, Vec<_>) =
        alone.into_iter().partition(|s| s.start.with_timezone(&tz).hour() >= EVENING_HOUR);

    let read = |sleeps: Vec<Vec<&WatchSession>>| -> Vec<WatchNight> {
        sleeps
            .iter()
            .map(|part| to_night(part, tz, day_start))
            .filter(|n| (first..=today).contains(&n.day) && n.minutes > 0)
            .collect()
    };
    let (mut nights, mut rest) = longest(read(at_night));
    let paused: Vec<_> = in_pause.iter().map(|s| to_night(&[s], tz, day_start)).filter(|p| p.minutes > 0).collect();
    // der Tag kommt von der Nacht, sonst zählte es ab 18:00 zum nächsten
    let within = |n: &WatchNight, in_pause: bool| -> Vec<WatchNap> {
        let inside = paused.iter().filter(|p| n.bed_at <= p.bed_at && p.bed_at < n.up_at);
        inside.map(|p| WatchNap { day: n.day, in_pause, ..to_nap(p.clone()) }).collect()
    };
    let mut naps: Vec<_> = nights.values().flat_map(|n| within(n, true)).collect();
    naps.extend(rest.iter().flat_map(|n| within(n, false)));
    // früh am Abend eingeschlafen und danach nicht mehr: eine kurze Nacht
    let (short, spare) = longest(read(blocks(evening)));
    for (day, night) in short {
        match nights.entry(day) {
            Entry::Vacant(free) => _ = free.insert(night),
            Entry::Occupied(_) => rest.push(night),
        }
    }
    rest.extend(spare);
    rest.extend(read(by_day.into_iter().map(|s| vec![s]).collect()));
    // jede Sitzung für sich, sonst nähme „Zählt nicht“ den Schlaf danach mit weg
    naps.extend(rest.into_iter().flat_map(|n| if n.parts.is_empty() { vec![to_nap(n)] } else { n.parts }));
    naps.sort_by_key(|n| n.start);
    WatchSleep { nights: nights.into_values().collect(), naps }
}

/// Kurzer Schlaf am Tag oder frühen Abend, alles andere gehört zu einer Nacht.
pub fn day_nap(from: DateTime<Utc>, till: DateTime<Utc>, tz: Tz) -> bool {
    till - from < NAP_UNDER && NAP_HOURS.contains(&from.with_timezone(&tz).hour())
}

/// Ob es nur Schlaf am frühen Abend war, der die Nacht vertritt, bis eine echte kommt.
pub fn evening_only(bed_at: DateTime<Utc>, up_at: DateTime<Utc>, tz: Tz) -> bool {
    let (bed, up) = (bed_at.with_timezone(&tz), up_at.with_timezone(&tz));
    (EVENING_HOUR..NAP_HOURS.end).contains(&bed.hour()) && bed.date_naive() == up.date_naive() && up.hour() < EVENING_OVER
}

fn to_nap(n: WatchNight) -> WatchNap {
    WatchNap { day: n.day, start: n.bed_at, end: n.up_at, minutes: n.minutes, in_pause: false }
}

// je Tag der längste Schlaf, dahinter alle anderen
fn longest(all: Vec<WatchNight>) -> (BTreeMap<NaiveDate, WatchNight>, Vec<WatchNight>) {
    let mut nights = BTreeMap::<NaiveDate, WatchNight>::new();
    let mut rest = Vec::new();
    for night in all {
        match nights.get_mut(&night.day) {
            Some(n) if n.minutes < night.minutes => rest.push(replace(n, night)),
            Some(_) => rest.push(night),
            None => {
                nights.insert(night.day, night);
            }
        }
    }
    (nights, rest)
}

// derselbe Schlaf aus zwei Apps zählt nur einmal
fn one_source(sessions: &[WatchSession], fits: impl Fn(&WatchSession) -> bool) -> Vec<&WatchSession> {
    let mut all: Vec<_> = sessions.iter().filter(|s| s.start < s.end && fits(s)).collect();
    // ist der Akku der Uhr nachts leer, endet ihre Sitzung mitten im Schlaf
    let cut_off = |s: &WatchSession| sessions.iter().any(|o| o.overlaps(s) && s.len() * 2 < o.len());
    all.sort_by_key(|s| (!s.staged || cut_off(s), -s.len(), s.start));
    let mut kept: Vec<&WatchSession> = Vec::new();
    for s in all {
        if !kept.iter().any(|k| k.overlaps(s)) {
            kept.push(s);
        }
    }
    kept.sort_by_key(|s| s.start);
    kept
}

fn blocks(sessions: Vec<&WatchSession>) -> Vec<Vec<&WatchSession>> {
    let mut nights: Vec<Vec<&WatchSession>> = Vec::new();
    for s in sessions {
        match nights.last_mut() {
            Some(night) if s.start - night[night.len() - 1].end <= PAUSE => night.push(s),
            _ => nights.push(vec![s]),
        }
    }
    nights
}

fn to_night(part: &[&WatchSession], tz: Tz, day_start: NaiveTime) -> WatchNight {
    let (bed_at, up_at) = (whole_minute(part[0].start), whole_minute(part[part.len() - 1].end));
    let pauses: TimeDelta = part.windows(2).map(|w| w[1].start - w[0].end).sum();
    let awake = pauses + part.iter().map(|s| s.awake()).sum::<TimeDelta>();
    let in_bed = (up_at - bed_at).num_minutes() as u32;
    let awake_min = ((awake.num_seconds() + 30) / 60).min(in_bed.into()) as u32;
    let day = day_of(bed_at, up_at, tz, day_start);
    let parts = if part.len() > 1 {
        let each = part.iter().map(|&s| to_night(&[s], tz, day_start)).filter(|n| n.minutes > 0);
        each.map(|n| WatchNap { day, ..to_nap(n) }).collect()
    } else {
        vec![]
    };
    WatchNight { day, bed_at, up_at, minutes: in_bed - awake_min, awake_min, parts }
}

// abends begonnen ist es die Nacht zum nächsten Morgen, auch wenn Mika vor der Tagesgrenze aufsteht
fn day_of(bed_at: DateTime<Utc>, up_at: DateTime<Utc>, tz: Tz, day_start: NaiveTime) -> NaiveDate {
    let up_day = local_day(up_at, tz, day_start);
    let bed = bed_at.with_timezone(&tz).time();
    if bed.hour() >= EVENING_HOUR || bed < day_start {
        up_day.max(local_day(bed_at, tz, day_start) + Days::new(1))
    } else {
        up_day
    }
}

fn whole_minute(at: DateTime<Utc>) -> DateTime<Utc> {
    at - TimeDelta::seconds(at.timestamp().rem_euclid(60)) - TimeDelta::nanoseconds(at.nanosecond().into())
}

#[cfg(test)]
mod tests {
    use chrono::NaiveDateTime;

    use super::*;

    const BERLIN: Tz = chrono_tz::Europe::Berlin;

    fn four() -> NaiveTime {
        NaiveTime::from_hms_opt(4, 0, 0).unwrap()
    }

    fn day(d: &str) -> NaiveDate {
        d.parse().unwrap()
    }

    fn at(local: &str) -> DateTime<Utc> {
        to_utc(BERLIN, NaiveDateTime::parse_from_str(local, "%Y-%m-%dT%H:%M").unwrap())
    }

    fn plain(start: &str, end: &str) -> WatchSession {
        WatchSession { start: at(start), end: at(end), staged: false, awake: vec![] }
    }

    fn staged(start: &str, end: &str, awake: &[(&str, &str)]) -> WatchSession {
        WatchSession { staged: true, awake: awake.iter().map(|(a, b)| (at(a), at(b))).collect(), ..plain(start, end) }
    }

    fn nights(sessions: &[WatchSession]) -> Vec<WatchNight> {
        nights_at("2027-01-01T12:00", sessions)
    }

    fn nights_at(now: &str, sessions: &[WatchSession]) -> Vec<WatchNight> {
        watch_sleep(sessions, BERLIN, four(), day("2026-01-01"), at(now)).nights
    }

    fn naps(sessions: &[WatchSession]) -> Vec<(String, String, u32)> {
        naps_at("2027-01-01T12:00", sessions)
    }

    fn naps_at(now: &str, sessions: &[WatchSession]) -> Vec<(String, String, u32)> {
        let clock = |at: DateTime<Utc>| at.with_timezone(&BERLIN).format("%H:%M").to_string();
        watch_sleep(sessions, BERLIN, four(), day("2026-01-01"), at(now))
            .naps
            .into_iter()
            .map(|n| (n.day.to_string(), format!("{} {}", clock(n.start), clock(n.end)), n.minutes))
            .collect()
    }

    fn nap(day: &str, clock: &str, minutes: u32) -> (String, String, u32) {
        (day.into(), clock.into(), minutes)
    }

    fn short(sessions: &[WatchSession]) -> Vec<(String, u32, u32)> {
        nights(sessions).into_iter().map(|n| (n.day.to_string(), n.minutes, n.awake_min)).collect()
    }

    #[test]
    fn dauer_ohne_die_wachen_phasen() {
        let s = staged(
            "2026-12-20T23:40",
            "2026-12-21T06:50",
            &[("2026-12-21T02:00", "2026-12-21T02:25"), ("2026-12-21T05:10", "2026-12-21T05:25")],
        );
        assert_eq!(
            nights(&[s]),
            [WatchNight {
                day: day("2026-12-21"),
                bed_at: at("2026-12-20T23:40"),
                up_at: at("2026-12-21T06:50"),
                minutes: 390,
                awake_min: 40,
                parts: vec![],
            }]
        );
    }

    #[test]
    fn ohne_phasen_zaehlt_die_ganze_sitzung() {
        assert_eq!(short(&[plain("2026-12-20T23:40", "2026-12-21T06:50")]), [("2026-12-21".into(), 430, 0)]);
        assert_eq!(short(&[]), []);
        assert_eq!(short(&[plain("2026-12-21T06:50", "2026-12-21T06:50")]), []);
    }

    #[test]
    fn nur_wach_ist_keine_nacht() {
        let s = staged("2026-12-20T23:00", "2026-12-21T06:00", &[("2026-12-20T22:00", "2026-12-21T07:00")]);
        assert_eq!(short(&[s]), []);
    }

    #[test]
    fn abends_begonnen_zaehlt_zum_kommenden_morgen() {
        let days = |start: &str, end: &str| short(&[plain(start, end)])[0].0.clone();
        for end in ["2026-12-21T03:30", "2026-12-21T03:59", "2026-12-21T04:00"] {
            assert_eq!(days("2026-12-20T22:00", end), "2026-12-21", "{end}");
        }
        assert_eq!(days("2026-12-20T18:00", "2026-12-20T23:30"), "2026-12-21");
        assert_eq!(days("2026-12-21T03:59", "2026-12-21T10:00"), "2026-12-21");
        assert_eq!(days("2026-12-21T04:00", "2026-12-21T10:00"), "2026-12-21");
        // vor 18:00 begonnen entscheidet das Ende
        assert_eq!(days("2026-12-20T17:59", "2026-12-21T03:59"), "2026-12-20");
        assert_eq!(days("2026-12-20T17:59", "2026-12-21T04:00"), "2026-12-21");
        // wach vor der Grenze, danach weitergeschlafen: eine Nacht am neuen Tag
        let early = [plain("2026-12-20T19:30", "2026-12-21T02:00"), plain("2026-12-21T02:30", "2026-12-21T07:00")];
        assert_eq!(short(&early[..1])[0].0, "2026-12-21");
        assert_eq!(short(&early), [("2026-12-21".into(), 660, 30)]);
        let split = [plain("2026-12-20T22:00", "2026-12-21T03:30"), plain("2026-12-21T04:30", "2026-12-21T08:00")];
        assert_eq!(short(&split), [("2026-12-21".into(), 540, 60)]);
    }

    #[test]
    fn ein_abend_verdraengt_nie_die_nacht_davor() {
        let sofa = plain("2026-12-20T20:30", "2026-12-20T22:00");
        let short_night = plain("2026-12-21T01:10", "2026-12-21T03:50");
        assert_eq!(short(&[sofa, short_night]), [("2026-12-21".into(), 160, 0)]);
    }

    #[test]
    fn die_kommende_nacht_wartet_auf_ihren_tag() {
        let first = plain("2026-12-20T22:00", "2026-12-21T03:30");
        assert_eq!(nights_at("2026-12-21T03:35", std::slice::from_ref(&first)), []);
        assert_eq!(nights_at("2026-12-21T03:59", std::slice::from_ref(&first)), []);
        assert_eq!(nights_at("2026-12-21T04:00", &[first])[0].day, day("2026-12-21"));
    }

    #[test]
    fn schichtschlaf_am_tag_zaehlt_zu_seinem_tag() {
        let after_shift = plain("2026-12-21T07:30", "2026-12-21T14:30");
        let next_night = plain("2026-12-21T22:30", "2026-12-22T06:00");
        assert_eq!(
            short(&[after_shift, next_night]),
            [("2026-12-21".into(), 420, 0), ("2026-12-22".into(), 450, 0)]
        );
        // vor der Nachtschicht geschlafen
        assert_eq!(short(&[plain("2026-12-21T13:00", "2026-12-21T20:30")])[0].0, "2026-12-21");
    }

    #[test]
    fn zwei_quellen_zaehlen_nicht_doppelt() {
        let watch = staged("2026-12-20T23:40", "2026-12-21T06:50", &[("2026-12-21T02:00", "2026-12-21T02:40")]);
        let phone = plain("2026-12-20T23:00", "2026-12-21T07:30");
        for both in [[watch.clone(), phone.clone()], [phone.clone(), watch.clone()]] {
            assert_eq!(short(&both), [("2026-12-21".into(), 390, 40)]);
        }
        // ohne Phasen gilt die längere, und genau dieselbe zweimal ist eine
        let shorter = plain("2026-12-20T23:40", "2026-12-21T06:50");
        assert_eq!(short(&[shorter.clone(), phone])[0].1, 510);
        assert_eq!(short(&[shorter.clone(), shorter])[0].1, 430);
    }

    #[test]
    fn eine_kurze_sitzung_mit_phasen_schlaegt_nicht_die_ganze_nacht() {
        let whole = plain("2026-12-20T23:00", "2026-12-21T07:00");
        let cut = |end: &str| staged("2026-12-20T23:00", end, &[]);
        assert_eq!(short(&[cut("2026-12-21T01:00"), whole.clone()])[0].1, 480);
        assert_eq!(short(&[cut("2026-12-21T02:59"), whole.clone()])[0].1, 480);
        assert_eq!(short(&[cut("2026-12-21T03:00"), whole])[0].1, 240);
    }

    #[test]
    fn hoechstens_zwei_stunden_pause_in_einer_nacht() {
        let first = plain("2026-12-20T23:00", "2026-12-21T02:00");
        let near = plain("2026-12-21T04:00", "2026-12-21T07:00");
        assert_eq!(short(&[near, first.clone()]), [("2026-12-21".into(), 360, 120)]);
        let far = plain("2026-12-21T04:01", "2026-12-21T07:01");
        assert_eq!(short(&[first, far]), [("2026-12-21".into(), 180, 0)]);
    }

    #[test]
    fn mittagsschlaf_zaehlt_nicht_zur_nacht() {
        let night = plain("2026-12-20T23:00", "2026-12-21T07:00");
        let nap = plain("2026-12-21T14:00", "2026-12-21T15:30");
        assert_eq!(short(&[night.clone(), nap.clone()]), [("2026-12-21".into(), 480, 0)]);
        assert_eq!(short(&[nap]), []);
        // auf dem Sofa eingeschlafen, danach ins Bett
        let sofa = plain("2026-12-21T19:59", "2026-12-21T21:30");
        let after = plain("2026-12-21T22:30", "2026-12-22T06:30");
        assert_eq!(nights(&[sofa, after])[0].bed_at, at("2026-12-21T22:30"));
        // eine kurze Nacht bleibt eine Nacht, ein langer Schlaf am Tag auch
        assert_eq!(short(&[plain("2026-12-21T04:00", "2026-12-21T06:00")])[0].1, 120);
        assert_eq!(short(&[plain("2026-12-21T09:59", "2026-12-21T11:00")])[0].1, 61);
        assert_eq!(short(&[plain("2026-12-21T10:00", "2026-12-21T12:59")]), []);
        assert_eq!(short(&[plain("2026-12-21T10:00", "2026-12-21T13:00")])[0].1, 180);
        assert_eq!(short(&[plain("2026-12-21T20:00", "2026-12-21T21:00")])[0].1, 60);
    }

    #[test]
    fn von_zwei_naechten_an_einem_tag_gilt_die_laengere() {
        let night = plain("2026-12-20T23:00", "2026-12-21T07:00");
        let day_sleep = plain("2026-12-21T11:00", "2026-12-21T16:00");
        assert_eq!(short(&[day_sleep, night]), [("2026-12-21".into(), 480, 0)]);
    }

    #[test]
    fn mittagsschlaf_ist_ein_nickerchen_seines_tages() {
        let night = plain("2026-12-20T23:00", "2026-12-21T07:00");
        let noon = staged("2026-12-21T14:00", "2026-12-21T15:30", &[("2026-12-21T14:20", "2026-12-21T14:40")]);
        assert_eq!(naps(&[night.clone(), noon.clone()]), [nap("2026-12-21", "14:00 15:30", 70)]);
        // auch an einem Tag ohne Nacht, und nur wach ist keins
        assert_eq!(naps(&[noon]), [nap("2026-12-21", "14:00 15:30", 70)]);
        let awake = staged("2026-12-21T14:00", "2026-12-21T15:00", &[("2026-12-21T14:00", "2026-12-21T15:00")]);
        assert_eq!(naps(&[night, awake]), []);
    }

    #[test]
    fn der_kuerzere_teil_der_nacht_ist_ein_nickerchen() {
        let first = plain("2026-12-20T22:00", "2026-12-21T00:30");
        let second = plain("2026-12-21T03:00", "2026-12-21T07:00");
        for both in [[first.clone(), second.clone()], [second, first]] {
            assert_eq!(short(&both), [("2026-12-21".into(), 240, 0)]);
            assert_eq!(naps(&both), [nap("2026-12-21", "22:00 00:30", 150)]);
        }
        // Schichtschlaf neben einer längeren Nacht
        let night = plain("2026-12-20T23:00", "2026-12-21T07:00");
        let by_day = plain("2026-12-21T11:00", "2026-12-21T16:00");
        assert_eq!(naps(&[by_day, night]), [nap("2026-12-21", "11:00 16:00", 300)]);
        // gleich lang: der frühere ist die Nacht
        let twins = [plain("2026-12-20T22:00", "2026-12-21T01:00"), plain("2026-12-21T04:00", "2026-12-21T07:00")];
        assert_eq!(naps(&twins), [nap("2026-12-21", "04:00 07:00", 180)]);
    }

    #[test]
    fn abends_auf_dem_sofa_zaehlt_zur_kommenden_nacht() {
        let sofa = plain("2026-12-21T19:59", "2026-12-21T21:30");
        let night = plain("2026-12-21T22:30", "2026-12-22T06:30");
        assert_eq!(naps(&[sofa.clone(), night.clone()]), [nap("2026-12-22", "19:59 21:30", 91)]);
        assert_eq!(short(&[sofa.clone(), night]), [("2026-12-22".into(), 480, 0)]);
        // 17:59 gehört noch zum Tag davor und zieht den späteren Schlaf nicht mit
        let before = plain("2026-12-21T17:59", "2026-12-21T18:40");
        assert_eq!(naps(&[before.clone(), sofa.clone()]), [nap("2026-12-21", "17:59 18:40", 41)]);
        assert_eq!(short(&[before, sofa.clone()]), [("2026-12-22".into(), 91, 0)]);
        // am Abend selbst wartet es auf seinen Tag
        assert_eq!(naps_at("2026-12-21T22:00", std::slice::from_ref(&sofa)), []);
        assert_eq!(nights_at("2026-12-21T22:00", &[sofa]), []);
    }

    #[test]
    fn frueher_abend_ohne_weiteren_schlaf_ist_eine_kurze_nacht() {
        for (from, minutes) in [("2026-12-21T18:00", 170), ("2026-12-21T19:59", 51)] {
            let evening = [plain(from, "2026-12-21T20:50")];
            assert_eq!(short(&evening), [("2026-12-22".into(), minutes, 0)], "{from}");
            assert_eq!(naps(&evening), []);
        }
        // mit kurzer Pause ist es eine Nacht
        let near = [plain("2026-12-21T18:00", "2026-12-21T18:30"), plain("2026-12-21T19:00", "2026-12-21T21:00")];
        assert_eq!(short(&near), [("2026-12-22".into(), 150, 30)]);
        // eine noch so kurze echte Nacht geht vor
        let late = [plain("2026-12-21T19:00", "2026-12-21T21:30"), plain("2026-12-22T01:00", "2026-12-22T02:00")];
        assert_eq!(short(&late), [("2026-12-22".into(), 60, 0)]);
        assert_eq!(naps(&late), [nap("2026-12-22", "19:00 21:30", 150)]);
        let [first, second] = near;
        assert_eq!(
            naps(&[first, second, late[1].clone()]),
            [nap("2026-12-22", "18:00 18:30", 30), nap("2026-12-22", "19:00 21:00", 120)]
        );
        // mittags bleibt es ein Nickerchen, auch ohne Nacht
        assert_eq!(short(&[plain("2026-12-21T17:59", "2026-12-21T20:00")]), []);
    }

    #[test]
    fn nickerchen_zaehlen_nie_doppelt() {
        let watch = staged("2026-12-21T14:00", "2026-12-21T15:00", &[("2026-12-21T14:10", "2026-12-21T14:20")]);
        let phone = plain("2026-12-21T13:50", "2026-12-21T15:10");
        assert_eq!(naps(&[phone, watch.clone(), watch.clone()]), [nap("2026-12-21", "14:00 15:00", 50)]);
        // Teil eines längeren Schlafs
        let long = plain("2026-12-21T13:00", "2026-12-21T17:00");
        assert_eq!(naps(&[watch, long]), []);
        // auch mit kurzer Pause steht jedes für sich, sonst nähme Mika beide weg
        let two = [plain("2026-12-21T12:00", "2026-12-21T12:30"), plain("2026-12-21T13:00", "2026-12-21T13:20")];
        assert_eq!(naps(&two), [nap("2026-12-21", "12:00 12:30", 30), nap("2026-12-21", "13:00 13:20", 20)]);
    }

    #[test]
    fn in_der_pause_einer_nacht_zaehlt_es_als_nickerchen() {
        let got = |sessions: &[WatchSession]| {
            let slept = watch_sleep(sessions, BERLIN, four(), day("2026-01-01"), at("2027-01-01T12:00"));
            slept.naps.iter().map(|n| (n.day.to_string(), n.minutes, n.in_pause)).collect::<Vec<_>>()
        };
        let around = [plain("2026-12-21T05:00", "2026-12-21T10:30"), plain("2026-12-21T12:15", "2026-12-21T16:00")];
        let between = plain("2026-12-21T11:00", "2026-12-21T12:00");
        let all = [around[0].clone(), between, around[1].clone()];
        // die Nacht bleibt, wie sie ist, die Pause steht in ihr als wach
        assert_eq!(short(&all), [("2026-12-21".into(), 555, 105)]);
        assert_eq!(got(&all), [("2026-12-21".into(), 60, true)]);
        // auch ab 18:00 gehört es zu seiner Nacht und wird selbst keine
        let late = [
            plain("2026-12-21T14:00", "2026-12-21T17:30"),
            plain("2026-12-21T18:15", "2026-12-21T18:45"),
            plain("2026-12-21T19:20", "2026-12-21T23:20"),
        ];
        assert_eq!(short(&late), [("2026-12-21".into(), 450, 110)]);
        assert_eq!(got(&late), [("2026-12-21".into(), 30, true)]);
        // ist der Schlaf drumherum selbst nur ein Nickerchen, liegt es in keiner Nacht
        let night = plain("2026-12-20T18:30", "2026-12-21T04:30");
        let later = plain("2026-12-21T08:00", "2026-12-21T10:30");
        let nested = [night, later, all[1].clone(), all[2].clone()];
        assert_eq!(got(&nested), [150, 60, 225].map(|minutes| ("2026-12-21".into(), minutes, false)));
    }

    #[test]
    fn eine_nacht_kennt_ihre_teile() {
        let parts = |sessions: &[WatchSession]| {
            nights(sessions)[0].parts.iter().map(|p| (p.start, p.end, p.minutes)).collect::<Vec<_>>()
        };
        let (from, till) = ("2026-12-21T23:00", "2026-12-22T02:00");
        let first = staged(from, till, &[(from, "2026-12-21T23:10")]);
        let rest = plain("2026-12-22T03:00", "2026-12-22T07:00");
        assert_eq!(parts(std::slice::from_ref(&first)), []);
        assert_eq!(parts(&[first, rest.clone()]), [(at(from), at(till), 170), (rest.start, rest.end, 240)]);
    }

    #[test]
    fn nur_kurz_am_fruehen_abend() {
        let only = |from: &str, to: &str| evening_only(at(from), at(to), BERLIN);
        assert!(only("2026-12-21T19:00", "2026-12-21T20:00"));
        // auch aus mehreren Teilen
        assert!(only("2026-12-21T18:10", "2026-12-21T21:30"));
        assert!(only("2026-12-21T18:00", "2026-12-21T22:59"));
        assert!(!only("2026-12-21T18:00", "2026-12-21T23:00"));
        assert!(!only("2026-12-21T19:00", "2026-12-22T06:00"));
        assert!(!only("2026-12-21T17:59", "2026-12-21T19:00"));
        assert!(!only("2026-12-21T20:00", "2026-12-21T21:00"));
    }

    #[test]
    fn nickerchen_ueber_die_zeitumstellung_und_am_rand() {
        // im Oktober ist der Abend davor schon der Tag der Umstellung
        let sofa = plain("2026-10-24T19:00", "2026-10-24T20:00");
        let night = plain("2026-10-24T23:00", "2026-10-25T07:00");
        assert_eq!(naps(&[sofa.clone(), night]), [nap("2026-10-25", "19:00 20:00", 60)]);
        let late = [plain("2026-03-28T21:00", "2026-03-28T23:30"), plain("2026-03-29T03:00", "2026-03-29T07:00")];
        assert_eq!(naps(&late), [nap("2026-03-29", "21:00 23:30", 150)]);
        let noon = [plain("2026-12-19T13:00", "2026-12-19T14:00"), plain("2026-12-20T13:00", "2026-12-20T14:00")];
        let got = watch_sleep(&noon, BERLIN, four(), day("2026-12-20"), at("2026-12-20T18:00")).naps;
        assert_eq!(got.iter().map(|n| n.day).collect::<Vec<_>>(), [day("2026-12-20")]);
    }

    #[test]
    fn zeitumstellung() {
        // im März fehlt die Stunde, im Oktober gibt es sie zweimal
        assert_eq!(short(&[plain("2026-03-28T23:00", "2026-03-29T07:00")]), [("2026-03-29".into(), 420, 0)]);
        assert_eq!(short(&[plain("2026-10-24T23:00", "2026-10-25T07:00")]), [("2026-10-25".into(), 540, 0)]);
        // vor 04:00 zu Ende: 23:00 bis 03:30 sind im März 210 Minuten, im Oktober 330
        assert_eq!(short(&[plain("2026-03-28T23:00", "2026-03-29T03:30")]), [("2026-03-29".into(), 210, 0)]);
        assert_eq!(short(&[plain("2026-10-24T23:00", "2026-10-25T03:30")]), [("2026-10-25".into(), 330, 0)]);
        // in der doppelten Stunde eingeschlafen, zweites 02:30
        let mut second = plain("2026-10-25T02:30", "2026-10-25T08:00");
        second.start += TimeDelta::hours(1);
        assert_eq!(short(&[second]), [("2026-10-25".into(), 330, 0)]);
        // nur der Tag der Umstellung ist 23 oder 25 Stunden lang, die Nacht wartet bis 04:00 Ortszeit
        for (bed, up, day) in [
            ("2026-03-28T22:00", "2026-03-29T03:30", "2026-03-29"),
            ("2026-10-24T22:00", "2026-10-25T03:30", "2026-10-25"),
        ] {
            assert_eq!(nights_at(&format!("{day}T03:59"), &[plain(bed, up)]), []);
            assert_eq!(nights_at(&format!("{day}T04:00"), &[plain(bed, up)])[0].day.to_string(), day);
        }
    }

    #[test]
    fn sekunden_fallen_weg_und_die_rechnung_geht_auf() {
        let mut s = staged("2026-12-20T23:40", "2026-12-21T06:50", &[]);
        s.start += TimeDelta::milliseconds(59_999);
        s.end += TimeDelta::seconds(31);
        s.awake = vec![(at("2026-12-21T02:00"), at("2026-12-21T02:01") + TimeDelta::seconds(30))];
        let n = &nights(&[s])[0];
        assert_eq!((n.bed_at, n.up_at), (at("2026-12-20T23:40"), at("2026-12-21T06:50")));
        assert_eq!((n.minutes, n.awake_min), (428, 2));
    }

    #[test]
    fn angeschnittene_tage_am_rand_fehlen() {
        let s = [plain("2026-12-18T23:00", "2026-12-19T07:00"), plain("2026-12-19T23:00", "2026-12-20T07:00")];
        let got = watch_sleep(&s, BERLIN, four(), day("2026-12-20"), at("2026-12-20T08:00")).nights;
        assert_eq!(got.iter().map(|n| n.day).collect::<Vec<_>>(), [day("2026-12-20")]);
    }

    #[test]
    fn fenster_ueber_dreissig_tage() {
        let now = at("2026-12-22T08:00");
        assert_eq!(watch_window(now, BERLIN, four()), (at("2026-11-23T04:00"), day("2026-11-24")));
    }

    #[test]
    fn fenster_nie_aelter_als_dreissig_tage() {
        // 03:59 vor der Grenze, dazwischen die lange Nacht im Oktober
        let now = at("2026-11-10T03:59");
        let (from, first) = watch_window(now, BERLIN, four());
        assert_eq!((from, first), (now - TimeDelta::days(30), day("2026-10-12")));
    }

    #[test]
    fn gedrosselt_bis_die_nacht_da_ist() {
        let now = at("2026-12-22T08:00");
        let due = |min: i64, known| watch_due(now, Some(now - TimeDelta::minutes(min)), known);
        assert!(watch_due(now, None, true));
        assert_eq!((due(9, false), due(10, false)), (false, true));
        assert_eq!((due(59, true), due(60, true)), (false, true));
        assert!(due(-1, true));
    }
}
