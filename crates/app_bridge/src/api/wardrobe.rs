use chrono::NaiveDate;
use domain::{wardrobe, weather};

use crate::api::motivation::at;
use crate::api::tasks::parse_day;

pub enum ClothPart {
    Top,
    Layer,
    Bottom,
    Whole,
    Jacket,
    Shoes,
    Extra,
}

pub enum Tone {
    Light,
    Dark,
    Color,
}

pub enum Care {
    C30,
    C40,
    C60,
    Gentle,
    Hand,
    Clean,
}

pub enum ClothAct {
    Worn,
    Basket,
    Washed,
}

pub enum ClothFeel {
    Cold,
    Cool,
    Mild,
    Warm,
}

/// `occasions` als Bitmaske Zuhause 1, Alltag 2, Schick 4, Sport 8, Büro 16; `formal` von 1 bis 5.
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

pub struct ClothMark {
    pub cloth_id: String,
    pub day: String,
    pub at_ms: i64,
    pub what: ClothAct,
}

/// `min` ist die Tiefsttemperatur, `occasion` genau ein Bit aus `Cloth.occasions`, `office_*` die Bürospanne.
pub struct ClothAsk {
    pub feel: ClothFeel,
    pub min: Option<f64>,
    pub rain: bool,
    pub occasion: u8,
    pub today: String,
    pub turn: u32,
    pub office_from: u8,
    pub office_to: u8,
}

/// Eine gespeicherte Kombination, die gefällt; `style` ist Claudes Note von 1 bis 10.
pub struct ClothMatch {
    pub id: String,
    pub cloth_ids: Vec<String>,
    pub style: Option<u8>,
}

/// `combined_ms`: zuletzt mit nach Kombinationen gefragt, sonst `None`.
pub struct ClothCandidate {
    pub id: String,
    pub part: ClothPart,
    pub occasions: u8,
    pub combined_ms: Option<i64>,
}

/// `ids` ist leer, wenn sich daraus nichts anziehen lässt; `fresh` zählt, was noch nie dabei war.
pub struct Combine {
    pub ids: Vec<String>,
    pub fresh: u32,
}

/// `match_id`: die gespeicherte Kombination, aus der es kommt.
pub struct Outfit {
    pub ids: Vec<String>,
    pub missing: Vec<ClothPart>,
    pub umbrella: bool,
    pub match_id: Option<String>,
}

/// `more`: es gibt noch weitere als die verlangten.
pub struct ClothChoice {
    pub outfits: Vec<Outfit>,
    pub more: bool,
}

/// Die ersten `fitting` passen heute, der Rest ist nur sauber oder mitgebracht.
pub struct ClothShelf {
    pub part: ClothPart,
    pub ids: Vec<String>,
    pub fitting: u32,
}

/// `again`: das Oberteil war auf der Reise schon dran.
pub struct TripDay {
    pub day: String,
    pub ids: Vec<String>,
    pub missing: Vec<ClothPart>,
    pub again: bool,
}

pub struct WashLoad {
    pub tone: Tone,
    pub care: Care,
    pub ids: Vec<String>,
}

/// `alone` sind ohne Etikett zu heikel für eine Ladung, bei `colorless` fehlt der Farbton.
pub struct Basket {
    pub loads: Vec<WashLoad>,
    pub rest: Vec<String>,
    pub alone: Vec<String>,
    pub colorless: Vec<String>,
}

pub struct DressPiece {
    pub id: String,
    pub formal: Option<u8>,
}

pub enum DressFit {
    Fits,
    TooEasy,
    TooSmart,
}

/// `id` ist das Teil, das am weitesten daneben liegt, bei `Fits` keines.
pub struct DressVerdict {
    pub fit: DressFit,
    pub id: Option<String>,
}

fn to_part(part: ClothPart) -> wardrobe::ClothPart {
    match part {
        ClothPart::Top => wardrobe::ClothPart::Top,
        ClothPart::Layer => wardrobe::ClothPart::Layer,
        ClothPart::Bottom => wardrobe::ClothPart::Bottom,
        ClothPart::Whole => wardrobe::ClothPart::Whole,
        ClothPart::Jacket => wardrobe::ClothPart::Jacket,
        ClothPart::Shoes => wardrobe::ClothPart::Shoes,
        ClothPart::Extra => wardrobe::ClothPart::Extra,
    }
}

