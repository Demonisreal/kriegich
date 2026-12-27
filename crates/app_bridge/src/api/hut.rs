use domain::{hut, weather};

use crate::api::climb::{GoalBook, GoalDone, GoalPick, TallyDay, TallySpan};
use crate::api::climb::{from_book, from_done, from_pick, to_book, to_tally};
use crate::api::motivation::at;
use crate::api::tag::zone_and_start;
use crate::api::tasks::parse_day;
use crate::api::weather::{SunTimes, to_sun};

pub enum HutArea {
    Tasks,
    Cooking,
    Bath,
    Plants,
    Activity,
    Outdoors,
    Learning,
    Shopping,
    Movie,
    Meds,
}

#[derive(Debug, PartialEq)]
pub enum HutStage {
    Started,
    Half,
    Almost,
}

pub struct HutBegun {
    pub part: String,
    pub stage: HutStage,
}

pub struct Hut {
    pub done: Vec<GoalDone>,
    pub building: Option<String>,
    pub begun: Vec<HutBegun>,
    pub next: Vec<String>,
}

#[derive(Debug, PartialEq)]
pub enum HutSeason {
    Spring,
    Summer,
    Autumn,
    Winter,
}

pub struct HutLight {
    pub season: HutSeason,
    pub night: bool,
}

#[flutter_rust_bridge::frb(sync)]
pub fn hut_hands(areas: Vec<HutArea>, steps: u32) -> u32 {
    let areas: Vec<_> = areas
        .into_iter()
        .map(|area| match area {
            HutArea::Tasks => hut::Area::Tasks,
            HutArea::Cooking => hut::Area::Cooking,
            HutArea::Bath => hut::Area::Bath,
            HutArea::Plants => hut::Area::Plants,
            HutArea::Activity => hut::Area::Activity,
            HutArea::Outdoors => hut::Area::Outdoors,
            HutArea::Learning => hut::Area::Learning,
            HutArea::Shopping => hut::Area::Shopping,
            HutArea::Movie => hut::Area::Movie,
            HutArea::Meds => hut::Area::Meds,
        })
        .collect();
    hut::hands(&areas, steps)
}

#[flutter_rust_bridge::frb(sync)]
pub fn hut_span(today: String, days: Vec<TallyDay>) -> Result<TallySpan, String> {
    let (from, to) = hut::span(parse_day(&today)?, &to_tally(&days)?);
    Ok(TallySpan { from: from.to_string(), to: to.to_string() })
}

#[flutter_rust_bridge::frb(sync)]
pub fn hut_now(book: GoalBook) -> Result<Hut, String> {
    let hut::Hut { done, building, begun, next } = hut::hut(&to_book(book)?);
    let begun = begun
        .into_iter()
        .map(|(part, stage)| HutBegun {
            part,
            stage: match stage {
                hut::Stage::Started => HutStage::Started,
                hut::Stage::Half => HutStage::Half,
                hut::Stage::Almost => HutStage::Almost,
            },
        })
        .collect();
    Ok(Hut { done: from_done(done), building, begun, next })
}

#[flutter_rust_bridge::frb(sync)]
pub fn hut_parts() -> Vec<String> {
    hut::PARTS.iter().map(|part| part.id.to_string()).collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn hut_choose(book: GoalBook, part: String, today: String) -> Result<Option<GoalPick>, String> {
    Ok(hut::choose(&to_book(book)?, &part, parse_day(&today)?).map(from_pick))
}

#[flutter_rust_bridge::frb(sync)]
pub fn hut_merge(phone: GoalBook, saved: GoalBook) -> Result<GoalBook, String> {
    Ok(from_book(hut::merge(to_book(phone)?, to_book(saved)?)))
}

#[flutter_rust_bridge::frb(sync)]
pub fn hut_light(sun: Vec<SunTimes>, now_ms: i64, time_zone: String) -> Result<HutLight, String> {
    let ((tz, _), now) = (zone_and_start(&time_zone, 0)?, at(now_ms)?);
    let sun: Vec<_> = sun.iter().filter_map(to_sun).collect();
    let season = match weather::season(now, tz) {
        weather::Photo::Spring => HutSeason::Spring,
        weather::Photo::Summer => HutSeason::Summer,
        weather::Photo::Autumn => HutSeason::Autumn,
        _ => HutSeason::Winter,
    };
    Ok(HutLight { season, night: !weather::is_day(&sun, now, tz) })
}
