use std::sync::LazyLock;

use chrono::{DateTime, NaiveDate, TimeDelta, Timelike, Utc};
use chrono_tz::Tz;
use serde::{Deserialize, Serialize};

use crate::{clock, to_utc};

pub const PACK_V: u8 = 1;
pub const NIGHT: Night = Night { from_min: 22 * 60, to_min: 6 * 60 + 30 };

const DAYS: usize = 7;
const DAY_TIMES: usize = 12;
const SHOWN_TIMES: usize = 4;
const MEAL_CHARS: usize = 40;
const TOMORROW_FROM_HOUR: u32 = 18;
const STILL_SHOWN: TimeDelta = TimeDelta::minutes(30);
const STAMP_AFTER: TimeDelta = TimeDelta::hours(12);
const STALE_AFTER: TimeDelta = TimeDelta::days(7);
const OWN_CHORE: &str = "Eine Sache im Haushalt";

static CHORES: LazyLock<Vec<&str>> = LazyLock::new(|| {
    let Templates { rooms, other } =
        serde_json::from_str(include_str!("../../../app/assets/household/de.json")).unwrap();
    rooms.into_iter().flat_map(|r| [r.chores, r.ideas]).chain([other]).flatten().map(|c| c.title).collect()
});

#[derive(Deserialize)]
struct Templates<'json> {
    #[serde(borrow)]
    rooms: Vec<Room<'json>>,
    other: Vec<Template<'json>>,
}

#[derive(Deserialize)]
struct Room<'json> {
    #[serde(borrow)]
    chores: Vec<Template<'json>>,
    ideas: Vec<Template<'json>>,
}

#[derive(Deserialize)]
struct Template<'json> {
    title: &'json str,
}

/// `shown`: fremder Termin mit Uhrzeit. Sonst zählt der Eintrag nur dafür, dass der Tag nicht frei ist.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Entry {
    pub at: DateTime<Utc>,
    pub shown: bool,
}

#[derive(Debug, Clone, Default)]
pub struct WallFacts {
    /// `None`: kein Kalender gelesen.
    pub entries: Option<Vec<Entry>>,
    pub meals: Vec<(NaiveDate, String)>,
    pub leave: Option<DateTime<Utc>>,
    /// Titel der Haushaltssache von heute, eigene Titel enden an `Chore`.
    pub chore: Option<String>,
    pub spot: Option<(f64, f64)>,
}

#[derive(Debug, Clone, Copy)]
pub struct Show {
    pub events: bool,
    pub weather: bool,
    pub meals: bool,
    pub next: bool,
}

/// Geht über Mitternacht, zweimal dieselbe Zeit heißt keine Nacht.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Night {
    pub from_min: u16,
    pub to_min: u16,
}

impl Night {
    fn covers(self, min: u16) -> bool {
        if self.from_min <= self.to_min {
            (self.from_min..self.to_min).contains(&min)
        } else {
            min >= self.from_min || min < self.to_min
        }
    }
}

/// Platz in den Vorlagen. Jeder andere Titel wird zu `None` und heißt an der Wand „Eine Sache im Haushalt“.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(from = "String", into = "&'static str")]
pub struct Chore(Option<usize>);

impl Chore {
    pub fn title(self) -> &'static str {
        self.0.map_or(OWN_CHORE, |place| CHORES[place])
    }
}

impl From<String> for Chore {
    fn from(title: String) -> Self {
        Self(CHORES.iter().position(|c| *c == title))
    }
}