fn from_part(part: wardrobe::ClothPart) -> ClothPart {
    match part {
        wardrobe::ClothPart::Top => ClothPart::Top,
        wardrobe::ClothPart::Layer => ClothPart::Layer,
        wardrobe::ClothPart::Bottom => ClothPart::Bottom,
        wardrobe::ClothPart::Whole => ClothPart::Whole,
        wardrobe::ClothPart::Jacket => ClothPart::Jacket,
        wardrobe::ClothPart::Shoes => ClothPart::Shoes,
        wardrobe::ClothPart::Extra => ClothPart::Extra,
    }
}

fn to_ask(ask: &ClothAsk) -> Result<wardrobe::Ask, String> {
    Ok(wardrobe::Ask {
        feel: match ask.feel {
            ClothFeel::Cold => weather::Feel::Cold,
            ClothFeel::Cool => weather::Feel::Cool,
            ClothFeel::Mild => weather::Feel::Mild,
            ClothFeel::Warm => weather::Feel::Warm,
        },
        cool_morning: wardrobe::cool_morning(ask.min),
        rain: ask.rain,
        occasion: ask.occasion,
        today: parse_day(&ask.today)?,
        turn: ask.turn,
        office: (ask.office_from, ask.office_to),
    })
}

fn to_matches(matches: Vec<ClothMatch>) -> Vec<wardrobe::Match> {
    matches.into_iter().map(|m| wardrobe::Match { id: m.id, cloth_ids: m.cloth_ids, style: m.style }).collect()
}

fn from_outfit(outfit: wardrobe::Outfit) -> Outfit {
    Outfit {
        ids: outfit.ids,
        missing: outfit.missing.into_iter().map(from_part).collect(),
        umbrella: outfit.umbrella,
        match_id: outfit.match_id,
    }
}

fn from_plan(plan: Vec<wardrobe::TripDay>, start: NaiveDate) -> Vec<TripDay> {
    let days = start.iter_days().zip(plan);
    days.map(|(day, d)| TripDay {
        day: day.to_string(),
        ids: d.ids,
        missing: d.missing.into_iter().map(from_part).collect(),
        again: d.again,
    })
    .collect()
}

fn to_cloth(c: Cloth) -> wardrobe::Cloth {
    wardrobe::Cloth {
        id: c.id,
        part: to_part(c.part),
        warmth: c.warmth,
        wears: c.wears,
        rain: c.rain,
        occasions: c.occasions,
        many: c.many,
        tone: c.tone.map(|tone| match tone {
            Tone::Light => wardrobe::Tone::Light,
            Tone::Dark => wardrobe::Tone::Dark,
            Tone::Color => wardrobe::Tone::Color,
        }),
        care: c.care.map(|care| match care {
            Care::C30 => wardrobe::Care::C30,
            Care::C40 => wardrobe::Care::C40,
            Care::C60 => wardrobe::Care::C60,
            Care::Gentle => wardrobe::Care::Gentle,
            Care::Hand => wardrobe::Care::Hand,
            Care::Clean => wardrobe::Care::Clean,
        }),
        formal: c.formal,
        delicate: c.delicate,
    }
}

