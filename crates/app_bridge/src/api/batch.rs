use domain::{batch, food};

use crate::api::food::CookStep;
use crate::api::week::{Load, to_load};

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum CookPlace {
    None,
    Plate,
    Oven,
}

pub struct StepTime {
    pub hands_min: u16,
    pub wait_min: u16,
    pub place: CookPlace,
    pub heat: Option<u16>,
    pub needs: Vec<u8>,
    pub ahead_min: u16,
    pub rice: bool,
    pub guessed: bool,
    pub missing: bool,
}

pub struct KnownStep {
    pub key: String,
    pub time: StepTime,
}

pub struct BatchDish {
    pub steps: Vec<StepTime>,
    pub rice: bool,
}

#[derive(Debug, PartialEq)]
pub enum BatchAct {
    Cook,
    Break,
    Fill,
}

#[derive(Debug, PartialEq)]
pub enum PlateOff {
    Now,
    AtBell,
}

pub struct BatchStep {
    pub start_min: u32,
    pub hands_min: u32,
    pub wait_min: u32,
    pub act: BatchAct,
    pub dish: Option<u32>,
    pub step: Option<u32>,
    pub plate_off: Option<PlateOff>,
}

pub struct BatchPlan {
    pub steps: Vec<BatchStep>,
    pub total_min: u32,
    pub hands_min: u32,
    pub apart: bool,
    pub long_break: bool,
}

#[derive(Debug, PartialEq)]
pub struct NoTime {
    pub dish: u32,
    pub step: u32,
}

pub struct BatchPlanned {
    pub plan: Option<BatchPlan>,
    pub gaps: Vec<NoTime>,
}

pub struct BatchFit {
    pub dishes: Vec<u32>,
    pub gaps: Vec<NoTime>,
}

pub struct CookedStep {
    pub dish: u32,
    pub step: u32,
    pub left_min: u16,
}

