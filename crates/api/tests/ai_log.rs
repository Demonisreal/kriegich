#![cfg(feature = "pg")]

mod common;

use std::io::{self, Write};
use std::sync::{Arc, Mutex};

use anthropic::Client;
use anthropic::types::messages::{Message, StopReason};
use api::ai::Claude;
use api::config::log_lines;
use axum::http::StatusCode;
use axum::routing::post;
use axum::{Json, Router};
use base64::prelude::*;
use common::*;
use serde_json::{Value, json};
use sqlx::PgPool;
use tokio::net::TcpListener;
use tracing_subscriber::fmt::MakeWriter;
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;
use tracing_subscriber::{EnvFilter, Layer, fmt};

const KEY: &str = "sk-ant-nur-ein-beispiel";
const TEXT: &str = "Nachbars Geheimsuppe";
const ANSWER: &str = "Kartoffelwasser";
const MEDICINE: &str = "Ibuhexal";
const PIECE: &str = "Lieblingspulli";
const WHY: &str = "Senfgelb hebt sich ab.";
const JUDGED: &str = "Die Hose stört etwas.";
const CHECKED: &str = "Fürs Büro zu entspannt.";
const PACK: &str = "Haferkeks";
const PACK_PHOTO: &[u8] = b"\xff\xd8\xffFoto der Packung";
const FRIDGE_PHOTO: &[u8] = b"\xff\xd8\xffFoto vom Fach";
const REFUSED_PHOTO: &[u8] = b"\xff\xd8\xffFoto ohne Antwort";
const FLYER_PHOTO: &[u8] = b"\xff\xd8\xffSeite vom Prospekt";
const SHOP: &str = "Frischhof";
const OFFER: &str = "Almglück Alpenbutter";
const SEEN: &str = "Ziegenkäse";
const STOCK: &str = "Pastinaken";
const NEVER: &str = "Rosenkohl";
const DISH: &str = "Ofengemüse";

#[derive(Clone, Default)]
struct Lines(Arc<Mutex<Vec<u8>>>);

impl Lines {
    fn take(&self) -> String {
        String::from_utf8(std::mem::take(&mut self.0.lock().unwrap())).unwrap()
    }
}

