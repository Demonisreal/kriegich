use domain::makeover;

use crate::api::tasks::parse_day;

/// Minuten je Schritt, Cent je Kauf.
pub struct RoomIdea {
    pub id: String,
    pub minutes: Vec<u16>,
    pub buys: Vec<u32>,
    pub drill: bool,
    pub paint: bool,
}

pub struct RoomLimits {
    pub cents: u32,
    pub no_drill: bool,
    pub no_paint: bool,
}

/// `next` ist `further` für „Andere Idee“, leer, wenn es keine andere gibt.
pub struct RoomPick {
    pub id: String,
    pub next: Option<u32>,
}

/// `drive` von heute, sonst von gestern; `quiet` ist `Standing.quiet_today`, `further` ist die Stelle in der Reihe.
#[flutter_rust_bridge::frb(sync)]
pub fn room_pick(
    ideas: Vec<RoomIdea>,
    limits: RoomLimits,
    today: String,
    drive: Option<u8>,
    quiet: bool,
    taken: Vec<String>,
    further: u32,
) -> Result<Option<RoomPick>, String> {
    let ideas: Vec<makeover::Idea> = ideas
        .into_iter()
        .map(|i| makeover::Idea { id: i.id, minutes: i.minutes, buys: i.buys, drill: i.drill, paint: i.paint })
        .collect();
    let limits = makeover::Limits { cents: limits.cents, no_drill: limits.no_drill, no_paint: limits.no_paint };
    let hard = makeover::hard_day(drive, quiet);
    Ok(makeover::pick(&ideas, &limits, parse_day(&today)?, hard, &taken, further)
        .map(|p| RoomPick { id: p.id, next: p.next }))
}

/// Gerundet auf halbe Stunden, sobald es über eine Stunde geht.
#[flutter_rust_bridge::frb(sync)]
pub fn room_minutes(steps: Vec<u16>) -> u32 {
    makeover::about_minutes(&steps)
}

/// Ganze Euro, 0 nur ohne Kauf.
#[flutter_rust_bridge::frb(sync)]
pub fn room_euros(buys: Vec<u32>) -> u32 {
    makeover::about_euros(&buys)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ideas() -> Vec<RoomIdea> {
        let idea = |id: &str, min, buys: &[u32], drill, paint| RoomIdea {
            id: id.into(),
            minutes: vec![min],
            buys: buys.to_vec(),
            drill,
            paint,
        };
        vec![
            idea("lampe", 5, &[2500], false, false),
            idea("leiste", 5, &[], true, false),
            idea("wand", 10, &[], false, true),
            idea("decke", 15, &[], false, false),
        ]
    }

    fn pick(cents: u32, no_drill: bool, no_paint: bool, drive: Option<u8>, quiet: bool) -> String {
        let limits = RoomLimits { cents, no_drill, no_paint };
        room_pick(ideas(), limits, "2026-01-02".into(), drive, quiet, vec![], 0).unwrap().unwrap().id
    }

    #[test]
    fn jede_angabe_kommt_richtig_an() {
        assert_eq!(pick(0, true, true, None, false), "decke");
        // am zweiten Tag die zweite, am schweren Tag die kleinste
        assert_eq!(pick(0, true, false, None, false), "decke");
        assert_eq!(pick(0, true, false, Some(2), false), "wand");
        assert_eq!(pick(0, false, true, None, true), "leiste");
        assert_eq!(pick(2500, true, true, None, false), "lampe");

        let limits = || RoomLimits { cents: 0, no_drill: false, no_paint: false };
        let next = room_pick(ideas(), limits(), "2026-01-01".into(), None, false, vec!["leiste".into()], 1);
        let next = next.unwrap().unwrap();
        assert_eq!((next.id.as_str(), next.next), ("decke", Some(0)));
        assert_eq!(
            room_pick(ideas(), limits(), "heute".into(), None, false, vec![], 0).err().unwrap(),
            "kein Datum: heute"
        );
        assert_eq!((room_minutes(vec![50, 30]), room_euros(vec![1299])), (90, 15));
    }
}
