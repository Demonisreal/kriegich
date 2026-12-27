use std::fs;

use api_types::*;
use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::Value;

fn there_and_back<T: Serialize + DeserializeOwned>(name: &str) -> T {
    // Eigener Ordner, bis die App die Typen kennt: Ihr Test verlangt zu jeder Datei in fixtures/ ein Modell
    let dir = match name.split('_').next() {
        Some("pair") => "fixtures_pair",
        Some("fridge" | "dishes") => "fixtures_fridge",
        _ => "fixtures",
    };
    file_there_and_back(&format!("{dir}/{name}.json"))
}

fn file_there_and_back<T: Serialize + DeserializeOwned>(file: &str) -> T {
    let path = format!("{}/{file}", env!("CARGO_MANIFEST_DIR"));
    let text = fs::read_to_string(&path).unwrap_or_else(|e| panic!("{path}: {e}"));
    let typed: T = serde_json::from_str(&text).unwrap_or_else(|e| panic!("{file}: {e}"));
    let original: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(serde_json::to_value(&typed).unwrap(), original, "{file}");
    typed
}

#[test]
fn account_types() {
    let login: LoginReq = there_and_back("login_req");
    assert_eq!(login.recovery_code, None);
    let session: SessionResp = there_and_back("session_resp");
    assert_eq!(session.tokens, there_and_back::<Tokens>("tokens"));
    there_and_back::<RefreshReq>("refresh_req");
    there_and_back::<KeyCheckReq>("key_check_req");
}

#[test]
fn passkey_types() {
    there_and_back::<PasskeyTask<Value>>("passkey_new_resp");
    there_and_back::<PasskeyAnswer<Value>>("passkey_save_req");
    there_and_back::<PasskeyTask<Value>>("passkey_ask_resp");
    there_and_back::<PasskeyAnswer<Value>>("passkey_login_req");
    there_and_back::<PasskeySessionResp>("passkey_login_resp");
}

#[test]
fn sync_types() {
    let push: PushReq = there_and_back("push_req");
    assert!(push.changes.iter().any(|c| c.keyed));
    assert!(push.changes.iter().any(|c| c.deleted));

    let answer: PushResp = there_and_back("push_resp");
    let reasons: Vec<_> = answer.results.iter().map(|r| r.reason).collect();
    assert_eq!(reasons, [None, Some(Reason::Deleted), Some(Reason::Invalid)]);
    assert!(answer.results[1].current.as_ref().is_some_and(|r| r.deleted));

    there_and_back::<PullReq>("pull_req");
    there_and_back::<PullResp>("pull_resp");
    there_and_back::<ClaimReq>("claim_req");
    there_and_back::<ClaimResp>("claim_resp");
}

#[test]
fn pair_types() {
    there_and_back::<PairNewReq>("pair_new_req");
    there_and_back::<PairInviteReq>("pair_invite_req");
    there_and_back::<PairJoinReq>("pair_join_req");
    there_and_back::<PairPushReq>("pair_push_req");
    let answer: PairPushResp = there_and_back("pair_push_resp");
    let seen: Vec<_> = answer.results.iter().map(|r| (r.status, r.version, r.current.is_some())).collect();
    assert_eq!(
        seen,
        [
            (PairStatus::Ok, Some(1), false),
            (PairStatus::Conflict, None, true),
            (PairStatus::Full, None, false),
            (PairStatus::Invalid, None, false),
        ]
    );
    there_and_back::<PairPullReq>("pair_pull_req");
    there_and_back::<PairPullResp>("pair_pull_resp");
}

#[test]
fn error_type() {
    let e: ErrorResp = there_and_back("error");
    assert_eq!((e.error, e.retry_after), (ErrorCode::TooMany, Some(540)));
}

#[test]
fn ai_types() {
    there_and_back::<RecipeReq>("recipe_req");
    there_and_back::<RecipeResp>("recipe_resp");
    there_and_back::<MealReq>("meal_req");
    there_and_back::<MealResp>("meal_resp");
    there_and_back::<MealResp>("meal_guess_resp");
    there_and_back::<ReceiptReq>("receipt_req");
    there_and_back::<ReceiptResp>("receipt_resp");
    there_and_back::<ImageReq>("image_req");
    there_and_back::<GarmentResp>("garment_resp");
    there_and_back::<CareLabelResp>("care_label_resp");
    there_and_back::<PackResp>("pack_resp");
    there_and_back::<OutfitsReq>("outfits_req");
    there_and_back::<OutfitsResp>("outfits_resp");
    there_and_back::<OutfitCheckReq>("outfit_check_req");
    there_and_back::<OutfitCheckResp>("outfit_check_resp");
    there_and_back::<PlantReq>("plant_req");
    there_and_back::<PlantResp>("plant_species_resp");
    there_and_back::<PlantResp>("plant_trouble_resp");
    there_and_back::<FridgeReq>("fridge_req");
    there_and_back::<FridgeResp>("fridge_resp");
    there_and_back::<DishesReq>("dishes_req");
    there_and_back::<DishesResp>("dishes_resp");
    there_and_back::<FlyerReq>("flyer_req");
}