impl Write for Lines {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0.lock().unwrap().write(bytes)
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl<'a> MakeWriter<'a> for Lines {
    type Writer = Self;

    fn make_writer(&'a self) -> Self {
        self.clone()
    }
}

// Spielt Claude auf diesem Rechner, damit auch der echte HTTP-Teil mitschreiben könnte
async fn claude(Json(asked): Json<Value>) -> (StatusCode, Json<Value>) {
    let asked = asked["messages"].to_string();
    let quote = json!({"type": "error", "error": {"type": "invalid_request_error", "message": asked}});
    let reply = if asked.contains("abgelehnt") || asked.contains(&BASE64_STANDARD.encode(REFUSED_PHOTO)) {
        return (StatusCode::BAD_REQUEST, Json(quote));
    } else if asked.contains("kaputt") {
        format!("{{\"name\": [\"{ANSWER}\"]}}")
    } else if asked.contains("effort") {
        json!({"dishes": [{"name": DISH, "effort": "cook", "uses": [STOCK], "missing": [], "ingredients": [STOCK],
            "steps": ["Backen."]}]})
        .to_string()
    } else if asked.contains(&BASE64_STANDARD.encode(FRIDGE_PHOTO)) {
        let medicine = json!({"kind": "other", "name": MEDICINE, "also": null, "sure": true});
        json!({"foods": [{"kind": "food", "name": SEEN, "also": null, "sure": true}, medicine]}).to_string()
    } else if asked.contains(&BASE64_STANDARD.encode(FLYER_PHOTO)) {
        let offer = json!({"image": 1, "raw": OFFER, "name": "Butter", "cents": 149, "starts_at": false, "for_packs": 1,
            "min_packs": 1, "per": "pack", "sure": true});
        json!({"pages": [{"image": 1, "readable": true, "shop": SHOP}], "offers": [offer]}).to_string()
    } else if asked.contains("occasion") {
        json!({"style": 8, "why": CHECKED}).to_string()
    } else if asked.contains("avoid") {
        json!({"outfits": [{"numbers": [1, 2], "why": WHY}]}).to_string()
    } else if asked.contains("pieces") {
        json!({"styles": [{"outfit": 1, "why": JUDGED, "style": 8}]}).to_string()
    } else if asked.contains(&BASE64_STANDARD.encode(PACK_PHOTO)) {
        json!({"name": PACK, "table": false, "prepared": false}).to_string()
    } else if asked.contains("image") {
        json!({"readable": true, "lines": [{"raw": MEDICINE, "kind": "medicine", "cents": 1}]}).to_string()
    } else {
        json!({"name": ANSWER, "ingredients": [], "steps": []}).to_string()
    };
    let mut message = Message::mock(reply);
    if asked.contains("verweigert") {
        message.stop_reason = Some(StopReason::Refusal);
    }
    (StatusCode::OK, Json(serde_json::to_value(message).unwrap()))
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn the_log_never_shows_key_text_photo_or_answer(pool: PgPool) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, Router::new().route("/v1/messages", post(claude))).await });
    let client = Client::builder().api_key(KEY).base_url(url).no_proxy();
    assert!(!format!("{client:?}").contains(KEY));
    let w = World::with_claude(pool, Claude::with(client, "claude-opus-5-6".into()).unwrap()).await;
    let access = w.login().await.tokens.access_token;
    let photo = BASE64_STANDARD.encode([&[0xff, 0xd8, 0xff][..], "Foto vom Bon".as_bytes()].concat());
    let pack_photo = BASE64_STANDARD.encode(PACK_PHOTO);
    let fridge_photo = BASE64_STANDARD.encode(FRIDGE_PHOTO);
    let flyer_photo = BASE64_STANDARD.encode(FLYER_PHOTO);
    let refused_photo = BASE64_STANDARD.encode(REFUSED_PHOTO);

    let lines = Lines::default();
    let asked = async || {
        let mut all = vec![];
        for text in ["", "kaputt", "verweigert", "abgelehnt"] {
            let text = json!({"text": format!("{TEXT} {text}")});
            all.push(w.call("POST", "/v1/ai/recipe", &access, text).await.0.as_u16());
        }
        let wrong = json!({"text": [TEXT]});
        all.push(w.call("POST", "/v1/ai/recipe", &access, wrong).await.0.as_u16());
        all.push(w.call("POST", "/v1/ai/receipt", &access, json!({"images": [photo]})).await.0.as_u16());
        let pieces = json!([
            {"number": 1, "part": "top", "name": PIECE, "image": photo},
            {"number": 2, "part": "bottom", "name": "Hose"},
        ]);
        let outfits = json!({"avoid": [], "pieces": pieces});
        all.push(w.call("POST", "/v1/ai/outfits", &access, outfits).await.0.as_u16());
        let check = json!({"occasion": "office", "pieces": pieces});
        all.push(w.call("POST", "/v1/ai/outfit-check", &access, check).await.0.as_u16());
        let pack = json!({"image": pack_photo});
        all.push(w.call("POST", "/v1/ai/pack", &access, pack).await.0.as_u16());
        let fridge = json!({"images": [fridge_photo]});
        all.push(w.call("POST", "/v1/ai/fridge", &access, fridge).await.0.as_u16());
        let dishes = json!({"foods": [STOCK], "first": [], "never": [NEVER], "effort": "cook"});
        all.push(w.call("POST", "/v1/ai/dishes", &access, dishes).await.0.as_u16());
        for images in [json!([refused_photo]), json!([STOCK]), json!(fridge_photo)] {
            all.push(w.call("POST", "/v1/ai/fridge", &access, json!({"images": images})).await.0.as_u16());
        }
        for (never, effort) in [("kaputt", "cook"), ("verweigert", "cook"), ("abgelehnt", "cook"), ("", NEVER)] {
            let dishes = json!({"foods": [STOCK], "first": [], "never": [format!("{NEVER} {never}")], "effort": effort});
            all.push(w.call("POST", "/v1/ai/dishes", &access, dishes).await.0.as_u16());
        }
        for jpeg in [json!(flyer_photo), json!(refused_photo), json!([flyer_photo])] {
            let flyer = json!({"images": [{"image": 1, "part": 1, "jpeg": jpeg}]});
            all.push(w.call("POST", "/v1/ai/flyer", &access, flyer).await.0.as_u16());
        }
        all
    };
    let expected = [200, 422, 422, 422, 400, 200, 200, 200, 200, 200, 200, 422, 400, 400, 422, 422, 422, 400, 200, 422, 400];

    let shown = fmt::layer().with_ansi(false).with_writer(lines.clone());
    let guard = tracing_subscriber::registry().with(shown.with_filter(EnvFilter::new("trace"))).set_default();
    assert_eq!(asked().await, expected);
    drop(guard);
    let open = lines.take();
    let photos = [&photo, &pack_photo, &fridge_photo, &flyer_photo, &refused_photo].map(String::as_str);
    let said = [TEXT, ANSWER, MEDICINE, PIECE, WHY, JUDGED, CHECKED, PACK, SEEN, STOCK, NEVER, DISH, SHOP, OFFER];
    for leak in said.into_iter().chain(photos) {
        assert!(open.contains(leak), "ohne Sperre müsste {leak} dastehen, sonst prüft dieser Test nichts");
    }

    for wanted in ["info", "anthropic=debug", "trace", "anthropic::http::body=trace,hyper=trace,axum=trace,api=debug"] {
        sqlx::query("delete from ai_usage").execute(&w.pool).await.unwrap();
        let guard = log_lines(EnvFilter::new(wanted), lines.clone()).set_default();
        assert_eq!(asked().await, expected);
        drop(guard);
        let log = lines.take();
        for hidden in said.into_iter().chain(photos).chain([KEY, "Nachbars", &access]) {
            assert!(!log.contains(hidden), "{wanted}: {hidden}\n{log}");
        }
        if wanted != "anthropic=debug" {
            for way in ["recipe", "fridge", "dishes", "flyer"] {
                assert!(log.contains(&format!("path=\"/v1/ai/{way}\" status=422")), "{wanted}\n{log}");
            }
            assert!(log.contains("weg=\"flyer\" modell=\"claude-"), "{wanted}\n{log}");
        }
    }
}
