use std::fmt;
use std::marker::PhantomData;

use schemars::JsonSchema;
use serde::de::{Error, IgnoredAny, SeqAccess, Visitor};
use serde::{Deserialize, Deserializer, Serialize};

pub const PUSH_MAX: usize = 200;
pub const PUSH_BYTES: usize = 2 << 20;
pub const PULL_DEFAULT: u32 = 500;
pub const PULL_MAX: u32 = 1000;
pub const PULL_BYTES: i64 = 4 << 20;
pub const SEALED_MAX: usize = 64 << 10;
pub const ACCOUNT_RECORDS: i64 = 500_000;
pub const ACCOUNT_BYTES: i64 = 512 << 20;
pub const PASSWORD_MIN: usize = 12;
pub const PASSWORD_MAX: usize = 256;
pub const ACCESS_SECS: i64 = 900;
pub const REFRESH_DAYS: i64 = 90;
pub const UNCLAIMED_DAYS: i64 = 30;
pub const IMAGES_MAX: usize = 3;
pub const POTS_MAX: usize = 20;
pub const INGREDIENTS_MAX: usize = 200;
pub const PIECES_MAX: usize = 40;
pub const CHECK_PIECES_MAX: usize = 8;
pub const AVOID_MAX: usize = 50;
pub const OUTFITS_MAX: usize = 12;
pub const FOODS_MAX: usize = 40;
pub const IDEAS_MAX: usize = 3;
pub const PAIR_PUSH_MAX: usize = 50;
pub const PAIR_PULL_MAX: i64 = 500;
pub const PAIR_PULL_BYTES: i64 = 128 << 10;
pub const PAIR_SEALED_MAX: usize = 4 << 10;
pub const PAIR_RECORDS: i64 = 2000;
pub const INVITE_SECS: i64 = 600;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LoginReq {
    pub email: String,
    pub password: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub code: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub recovery_code: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Tokens {
    pub access_token: String,
    pub access_expires_in: i64,
    pub refresh_token: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SessionResp {
    pub user_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub key_check: Option<String>,
    pub epoch: String,
    pub tokens: Tokens,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct RefreshReq {
    pub refresh_token: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct KeyCheckReq {
    pub key_check: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PasskeyTask<T> {
    pub ticket: String,
    pub options: T,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PasskeyAnswer<T> {
    pub ticket: String,
    pub credential: T,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PasskeySessionResp {
    #[serde(flatten)]
    pub session: SessionResp,
    pub email: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Change {
    pub tbl: String,
    pub id: String,
    pub base: u64,
    pub keyed: bool,
    pub deleted: bool,
    pub sealed: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PushReq {
    pub epoch: String,
    pub key_check: String,
    pub changes: Vec<Change>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PushStatus {
    Ok,
    Rejected,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Reason {
    Deleted,
    Invalid,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Record {
    pub tbl: String,
    pub id: String,
    pub version: u64,
    pub seq: u64,
    pub deleted: bool,
    pub sealed: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PushResult {
    pub id: String,
    pub status: PushStatus,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub version: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<Reason>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current: Option<Record>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PushResp {
    pub results: Vec<PushResult>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ClaimReq {
    pub epoch: String,
    pub key_check: String,
    pub cursor: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ClaimResp {
    pub epoch: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PullReq {
    pub epoch: String,
    pub key_check: String,
    pub cursor: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub limit: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PullResp {
    pub epoch: String,
    pub epoch_seq: u64,
    pub cursor: u64,
    pub more: bool,
    pub records: Vec<Record>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairNewReq {
    pub token_hash: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairInviteReq {
    pub secret_hash: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairJoinReq {
    pub secret: String,
    pub token_hash: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairChange {
    pub id: String,
    pub base: u64,
    pub deleted: bool,
    pub sealed: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairPushReq {
    pub changes: Vec<PairChange>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PairStatus {
    Ok,
    Conflict,
    Full,
    Invalid,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairRecord {
    pub id: String,
    pub version: u64,
    pub seq: u64,
    pub deleted: bool,
    pub sealed: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairResult {
    pub id: String,
    pub status: PairStatus,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub version: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub current: Option<PairRecord>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairPushResp {
    pub results: Vec<PairResult>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairPullReq {
    pub cursor: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairPullResp {
    pub cursor: u64,
    pub more: bool,
    pub joined: bool,
    pub records: Vec<PairRecord>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    BadRequest,
    Unauthorized,
    BadLogin,
    RefreshInvalid,
    SessionRevoked,
    NotFound,
    KeySet,
    Resync,
    KeyMismatch,
    TakenOver,
    Behind,
    TooLarge,
    TooMany,
    Internal,
    AiOff,
    AiBusy,
    AiLimit,
    AiUnreadable,
    ReceiptTooLong,
    LoginAgain,
    BadPasskey,
    PasskeysFull,
    PairGone,
    PairTaken,
    InviteInvalid,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ErrorResp {
    pub error: ErrorCode,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub retry_after: Option<u64>,
}

// Bricht beim ersten Eintrag zu viel ab, Millionen leerer Texte füllen sonst beim Einlesen den Speicher
fn at_most<'de, D: Deserializer<'de>, T: Deserialize<'de>, const MAX: usize>(from: D) -> Result<Vec<T>, D::Error> {
    struct Short<T, const MAX: usize>(PhantomData<T>);

    impl<'de, T: Deserialize<'de>, const MAX: usize> Visitor<'de> for Short<T, MAX> {
        type Value = Vec<T>;

        fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
            write!(f, "höchstens {MAX} Einträge")
        }

        fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Vec<T>, A::Error> {
            let mut list = vec![];
            while list.len() < MAX {
                match seq.next_element()? {
                    Some(one) => list.push(one),
                    None => return Ok(list),
                }
            }
            match seq.next_element::<IgnoredAny>()? {
                Some(_) => Err(A::Error::invalid_length(MAX + 1, &self)),
                None => Ok(list),
            }
        }
    }

    from.deserialize_seq(Short::<T, MAX>(PhantomData))
}

// Ab hier kein Debug, damit Text, Bild und Antwort in keinem Log landen können
#[derive(Clone, Serialize, Deserialize)]
pub struct RecipeReq {
    pub text: String,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
pub struct RecipeResp {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub servings: Option<u32>,
    pub ingredients: Vec<Ingredient>,
    pub steps: Vec<String>,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
pub struct Ingredient {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub amount: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unit: Option<String>,
    pub name: String,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct MealReq {
    pub image: String,
    #[serde(deserialize_with = "at_most::<_, _, POTS_MAX>")]
    pub pots: Vec<Pot>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Pot {
    #[serde(rename = "ref")]
    pub number: u32,
    pub name: String,
    pub servings: f64,
    #[serde(deserialize_with = "at_most::<_, _, INGREDIENTS_MAX>")]
    pub ingredients: Vec<String>,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct MealResp {
    #[serde(rename = "ref", skip_serializing_if = "Option::is_none")]
    pub pot: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub portions: Option<f64>,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kcal_low: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kcal_high: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub protein: Option<Range>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fat: Option<Range>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub carbs: Option<Range>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub parts: Vec<MealPart>,
}

#[derive(Clone, Copy, Serialize, Deserialize)]
pub struct Range {
    pub low: u32,
    pub high: u32,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct MealPart {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub count: Option<u32>,
    pub grams: u32,
    pub kcal: u32,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct ReceiptReq {
    #[serde(deserialize_with = "at_most::<_, _, IMAGES_MAX>")]
    pub images: Vec<String>,
}

#[derive(Clone, Default, Serialize, Deserialize)]
pub struct ReceiptResp {
    pub readable: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shop: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub date: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub time: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub number: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total_cents: Option<i64>,
    pub dropped: u32,
    pub lines: Vec<ReceiptLine>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct ReceiptLine {
    pub raw: String,
    pub kind: LineKind,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub qty: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unit_cents: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub weight_g: Option<i64>,
    pub cents: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub for_line: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub guess: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub household: Option<bool>,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LineKind {
    Goods,
    Deposit,
    DepositReturn,
    Discount,
    Other,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct ImageReq {
    pub image: String,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
pub struct GarmentResp {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub part: Option<ClothPart>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub warmth: Option<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub color: Option<ClothColor>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub formal: Option<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub delicate: Option<bool>,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum ClothPart {
    Top,
    Layer,
    Bottom,
    Whole,
    Jacket,
    Shoes,
    Extra,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub enum ClothColor {
    #[serde(rename = "Schwarz")]
    Black,
    #[serde(rename = "Weiß")]
    White,
    #[serde(rename = "Grau")]
    Grey,
    #[serde(rename = "Blau")]
    Blue,
    #[serde(rename = "Grün")]
    Green,
    #[serde(rename = "Rot")]
    Red,
    #[serde(rename = "Beige")]
    Beige,
    #[serde(rename = "Bunt")]
    Mixed,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct OutfitsReq {
    #[serde(deserialize_with = "at_most::<_, _, PIECES_MAX>")]
    pub pieces: Vec<Piece>,
    #[serde(deserialize_with = "combos")]
    pub avoid: Vec<Vec<u32>>,
}

fn combos<'de, D: Deserializer<'de>>(from: D) -> Result<Vec<Vec<u32>>, D::Error> {
    #[derive(Deserialize)]
    struct Combo(#[serde(deserialize_with = "at_most::<_, _, PIECES_MAX>")] Vec<u32>);

    let combos = at_most::<_, Combo, AVOID_MAX>(from)?;
    Ok(combos.into_iter().map(|c| c.0).collect())
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Piece {
    pub number: u32,
    pub part: ClothPart,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub color: Option<ClothColor>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub image: Option<String>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct OutfitsResp {
    pub outfits: Vec<Match>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Match {
    pub numbers: Vec<u32>,
    pub why: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub style: Option<u8>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct OutfitCheckReq {
    #[serde(deserialize_with = "at_most::<_, _, CHECK_PIECES_MAX>")]
    pub pieces: Vec<Piece>,
    pub occasion: Occasion,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Occasion {
    Home,
    Everyday,
    Office,
    Smart,
    Sport,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
pub struct OutfitCheckResp {
    pub why: String,
    pub style: u8,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
pub struct CareLabelResp {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub care: Option<Care>,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Care {
    C30,
    C40,
    C60,
    Gentle,
    Hand,
    Clean,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct PackResp {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    pub table: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kcal100: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub protein100: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fat100: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub carbs100: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pack_amount: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pack_unit: Option<PackUnit>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub piece_g: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub piece_word: Option<String>,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum PackUnit {
    G,
    Ml,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct PlantReq {
    pub image: String,
    pub mode: PlantMode,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PlantMode {
    Identify,
    Trouble,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
pub struct PlantResp {
    pub species: Vec<Species>,
    pub checks: Vec<String>,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
pub struct Species {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub botanical: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub light: Option<PlantLight>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub water: Option<PlantWater>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub summer_days: Option<u16>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub winter_days: Option<u16>,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub enum PlantLight {
    #[serde(rename = "sonnig")]
    Sunny,
    #[serde(rename = "hell")]
    Bright,
    #[serde(rename = "hell, keine direkte Sonne")]
    Indirect,
    #[serde(rename = "hell bis halbschattig")]
    BrightToHalf,
    #[serde(rename = "halbschattig")]
    Half,
    #[serde(rename = "hell bis schattig")]
    BrightToShady,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub enum PlantWater {
    #[serde(rename = "wenig")]
    Little,
    #[serde(rename = "mittel")]
    Medium,
    #[serde(rename = "viel")]
    Much,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct FridgeReq {
    #[serde(deserialize_with = "at_most::<_, _, IMAGES_MAX>")]
    pub images: Vec<String>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct FridgeResp {
    pub foods: Vec<SeenFood>,
    pub other: bool,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct SeenFood {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub also: Option<String>,
    pub sure: bool,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct DishesReq {
    #[serde(deserialize_with = "at_most::<_, _, FOODS_MAX>")]
    pub foods: Vec<String>,
    #[serde(deserialize_with = "at_most::<_, _, FOODS_MAX>")]
    pub first: Vec<String>,
    #[serde(deserialize_with = "at_most::<_, _, AVOID_MAX>")]
    pub never: Vec<String>,
    pub effort: DishEffort,
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum DishEffort {
    None,
    Quick,
    Cook,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
pub struct DishesResp {
    pub dishes: Vec<DishIdea>,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
pub struct DishIdea {
    pub name: String,
    pub effort: DishEffort,
    pub uses: Vec<String>,
    pub missing: Vec<String>,
    pub ingredients: Vec<String>,
    pub steps: Vec<String>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct FlyerReq {
    #[serde(deserialize_with = "at_most::<_, _, IMAGES_MAX>")]
    pub images: Vec<FlyerShot>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct FlyerShot {
    pub image: u8,
    pub part: u8,
    pub jpeg: String,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct FlyerResp {
    pub pages: Vec<FlyerPage>,
    pub offers: Vec<FlyerRead>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct FlyerPage {
    pub image: u8,
    pub readable: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shop: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<DayMonth>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub until: Option<DayMonth>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct DayMonth {
    pub day: u8,
    pub month: u8,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct FlyerRead {
    pub image: u8,
    pub raw: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub brand: Option<String>,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub also: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cents: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub card_cents: Option<i64>,
    pub starts_at: bool,
    pub for_packs: u8,
    pub min_packs: u8,
    pub per: FlyerPer,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub count: Option<u8>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub size: Option<f32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unit: Option<FlyerUnit>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub base_cents: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub base_per: Option<FlyerBase>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub was_cents: Option<i64>,
    pub sure: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from: Option<DayMonth>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub until: Option<DayMonth>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub from_weekday: Option<FlyerWeekday>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum FlyerPer {
    Pack,
    Kilo,
    G100,
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum FlyerUnit {
    G,
    Kg,
    Ml,
    L,
    Piece,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum FlyerBase {
    Kilo,
    G100,
    Litre,
    Ml100,
    Piece,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum FlyerWeekday {
    Monday,
    Tuesday,
    Wednesday,
    Thursday,
    Friday,
    Saturday,
    Sunday,
}
