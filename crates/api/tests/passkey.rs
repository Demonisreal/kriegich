#![cfg(feature = "pg")]

mod common;

use std::pin::pin;
use std::time::Duration;

use api::admin;
use api_types::*;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use base64::prelude::*;
use common::*;
use serde_json::{Value, json};
use sqlx::PgPool;
use tokio::time::timeout;
use uuid::Uuid;

const PATHS: [&str; 4] = ["/v1/passkey/new", "/v1/passkey/save", "/v1/passkey/ask", "/v1/passkey/login"];

async fn new(w: &World, access: &str) -> (StatusCode, Value) {
    w.call("POST", "/v1/passkey/new", access, Value::Null).await
}

async fn save(w: &World, access: &str, task: &Value, credential: Value) -> (u16, String) {
    let body = json!({"ticket": task["ticket"], "credential": credential});
    code(w.call("POST", "/v1/passkey/save", access, body).await)
}

async fn ask(w: &World) -> Value {
    ok(w.call("POST", "/v1/passkey/ask", "", Value::Null).await)
}

async fn login(w: &World, task: &Value, credential: Value) -> (StatusCode, Value) {
    w.call("POST", "/v1/passkey/login", "", json!({"ticket": task["ticket"], "credential": credential})).await
}

async fn sign_in(w: &World, manager: &mut Manager) -> (StatusCode, Value) {
    let task = ask(w).await;
    login(w, &task, manager.sign(APP, &task)).await
}

async fn with_passkey(w: &World) -> Manager {
    let access = w.login().await.tokens.access_token;
    let mut manager = Manager::new();
    let task = ok(new(w, &access).await);
    assert_eq!(save(w, &access, &task, manager.create(APP, &task)).await, error(204, ""));
    manager
}

