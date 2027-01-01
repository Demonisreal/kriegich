use std::cmp::Reverse;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::ops::RangeInclusive;
use std::{iter, slice};

use chrono::{DateTime, Days, NaiveDate, Utc};

use crate::weather::Feel;

const COOL_MORNING: f64 = 12.0;
const FULL_LOAD: usize = 5;
const MAX_EXTRAS: usize = 2;
// mehr nimmt der Server nicht an
const MAX_COMBINED: usize = 40;
// länger packt niemand, ab acht Tagen steht Waschen auf der Reiseseite
const MAX_TRIP_DAYS: usize = 7;
// so viel zählt auch ein Outfit ohne Note
const GOOD_STYLE: u8 = 6;
const REST_DAYS: u64 = 7;
// weitere mit demselben Oberteil stehen hinten
const SAME_TOP: usize = 2;
const HOME: u8 = 1;
const EVERYDAY: u8 = 2;
pub const OFFICE: u8 = 16;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ClothPart {
    Top,
    Layer,
    Bottom,
    Whole,
    Jacket,
    Shoes,
    Extra,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Tone {
    Light,
    Dark,
    Color,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Care {
    C30,
    C40,
    C60,
    Gentle,
    Hand,
    Clean,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClothAct {
    Worn,
    Basket,
    Washed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cloth {
    pub id: String,
    pub part: ClothPart,
    pub warmth: u8,
    pub wears: u16,
    pub rain: bool,
    pub occasions: u8,
    pub many: bool,
    pub tone: Option<Tone>,
    pub care: Option<Care>,
    pub formal: Option<u8>,
    pub delicate: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ClothEvent {
    pub cloth_id: String,
    pub day: NaiveDate,
    pub at: DateTime<Utc>,
    pub what: ClothAct,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ask {
    pub feel: Feel,
    pub cool_morning: bool,
    pub rain: bool,
    pub occasion: u8,
    pub today: NaiveDate,
    pub turn: u32,
    pub office: (u8, u8),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Match {
    pub id: String,
    pub cloth_ids: Vec<String>,
    pub style: Option<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    pub id: String,
    pub part: ClothPart,
    pub occasions: u8,
    pub combined: Option<DateTime<Utc>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Combine {
    pub ids: Vec<String>,
    pub fresh: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Outfit {
    pub ids: Vec<String>,
    pub missing: Vec<ClothPart>,
    pub umbrella: bool,
    // die gespeicherte Kombination, aus der es kommt
    pub match_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Choice {
    pub outfits: Vec<Outfit>,
    pub more: bool,
}

// die ersten fitting passen heute, der Rest ist nur sauber oder mitgebracht
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Shelf {
    pub part: ClothPart,
    pub ids: Vec<String>,
    pub fitting: usize,
}

// again: das Oberteil war auf der Reise schon dran
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct TripDay {
    pub ids: Vec<String>,
    pub missing: Vec<ClothPart>,
    pub again: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Load {
    pub tone: Tone,
    pub care: Care,
    pub ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Basket {
    pub loads: Vec<Load>,
    pub rest: Vec<String>,
    pub alone: Vec<String>,
    pub colorless: Vec<String>,
}

// die ID ist das Teil, das am weitesten daneben liegt
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Dress {
    Fits,
    TooEasy(String),
    TooSmart(String),
}

pub fn cool_morning(min: Option<f64>) -> bool {
    min.is_some_and(|min| min < COOL_MORNING)
}

fn by_cloth<'a>(events: impl Iterator<Item = &'a ClothEvent>) -> HashMap<&'a str, Vec<&'a ClothEvent>> {
    let mut logs: HashMap<&str, Vec<&ClothEvent>> = HashMap::new();
    for event in events {
        logs.entry(&event.cloth_id).or_default().push(event);
    }
    logs
}

fn dirty(cloth: &Cloth, log: &[&ClothEvent]) -> bool {
    let washed = log.iter().filter(|e| e.what == ClothAct::Washed).map(|e| e.at).max();
    let since: Vec<_> = log.iter().filter(|e| washed.is_none_or(|at| e.at > at)).collect();
    if since.iter().any(|e| e.what == ClothAct::Basket) {
        return true;
    }
    let days: HashSet<NaiveDate> = since.iter().filter(|e| e.what == ClothAct::Worn).map(|e| e.day).collect();
    !cloth.many && cloth.wears > 0 && days.len() >= cloth.wears.into()
}

pub fn in_basket(cloth: &Cloth, events: &[ClothEvent]) -> bool {
    let log: Vec<&ClothEvent> = events.iter().filter(|e| e.cloth_id == cloth.id).collect();
    dirty(cloth, &log)
}

fn pick<'a>(fits: &[&'a Cloth], saved: &[&'a Cloth], turn: usize) -> Option<&'a Cloth> {
    saved.iter().find(|c| fits.contains(c)).or_else(|| fits.get(turn % fits.len().max(1))).copied()
}

fn near<'a>(ranked: &[&'a Cloth], warm: RangeInclusive<u8>) -> Vec<&'a Cloth> {
    let off = |c: &Cloth| warm.start().saturating_sub(c.warmth).max(c.warmth.saturating_sub(*warm.end()));
    let least = ranked.iter().map(|c| off(c)).min();
    ranked.iter().copied().filter(|c| Some(off(c)) == least).collect()
}

fn outer(c: &Cloth) -> bool {
    matches!(c.part, ClothPart::Jacket | ClothPart::Shoes | ClothPart::Extra)
}

fn suits(c: &Cloth, ask: &Ask) -> bool {
    if ask.occasion != OFFICE {
        return c.occasions & ask.occasion != 0;
    }
    let (from, to) = ask.office;
    // sonst fehlte morgens die Jacke
    let everyday = outer(c) && c.occasions & EVERYDAY != 0;
    c.occasions & OFFICE != 0 || everyday || c.occasions != 0 && c.formal.is_some_and(|f| (from..=to).contains(&f))
}

fn same_spot(a: ClothPart, b: ClothPart) -> bool {
    let halves = [ClothPart::Top, ClothPart::Bottom];
    a == b && a != ClothPart::Extra
        || a == ClothPart::Whole && halves.contains(&b)
        || b == ClothPart::Whole && halves.contains(&a)
}

// je Platz, was sauber ist und passt; None heißt, der Platz bleibt heute leer
struct Slots<'a> {
    upper: Vec<&'a Cloth>,
    layer: Option<Vec<&'a Cloth>>,
    bottom: Vec<&'a Cloth>,
    jacket: Option<Vec<&'a Cloth>>,
    shoes: Option<Vec<&'a Cloth>>,
    extra: Vec<&'a Cloth>,
}

impl<'a> Slots<'a> {
    fn suiting(&self, saved: &Match, clothes: &'a [Cloth], worn: &[&Cloth]) -> Option<Vec<&'a Cloth>> {
        let mut pieces = vec![];
        for id in &saved.cloth_ids {
            pieces.push(clothes.iter().find(|c| c.id == *id)?);
        }
        // die Art kann sich seit dem Kombinieren geändert haben
        let has = |part| pieces.iter().any(|c| c.part == part);
        let whole = has(ClothPart::Whole) || has(ClothPart::Top) && has(ClothPart::Bottom);
        let twice = pieces.iter().enumerate().any(|(i, a)| pieces[..i].iter().any(|b| same_spot(a.part, b.part)));
        if !whole || twice {
            return None;
        }
        let taken = |c: &Cloth| worn.iter().any(|w| w.id != c.id && same_spot(w.part, c.part));
        let bare = self.layer.as_ref().is_some_and(|fits| !fits.is_empty())
            && !pieces.iter().any(|c| c.part == ClothPart::Layer);
        if bare || pieces.iter().any(|c| taken(c)) {
            return None;
        }
        let mut kept = vec![];
        for c in pieces {
            let fits = match c.part {
                ClothPart::Top | ClothPart::Whole => Some(&self.upper),
                ClothPart::Bottom => Some(&self.bottom),
                ClothPart::Layer => Some(self.layer.as_ref()?),
                ClothPart::Jacket => self.jacket.as_ref(),
                ClothPart::Shoes => self.shoes.as_ref(),
                ClothPart::Extra => Some(&self.extra).filter(|fits| fits.contains(&c)),
            };
            // Jacke, Schuhe und Zubehör bleiben weg, wenn heute keine nötig sind
            let Some(fits) = fits else { continue };
            if !fits.contains(&c) {
                return None;
            }
            kept.push(c);
        }
        Some(kept)
    }
}

// sauber oder in keep, am längsten nicht getragen zuerst; was heute an ist, macht noch nichts schmutzig
fn rested<'a>(
    clothes: &'a [Cloth],
    events: &[ClothEvent],
    keep: &[String],
    today: NaiveDate,
) -> Vec<(Option<NaiveDate>, &'a Cloth)> {
    let logs = by_cloth(events.iter().filter(|e| e.what != ClothAct::Worn || e.day != today));
    let log = |c: &Cloth| logs.get(c.id.as_str()).map_or(&[][..], Vec::as_slice);
    let last_worn = |c: &Cloth| log(c).iter().filter(|e| e.what == ClothAct::Worn).map(|e| e.day).max();
    let mut ready: Vec<_> = clothes
        .iter()
        .filter(|c| keep.contains(&c.id) || !dirty(c, log(c)))
        .map(|c| (last_worn(c), c))
        .collect();
    ready.sort_by_key(|&(last_worn, c)| (last_worn, &c.id));
    ready
}

fn warm(feel: Feel, part: ClothPart) -> RangeInclusive<u8> {
    match (feel, part) {
        (Feel::Cold, ClothPart::Jacket | ClothPart::Shoes) => 3..=3,
        (Feel::Cold, _) => 2..=3,
        (Feel::Cool | Feel::Mild, ClothPart::Top | ClothPart::Whole) | (Feel::Mild, ClothPart::Bottom) => 1..=2,
        (Feel::Cool | Feel::Mild, _) => 2..=2,
        (Feel::Warm, _) => 1..=1,
    }
}

fn fitting<'a>(ready: &[&'a Cloth], part: ClothPart, ask: &Ask) -> Vec<&'a Cloth> {
    let mut here: Vec<&Cloth> = ready.iter().copied().filter(|c| c.part == part).collect();
    if part == ClothPart::Jacket && ask.rain && ask.occasion != HOME && ask.feel != Feel::Warm {
        let dry: Vec<&Cloth> =
            here.iter().copied().filter(|c| c.rain && (ask.feel != Feel::Cold || c.warmth >= 3)).collect();
        if !dry.is_empty() {
            here = dry;
        }
    }
    near(&here, warm(ask.feel, part))
}

// was an einem Tag zur Wahl steht, jeder Zug ergibt ein Outfit
struct Rail<'a> {
    slots: Slots<'a>,
    first: Vec<(&'a Match, Vec<&'a Cloth>)>,
    late: Vec<(&'a Match, Vec<&'a Cloth>)>,
    // schon an und in jedem Outfit dabei
    fixed: Vec<&'a Cloth>,
    rain: bool,
}

impl<'a> Rail<'a> {
    fn new(
        clothes: &'a [Cloth],
        events: &[ClothEvent],
        matches: &'a [Match],
        worn: &[String],
        ask: &Ask,
        fix: bool,
    ) -> Self {
        let feel = ask.feel;
        let outside = ask.occasion != HOME;
        let rain = ask.rain && outside;
        let rested = rested(clothes, events, &[], ask.today);
        let last_worn = |c: &Cloth| rested.iter().find(|(_, r)| r.id == c.id).and_then(|&(last, _)| last);
        let ready: Vec<&Cloth> = rested.iter().map(|&(_, c)| c).filter(|c| suits(c, ask)).collect();
        let worn: Vec<&Cloth> = clothes.iter().filter(|c| worn.contains(&c.id)).collect();
        let fixed = if fix { worn.clone() } else { vec![] };
        let on = |part: ClothPart| fixed.iter().find(|c| c.part == part).map(|&c| vec![c]);

        let bottom = on(ClothPart::Bottom).unwrap_or_else(|| fitting(&ready, ClothPart::Bottom, ask));
        let no_whole = on(ClothPart::Bottom).is_some() || !ready.iter().any(|c| c.part == ClothPart::Whole);
        let uppers: Vec<&Cloth> = ready
            .iter()
            .copied()
            .filter(|c| match c.part {
                ClothPart::Whole => !no_whole,
                ClothPart::Top => no_whole || !bottom.is_empty(),
                _ => false,
            })
            .collect();
        let jackets = fitting(&ready, ClothPart::Jacket, ask);
        let cold = matches!(feel, Feel::Cold | Feel::Cool);
        let jacket = outside && (cold || rain && feel == Feel::Mild && jackets.iter().any(|c| c.rain));
        let mut extra: Vec<&Cloth> = ready.iter().copied().filter(|c| c.part == ClothPart::Extra).collect();
        extra.retain(|c| outside && feel == Feel::Cold && c.warmth >= 2 && !fixed.contains(c));

        let slots = Slots {
            upper: on(ClothPart::Whole)
                .or_else(|| on(ClothPart::Top))
                .unwrap_or_else(|| near(&uppers, warm(feel, ClothPart::Top))),
            layer: on(ClothPart::Layer).or_else(|| {
                (cold || feel == Feel::Mild && ask.cool_morning).then(|| fitting(&ready, ClothPart::Layer, ask))
            }),
            bottom,
            jacket: on(ClothPart::Jacket).or_else(|| jacket.then_some(jackets)),
            shoes: on(ClothPart::Shoes).or_else(|| outside.then(|| fitting(&ready, ClothPart::Shoes, ask))),
            extra,
        };

        let suiting = matches.iter().filter_map(|m| Some((m, slots.suiting(m, clothes, &worn)?)));
        let rest = |pieces: &[&Cloth], parts: &[ClothPart]| {
            pieces.iter().find(|c| parts.contains(&c.part)).and_then(|c| last_worn(c))
        };
        let upper_rest = |pieces: &[&Cloth]| rest(pieces, &[ClothPart::Top, ClothPart::Whole]);
        let style = |m: &Match| m.style.unwrap_or(GOOD_STYLE);
        // was gestern an war, kommt erst, wenn die Regel alle Oberteile einmal gezeigt hat
        let yesterday = ask.today.pred_opt();
        let again = |pieces: &[&Cloth]| {
            let upper = pieces.iter().find(|c| slots.upper.contains(c));
            slots.upper.len() > 1 && upper.is_some_and(|c| !worn.contains(c) && last_worn(c) == yesterday)
        };
        let (mut late, mut first): (Vec<_>, Vec<_>) =
            suiting.partition(|(m, pieces)| style(m) < GOOD_STYLE || again(pieces));
        late.sort_by_key(|(m, pieces)| {
            (Reverse(style(m)), upper_rest(pieces), rest(pieces, &[ClothPart::Bottom]), &m.id)
        });
        // sonst käme das beste Outfit jeden zweiten Tag
        let week_ago = ask.today.checked_sub_days(Days::new(REST_DAYS));
        first.sort_by_key(|(m, pieces)| {
            let last = upper_rest(pieces);
            (last > week_ago, Reverse(style(m)), last, rest(pieces, &[ClothPart::Bottom]), &m.id)
        });
        Rail { slots, first, late, fixed, rain }
    }

    // so viele Züge zeigen jedes Oberteil mit jeder Hose und jedem Pullover, jedes Kleid auch mit allen Schuhen
    fn turns(&self) -> usize {
        let dress = self.slots.upper.iter().any(|c| c.part == ClothPart::Whole);
        let shoes = self.slots.shoes.as_ref().filter(|_| dress).map_or(1, |fits| fits.len().max(1));
        self.first.len() + self.late.len() + self.layered() * shoes
    }

    fn pairs(&self) -> usize {
        self.slots.upper.len().max(1) * self.slots.bottom.len().max(1)
    }

    fn layered(&self) -> usize {
        self.pairs() * self.slots.layer.as_ref().map_or(1, |fits| fits.len().max(1))
    }

    fn outfit(&self, turn: usize, every: bool) -> Outfit {
        let Rail { slots, first, late, .. } = self;
        let round = if late.is_empty() { 0 } else { slots.upper.len() };
        let behind = turn.checked_sub(first.len() + round);
        let (match_id, saved, turn) = match first.get(turn).or_else(|| late.get(behind?)) {
            Some((m, pieces)) => (Some(m.id.clone()), pieces.as_slice(), 0),
            None => (None, &[][..], turn - first.len() - behind.map_or(0, |_| late.len())),
        };
        let upper = pick(&slots.upper, saved, turn);
        let mut chosen = vec![(ClothPart::Top, upper)];
        if let Some(fits) = &slots.layer {
            let turn = if every { turn + turn / lap(self.pairs(), fits.len()) } else { turn };
            chosen.push((ClothPart::Layer, pick(fits, saved, turn)));
        }
        if upper.is_none_or(|c| c.part == ClothPart::Top) {
            let pair = turn % self.pairs();
            let turn = if every { pair + pair / lap(slots.upper.len(), slots.bottom.len()) } else { turn };
            chosen.push((ClothPart::Bottom, pick(&slots.bottom, saved, turn)));
        }
        if let Some(fits) = &slots.jacket {
            chosen.push((ClothPart::Jacket, pick(fits, saved, turn)));
        }
        if let Some(fits) = &slots.shoes {
            let turn = if every { turn + turn / lap(self.layered(), fits.len()) } else { turn };
            chosen.push((ClothPart::Shoes, pick(fits, saved, turn)));
        }

        let mut extras = slots.extra.clone();
        if !extras.is_empty() {
            let start = turn % extras.len();
            extras.rotate_left(start);
        }
        extras.sort_by_key(|c| !saved.contains(c));

        let missing = chosen.iter().filter(|(_, c)| c.is_none()).map(|(part, _)| *part).collect();
        let mut wearing: Vec<&Cloth> = chosen.into_iter().filter_map(|(_, c)| c).collect();
        let umbrella = self.rain && !wearing.iter().any(|c| c.part == ClothPart::Jacket && c.rain);
        let on: Vec<&Cloth> = self.fixed.iter().copied().filter(|c| c.part == ClothPart::Extra).collect();
        let free = MAX_EXTRAS.saturating_sub(on.len());
        wearing.extend(on.iter().chain(extras.iter().take(free)));
        Outfit { ids: wearing.iter().map(|c| c.id.clone()).collect(), missing, umbrella, match_id }
    }
}

// nach so vielen Zügen stehen beide Reihen wieder gleich
fn lap(a: usize, b: usize) -> usize {
    let (a, b) = (a.max(1), b.max(1));
    (a..=a * b).step_by(a).find(|n| n % b == 0).unwrap_or(a * b)
}

pub fn outfit(clothes: &[Cloth], events: &[ClothEvent], matches: &[Match], worn: &[String], ask: &Ask) -> Outfit {
    Rail::new(clothes, events, matches, worn, ask, false).outfit(ask.turn as usize, false)
}

// woran man ein Outfit wiedererkennt; None, wenn ein Teil nicht mehr da ist
fn look<'a>(by_id: &HashMap<&str, &'a Cloth>, ids: &[String]) -> Option<Vec<&'a str>> {
    let mut pieces: Vec<&Cloth> = ids.iter().map(|id| by_id.get(id.as_str()).copied()).collect::<Option<_>>()?;
    // zum Kleid gehören Jacke und Schuhe dazu, sonst wäre nach einem „Passt nicht“ das Kleid gesperrt
    if !pieces.iter().any(|c| c.part == ClothPart::Whole) {
        pieces.retain(|c| !outer(c));
    }
    let mut look: Vec<&str> = pieces.iter().map(|c| c.id.as_str()).collect();
    look.sort_unstable();
    Some(look)
}

pub fn same_look(clothes: &[Cloth], a: &[String], b: &[String]) -> bool {
    let by_id = clothes.iter().map(|c| (c.id.as_str(), c)).collect();
    look(&by_id, a).is_some_and(|seen| look(&by_id, b) == Some(seen))
}

pub fn outfits(
    clothes: &[Cloth],
    events: &[ClothEvent],
    matches: &[Match],
    refused: &[Vec<String>],
    worn: &[String],
    ask: &Ask,
    most: usize,
) -> Choice {
    let rail = Rail::new(clothes, events, matches, worn, ask, true);
    let by_id: HashMap<&str, &Cloth> = clothes.iter().map(|c| (c.id.as_str(), c)).collect();
    let refused: HashSet<Vec<&str>> = refused.iter().filter_map(|ids| look(&by_id, ids)).collect();
    let behind = rail.first.len() + rail.slots.upper.len();
    // kommt später mit seiner Note, die Regel soll es nicht ohne vorziehen
    let judged: HashSet<Vec<&str>> =
        (0..rail.late.len()).filter_map(|i| look(&by_id, &rail.outfit(behind + i, true).ids)).collect();
    let mut seen = HashSet::new();
    let mut shown: HashMap<&str, usize> = HashMap::new();
    let (mut front, mut back) = (vec![], vec![]);
    for turn in 0..rail.turns() {
        if front.len() > most {
            break;
        }
        let next = rail.outfit(turn, true);
        let Some(look) = look(&by_id, &next.ids) else { continue };
        let ruled = next.match_id.is_none() && judged.contains(&look);
        if ruled || refused.contains(&look) || look.iter().all(|id| outer(by_id[id])) || !seen.insert(look) {
            continue;
        }
        let top = next.ids.iter().map(|id| by_id[id.as_str()]).find(|c| upper(c) && !worn.contains(&c.id));
        let times = top.map_or(0, |c| {
            let times = shown.entry(&c.id).or_default();
            *times += 1;
            *times
        });
        if times > SAME_TOP { back.push(next) } else { front.push(next) }
    }
    front.append(&mut back);
    let more = front.len() > most;
    front.truncate(most);
    Choice { outfits: front, more }
}

const SHELVES: [ClothPart; 7] = [
    ClothPart::Jacket,
    ClothPart::Layer,
    ClothPart::Top,
    ClothPart::Whole,
    ClothPart::Bottom,
    ClothPart::Shoes,
    ClothPart::Extra,
];

pub fn shelves(clothes: &[Cloth], events: &[ClothEvent], keep: &[String], ask: &Ask) -> Vec<Shelf> {
    let ready: Vec<&Cloth> =
        rested(clothes, events, &[], ask.today).into_iter().map(|(_, c)| c).filter(|c| suits(c, ask)).collect();
    let there = rested(clothes, events, keep, ask.today);
    SHELVES
        .into_iter()
        .filter(|part| clothes.iter().any(|c| c.part == *part))
        .map(|part| {
            let fits = fitting(&ready, part, ask);
            let rest = there.iter().map(|&(_, c)| c).filter(|c| c.part == part && !fits.contains(c));
            let ids = fits.iter().copied().chain(rest).map(|c| c.id.clone()).collect();
            Shelf { part, ids, fitting: fits.len() }
        })
        .collect()
}

fn upper(c: &Cloth) -> bool {
    matches!(c.part, ClothPart::Top | ClothPart::Whole)
}

fn worn_on(ids: &[String], day: NaiveDate) -> impl Iterator<Item = ClothEvent> {
    // nach jeder Wäsche, die schon eingetragen ist
    let at = DateTime::<Utc>::MAX_UTC;
    ids.iter().map(move |id| ClothEvent { cloth_id: id.clone(), day, at, what: ClothAct::Worn })
}

// eingetragen bis heute und dazu die Reise, als wäre sie schon getragen
fn with_trip(events: &[ClothEvent], plan: &[TripDay], start: NaiveDate) -> Vec<ClothEvent> {
    let ahead = start.iter_days().zip(plan).flat_map(|(day, d)| worn_on(&d.ids, day));
    events.iter().cloned().chain(ahead).collect()
}

fn repeats(clothes: &[Cloth], before: &[TripDay], ids: &[String]) -> bool {
    clothes
        .iter()
        .filter(|c| upper(c) && !c.many && ids.contains(&c.id))
        .any(|c| before.iter().any(|d| d.ids.contains(&c.id)))
}

// was unterwegs schmutzig wird, kommt an den Tagen danach nicht mehr
pub fn trip(clothes: &[Cloth], events: &[ClothEvent], matches: &[Match], first: &Ask, days: usize) -> Vec<TripDay> {
    let mut plan: Vec<TripDay> = vec![];
    for today in first.today.iter_days().take(days.min(MAX_TRIP_DAYS)) {
        let log = with_trip(events, &plan, first.today);
        let packed: Vec<&Cloth> = clothes.iter().filter(|c| plan.iter().any(|d| d.ids.contains(&c.id))).collect();
        let had = |c: &Cloth| upper(c) && !c.many && packed.contains(&c);
        // solange die eingepackte Hose sauber ist, braucht es keine zweite
        let spare = |c: &Cloth| {
            !upper(c) && !packed.contains(&c) && packed.iter().any(|p| p.part == c.part && !in_basket(p, &log))
        };
        let without = |left_out: &dyn Fn(&Cloth) -> bool| {
            let rest: Vec<Cloth> = clothes.iter().filter(|c| !left_out(c)).cloned().collect();
            outfit(&rest, &log, matches, &[], &Ask { today, ..*first })
        };

        let mut picked = without(&|c| had(c) || spare(c));
        if picked.match_id.is_none() {
            let saved = without(&had);
            if saved.match_id.is_some() {
                picked = saved;
            }
        }
        if picked.missing.contains(&ClothPart::Top) {
            picked = without(&spare);
        }
        let again = repeats(clothes, &plan, &picked.ids);
        plan.push(TripDay { ids: picked.ids, missing: picked.missing, again });
    }
    plan
}

// ein Oberteil tauscht nur diesen Tag, alles andere jeden Tag, an dem es dran ist; None heißt, nichts anderes passt
pub fn trip_swap(
    clothes: &[Cloth],
    events: &[ClothEvent],
    first: &Ask,
    plan: &[TripDay],
    at: usize,
    id: &str,
) -> Option<Vec<TripDay>> {
    let old = clothes.iter().find(|c| c.id == id)?;
    let wears = |d: &TripDay, id: &str| d.ids.iter().any(|own| own == id);
    let others = (0..plan.len()).filter(|&i| i != at && !upper(old) && wears(&plan[i], id));
    let on: Vec<usize> = iter::once(at).chain(others).collect();

    let mut rest = plan.to_vec();
    for &i in &on {
        rest[i].ids.retain(|own| own != id);
    }
    let mut log = with_trip(events, &rest, first.today);
    let fits: Vec<Cloth> = clothes
        .iter()
        .filter(|c| c.part == old.part && !wears(&rest[at], &c.id))
        .filter(|c| c.id == id || !in_basket(c, &log) && !repeats(clothes, &rest, slice::from_ref(&c.id)))
        .cloned()
        .collect();
    let mut ring: Vec<String> = vec![];
    for turn in 0..fits.len() as u32 {
        let next = outfit(&fits, events, &[], &[], &Ask { turn, ..*first }).ids.into_iter().next();
        ring.extend(next.filter(|id| !ring.contains(id)));
    }
    let here = ring.iter().position(|own| own == id).map_or(0, |i| i + 1);
    ring.rotate_left(here);
    let new = clothes.iter().find(|c| c.id != id && ring.first() == Some(&c.id))?;

    let mut swapped = plan.to_vec();
    for i in on {
        if in_basket(new, &log) || wears(&plan[i], &new.id) {
            continue;
        }
        log.extend(worn_on(slice::from_ref(&new.id), first.today + Days::new(i as u64)));
        for own in swapped[i].ids.iter_mut().filter(|own| *own == id) {
            own.clone_from(&new.id);
        }
    }
    for i in 0..swapped.len() {
        swapped[i].again = repeats(clothes, &swapped[..i], &swapped[i].ids);
    }
    Some(swapped)
}

pub fn dress(pieces: &[(String, Option<u8>)], (from, to): (u8, u8)) -> Option<Dress> {
    let off = |formal: u8| from.saturating_sub(formal).max(formal.saturating_sub(to));
    let rated = pieces.iter().filter_map(|(id, formal)| Some((id, (*formal)?)));
    // max_by_key nimmt bei Gleichstand das letzte, gemeint ist das erste
    let (id, formal) = rated.rev().max_by_key(|&(_, formal)| off(formal))?;
    Some(if formal < from {
        Dress::TooEasy(id.clone())
    } else if formal > to {
        Dress::TooSmart(id.clone())
    } else {
        Dress::Fits
    })
}

pub fn combine(clothes: &[Candidate]) -> Combine {
    // ohne Anlass kommt eine Sache in keinem Vorschlag vor
    let mut waiting: Vec<&Candidate> = clothes.iter().filter(|c| c.occasions != 0).collect();
    waiting.sort_by_key(|c| (c.combined, &c.id));
    let fresh = waiting.iter().filter(|c| c.combined.is_none()).count();
    let has = |part| waiting.iter().any(|c| c.part == part);
    let besides = [ClothPart::Layer, ClothPart::Jacket, ClothPart::Shoes, ClothPart::Extra];
    let wearable =
        has(ClothPart::Top) && has(ClothPart::Bottom) || has(ClothPart::Whole) && besides.into_iter().any(has);
    if !wearable {
        return Combine { ids: vec![], fresh };
    }
    // reihum je Art, sonst gingen bei vielen neuen Oberteilen keine Hosen mit
    let mut seen: HashMap<ClothPart, usize> = HashMap::new();
    let mut lined: Vec<(usize, &Candidate)> = waiting
        .into_iter()
        .map(|c| {
            let place = seen.entry(c.part).or_default();
            *place += 1;
            (*place, c)
        })
        .collect();
    lined.sort_by_key(|(place, _)| *place);
    Combine { ids: lined.iter().take(MAX_COMBINED).map(|(_, c)| c.id.clone()).collect(), fresh }
}

pub fn loads(clothes: &[Cloth], events: &[ClothEvent]) -> Basket {
    let logs = by_cloth(events.iter());
    let mut full: Vec<&Cloth> =
        clothes.iter().filter(|c| logs.get(c.id.as_str()).is_some_and(|log| dirty(c, log))).collect();
    full.sort_by_key(|c| &c.id);

    let mut basket = Basket::default();
    let mut groups: BTreeMap<(Tone, bool), Vec<(Care, String)>> = BTreeMap::new();
    for c in full {
        match (c.care, c.tone) {
            (Some(Care::Hand | Care::Clean), _) => basket.rest.push(c.id.clone()),
            (None, _) if c.delicate || outer(c) => basket.alone.push(c.id.clone()),
            (_, None) => basket.colorless.push(c.id.clone()),
            (care, Some(tone)) => {
                let care = care.unwrap_or(Care::C30);
                groups.entry((tone, care == Care::Gentle)).or_default().push((care, c.id.clone()));
            }
        }
    }
    for ((tone, _), group) in groups {
        let coolest = group.iter().map(|(care, _)| *care).min();
        let ids = group.into_iter().map(|(_, id)| id);
        match coolest {
            Some(care) if ids.len() >= FULL_LOAD => basket.loads.push(Load { tone, care, ids: ids.collect() }),
            _ => basket.rest.extend(ids),
        }
    }
    basket.rest.sort_unstable();
    basket
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;
    use crate::{clock, local_day};

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        call: String,
        args: Value,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseCloth {
        id: String,
        part: String,
        #[serde(default = "two")]
        warmth: u8,
        #[serde(default = "one")]
        wears: u16,
        #[serde(default)]
        rain: bool,
        #[serde(default = "home_and_everyday")]
        occasions: u8,
        #[serde(default)]
        many: bool,
        tone: Option<String>,
        care: Option<String>,
        formal: Option<u8>,
        #[serde(default)]
        delicate: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseCandidate {
        id: String,
        part: String,
        #[serde(default = "home_and_everyday")]
        occasions: u8,
        combined: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseAsk {
        feel: String,
        #[serde(default)]
        cool_morning: bool,
        #[serde(default)]
        rain: bool,
        #[serde(default = "two")]
        occasion: u8,
        today: String,
        #[serde(default)]
        turn: u32,
        #[serde(default = "neat")]
        office: (u8, u8),
    }

    fn one() -> u16 {
        1
    }

    fn two() -> u8 {
        2
    }

    fn home_and_everyday() -> u8 {
        3
    }

    fn neat() -> (u8, u8) {
        (3, 4)
    }

    const PARTS: [(&str, ClothPart); 7] = [
        ("top", ClothPart::Top),
        ("layer", ClothPart::Layer),
        ("bottom", ClothPart::Bottom),
        ("whole", ClothPart::Whole),
        ("jacket", ClothPart::Jacket),
        ("shoes", ClothPart::Shoes),
        ("extra", ClothPart::Extra),
    ];
    const TONES: [(&str, Tone); 3] = [("light", Tone::Light), ("dark", Tone::Dark), ("color", Tone::Color)];
    const CARES: [(&str, Care); 6] = [
        ("c30", Care::C30),
        ("c40", Care::C40),
        ("c60", Care::C60),
        ("gentle", Care::Gentle),
        ("hand", Care::Hand),
        ("clean", Care::Clean),
    ];
    const ACTS: [(&str, ClothAct); 3] =
        [("worn", ClothAct::Worn), ("basket", ClothAct::Basket), ("washed", ClothAct::Washed)];
    const FEELS: [(&str, Feel); 4] =
        [("cold", Feel::Cold), ("cool", Feel::Cool), ("mild", Feel::Mild), ("warm", Feel::Warm)];

    fn named<T: Copy>(table: &[(&str, T)], word: &str) -> T {
        table.iter().find(|(name, _)| *name == word).unwrap_or_else(|| panic!("unbekannt: {word}")).1
    }

    fn word<T: PartialEq>(table: &[(&'static str, T)], kind: T) -> &'static str {
        table.iter().find(|(_, k)| *k == kind).unwrap().0
    }

    fn event(id: &str, at: &str, what: &str) -> ClothEvent {
        let at: DateTime<Utc> = at.parse().unwrap_or_else(|_| panic!("keine Zeit: {at}"));
        let day = local_day(at, chrono_tz::Europe::Berlin, clock(4 * 60));
        ClothEvent { cloth_id: id.into(), day, at, what: named(&ACTS, what) }
    }

    fn take<T: serde::de::DeserializeOwned>(args: &Value) -> T {
        serde_json::from_value(args.clone()).unwrap()
    }

    fn clothes(args: &Value) -> Vec<Cloth> {
        take::<Vec<CaseCloth>>(args)
            .into_iter()
            .map(|c| Cloth {
                id: c.id,
                part: named(&PARTS, &c.part),
                warmth: c.warmth,
                wears: c.wears,
                rain: c.rain,
                occasions: c.occasions,
                many: c.many,
                tone: c.tone.map(|t| named(&TONES, &t)),
                care: c.care.map(|c| named(&CARES, &c)),
                formal: c.formal,
                delicate: c.delicate,
            })
            .collect()
    }

    fn ask(args: &Value) -> Ask {
        let a: CaseAsk = take(args);
        Ask {
            feel: named(&FEELS, &a.feel),
            cool_morning: a.cool_morning,
            rain: a.rain,
            occasion: a.occasion,
            today: day(&a.today),
            turn: a.turn,
            office: a.office,
        }
    }

    // jede Kombination als [ID, Teile …], die Noten daneben in „styles“
    fn matches(args: &Value) -> Vec<Match> {
        let styles: HashMap<String, u8> = args.get("styles").map_or(HashMap::new(), take);
        args.get("matches").map_or(vec![], take::<Vec<Vec<String>>>).into_iter().map(|mut row| {
            let id = row.remove(0);
            Match { style: styles.get(&id).copied(), id, cloth_ids: row }
        }).collect()
    }

    fn told(plan: &[TripDay]) -> Value {
        plan.iter()
            .map(|d| {
                let missing: Vec<&str> = d.missing.iter().map(|p| word(&PARTS, *p)).collect();
                let mut day = json!({ "ids": d.ids, "missing": missing });
                if d.again {
                    day["again"] = json!(true);
                }
                day
            })
            .collect()
    }

    fn run(call: &str, args: &Value, clothes: &[Cloth], events: &[ClothEvent], matches: &[Match]) -> Value {
        let worn: Vec<String> = args.get("worn").map_or(vec![], take);
        match call {
            "cool_morning" => take::<Vec<Option<f64>>>(&args["min"]).into_iter().map(cool_morning).collect(),
            "in_basket" => {
                let mut ids: Vec<&str> =
                    clothes.iter().filter(|c| in_basket(c, events)).map(|c| c.id.as_str()).collect();
                ids.sort_unstable();
                json!(ids)
            }
            "outfit" => {
                let o = outfit(clothes, events, matches, &worn, &ask(&args["ask"]));
                let missing: Vec<&str> = o.missing.iter().map(|p| word(&PARTS, *p)).collect();
                let mut picked = json!({ "ids": o.ids, "missing": missing, "umbrella": o.umbrella });
                if let Some(id) = o.match_id {
                    picked["match"] = json!(id);
                }
                picked
            }
            "outfits" => {
                let refused: Vec<Vec<String>> = args.get("refused").map_or(vec![], take);
                let (ask, most) = (ask(&args["ask"]), take(&args["most"]));
                let c = outfits(clothes, events, matches, &refused, &worn, &ask, most);
                // „Mehr Outfits“ hängt nur an, nichts springt
                let longer = outfits(clothes, events, matches, &refused, &worn, &ask, most + 6);
                assert!(longer.outfits.starts_with(&c.outfits));
                assert_eq!(c.more, longer.outfits.len() > most);
                let rows: Vec<Value> = c.outfits.iter().map(|o| json!([o.match_id, o.ids])).collect();
                let missing: Vec<&str> =
                    c.outfits.first().map_or(vec![], |o| o.missing.iter().map(|p| word(&PARTS, *p)).collect());
                json!({ "outfits": rows, "missing": missing, "more": c.more })
            }
            "same_look" => take::<Vec<(Vec<String>, Vec<String>)>>(&args["pairs"])
                .iter()
                .map(|(a, b)| same_look(clothes, a, b))
                .collect(),
            "shelves" => {
                let keep: Vec<String> = args.get("keep").map_or(vec![], take);
                shelves(clothes, events, &keep, &ask(&args["ask"]))
                    .iter()
                    .map(|s| json!([word(&PARTS, s.part), s.ids, s.fitting]))
                    .collect()
            }
            "turns" => {
                let first = ask(&args["ask"]);
                (0..take(&args["turns"]))
                    .map(|turn| outfit(clothes, events, matches, &worn, &Ask { turn, ..first }).ids)
                    .collect()
            }
            "trip" => {
                let first = ask(&args["ask"]);
                told(&trip(clothes, events, matches, &first, take(&args["days"])))
            }
            "trip_swap" => {
                let plan: Vec<TripDay> = take::<Vec<Vec<String>>>(&args["plan"])
                    .into_iter()
                    .map(|ids| TripDay { ids, ..TripDay::default() })
                    .collect();
                let id: String = take(&args["id"]);
                let first = ask(&args["ask"]);
                trip_swap(clothes, events, &first, &plan, take(&args["at"]), &id).map_or(Value::Null, |p| told(&p))
            }
            "loads" => {
                let b = loads(clothes, events);
                let full: Vec<Value> =
                    b.loads.iter().map(|l| json!([word(&TONES, l.tone), word(&CARES, l.care), l.ids])).collect();
                json!({ "loads": full, "rest": b.rest, "alone": b.alone, "colorless": b.colorless })
            }
            "dress" => take::<Vec<Vec<(String, Option<u8>)>>>(&args["outfits"])
                .iter()
                .map(|pieces| match dress(pieces, take(&args["office"])) {
                    None => Value::Null,
                    Some(Dress::Fits) => json!("fits"),
                    Some(Dress::TooEasy(id)) => json!(["too_easy", id]),
                    Some(Dress::TooSmart(id)) => json!(["too_smart", id]),
                })
                .collect(),
            "combine" => {
                let candidate = |c: CaseCandidate| Candidate {
                    id: c.id,
                    part: named(&PARTS, &c.part),
                    occasions: c.occasions,
                    combined: c.combined.map(|at| at.parse().unwrap()),
                };
                let clothes: Vec<_> = take::<Vec<_>>(&args["candidates"]).into_iter().map(candidate).collect();
                let combine = combine(&clothes);
                json!({ "ids": combine.ids, "fresh": combine.fresh })
            }
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/wardrobe");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 154);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let mut clothes = case.args.get("clothes").map_or(vec![], clothes);
            let mut events: Vec<ClothEvent> = case.args.get("events").map_or(vec![], |rows| {
                take::<Vec<(String, String, String)>>(rows).iter().map(|(id, at, what)| event(id, at, what)).collect()
            });
            let mut matches = matches(&case.args);
            // rückwärts muss dasselbe herauskommen, die Datenbank verspricht keine Reihenfolge
            for order in ["", " rückwärts"] {
                let got = run(&case.call, &case.args, &clothes, &events, &matches);
                if got != case.expect {
                    fails.push(format!("{name}{order} ({}): ist {got}, erwartet {}", case.fall, case.expect));
                }
                clothes.reverse();
                events.reverse();
                matches.reverse();
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    fn cloth(id: String, part: ClothPart, warmth: u8, wears: u16) -> Cloth {
        let (tone, care) = (Some(Tone::Dark), Some(Care::C40));
        let (rain, many, delicate) = (false, false, false);
        Cloth { id, part, warmth, wears, rain, occasions: 2, many, tone, care, formal: None, delicate }
    }

    #[test]
    fn viele_sachen_und_jahre_an_ereignissen() {
        let clothes: Vec<Cloth> =
            (0..5000).map(|i| cloth(format!("{i:05}"), PARTS[i % PARTS.len()].1, (i % 4) as u8, 3)).collect();
        let first: DateTime<Utc> = "2016-01-01T11:00:00Z".parse().unwrap();
        let events: Vec<ClothEvent> = (0..100_000)
            .map(|i| {
                let at = first + chrono::TimeDelta::hours(i);
                let what = ACTS[(i / 5000 % 3) as usize].1;
                ClothEvent { cloth_id: format!("{:05}", i % 5000), day: at.date_naive(), at, what }
            })
            .collect();
        // zuletzt lief für jede Sache „in die Wäsche“
        let all_in = loads(&clothes, &events);
        assert_eq!(all_in.loads.len(), 1);
        assert_eq!(all_in.loads[0].ids.len(), 5000);

        let ask = Ask {
            feel: Feel::Cold,
            cool_morning: false,
            rain: false,
            occasion: 2,
            today: day("2027-12-22"),
            turn: u32::MAX,
            office: neat(),
        };
        assert_eq!(outfit(&clothes, &events, &[], &[], &ask).ids, Vec::<String>::new());
        assert_eq!(outfit(&clothes, &events[..90_000], &[], &[], &ask).ids.len(), 7);
    }

    #[test]
    fn hoechstens_vierzig_sachen_und_immer_auch_hosen() {
        let candidate = |i: usize, part| Candidate { id: format!("{i:02}"), part, occasions: 2, combined: None };
        let mut clothes: Vec<Candidate> = (0..50).map(|i| candidate(i, ClothPart::Top)).collect();
        clothes.extend((50..53).map(|i| candidate(i, ClothPart::Bottom)));
        let Combine { ids, fresh } = combine(&clothes);
        assert_eq!((ids.len(), fresh), (40, 53));
        assert!(["50", "51", "52"].iter().all(|id| ids.iter().any(|i| i == id)));
    }

    #[test]
    fn anziehen_laesst_den_vorschlag_bis_zum_naechsten_tag_stehen() {
        let clothes: Vec<Cloth> = ["hemd1", "hemd2"]
            .map(|id| cloth(id.into(), ClothPart::Top, 1, 1))
            .into_iter()
            .chain([cloth("hose".into(), ClothPart::Bottom, 1, 3), cloth("schuhe".into(), ClothPart::Shoes, 1, 0)])
            .collect();
        let mut ask = Ask {
            feel: Feel::Warm,
            cool_morning: false,
            rain: false,
            occasion: 2,
            today: day("2026-07-01"),
            turn: 0,
            office: neat(),
        };
        let before = outfit(&clothes, &[], &[], &[], &ask);
        assert_eq!(before.ids, ["hemd1", "hose", "schuhe"]);
        let worn: Vec<ClothEvent> = before.ids.iter().map(|id| event(id, "2026-07-01T06:00:00Z", "worn")).collect();
        assert_eq!(outfit(&clothes, &worn, &[], &[], &ask), before);
        ask.today = day("2026-07-02");
        assert_eq!(outfit(&clothes, &worn, &[], &[], &ask).ids, ["hemd2", "hose", "schuhe"]);
    }
}