fn to_events(log: Vec<ClothMark>) -> Result<Vec<wardrobe::ClothEvent>, String> {
    log.into_iter()
        .map(|e| {
            Ok(wardrobe::ClothEvent {
                day: parse_day(&e.day)?,
                at: at(e.at_ms)?,
                cloth_id: e.cloth_id,
                what: match e.what {
                    ClothAct::Worn => wardrobe::ClothAct::Worn,
                    ClothAct::Basket => wardrobe::ClothAct::Basket,
                    ClothAct::Washed => wardrobe::ClothAct::Washed,
                },
            })
        })
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn cloth_feel(max: f64) -> ClothFeel {
    match weather::feel(max) {
        weather::Feel::Cold => ClothFeel::Cold,
        weather::Feel::Cool => ClothFeel::Cool,
        weather::Feel::Mild => ClothFeel::Mild,
        weather::Feel::Warm => ClothFeel::Warm,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn cloth_outfit(
    clothes: Vec<Cloth>,
    log: Vec<ClothMark>,
    matches: Vec<ClothMatch>,
    worn: Vec<String>,
    ask: ClothAsk,
) -> Result<Outfit, String> {
    let clothes: Vec<_> = clothes.into_iter().map(to_cloth).collect();
    let ask = to_ask(&ask)?;
    let matches = to_matches(matches);
    Ok(from_outfit(wardrobe::outfit(&clothes, &to_events(log)?, &matches, &worn, &ask)))
}

/// Höchstens `most` verschiedene, `worn` ist in jedem dabei. `refused` sind die abgelehnten.
#[flutter_rust_bridge::frb(sync)]
pub fn cloth_outfits(
    clothes: Vec<Cloth>,
    log: Vec<ClothMark>,
    matches: Vec<ClothMatch>,
    refused: Vec<Vec<String>>,
    worn: Vec<String>,
    ask: ClothAsk,
    most: u32,
) -> Result<ClothChoice, String> {
    let clothes: Vec<_> = clothes.into_iter().map(to_cloth).collect();
    let (events, matches) = (to_events(log)?, to_matches(matches));
    let picked = wardrobe::outfits(&clothes, &events, &matches, &refused, &worn, &to_ask(&ask)?, most as usize);
    Ok(ClothChoice { outfits: picked.outfits.into_iter().map(from_outfit).collect(), more: picked.more })
}

/// Je Art eine Reihe; was in `keep` steht, bleibt auch schmutzig dabei.
#[flutter_rust_bridge::frb(sync)]
pub fn cloth_shelves(
    clothes: Vec<Cloth>,
    log: Vec<ClothMark>,
    keep: Vec<String>,
    ask: ClothAsk,
) -> Result<Vec<ClothShelf>, String> {
    let clothes: Vec<_> = clothes.into_iter().map(to_cloth).collect();
    let shelves = wardrobe::shelves(&clothes, &to_events(log)?, &keep, &to_ask(&ask)?);
    Ok(shelves
        .into_iter()
        .map(|s| ClothShelf { part: from_part(s.part), ids: s.ids, fitting: s.fitting as u32 })
        .collect())
}

/// Ob eine Ablehnung von `a` auch `b` träfe.
#[flutter_rust_bridge::frb(sync)]
pub fn cloth_same_look(clothes: Vec<Cloth>, a: Vec<String>, b: Vec<String>) -> bool {
    let clothes: Vec<_> = clothes.into_iter().map(to_cloth).collect();
    wardrobe::same_look(&clothes, &a, &b)
}

/// Ab `ask.today` je Tag ein Outfit, höchstens sieben.
#[flutter_rust_bridge::frb(sync)]
pub fn cloth_trip(
    clothes: Vec<Cloth>,
    log: Vec<ClothMark>,
    matches: Vec<ClothMatch>,
    ask: ClothAsk,
    end_day: String,
) -> Result<Vec<TripDay>, String> {
    let clothes: Vec<_> = clothes.into_iter().map(to_cloth).collect();
    let first = to_ask(&ask)?;
    let days = (parse_day(&end_day)? - first.today).num_days().max(0) as usize + 1;
    Ok(from_plan(wardrobe::trip(&clothes, &to_events(log)?, &to_matches(matches), &first, days), first.today))
}

/// `None` heißt, dafür passt nichts anderes.
#[flutter_rust_bridge::frb(sync)]
pub fn cloth_trip_swap(
    clothes: Vec<Cloth>,
    log: Vec<ClothMark>,
    ask: ClothAsk,
    plan: Vec<TripDay>,
    at: u32,
    id: String,
) -> Result<Option<Vec<TripDay>>, String> {
    let clothes: Vec<_> = clothes.into_iter().map(to_cloth).collect();
    let first = to_ask(&ask)?;
    let plan: Vec<_> = plan
        .into_iter()
        .map(|d| wardrobe::TripDay {
            ids: d.ids,
            missing: d.missing.into_iter().map(to_part).collect(),
            again: d.again,
        })
        .collect();
    let swapped = wardrobe::trip_swap(&clothes, &to_events(log)?, &first, &plan, at as usize, &id);
    Ok(swapped.map(|plan| from_plan(plan, first.today)))
}

/// Welche Sachen beim nächsten Fragen mitgehen, höchstens 40.
#[flutter_rust_bridge::frb(sync)]
pub fn cloth_combine(clothes: Vec<ClothCandidate>) -> Result<Combine, String> {
    let clothes = clothes
        .into_iter()
        .map(|c| {
            Ok(wardrobe::Candidate {
                id: c.id,
                part: to_part(c.part),
                occasions: c.occasions,
                combined: c.combined_ms.map(at).transpose()?,
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    let combine = wardrobe::combine(&clothes);
    Ok(Combine { ids: combine.ids, fresh: combine.fresh as u32 })
}

#[flutter_rust_bridge::frb(sync)]
pub fn cloth_basket(clothes: Vec<Cloth>, log: Vec<ClothMark>) -> Result<Basket, String> {
    let clothes: Vec<_> = clothes.into_iter().map(to_cloth).collect();
    let basket = wardrobe::loads(&clothes, &to_events(log)?);
    Ok(Basket {
        loads: basket
            .loads
            .into_iter()
            .map(|load| WashLoad {
                tone: match load.tone {
                    wardrobe::Tone::Light => Tone::Light,
                    wardrobe::Tone::Dark => Tone::Dark,
                    wardrobe::Tone::Color => Tone::Color,
                },
                care: match load.care {
                    wardrobe::Care::C30 => Care::C30,
                    wardrobe::Care::C40 => Care::C40,
                    wardrobe::Care::C60 => Care::C60,
                    wardrobe::Care::Gentle => Care::Gentle,
                    wardrobe::Care::Hand => Care::Hand,
                    wardrobe::Care::Clean => Care::Clean,
                },
                ids: load.ids,
            })
            .collect(),
        rest: basket.rest,
        alone: basket.alone,
        colorless: basket.colorless,
    })
}

/// `None`, wenn bei keinem Teil `formal` bekannt ist.
#[flutter_rust_bridge::frb(sync)]
pub fn cloth_dress(pieces: Vec<DressPiece>, office_from: u8, office_to: u8) -> Option<DressVerdict> {
    let pieces: Vec<_> = pieces.into_iter().map(|p| (p.id, p.formal)).collect();
    let (fit, id) = match wardrobe::dress(&pieces, (office_from, office_to))? {
        wardrobe::Dress::Fits => (DressFit::Fits, None),
        wardrobe::Dress::TooEasy(id) => (DressFit::TooEasy, Some(id)),
        wardrobe::Dress::TooSmart(id) => (DressFit::TooSmart, Some(id)),
    };
    Some(DressVerdict { fit, id })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cloth(id: &str, part: ClothPart, warmth: u8) -> Cloth {
        Cloth {
            id: id.into(),
            part,
            warmth,
            wears: 1,
            rain: false,
            occasions: 2,
            many: false,
            tone: Some(Tone::Dark),
            care: Some(Care::C40),
            formal: None,
            delicate: false,
        }
    }

    fn worn(id: &str, day: &str, at_ms: i64) -> ClothMark {
        ClothMark { cloth_id: id.into(), day: day.into(), at_ms, what: ClothAct::Worn }
    }

    fn ask(feel: ClothFeel, min: Option<f64>) -> ClothAsk {
        let today = "2026-12-22".into();
        ClothAsk { feel, min, rain: true, occasion: 2, today, turn: 0, office_from: 3, office_to: 4 }
    }

    #[test]
    fn outfit_mit_dem_was_fehlt() {
        let clothes = || {
            vec![
                cloth("jeans", ClothPart::Bottom, 2),
                cloth("shirt", ClothPart::Top, 1),
                cloth("pulli", ClothPart::Layer, 2),
            ]
        };
        let mild = cloth_outfit(clothes(), vec![], vec![], vec![], ask(ClothFeel::Mild, Some(12.0))).unwrap();
        assert_eq!(mild.ids, ["shirt", "jeans"]);
        assert!(matches!(mild.missing[..], [ClothPart::Shoes]) && mild.umbrella);
        let cool = cloth_outfit(clothes(), vec![], vec![], vec![], ask(ClothFeel::Mild, Some(11.9))).unwrap();
        assert_eq!(cool.ids, ["shirt", "pulli", "jeans"]);
        let log = vec![worn("shirt", "2026-12-21", 1)];
        let dirty = cloth_outfit(clothes(), log, vec![], vec![], ask(ClothFeel::Mild, None)).unwrap();
        assert_eq!(dirty.ids, ["jeans"]);
    }

    #[test]
    fn mehrere_outfits_und_reihen() {
        let clothes = || {
            let shirts = ["a", "b"].map(|id| cloth(id, ClothPart::Top, 1)).into_iter();
            shirts.chain([cloth("jeans", ClothPart::Bottom, 2), cloth("schuh", ClothPart::Shoes, 2)]).collect()
        };
        let mild = || ask(ClothFeel::Mild, None);
        let refused = vec![vec!["a".into(), "jeans".into()]];
        let all = cloth_outfits(clothes(), vec![], vec![], vec![], vec![], mild(), 1).unwrap();
        assert!(all.outfits.len() == 1 && all.more);
        let left = cloth_outfits(clothes(), vec![], vec![], refused, vec![], mild(), 6).unwrap();
        assert_eq!(left.outfits.iter().map(|o| o.ids.join(" ")).collect::<Vec<_>>(), ["b jeans schuh"]);
        assert!(!left.more);

        let log = || vec![worn("a", "2026-12-21", 1)];
        let tops = |keep: Vec<String>| cloth_shelves(clothes(), log(), keep, mild()).unwrap().remove(0);
        assert_eq!((tops(vec![]).ids, tops(vec![]).fitting), (vec!["b".to_string()], 1));
        assert_eq!(tops(vec!["a".into()]).ids, ["b", "a"]);

        let look = |ids: &[&str]| ids.iter().map(|id| id.to_string()).collect::<Vec<_>>();
        assert!(cloth_same_look(clothes(), look(&["a", "jeans"]), look(&["jeans", "a", "schuh"])));
        assert!(!cloth_same_look(clothes(), look(&["a", "jeans"]), look(&["b", "jeans"])));
    }

    #[test]
    fn reise_und_tauschen() {
        let clothes = || {
            let shirts = ["a", "b", "c"].map(|id| cloth(id, ClothPart::Top, 1)).into_iter();
            shirts.chain([Cloth { wears: 0, ..cloth("jeans", ClothPart::Bottom, 2) }]).collect::<Vec<_>>()
        };
        let first = || ask(ClothFeel::Mild, None);
        let plan = cloth_trip(clothes(), vec![], vec![], first(), "2026-12-23".into()).unwrap();
        assert_eq!(plan.iter().map(|d| d.day.as_str()).collect::<Vec<_>>(), ["2026-12-22", "2026-12-23"]);
        assert_eq!(plan[1].ids, ["b", "jeans"]);
        assert!(matches!(plan[1].missing[..], [ClothPart::Shoes]) && !plan[1].again);

        let swapped = cloth_trip_swap(clothes(), vec![], first(), plan, 1, "b".into()).unwrap().unwrap();
        assert_eq!(swapped[1].ids, ["c", "jeans"]);
        assert!(matches!(swapped[1].missing[..], [ClothPart::Shoes]));
        assert!(cloth_trip_swap(clothes(), vec![], first(), swapped, 0, "jeans".into()).unwrap().is_none());
        assert_eq!(cloth_trip(clothes(), vec![], vec![], first(), "2026-12-01".into()).unwrap().len(), 1);
    }

    #[test]
    fn gespeicherte_kombination_und_was_mitgeht() {
        let clothes = ["a", "b"].map(|id| cloth(id, ClothPart::Top, 1)).into_iter();
        let clothes: Vec<_> = clothes.chain([cloth("jeans", ClothPart::Bottom, 2)]).collect();
        let saved = |id: &str, top: &str, style| {
            let cloth_ids = vec![top.into(), "jeans".into()];
            ClothMatch { id: id.into(), cloth_ids, style }
        };
        let matches = vec![saved("a", "a", None), saved("m", "b", Some(8))];
        let picked = cloth_outfit(clothes, vec![], matches, vec![], ask(ClothFeel::Mild, None)).unwrap();
        assert_eq!(picked.ids, ["b", "jeans"]);
        assert_eq!(picked.match_id.as_deref(), Some("m"));
        let candidate = |id: &str, part, combined_ms| ClothCandidate { id: id.into(), part, occasions: 2, combined_ms };
        let combine = cloth_combine(vec![
            candidate("b", ClothPart::Top, Some(1)),
            candidate("a", ClothPart::Top, None),
            candidate("jeans", ClothPart::Bottom, None),
        ]);
        let combine = combine.unwrap();
        assert_eq!((combine.ids, combine.fresh), (vec!["a".into(), "jeans".into(), "b".into()], 2));
    }

    #[test]
    fn korb_mit_ladung_und_was_einzeln_bleibt() {
        let mut clothes: Vec<_> = ["a", "b", "c", "d", "e"].map(|id| cloth(id, ClothPart::Top, 1)).into();
        clothes[4].care = None;
        clothes.push(Cloth { care: None, delicate: true, ..cloth("f", ClothPart::Top, 1) });
        clothes.push(Cloth { care: Some(Care::Hand), ..cloth("g", ClothPart::Top, 1) });
        clothes.push(Cloth { tone: None, ..cloth("h", ClothPart::Top, 1) });
        let log = ["a", "b", "c", "d", "e", "f", "g", "h"].map(|id| worn(id, "2026-12-20", 1)).into();
        let basket = cloth_basket(clothes, log).unwrap();
        assert_eq!(basket.loads.len(), 1);
        assert_eq!(basket.loads[0].ids, ["a", "b", "c", "d", "e"]);
        assert!(matches!((&basket.loads[0].tone, &basket.loads[0].care), (Tone::Dark, Care::C30)));
        assert_eq!([basket.rest, basket.alone, basket.colorless], [["g"], ["f"], ["h"]]);
    }

    #[test]
    fn buero_mit_urteil() {
        let clothes = vec![
            cloth("a_shirt", ClothPart::Top, 1),
            Cloth { formal: Some(5), ..cloth("smoking", ClothPart::Top, 1) },
            cloth("sneaker", ClothPart::Shoes, 2),
        ];
        let office = ClothAsk { occasion: 16, office_from: 4, office_to: 5, ..ask(ClothFeel::Mild, None) };
        assert_eq!(cloth_outfit(clothes, vec![], vec![], vec![], office).unwrap().ids, ["smoking", "sneaker"]);

        let verdict = |formal| cloth_dress(vec![DressPiece { id: "a".into(), formal }], 3, 4);
        assert!(verdict(None).is_none());
        assert!(matches!(verdict(Some(3)), Some(DressVerdict { fit: DressFit::Fits, id: None })));
        assert!(matches!(verdict(Some(2)), Some(DressVerdict { fit: DressFit::TooEasy, id: Some(id) }) if id == "a"));
        assert!(matches!(verdict(Some(5)), Some(DressVerdict { fit: DressFit::TooSmart, id: Some(id) }) if id == "a"));
    }

    #[test]
    fn gefuehl_und_kaputter_tag() {
        assert!(matches!(cloth_feel(7.9), ClothFeel::Cold));
        assert!(matches!(cloth_feel(23.0), ClothFeel::Warm));
        let err = cloth_outfit(vec![], vec![worn("a", "gestern", 1)], vec![], vec![], ask(ClothFeel::Warm, None))
            .err()
            .unwrap();
        assert_eq!(err, "kein Datum: gestern");
    }
}