async fn code_misses(w: &World) -> i32 {
    sqlx::query_scalar("select code_misses from users").fetch_one(&w.pool).await.unwrap()
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn without_a_domain_there_is_nothing(pool: PgPool) {
    let w = World::new(pool).await;
    let access = w.login().await.tokens.access_token;
    for path in PATHS {
        assert_eq!(code(w.call("POST", path, &access, Value::Null).await), error(404, "not_found"), "{path}");
        assert_eq!(code(w.call("POST", path, "", Value::Null).await), error(404, "not_found"), "{path}");
    }
    let links = Request::get("/.well-known/assetlinks.json").body(Body::empty()).unwrap();
    assert_eq!(code(w.send(links).await), error(404, "not_found"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_passkey_signs_in(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    let known = w.device().await;
    for _ in 0..2 {
        let session: SessionResp = ok(sign_in(&w, &mut manager).await);
        assert_eq!((session.epoch, session.key_check.as_deref()), (known.epoch.clone(), Some(KEY_CHECK)));
        assert!(w.is_valid(&session.tokens.access_token).await);
        ok::<Tokens>(w.refresh(&session.tokens.refresh_token).await);
    }
    w.login().await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn only_a_passkey_login_names_the_email(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    w.device().await;
    w.wait(30);
    let (_, mut typed) = w.try_login(EMAIL, PASSWORD, &w.code()).await;
    let (status, mut signed) = sign_in(&w, &mut manager).await;
    assert_eq!((status, &signed["email"]), (StatusCode::OK, &json!(EMAIL)));
    signed.as_object_mut().unwrap().remove("email");
    for tokens in [&mut typed["tokens"], &mut signed["tokens"]] {
        tokens["access_token"].take();
        tokens["refresh_token"].take();
    }
    assert_eq!(signed, typed);

    let task = ask(&w).await;
    let (_, refused) = login(&w, &task, manager.sign("https://example.org", &task)).await;
    assert_eq!(refused, json!({"error": "bad_login"}));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn creating_may_be_asked_as_often_as_wanted(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let access = w.login().await.tokens.access_token;
    let mut task = Value::Null;
    for _ in 0..100 {
        task = ok(new(&w, &access).await);
    }
    assert_eq!(save(&w, &access, &task, Manager::new().create(APP, &task)).await, error(204, ""));
    ok::<Value>(w.call("POST", "/v1/passkey/ask", "", Value::Null).await);
    w.login().await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn options_are_what_android_reads(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let manager = with_passkey(&w).await;
    let session = w.login().await;
    let task: Value = ok(new(&w, &session.tokens.access_token).await);
    let options = &task["options"];
    assert_eq!(options["rp"], json!({"id": "schritt.example.org", "name": "Kriegich"}));
    assert_eq!((&options["user"]["name"], &options["user"]["displayName"]), (&json!(EMAIL), &json!(EMAIL)));
    assert_eq!(options["excludeCredentials"][0]["id"], manager.cred);
    assert_eq!(options["timeout"], 300_000);
    let choice = &options["authenticatorSelection"];
    assert_eq!((&choice["residentKey"], &choice["userVerification"]), (&json!("required"), &json!("required")));

    let options = &ask(&w).await["options"];
    assert_eq!((&options["rpId"], &options["userVerification"]), (&json!("schritt.example.org"), &json!("required")));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn creating_needs_a_code_from_the_last_ten_minutes(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let first = w.login().await.tokens;
    w.wait(9 * 60);
    ok::<Value>(new(&w, &first.access_token).await);
    let second: Tokens = ok(w.refresh(&first.refresh_token).await);
    w.wait(2 * 60);
    for access in [&first.access_token, &second.access_token] {
        assert_eq!(code(new(&w, access).await), error(403, "login_again"));
    }

    let mut manager = with_passkey(&w).await;
    let session: SessionResp = ok(sign_in(&w, &mut manager).await);
    assert_eq!(code(new(&w, &session.tokens.access_token).await), error(403, "login_again"));

    let fresh = w.login().await.tokens.access_token;
    ok::<Value>(new(&w, &fresh).await);
    sqlx::query("update sessions set code_at = null").execute(&w.pool).await.unwrap();
    assert_eq!(code(new(&w, &fresh).await), error(403, "login_again"));
    assert_eq!(code(new(&w, "").await), error(401, "unauthorized"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn saving_ends_twelve_minutes_after_the_code(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    for (late, outcome) in [(120, error(204, "")), (121, error(403, "login_again"))] {
        let access = w.login().await.tokens.access_token;
        w.wait(10 * 60);
        let task = ok(new(&w, &access).await);
        let made = Manager::new().create(APP, &task);
        w.wait(late);
        assert_eq!(save(&w, &access, &task, made).await, outcome, "{late}");
    }
    assert_eq!(w.count("passkeys").await, 1);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_ticket_to_create_works_once_for_its_session(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let access = w.login().await.tokens.access_token;
    let other = w.login().await.tokens.access_token;
    let bad = error(400, "bad_passkey");
    let mut manager = Manager::new();

    let task = ok(new(&w, &access).await);
    ok::<Value>(new(&w, &other).await);
    let made = manager.create(APP, &task);
    assert_eq!(save(&w, &other, &task, made.clone()).await, bad);
    assert_eq!(save(&w, &access, &task, made.clone()).await, error(204, ""));
    assert_eq!(save(&w, &access, &task, made).await, bad);

    let (old, newer) = (ok(new(&w, &access).await), ok(new(&w, &access).await));
    assert_eq!(save(&w, &access, &old, manager.create(APP, &old)).await, bad);
    assert_eq!(save(&w, &access, &newer, manager.create(APP, &newer)).await, bad);

    let mut task: Value = ok(new(&w, &access).await);
    let made = manager.create(APP, &task);
    let ticket = std::mem::replace(&mut task["ticket"], "geraten".into());
    assert_eq!(save(&w, &access, &task, made.clone()).await, bad);
    task["ticket"] = ticket;
    assert_eq!(save(&w, &access, &task, made).await, bad);

    let task = ok(new(&w, &access).await);
    let made = manager.create(APP, &task);
    w.wait(300);
    assert_eq!(save(&w, &access, &task, made).await, bad);
    assert_eq!(w.count("passkeys").await, 1);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_ticket_to_sign_in_works_once(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    let bad = error(401, "bad_login");

    let task = ask(&w).await;
    let signed = manager.sign(APP, &task);
    ok::<SessionResp>(login(&w, &task, signed.clone()).await);
    assert_eq!(code(login(&w, &task, signed).await), bad);

    let task = ask(&w).await;
    assert_eq!(code(login(&w, &task, manager.sign("https://boese.example.org", &task)).await), bad);
    assert_eq!(code(login(&w, &task, manager.sign(APP, &task)).await), bad);

    let task = ask(&w).await;
    let signed = manager.sign(APP, &task);
    w.wait(300);
    assert_eq!(code(login(&w, &task, signed).await), bad);

    let (one, two) = (ask(&w).await, ask(&w).await);
    assert_eq!(code(login(&w, &two, manager.sign(APP, &one)).await), bad);
    ok::<SessionResp>(sign_in(&w, &mut manager).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn only_our_app_may_sign(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    let access = w.login().await.tokens.access_token;
    let foreign = [
        "android:apk-key-hash:AAAAAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
        &APP.to_lowercase(),
        "https://example.org",
        "https://sub.schritt.example.org",
        "http://schritt.example.org",
    ];
    for origin in foreign {
        let task = ask(&w).await;
        let outcome = login(&w, &task, manager.sign(origin, &task)).await;
        assert_eq!(code(outcome), error(401, "bad_login"), "{origin}");
        let task = ok(new(&w, &access).await);
        let outcome = save(&w, &access, &task, Manager::new().create(origin, &task)).await;
        assert_eq!(outcome, error(400, "bad_passkey"), "{origin}");
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn the_manager_must_have_checked_the_user(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    let mut task = ask(&w).await;
    task["options"]["userVerification"] = "preferred".into();
    assert_eq!(code(login(&w, &task, manager.sign(APP, &task)).await), error(401, "bad_login"));

    let access = w.login().await.tokens.access_token;
    let mut task: Value = ok(new(&w, &access).await);
    task["options"]["authenticatorSelection"]["userVerification"] = "preferred".into();
    let made = Manager::new().create(APP, &task);
    assert_eq!(save(&w, &access, &task, made).await, error(400, "bad_passkey"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_passkey_opens_only_its_own_account(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    w.stranger().await;
    let stranger: Uuid =
        sqlx::query_scalar("select id from users where email <> $1").bind(EMAIL).fetch_one(&w.pool).await.unwrap();
    let mine = std::mem::replace(&mut manager.user, BASE64_URL_SAFE_NO_PAD.encode(stranger).into());
    assert_eq!(code(sign_in(&w, &mut manager).await), error(401, "bad_login"));
    manager.user = Value::Null;
    assert_eq!(code(sign_in(&w, &mut manager).await), error(401, "bad_login"));
    manager.user = mine;
    ok::<SessionResp>(sign_in(&w, &mut manager).await);

    let mut unknown = Manager::new();
    unknown.create(APP, &ok(new(&w, &w.login().await.tokens.access_token).await));
    assert_eq!(code(sign_in(&w, &mut unknown).await), error(401, "bad_login"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_counter_that_goes_back_is_refused(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    let (one, two) = (ask(&w).await, ask(&w).await);
    let (first, second) = (manager.sign(APP, &one), manager.sign(APP, &two));
    ok::<SessionResp>(login(&w, &two, second).await);
    assert_eq!(code(login(&w, &one, first).await), error(401, "bad_login"));
    w.login().await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn every_reset_but_reset_keys_deletes_the_passkeys(pool: PgPool) {
    let mut w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    admin::reset_keys(&w.server, &mut w.answers(&[EMAIL]), EMAIL).await.unwrap();
    ok::<SessionResp>(sign_in(&w, &mut manager).await);

    admin::reset_password(&w.server, &mut w.answers(&[PASSWORD, PASSWORD]), EMAIL).await.unwrap();
    assert_eq!(code(sign_in(&w, &mut manager).await), error(401, "bad_login"));

    let mut manager = with_passkey(&w).await;
    let mut said = w.answers(&[]);
    admin::reset_totp(&w.server, &mut said, EMAIL).await.unwrap();
    w.totp = said.totp();
    assert_eq!(code(sign_in(&w, &mut manager).await), error(401, "bad_login"));

    let mut manager = with_passkey(&w).await;
    admin::new_epoch(&w.server, &mut w.answers(&[]), EMAIL).await.unwrap();
    assert_eq!(code(sign_in(&w, &mut manager).await), error(401, "bad_login"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn nothing_that_waits_survives_a_reset(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    let access = w.login().await.tokens.access_token;
    let (create, enter) = (ok(new(&w, &access).await), ask(&w).await);
    let (made, signed) = (Manager::new().create(APP, &create), manager.sign(APP, &enter));

    let mut tx = w.pool.begin().await.unwrap();
    let user = db::auth::lock_user(&mut tx, EMAIL).await.unwrap().unwrap();
    let mut saving = pin!(save(&w, &access, &create, made));
    let mut entering = pin!(login(&w, &enter, signed));
    assert!(timeout(Duration::from_millis(300), &mut saving).await.is_err());
    assert!(timeout(Duration::from_millis(300), &mut entering).await.is_err());
    db::auth::revoke_all(&mut tx, user.id, w.now()).await.unwrap();
    db::passkey::delete_all(&mut tx, user.id).await.unwrap();
    tx.commit().await.unwrap();

    assert_eq!(saving.await, error(401, "unauthorized"));
    assert_eq!(code(entering.await), error(401, "bad_login"));
    assert_eq!(w.count("passkeys").await, 0);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn five_passkeys_are_the_most(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    for _ in 0..4 {
        with_passkey(&w).await;
    }
    let (one, two) = (w.login().await.tokens.access_token, w.login().await.tokens.access_token);
    let (fifth, sixth) = (ok(new(&w, &one).await), ok(new(&w, &two).await));
    assert_eq!(save(&w, &one, &fifth, Manager::new().create(APP, &fifth)).await, error(204, ""));
    assert_eq!(save(&w, &two, &sixth, Manager::new().create(APP, &sixth)).await, error(409, "passkeys_full"));
    assert_eq!(code(new(&w, &two).await), error(409, "passkeys_full"));
    assert_eq!(w.count("passkeys").await, 5);
    w.wait(11 * 60);
    assert_eq!(code(new(&w, &two).await), error(403, "login_again"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn asking_gives_nothing_away(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let shape = async || {
        let mut task = ask(&w).await;
        for random in [task["ticket"].take(), task["options"]["challenge"].take()] {
            assert_eq!(random.as_str().unwrap().len(), 43);
        }
        assert_eq!(task["options"]["allowCredentials"], json!([]));
        task
    };
    let without = shape().await;
    with_passkey(&w).await;
    assert_eq!(shape().await, without);
    sqlx::query("truncate users cascade").execute(&w.pool).await.unwrap();
    assert_eq!(shape().await, without);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn asking_and_signing_in_have_their_own_limits(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    w.wait(900);
    let tasks = ask_often(&w, 60).await;
    let refused = w.call("POST", "/v1/passkey/ask", "", Value::Null).await;
    assert!(refused.1["retry_after"].as_u64().is_some_and(|secs| secs <= 900), "{refused:?}");
    assert_eq!(code(refused), error(429, "too_many"));

    for task in &tasks[..25] {
        ok::<SessionResp>(login(&w, task, manager.sign(APP, task)).await);
    }
    for task in &tasks[25..45] {
        let foreign = manager.sign("https://example.org", task);
        assert_eq!(code(login(&w, task, foreign).await), error(401, "bad_login"));
    }
    let last = &tasks[45];
    assert_eq!(code(login(&w, last, manager.sign(APP, last)).await), error(429, "too_many"));
    let from = [198, 51, 100, 7];
    let typed = json!({"email": EMAIL, "password": PASSWORD, "code": w.code()});
    ok::<SessionResp>(w.call_from(from, "POST", "/v1/login", "", typed).await);
}

async fn ask_often(w: &World, times: usize) -> Vec<Value> {
    let mut tasks = vec![];
    for _ in 0..times {
        tasks.push(ask(w).await);
    }
    tasks
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_passkey_does_not_forgive_wrong_codes(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    for _ in 0..3 {
        w.try_login(EMAIL, PASSWORD, "abcdef").await;
    }
    ok::<SessionResp>(sign_in(&w, &mut manager).await);
    assert_eq!(code_misses(&w).await, 3);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn only_who_is_signed_in_may_send_64_kib(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let access = w.login().await.tokens.access_token;
    for (path, max) in [("/v1/passkey/save", 64 << 10), ("/v1/passkey/login", 16 << 10)] {
        let long = |bytes: usize| json!({"ticket": "x".repeat(bytes)});
        assert_eq!(code(w.call("POST", path, &access, long(max - 100)).await), error(400, "bad_request"), "{path}");
        assert_eq!(code(w.call("POST", path, &access, long(max)).await), error(413, "too_large"), "{path}");
    }
}

// Mehr als 1023 Bytes erlaubt WebAuthn für die Kennung nicht, 512 Bytes hat eine Unterschrift mit RSA-4096
#[sqlx::test(migrator = "db::MIGRATOR")]
async fn the_longest_signature_still_fits(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let mut manager = with_passkey(&w).await;
    let task = ask(&w).await;
    let mut signed = manager.sign(APP, &task);
    let id = BASE64_URL_SAFE_NO_PAD.encode([7; 1023]);
    (signed["id"], signed["rawId"]) = (id.clone().into(), id.into());
    signed["response"]["signature"] = BASE64_URL_SAFE_NO_PAD.encode([7; 512]).into();
    let size = signed.to_string().len();
    assert!((3_000..5_000).contains(&size), "{size}");
    assert_eq!(code(login(&w, &task, signed).await), error(401, "bad_login"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn android_finds_the_app(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    let links = || Request::get("/.well-known/assetlinks.json").body(Body::empty()).unwrap();
    assert_eq!(w.answer(links()).await.headers()[header::CONTENT_TYPE], "application/json");
    let (status, links) = w.send(links()).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        links,
        json!([{
            "relation": ["delegate_permission/common.handle_all_urls", "delegate_permission/common.get_login_creds"],
            "target": {
                "namespace": "android_app",
                "package_name": "de.schritt.schritt",
                "sha256_cert_fingerprints": [CERT],
            },
        }])
    );
}