impl From<Chore> for &'static str {
    fn from(chore: Chore) -> Self {
        chore.title()
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PackDay {
    pub day: String,
    pub times_ms: Vec<i64>,
    pub more: u8,
    pub free: bool,
    pub meal: Option<String>,
}

/// Was versiegelt ans Tablet geht. Freier Text ist nur der Name des Gerichts.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct WallPack {
    pub v: u8,
    pub made_ms: i64,
    pub night: Night,
    pub guest_until_ms: Option<i64>,
    pub days: Vec<PackDay>,
    pub leave_ms: Option<i64>,
    pub chore: Option<Chore>,
    pub chore_day: Option<String>,
    pub spot: Option<(f64, f64)>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Next {
    Leave(i64),
    Chore(Chore),
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct WallView {
    pub night: bool,
    pub picture_only: bool,
    pub unknown: bool,
    pub stale: bool,
    pub stamp_ms: Option<i64>,
    pub times_ms: Vec<i64>,
    pub more: u8,
    pub free: bool,
    pub tomorrow_ms: Vec<i64>,
    pub tomorrow_more: u8,
    pub meal: Option<String>,
    pub next: Option<Next>,
    pub spot: Option<(f64, f64)>,
}

/// Läuft am Handy vor dem Versiegeln.
pub fn pack(
    facts: &WallFacts,
    show: &Show,
    night: Night,
    guest_until: Option<DateTime<Utc>>,
    now: DateTime<Utc>,
    tz: Tz,
) -> WallPack {
    let today = now.with_timezone(&tz).date_naive();
    let chore = facts.chore.clone().filter(|_| show.next).map(Chore::from);
    WallPack {
        v: PACK_V,
        made_ms: now.timestamp_millis(),
        night,
        guest_until_ms: guest_until.map(|until| until.timestamp_millis()),
        days: today.iter_days().take(DAYS).map(|day| pack_day(facts, show, day, tz)).collect(),
        leave_ms: facts.leave.filter(|leave| show.next && *leave > now).map(|leave| leave.timestamp_millis()),
        chore,
        chore_day: chore.map(|_| today.to_string()),
        spot: facts.spot.filter(|_| show.weather),
    }
}

fn pack_day(facts: &WallFacts, show: &Show, day: NaiveDate, tz: Tz) -> PackDay {
    let on_day = |e: &&Entry| e.at.with_timezone(&tz).date_naive() == day;
    let entries: Vec<&Entry> = facts.entries.iter().flatten().filter(on_day).collect();
    let mut times_ms: Vec<i64> =
        entries.iter().filter(|e| show.events && e.shown).map(|e| e.at.timestamp_millis()).collect();
    times_ms.sort_unstable();
    let more = cut(&mut times_ms, DAY_TIMES);
    PackDay {
        day: day.to_string(),
        times_ms,
        more,
        free: show.events && facts.entries.is_some() && entries.is_empty(),
        meal: facts
            .meals
            .iter()
            .find(|(d, _)| show.meals && *d == day)
            .map(|(_, dish)| dish.chars().take(MEAL_CHARS).collect()),
    }
}

/// Kürzt auf `most` und sagt, wie viele wegfielen.
fn cut(times_ms: &mut Vec<i64>, most: usize) -> u8 {
    let over = times_ms.len().saturating_sub(most);
    times_ms.truncate(most);
    over.try_into().unwrap_or(u8::MAX)
}

/// Läuft am Tablet und in der Vorschau. `picture_until` ist „Nur Bild“ am Tablet.
pub fn view(pack: Option<&WallPack>, picture_until: Option<DateTime<Utc>>, now: DateTime<Utc>, tz: Tz) -> WallView {
    let local = now.with_timezone(&tz);
    let min = (local.num_seconds_from_midnight() / 60) as u16;
    if pack.map_or(NIGHT, |p| p.night).covers(min) {
        return WallView { night: true, ..Default::default() };
    }
    let Some(pack) = pack else { return WallView::default() };
    if pack.v != PACK_V {
        return WallView { unknown: true, ..Default::default() };
    }
    let now_ms = now.timestamp_millis();
    let age = TimeDelta::milliseconds(now_ms - pack.made_ms);
    let bare = WallView {
        stamp_ms: (age > STAMP_AFTER).then_some(pack.made_ms),
        spot: pack.spot,
        ..Default::default()
    };
    if age > STALE_AFTER {
        return WallView { stale: true, ..bare };
    }
    if picture_until.is_some_and(|until| now < until) || pack.guest_until_ms.is_some_and(|until| now_ms < until) {
        return WallView { picture_only: true, ..bare };
    }

    let today = local.date_naive();
    let falls_on = |ms: i64, day: NaiveDate| {
        DateTime::from_timestamp_millis(ms).is_some_and(|at| at.with_timezone(&tz).date_naive() == day)
    };
    // nach der Uhr des Tablets, das Handy kann in einer anderen Zone gepackt haben
    let times_on = |day: NaiveDate| -> Vec<i64> {
        pack.days.iter().flat_map(|d| &d.times_ms).copied().filter(|ms| falls_on(*ms, day)).collect()
    };
    let packed = |day: NaiveDate| pack.days.iter().find(|d| d.day == day.to_string());
    let more_on = |day: NaiveDate| packed(day).map_or(0, |d| d.more);

    let mut times_ms = times_on(today);
    let free = times_ms.is_empty() && packed(today).is_some_and(|d| d.free);
    times_ms.retain(|ms| *ms >= now_ms - STILL_SHOWN.num_milliseconds());
    let more = cut(&mut times_ms, SHOWN_TIMES).saturating_add(more_on(today));

    let evening = local.hour() >= TOMORROW_FROM_HOUR;
    let tomorrow = today.succ_opt().filter(|_| evening);
    let mut tomorrow_ms = tomorrow.map(times_on).unwrap_or_default();
    let tomorrow_more = cut(&mut tomorrow_ms, SHOWN_TIMES).saturating_add(tomorrow.map_or(0, more_on));

    let leave = pack.leave_ms.filter(|ms| *ms > now_ms && falls_on(*ms, today)).map(Next::Leave);
    let chore = pack.chore.filter(|_| pack.chore_day == Some(today.to_string())).map(Next::Chore);
    WallView {
        times_ms,
        more,
        free,
        tomorrow_ms,
        tomorrow_more,
        meal: packed(today).and_then(|d| d.meal.clone()),
        next: leave.or(chore),
        ..bare
    }
}

/// So lange gilt „Besuch ist da“.
pub fn night_end(night: Night, now: DateTime<Utc>, tz: Tz) -> DateTime<Utc> {
    let today = now.with_timezone(&tz).date_naive();
    today.iter_days().map(|day| to_utc(tz, day.and_time(clock(night.to_min)))).find(|end| *end > now).unwrap()
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeSet;
    use std::fs;
    use std::path::Path;

    use chrono::TimeZone;
    use chrono_tz::{America, Asia, Europe};
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::{day, local};

    const BERLIN: Tz = Europe::Berlin;
    const ALL: Show = Show { events: true, weather: true, meals: true, next: true };
    const NEVER: Night = Night { from_min: 0, to_min: 0 };

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        call: String,
        args: Args,
        expect: Value,
    }

    #[derive(Deserialize, Default)]
    #[serde(deny_unknown_fields, default)]
    struct Args {
        now: String,
        /// sonst `now`
        made: Option<String>,
        /// at, shown
        entries: Option<Vec<(String, bool)>>,
        meals: Vec<(String, String)>,
        leave: Option<String>,
        chore: Option<String>,
        spot: Option<(f64, f64)>,
        off: Vec<String>,
        night: Option<(u16, u16)>,
        guest_until: Option<String>,
        picture_until: Option<String>,
        v: Option<u8>,
        no_pack: bool,
    }

    fn at(s: &str) -> DateTime<Utc> {
        local(BERLIN, s)
    }

    fn shown(ms: i64) -> Value {
        let at = DateTime::from_timestamp_millis(ms).unwrap();
        json!(at.with_timezone(&BERLIN).format("%Y-%m-%dT%H:%M").to_string())
    }

    fn packed(a: &Args) -> WallPack {
        let facts = WallFacts {
            entries: a
                .entries
                .as_ref()
                .map(|rows| rows.iter().map(|(when, shown)| Entry { at: at(when), shown: *shown }).collect()),
            meals: a.meals.iter().map(|(d, dish)| (day(d), dish.clone())).collect(),
            leave: a.leave.as_deref().map(at),
            chore: a.chore.clone(),
            spot: a.spot,
        };
        let on = |name: &str| !a.off.iter().any(|off| off == name);
        let show = Show { events: on("events"), weather: on("weather"), meals: on("meals"), next: on("next") };
        let made = at(a.made.as_ref().unwrap_or(&a.now));
        let mut pack = pack(&facts, &show, night(a), a.guest_until.as_deref().map(at), made, BERLIN);
        pack.v = a.v.unwrap_or(pack.v);
        pack
    }

    fn night(a: &Args) -> Night {
        a.night.map_or(NIGHT, |(from_min, to_min)| Night { from_min, to_min })
    }

    /// Nur was von der leeren Ansicht abweicht.
    fn view_shown(view: &WallView) -> Value {
        let times = |ms: &[i64]| ms.iter().map(|ms| shown(*ms)).collect::<Value>();
        let all = [
            ("night", json!(view.night)),
            ("picture_only", json!(view.picture_only)),
            ("unknown", json!(view.unknown)),
            ("stale", json!(view.stale)),
            ("stamp", json!(view.stamp_ms.map(shown))),
            ("times", times(&view.times_ms)),
            ("more", json!(view.more)),
            ("free", json!(view.free)),
            ("tomorrow", times(&view.tomorrow_ms)),
            ("tomorrow_more", json!(view.tomorrow_more)),
            ("meal", json!(view.meal)),
            (
                "next",
                match view.next {
                    None => Value::Null,
                    Some(Next::Leave(ms)) => json!({ "leave": shown(ms) }),
                    Some(Next::Chore(chore)) => json!({ "chore": chore.title() }),
                },
            ),
            ("spot", json!(view.spot)),
        ];
        let empty = [Value::Null, json!(false), json!(0), json!([])];
        let differs = all.into_iter().filter(|(_, v)| !empty.contains(v));
        Value::Object(differs.map(|(name, v)| (name.to_string(), v)).collect())
    }

    fn run(call: &str, a: &Args) -> Value {
        match call {
            "view" => {
                let pack = (!a.no_pack).then(|| packed(a));
                view_shown(&view(pack.as_ref(), a.picture_until.as_deref().map(at), at(&a.now), BERLIN))
            }
            "pack" => {
                let WallPack { days, leave_ms, chore, chore_day, spot, .. } = packed(a);
                json!({
                    "meals": days.iter().filter_map(|d| d.meal.as_ref()).collect::<Vec<_>>(),
                    "leave": leave_ms.map(shown),
                    "chore": chore,
                    "chore_day": chore_day,
                    "spot": spot,
                })
            }
            "night_end" => shown(night_end(night(a), at(&a.now), BERLIN).timestamp_millis()),
            other => panic!("kein Aufruf: {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/wall");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 30);

        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, args, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            assert_eq!(run(&call, &args), expect, "{name} ({fall})");
        }
    }

    /// Alles an, zwölf Termine und ein Gericht je Tag.
    fn full(dish: &str, chore: &str) -> WallPack {
        let now = at("2026-12-26T00:00");
        let days = || now.with_timezone(&BERLIN).date_naive().iter_days().take(7);
        let facts = WallFacts {
            entries: Some((0..7 * 24).map(|h| Entry { at: now + TimeDelta::hours(h), shown: true }).collect()),
            meals: days().map(|d| (d, dish.to_string())).collect(),
            leave: Some(at("2026-12-26T09:15")),
            chore: Some(chore.to_string()),
            spot: Some((47.421_066_6, 10.985_363_3)),
        };
        pack(&facts, &ALL, NIGHT, Some(at("2026-12-27T06:30")), now, BERLIN)
    }

    fn fields(json: &Value, path: &str, found: &mut BTreeSet<String>) {
        match json {
            Value::Object(map) => {
                for (name, inner) in map {
                    fields(inner, format!("{path}.{name}").trim_start_matches('.'), found);
                }
            }
            Value::Array(list) if list.iter().any(Value::is_object) => {
                list.iter().for_each(|inner| fields(inner, path, found));
            }
            _ => {
                found.insert(path.to_string());
            }
        }
    }

    #[test]
    fn das_paket_hat_nur_diese_felder() {
        let mut found = BTreeSet::new();
        fields(&serde_json::to_value(full("Linsensuppe", "Staub wischen")).unwrap(), "", &mut found);
        let allowed = [
            "v",
            "made_ms",
            "night.from_min",
            "night.to_min",
            "guest_until_ms",
            "days.day",
            "days.times_ms",
            "days.more",
            "days.free",
            "days.meal",
            "leave_ms",
            "chore",
            "chore_day",
            "spot",
        ];
        assert_eq!(found, allowed.map(String::from).into());
    }

    #[test]
    fn das_groesste_paket_passt_in_acht_kilobyte() {
        let sealed = serde_json::to_string(&full(&"🍲".repeat(60), "Tabletten holen")).unwrap();
        assert!(sealed.len() < 8192, "{}", sealed.len());
    }

    fn texts(json: &Value, found: &mut Vec<String>) {
        match json {
            Value::String(text) => found.push(text.clone()),
            Value::Array(list) => list.iter().for_each(|inner| texts(inner, found)),
            Value::Object(map) => map.values().for_each(|inner| texts(inner, found)),
            _ => {}
        }
    }

    #[test]
    fn eingeschleuste_namen_stehen_nie_im_paket() {
        for private in [
            "Tabletten holen",
            "Ibuprofen 400 mg nehmen",
            "Zahnarzt Dr. Muster",
            "Stimmung eintragen",
            "Miete 600 € überweisen",
            "Los zum Bahnhof",
            "Notiz: Anna anrufen",
            "Staub wischen bei Anna",
            " Staub wischen",
            "staub wischen",
            "",
        ] {
            let sealed = serde_json::to_string(&full("Linsensuppe", private)).unwrap();
            assert!(!sealed.contains(&json!(private).to_string()), "{private}");
            assert_eq!(sealed.matches(OWN_CHORE).count(), 1, "{private}");

            let mut found = vec![];
            texts(&serde_json::from_str(&sealed).unwrap(), &mut found);
            found.retain(|text| text.parse::<NaiveDate>().is_err() && text != "Linsensuppe");
            assert_eq!(found, [OWN_CHORE], "{private}");
        }
    }

    #[test]
    fn auch_beim_oeffnen_bleibt_nur_ein_titel_aus_den_vorlagen() {
        let sealed = full("Linsensuppe", "Staub wischen");
        let json = serde_json::to_string(&sealed).unwrap();
        assert_eq!(serde_json::from_str::<WallPack>(&json).unwrap(), sealed);
        let forged = json.replace("Staub wischen", "Zahnarzt Dr. Muster");
        assert_eq!(serde_json::from_str::<WallPack>(&forged).unwrap().chore.unwrap().title(), OWN_CHORE);
    }

    #[test]
    fn jede_vorlage_steht_mit_ihrem_namen_da() {
        assert!(CHORES.len() > 20);
        assert!(CHORES.iter().all(|title| Chore::from(title.to_string()).title() == *title));
    }

    fn entry(at: DateTime<Utc>) -> Entry {
        Entry { at, shown: true }
    }

    fn seen(entries: Vec<Entry>, made: DateTime<Utc>, phone: Tz, now: DateTime<Utc>, tablet: Tz) -> WallView {
        let facts = WallFacts { entries: Some(entries), ..Default::default() };
        view(Some(&pack(&facts, &ALL, NEVER, None, made, phone)), None, now, tablet)
    }

    #[test]
    fn grenzen_genau() {
        let now = at("2026-12-26T12:00");
        let made = |ago| packed_at(now - ago, None);
        let twelve = TimeDelta::hours(12);
        assert_eq!(view(Some(&made(twelve)), None, now, BERLIN).stamp_ms, None);
        let late = made(twelve + TimeDelta::minutes(1));
        assert_eq!(view(Some(&late), None, now, BERLIN).stamp_ms, Some(late.made_ms));

        let fresh = made(TimeDelta::zero());
        assert!(!view(Some(&fresh), Some(now), now, BERLIN).picture_only);
        assert!(view(Some(&fresh), Some(now + TimeDelta::minutes(1)), now, BERLIN).picture_only);

        assert_eq!(packed_at(now, Some(now)).leave_ms, None);
        assert!(packed_at(now, Some(now + TimeDelta::minutes(1))).leave_ms.is_some());
    }

    fn packed_at(made: DateTime<Utc>, leave: Option<DateTime<Utc>>) -> WallPack {
        pack(&WallFacts { leave, ..Default::default() }, &ALL, NEVER, None, made, BERLIN)
    }

    #[test]
    fn handy_auf_reisen_tablet_daheim() {
        // 19:00 in New York ist in Berlin schon 01:00 am 27.12.
        let late = local(America::New_York, "2026-12-26T19:00");
        let made = at("2026-12-26T12:00");
        let evening = seen(vec![entry(late)], made, America::New_York, at("2026-12-26T19:00"), BERLIN);
        assert_eq!((evening.times_ms, evening.tomorrow_ms), (vec![], vec![late.timestamp_millis()]));
        let night = seen(vec![entry(late)], made, America::New_York, at("2026-12-27T00:15"), BERLIN);
        assert_eq!((night.times_ms, night.free), (vec![late.timestamp_millis()], false));
    }

    #[test]
    fn umstellung_verschiebt_keinen_tag() {
        for (made, day_before, day_after, hours) in [
            ("2026-10-24T12:00", "2026-10-24T23:30", "2026-10-26T00:30", 26),
            ("2027-03-27T12:00", "2027-03-27T23:30", "2027-03-29T00:30", 24),
        ] {
            let (before, after) = (at(day_before), at(day_after));
            assert_eq!(after - before, TimeDelta::hours(hours));
            let on = |now| seen(vec![entry(before), entry(after)], at(made), BERLIN, now, BERLIN);
            assert_eq!(on(before).times_ms, [before.timestamp_millis()]);
            assert_eq!(on(after).times_ms, [after.timestamp_millis()]);
            assert!(on(before + TimeDelta::hours(6)).free);
        }
    }

    #[test]
    fn doppelte_stunde_zaehlt_zum_selben_tag() {
        let twice = [0, 1].map(|h| entry(Utc.with_ymd_and_hms(2026, 10, 25, h, 30, 0).unwrap()));
        let view = seen(twice.to_vec(), at("2026-10-25T00:30"), BERLIN, at("2026-10-25T00:30"), BERLIN);
        assert_eq!(view.times_ms, twice.map(|e| e.at.timestamp_millis()));
    }

    #[test]
    fn nachtende_liegt_immer_vor_uns() {
        let night = Night { from_min: 22 * 60, to_min: 2 * 60 + 30 };
        for start in ["2026-10-24T20:00", "2027-03-27T20:00"] {
            for min in 0..=12 * 60 {
                let now = at(start) + TimeDelta::minutes(min);
                let end = night_end(night, now, BERLIN);
                assert!(end > now && end - now <= TimeDelta::hours(25), "{now}: {end}");
            }
        }
    }

    fn random(seed: &mut u64, below: i64) -> i64 {
        *seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
        ((*seed >> 33) % below as u64) as i64
    }

    #[test]
    fn die_wand_zeigt_nie_verborgenes_und_nie_andere_tage() {
        let zones = [BERLIN, America::New_York, Asia::Kathmandu];
        let start = Utc.with_ymd_and_hms(2026, 10, 1, 0, 0, 0).unwrap();
        let mut seed = 51;
        for _ in 0..3_000 {
            let (phone, tablet) = (zones[random(&mut seed, 3) as usize], zones[random(&mut seed, 3) as usize]);
            let made = start + TimeDelta::minutes(random(&mut seed, 200 * 24 * 60));
            let now = made + TimeDelta::minutes(random(&mut seed, 8 * 24 * 60));
            let entries: Vec<Entry> = (0..random(&mut seed, 60))
                .map(|_| Entry {
                    at: made + TimeDelta::minutes(random(&mut seed, 8 * 24 * 60) - 24 * 60),
                    shown: random(&mut seed, 3) > 0,
                })
                .collect();
            let facts = WallFacts {
                entries: Some(entries.clone()),
                chore: Some("Tabletten holen".into()),
                ..Default::default()
            };
            let pack = pack(&facts, &ALL, NIGHT, None, made, phone);
            let view = view(Some(&pack), None, now, tablet);
            let case = format!("{made} {phone}, {now} {tablet}");

            let local = now.with_timezone(&tablet);
            let min = local.hour() * 60 + local.minute();
            assert_eq!(view.night, !(6 * 60 + 30..22 * 60).contains(&min), "{case}");
            if view.night {
                assert_eq!(view, WallView { night: true, ..Default::default() }, "{case}");
            }
            let today = local.date_naive();
            for (times, day) in [(&view.times_ms, today), (&view.tomorrow_ms, today.succ_opt().unwrap())] {
                assert!(times.len() <= 4 && times.is_sorted(), "{case}");
                for ms in times {
                    let at = DateTime::from_timestamp_millis(*ms).unwrap();
                    assert_eq!(at.with_timezone(&tablet).date_naive(), day, "{case}");
                    assert!(at >= now - TimeDelta::minutes(30), "{case}");
                    assert!(entries.contains(&entry(at)), "{case}");
                }
            }
            assert!(!view.free || view.times_ms.is_empty(), "{case}");
        }
    }
}