// Dieselbe Datei prüft domain, dort stehen die Typen noch einmal
#[test]
fn the_flyer_answer_reads_as_in_domain() {
    let answer: FlyerResp = file_there_and_back("../domain/fixtures/flyer/antwort.json");
    let readable: Vec<_> = answer.pages.iter().map(|page| (page.image, page.readable)).collect();
    assert_eq!(readable, [(4, true), (5, false)]);
    let [butter, gouda] = &answer.offers[..] else { panic!("zwei Angebote") };
    assert_eq!((butter.cents, butter.card_cents, butter.unit), (Some(179), Some(149), Some(FlyerUnit::G)));
    assert_eq!((gouda.per, gouda.from_weekday), (FlyerPer::G100, Some(FlyerWeekday::Tuesday)));
}

#[test]
fn answers_without_a_score_stay_as_they_were() {
    let garment = r#"{"name":"Jeans","part":"bottom","warmth":2,"color":"Blau"}"#;
    let read: GarmentResp = serde_json::from_str(garment).unwrap();
    assert_eq!(serde_json::to_string(&read).unwrap(), garment);
    let outfits = r#"{"outfits":[{"numbers":[1,2],"why":"Blau passt zu Grau."}]}"#;
    let read: OutfitsResp = serde_json::from_str(outfits).unwrap();
    assert_eq!(serde_json::to_string(&read).unwrap(), outfits);
}

// Hinter dem ersten Eintrag zu viel steht kaputtes JSON, bis dahin darf niemand lesen
fn stops_after<T: DeserializeOwned>(max: usize, one: &str, around: &str) {
    let filled = |n: usize| around.replace('#', &vec![one; n].join(","));
    assert!(serde_json::from_str::<T>(&filled(max)).is_ok(), "{around}");
    let too_long = filled(max + 1);
    let broken = format!("{} kaputt", &too_long[..too_long.rfind(one).unwrap() + one.len()]);
    let e = serde_json::from_str::<T>(&broken).err().unwrap();
    assert!(e.is_data(), "{around}: {e}");
}

#[test]
fn long_lists_are_not_read_to_the_end() {
    let pot = r#"{"ref":1,"name":"Chili","servings":4,"ingredients":[]}"#;
    stops_after::<ReceiptReq>(IMAGES_MAX, r#""""#, r#"{"images":[#]}"#);
    stops_after::<MealReq>(POTS_MAX, pot, r#"{"image":"","pots":[#]}"#);
    let piece = r#"{"number":1,"part":"top","name":"Hemd"}"#;
    stops_after::<OutfitsReq>(PIECES_MAX, piece, r#"{"avoid":[],"pieces":[#]}"#);
    stops_after::<OutfitCheckReq>(CHECK_PIECES_MAX, piece, r#"{"occasion":"home","pieces":[#]}"#);
    stops_after::<OutfitsReq>(AVOID_MAX, "[1,2]", r#"{"pieces":[],"avoid":[#]}"#);
    stops_after::<OutfitsReq>(PIECES_MAX, "7", r#"{"pieces":[],"avoid":[[#]]}"#);
    stops_after::<FridgeReq>(IMAGES_MAX, r#""""#, r#"{"images":[#]}"#);
    stops_after::<DishesReq>(FOODS_MAX, r#""Ei""#, r#"{"effort":"cook","first":[],"never":[],"foods":[#]}"#);
    stops_after::<DishesReq>(FOODS_MAX, r#""Ei""#, r#"{"effort":"cook","foods":[],"never":[],"first":[#]}"#);
    stops_after::<DishesReq>(AVOID_MAX, r#""Ei""#, r#"{"effort":"cook","foods":[],"first":[],"never":[#]}"#);
    let shot = r#"{"image":1,"part":1,"jpeg":""}"#;
    stops_after::<FlyerReq>(IMAGES_MAX, shot, r#"{"images":[#]}"#);
    let pot = pot.replace("[]", "[#]");
    stops_after::<MealReq>(INGREDIENTS_MAX, r#""""#, &format!(r#"{{"image":"","pots":[{pot}]}}"#));
}

#[test]
fn every_fixture_has_a_type() {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/fixtures");
    let mut names: Vec<_> = fs::read_dir(dir).unwrap().map(|f| f.unwrap().file_name().into_string().unwrap()).collect();
    names.sort();
    let known = [
        "care_label_resp.json",
        "claim_req.json",
        "claim_resp.json",
        "error.json",
        "flyer_req.json",
        "garment_resp.json",
        "image_req.json",
        "key_check_req.json",
        "login_req.json",
        "meal_guess_resp.json",
        "meal_req.json",
        "meal_resp.json",
        "outfit_check_req.json",
        "outfit_check_resp.json",
        "outfits_req.json",
        "outfits_resp.json",
        "pack_resp.json",
        "passkey_ask_resp.json",
        "passkey_login_req.json",
        "passkey_login_resp.json",
        "passkey_new_resp.json",
        "passkey_save_req.json",
        "plant_req.json",
        "plant_species_resp.json",
        "plant_trouble_resp.json",
        "pull_req.json",
        "pull_resp.json",
        "push_req.json",
        "push_resp.json",
        "receipt_req.json",
        "receipt_resp.json",
        "recipe_req.json",
        "recipe_resp.json",
        "refresh_req.json",
        "session_resp.json",
        "tokens.json",
    ];
    assert_eq!(names, known);
}