pub struct BatchUnderway {
    pub done: Vec<CookedStep>,
    pub filled: Vec<u32>,
    pub stretch_min: u16,
    pub quiet_min: u16,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum KeepKind {
    Cooked,
    Fat,
    Rice,
    Raw,
    Fish,
}

#[derive(Clone, Copy)]
pub struct KeepFor {
    pub fridge_days: u8,
    pub freezer_weeks: Option<u8>,
}

pub struct CookedDish {
    pub portions: u16,
    pub keep: KeepFor,
}

pub struct BatchServing {
    pub day: u8,
    pub dish: u32,
    pub frozen: bool,
}

pub struct BatchSplit {
    pub today: u16,
    pub fridge: u16,
    pub freeze: u16,
    pub over: u16,
}

pub struct BatchShare {
    pub servings: Vec<BatchServing>,
    pub splits: Vec<BatchSplit>,
}

fn to_steps(steps: Vec<CookStep>) -> Vec<food::CookStep> {
    steps.into_iter().map(|s| food::CookStep { number: s.number, text: s.text }).collect()
}

fn to_time(time: StepTime) -> Result<batch::StepTime, String> {
    Ok(batch::StepTime {
        hands_min: time.hands_min,
        wait_min: time.wait_min,
        place: match time.place {
            CookPlace::None => batch::CookPlace::None,
            CookPlace::Plate => batch::CookPlace::Plate,
            CookPlace::Oven => batch::CookPlace::Oven(time.heat.ok_or("Ofen ohne Grad")?),
        },
        needs: time.needs,
        ahead_min: time.ahead_min,
        rice: time.rice,
        guessed: time.guessed,
        missing: time.missing,
    })
}

fn from_time(time: batch::StepTime) -> StepTime {
    let (place, heat) = match time.place {
        batch::CookPlace::None => (CookPlace::None, None),
        batch::CookPlace::Plate => (CookPlace::Plate, None),
        batch::CookPlace::Oven(heat) => (CookPlace::Oven, Some(heat)),
    };
    StepTime {
        hands_min: time.hands_min,
        wait_min: time.wait_min,
        place,
        heat,
        needs: time.needs,
        ahead_min: time.ahead_min,
        rice: time.rice,
        guessed: time.guessed,
        missing: time.missing,
    }
}

fn to_dishes(dishes: Vec<BatchDish>) -> Result<Vec<batch::BatchDish>, String> {
    dishes
        .into_iter()
        .map(|d| {
            let steps = d.steps.into_iter().map(to_time).collect::<Result<_, _>>()?;
            Ok(batch::BatchDish { steps, rice: d.rice })
        })
        .collect()
}

fn to_underway(underway: BatchUnderway) -> batch::Underway {
    let done = |d: CookedStep| batch::Done { dish: d.dish as usize, step: d.step as usize, left_min: d.left_min };
    batch::Underway {
        done: underway.done.into_iter().map(done).collect(),
        filled: underway.filled.into_iter().map(|dish| dish as usize).collect(),
        stretch_min: underway.stretch_min,
        quiet_min: underway.quiet_min,
    }
}

fn from_step(step: batch::PlanStep) -> BatchStep {
    let (act, dish, step_at) = match step.act {
        batch::Act::Cook { dish, step } => (BatchAct::Cook, Some(dish as u32), Some(step as u32)),
        batch::Act::Break => (BatchAct::Break, None, None),
        batch::Act::Fill { dish } => (BatchAct::Fill, Some(dish as u32), None),
    };
    BatchStep {
        start_min: step.start_min,
        hands_min: step.hands_min,
        wait_min: step.wait_min,
        act,
        dish,
        step: step_at,
        plate_off: step.plate_off.map(|off| match off {
            batch::PlateOff::Now => PlateOff::Now,
            batch::PlateOff::AtBell => PlateOff::AtBell,
        }),
    }
}

fn from_plan(plan: batch::Plan) -> BatchPlan {
    BatchPlan {
        steps: plan.steps.into_iter().map(from_step).collect(),
        total_min: plan.total_min,
        hands_min: plan.hands_min,
        apart: plan.apart,
        long_break: plan.long_break,
    }
}

fn from_gaps(gaps: Vec<batch::NoTime>) -> Vec<NoTime> {
    gaps.into_iter().map(|gap| NoTime { dish: gap.dish as u32, step: gap.step as u32 }).collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn step_key(step: String) -> String {
    batch::steps_key(&step)
}

#[flutter_rust_bridge::frb(sync)]
pub fn step_times(steps: Vec<CookStep>, known: Vec<KnownStep>) -> Result<Vec<StepTime>, String> {
    let known = known.into_iter().map(|k| Ok((k.key, to_time(k.time)?))).collect::<Result<Vec<_>, String>>()?;
    Ok(batch::known_steps(&to_steps(steps), &known).into_iter().map(from_time).collect())
}

pub fn batch_plan(dishes: Vec<BatchDish>, underway: Option<BatchUnderway>) -> Result<BatchPlanned, String> {
    let underway = underway.map(to_underway).unwrap_or_default();
    Ok(match batch::replan(&to_dishes(dishes)?, batch::Limits::default(), &underway) {
        Ok(plan) => BatchPlanned { plan: Some(from_plan(plan)), gaps: vec![] },
        Err(gaps) => BatchPlanned { plan: None, gaps: from_gaps(gaps) },
    })
}

pub fn batch_fit(dishes: Vec<BatchDish>, load: Load) -> Result<BatchFit, String> {
    Ok(match batch::fit(&to_dishes(dishes)?, batch::Limits::default(), to_load(load)) {
        Ok(dishes) => BatchFit { dishes: dishes.into_iter().map(|dish| dish as u32).collect(), gaps: vec![] },
        Err(gaps) => BatchFit { dishes: vec![], gaps: from_gaps(gaps) },
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn batch_oven_clash(dishes: Vec<BatchDish>) -> Result<bool, String> {
    Ok(batch::oven_clash(&to_dishes(dishes)?))
}

#[flutter_rust_bridge::frb(sync)]
pub fn keep_kinds(name: String, ingredients: Vec<String>) -> Vec<KeepKind> {
    batch::keep_kinds(&name, &ingredients)
        .into_iter()
        .map(|kind| match kind {
            batch::KeepKind::Cooked => KeepKind::Cooked,
            batch::KeepKind::Fat => KeepKind::Fat,
            batch::KeepKind::Rice => KeepKind::Rice,
            batch::KeepKind::Raw => KeepKind::Raw,
            batch::KeepKind::Fish => KeepKind::Fish,
        })
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn keep_for(kinds: Vec<KeepKind>) -> KeepFor {
    let kinds: Vec<_> = kinds
        .into_iter()
        .map(|kind| match kind {
            KeepKind::Cooked => batch::KeepKind::Cooked,
            KeepKind::Fat => batch::KeepKind::Fat,
            KeepKind::Rice => batch::KeepKind::Rice,
            KeepKind::Raw => batch::KeepKind::Raw,
            KeepKind::Fish => batch::KeepKind::Fish,
        })
        .collect();
    let batch::Keep { fridge_days, freezer_weeks } = batch::keep(&kinds);
    KeepFor { fridge_days, freezer_weeks }
}

#[flutter_rust_bridge::frb(sync)]
pub fn batch_share(cooked: Vec<CookedDish>, days: u8, per_day: u8) -> BatchShare {
    let cooked: Vec<_> = cooked
        .into_iter()
        .map(|c| batch::Cooked {
            portions: c.portions,
            keep: batch::Keep { fridge_days: c.keep.fridge_days, freezer_weeks: c.keep.freezer_weeks },
        })
        .collect();
    let batch::Share { servings, splits } = batch::share_out(&cooked, days, per_day);
    BatchShare {
        servings: servings
            .into_iter()
            .map(|s| BatchServing { day: s.day, dish: s.dish as u32, frozen: s.frozen })
            .collect(),
        splits: splits
            .into_iter()
            .map(|s| BatchSplit { today: s.today, fridge: s.fridge, freeze: s.freeze, over: s.over })
            .collect(),
    }
}
