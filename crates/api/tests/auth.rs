#![cfg(feature = "pg")]

mod common;

use std::net::SocketAddr;
use std::time::{Duration, Instant};

use api::admin;
use api_types::*;
use axum::body::Body;
use axum::extract::ConnectInfo;
use axum::http::{Request, StatusCode};
use common::*;
use serde_json::{Value, json};
use sqlx::PgPool;
use tokio::time::timeout;

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn login_gives_a_session(pool: PgPool) {
    let w = World::new(pool).await;
    let session = w.login().await;
    assert_eq!(session.key_check, None);
    assert_eq!(session.tokens.access_expires_in, 900);
    assert!(w.is_valid(&session.tokens.access_token).await);
    assert!(!w.is_valid(&session.tokens.refresh_token).await);
    assert!(!w.is_valid("").await);

    w.wait(900);
    assert!(!w.is_valid(&session.tokens.access_token).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn email_is_normalized_and_every_part_must_fit(pool: PgPool) {
    let w = World::new(pool).await;
    w.wait(30);
    let bad = error(401, "bad_login");
    assert_eq!(code(w.try_login(EMAIL, "falsches-passwort", &w.code()).await), bad);
    assert_eq!(code(w.try_login("fremd@example.org", PASSWORD, &w.code()).await), bad);
    w.wait(900);
    let late = w.code();
    w.wait(90);
    assert_eq!(code(w.try_login(EMAIL, PASSWORD, &late).await), bad);
    let without_code = w.call("POST", "/v1/login", "", json!({"email": EMAIL, "password": PASSWORD})).await;
    assert_eq!(code(without_code), bad);
    ok::<SessionResp>(w.try_login(" Test@Example.ORG ", PASSWORD, &w.code()).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn only_one_account(pool: PgPool) {
    let w = World::new(pool).await;
    let again = admin::create_account(&w.server, &mut w.answers(&[]), "zweites@example.org").await;
    assert_eq!(again.unwrap_err().to_string(), "Es gibt schon ein Konto.");
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn the_code_that_confirmed_the_account_is_used_up(pool: PgPool) {
    let w = World::new(pool).await;
    assert_eq!(code(w.try_login(EMAIL, PASSWORD, &w.code()).await), error(401, "bad_login"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_code_works_once_even_at_the_same_time(pool: PgPool) {
    let w = World::new(pool).await;
    w.wait(30);
    let totp = w.code();
    let (a, b) = tokio::join!(w.try_login(EMAIL, PASSWORD, &totp), w.try_login(EMAIL, PASSWORD, &totp));
    assert_eq!([a.0, b.0].iter().filter(|s| **s == StatusCode::OK).count(), 1);
    assert_eq!(code(w.try_login(EMAIL, PASSWORD, &totp).await), error(401, "bad_login"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_recovery_code_works_once_even_at_the_same_time(pool: PgPool) {
    let w = World::new(pool).await;
    assert_eq!(w.recovery_codes.len(), 10);
    let with = |code: &str| json!({"email": EMAIL, "password": PASSWORD, "recovery_code": code.to_lowercase().replace('-', "")});
    let first = with(&w.recovery_codes[0]);
    let (a, b) =
        tokio::join!(w.call("POST", "/v1/login", "", first.clone()), w.call("POST", "/v1/login", "", first.clone()));
    assert_eq!([a.0, b.0].iter().filter(|s| **s == StatusCode::OK).count(), 1);
    ok::<SessionResp>(w.call("POST", "/v1/login", "", with(&w.recovery_codes[1])).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn sixth_failure_is_locked_out_whatever_was_wrong(pool: PgPool) {
    let w = World::new(pool).await;
    w.wait(30);
    for _ in 0..3 {
        assert_eq!(code(w.try_login(EMAIL, "falsches-passwort", &w.code()).await), error(401, "bad_login"));
        assert_eq!(code(w.try_login("fremd@example.org", PASSWORD, "000000").await), error(401, "bad_login"));
    }
    for _ in 0..2 {
        assert_eq!(code(w.try_login(EMAIL, PASSWORD, "abcdef").await), error(401, "bad_login"));
        assert_eq!(code(w.try_login("fremd@example.org", PASSWORD, "000000").await), error(401, "bad_login"));
    }
    let locked = w.try_login(EMAIL, PASSWORD, &w.code()).await;
    assert_eq!(locked.1, json!({"error": "too_many", "retry_after": 870}));
    assert_eq!(code(locked), error(429, "too_many"));
    assert_eq!(code(w.try_login("fremd@example.org", PASSWORD, "000000").await), error(429, "too_many"));

    let right = json!({"email": EMAIL, "password": PASSWORD, "code": w.code()});
    ok::<SessionResp>(w.call_from([198, 51, 100, 9], "POST", "/v1/login", "", right).await);
    w.wait(870);
    w.login().await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn successful_logins_do_not_count(pool: PgPool) {
    let w = World::new(pool).await;
    for _ in 0..6 {
        w.login().await;
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn under_attack_a_recovery_code_still_gets_in(pool: PgPool) {
    let w = World::new(pool).await;
    w.wait(30);
    let guess = json!({"email": EMAIL, "password": PASSWORD, "code": "abcdef"});
    for n in 0..50 {
        let failed = w.call_from([198, 51, 100, n / 5], "POST", "/v1/login", "", guess.clone()).await;
        assert_eq!(code(failed), error(401, "bad_login"));
    }
    assert_eq!(code(w.try_login(EMAIL, PASSWORD, &w.code()).await), error(429, "too_many"));
    let mut spare = json!({"email": EMAIL, "password": PASSWORD, "recovery_code": w.recovery_codes[0]});
    spare["code"] = "abcdef".into();
    assert_eq!(code(w.call("POST", "/v1/login", "", spare.clone()).await), error(429, "too_many"));
    spare["code"] = Value::Null;
    ok::<SessionResp>(w.call("POST", "/v1/login", "", spare).await);
}

async fn guess_codes(w: &World, password: &str, times: usize) {
    for n in 0..times {
        if n % 5 == 0 {
            w.wait(900);
        }
        assert_eq!(code(w.try_login(EMAIL, password, "abcdef").await), error(401, "bad_login"));
    }
    w.wait(900);
}

fn spare(w: &World, password: &str, n: usize) -> Value {
    json!({"email": EMAIL, "password": password, "recovery_code": w.recovery_codes[n]})
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn after_twenty_wrong_codes_only_a_recovery_code_gets_in(pool: PgPool) {
    let mut w = World::new(pool).await;
    guess_codes(&w, PASSWORD, 19).await;
    w.login().await;
    guess_codes(&w, PASSWORD, 20).await;
    w.restart();
    w.wait(30 * 24 * 60 * 60);
    let locked = w.try_login(EMAIL, PASSWORD, &w.code()).await;
    assert_eq!(locked, w.try_login(EMAIL, "falsches-passwort", &w.code()).await);
    assert_eq!(code(locked), error(401, "bad_login"));

    ok::<SessionResp>(w.call("POST", "/v1/login", "", spare(&w, PASSWORD, 0)).await);
    w.login().await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn without_the_password_nobody_locks_the_code(pool: PgPool) {
    let w = World::new(pool).await;
    guess_codes(&w, "falsches-passwort", 25).await;
    w.login().await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn both_resets_unlock_the_code(pool: PgPool) {
    let mut w = World::new(pool).await;
    guess_codes(&w, PASSWORD, 20).await;
    assert_eq!(code(w.try_login(EMAIL, PASSWORD, &w.code()).await), error(401, "bad_login"));
    admin::reset_password(&w.server, &mut w.answers(&[PASSWORD, PASSWORD]), EMAIL).await.unwrap();
    w.login().await;

    guess_codes(&w, PASSWORD, 20).await;
    let mut ask = w.answers(&[]);
    admin::reset_totp(&w.server, &mut ask, EMAIL).await.unwrap();
    w.totp = ask.totp();
    w.login().await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_wrong_password_checks_the_code_too_but_never_uses_it_up(pool: PgPool) {
    let w = World::new(pool).await;
    let mut tx = w.pool.begin().await.unwrap();
    sqlx::query("select from recovery_codes for update").execute(&mut *tx).await.unwrap();
    let mut login = std::pin::pin!(w.call("POST", "/v1/login", "", spare(&w, "falsches-passwort", 0)));
    assert!(timeout(Duration::from_millis(1500), &mut login).await.is_err(), "der Code wurde nicht geprüft");
    tx.commit().await.unwrap();
    assert_eq!(code(login.await), error(401, "bad_login"));
    ok::<SessionResp>(w.call("POST", "/v1/login", "", spare(&w, PASSWORD, 0)).await);

    w.wait(30);
    let totp = w.code();
    assert_eq!(code(w.try_login(EMAIL, "falsches-passwort", &totp).await), error(401, "bad_login"));
    ok::<SessionResp>(w.try_login(EMAIL, PASSWORD, &totp).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn behind_a_proxy_every_client_counts_for_itself(pool: PgPool) {
    let w = World::behind_proxy(pool).await;
    w.wait(30);
    let login = async |ip: &str, email: &str| {
        let body = json!({"email": email, "password": PASSWORD, "code": w.code()});
        let req = Request::post("/v1/login")
            .header("content-type", "application/json")
            .header("x-forwarded-for", "192.0.2.1")
            .header("x-real-ip", ip)
            .extension(ConnectInfo(SocketAddr::from(([172, 18, 0, 2], 40000))));
        w.send(req.body(Body::from(body.to_string())).unwrap()).await
    };
    for n in 0..20 {
        assert_eq!(code(login("198.51.100.7", &format!("{n}@example.org")).await), error(401, "bad_login"));
    }
    assert_eq!(code(login("198.51.100.7", EMAIL).await), error(429, "too_many"));
    ok::<SessionResp>(login("2001:db8::7", EMAIL).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn without_a_proxy_nobody_picks_his_own_address(pool: PgPool) {
    let w = World::new(pool).await;
    for n in 0..6 {
        let body = json!({"email": EMAIL, "password": PASSWORD, "code": "abcdef"});
        let req = Request::post("/v1/login")
            .header("content-type", "application/json")
            .header("x-real-ip", format!("198.51.100.{n}"))
            .extension(ConnectInfo(SocketAddr::from(([203, 0, 113, 1], 40000))));
        let answer = w.send(req.body(Body::from(body.to_string())).unwrap()).await;
        assert_eq!(answer.0, if n < 5 { StatusCode::UNAUTHORIZED } else { StatusCode::TOO_MANY_REQUESTS });
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn an_unknown_email_costs_as_much_time(pool: PgPool) {
    let w = World::new(pool).await;
    let fastest = async |email: &str| {
        let mut best = Duration::MAX;
        for _ in 0..5 {
            let start = Instant::now();
            assert_eq!(code(w.try_login(email, "falsches-passwort", "000000").await), error(401, "bad_login"));
            best = best.min(start.elapsed());
        }
        best
    };
    let (known, unknown) = (fastest(EMAIL).await, fastest("fremd@example.org").await);
    assert!(unknown * 2 > known, "bekannt {known:?}, unbekannt {unknown:?}");
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn oversized_input_never_reaches_argon2(pool: PgPool) {
    let w = World::new(pool).await;
    // Keiner der Versuche wird gebucht, also endet die Anfrage vor Limit und argon2
    for _ in 0..8 {
        assert_eq!(code(w.try_login(EMAIL, &"x".repeat(300), "000000").await), error(401, "bad_login"));
        assert_eq!(code(w.try_login(&"x".repeat(300), PASSWORD, "000000").await), error(401, "bad_login"));
        assert_eq!(code(w.try_login("\0", PASSWORD, "000000").await), error(401, "bad_login"));
    }
    w.login().await;
    assert_eq!(code(w.try_login(EMAIL, &"x".repeat(20_000), "").await), error(413, "too_large"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn refresh_rotates(pool: PgPool) {
    let w = World::new(pool).await;
    let first = w.login().await.tokens;
    let second: Tokens = ok(w.refresh(&first.refresh_token).await);
    assert_ne!(second.refresh_token, first.refresh_token);
    assert!(w.is_valid(&second.access_token).await);
    let third: Tokens = ok(w.refresh(&second.refresh_token).await);
    assert!(w.is_valid(&third.access_token).await);
    assert_eq!(code(w.refresh("unbekannt").await), error(401, "refresh_invalid"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn lost_answer_can_be_asked_for_again(pool: PgPool) {
    let w = World::new(pool).await;
    for later in [30, 10 * 60, 2 * 24 * 60 * 60] {
        let first = w.login().await.tokens;
        let lost: Tokens = ok(w.refresh(&first.refresh_token).await);
        w.wait(later);
        let lost_too: Tokens = ok(w.refresh(&first.refresh_token).await);
        let again: Tokens = ok(w.refresh(&first.refresh_token).await);
        assert!(!w.is_valid(&lost.access_token).await);
        assert!(!w.is_valid(&lost_too.access_token).await);
        assert!(w.is_valid(&again.access_token).await);

        let next: Tokens = ok(w.refresh(&again.refresh_token).await);
        assert_eq!(code(w.refresh(&lost.refresh_token).await), error(401, "session_revoked"), "{later}");
        assert!(!w.is_valid(&next.access_token).await);
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_thief_before_the_successor_was_used_gives_himself_away(pool: PgPool) {
    let w = World::new(pool).await;
    let shared = w.login().await.tokens;
    let phone: Tokens = ok(w.refresh(&shared.refresh_token).await);
    let thief: Tokens = ok(w.refresh(&shared.refresh_token).await);
    w.wait(900);
    let thief: Tokens = ok(w.refresh(&thief.refresh_token).await);

    assert_eq!(code(w.refresh(&phone.refresh_token).await), error(401, "session_revoked"));
    assert!(!w.is_valid(&thief.access_token).await);
    assert_eq!(code(w.refresh(&thief.refresh_token).await), error(401, "session_revoked"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_thief_and_a_lost_answer_never_both_stay(pool: PgPool) {
    let w = World::new(pool).await;
    for (thief_calls, phone_gets_in) in [(true, false), (false, true)] {
        let first = w.login().await.tokens;
        ok::<Tokens>(w.refresh(&first.refresh_token).await);
        w.wait(600);
        let thief: Tokens = ok(w.refresh(&first.refresh_token).await);
        if thief_calls {
            assert!(w.is_valid(&thief.access_token).await);
        }
        w.wait(600);
        let phone = w.refresh(&first.refresh_token).await;
        assert!(!w.is_valid(&thief.access_token).await);
        if phone_gets_in {
            assert!(w.is_valid(&ok::<Tokens>(phone).access_token).await);
        } else {
            assert_eq!(code(phone), error(401, "session_revoked"));
        }
        assert_eq!(code(w.refresh(&thief.refresh_token).await), error(401, "session_revoked"));
        assert_eq!(code(w.refresh(&first.refresh_token).await), error(401, "session_revoked"));
    }
}

fn too_early(retry_after: u64) -> (StatusCode, Value) {
    (StatusCode::TOO_MANY_REQUESTS, json!({"error": "too_many", "retry_after": retry_after}))
}

// Das Handy bricht A ab, B kommt durch, und A erreicht den Server erst danach
#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_late_double_does_not_sign_out(pool: PgPool) {
    let w = World::new(pool).await;
    let first = w.login().await.tokens;
    let second: Tokens = ok(w.refresh(&first.refresh_token).await);
    assert!(w.is_valid(&second.access_token).await);
    let issued = w.count("refresh_tokens").await;
    for (wait, left) in [(0, 120), (60, 60), (59, 1)] {
        w.wait(wait);
        assert_eq!(w.refresh(&first.refresh_token).await, too_early(left));
        assert!(w.is_valid(&second.access_token).await);
    }
    assert_eq!(w.count("refresh_tokens").await, issued);

    let third: Tokens = ok(w.refresh(&second.refresh_token).await);
    assert!(w.is_valid(&third.access_token).await);
    w.wait(2);
    assert_eq!(code(w.refresh(&first.refresh_token).await), error(401, "session_revoked"));
    assert!(!w.is_valid(&third.access_token).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_late_double_after_a_lost_answer_does_not_sign_out(pool: PgPool) {
    let w = World::new(pool).await;
    let first = w.login().await.tokens;
    let lost: Tokens = ok(w.refresh(&first.refresh_token).await);
    w.wait(2 * 24 * 60 * 60);
    let again: Tokens = ok(w.refresh(&first.refresh_token).await);
    assert!(w.is_valid(&again.access_token).await);
    w.wait(119);
    assert_eq!(w.refresh(&first.refresh_token).await, too_early(1));
    assert!(w.is_valid(&again.access_token).await);
    assert_eq!(code(w.refresh(&lost.refresh_token).await), error(401, "session_revoked"));
    assert!(!w.is_valid(&again.access_token).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_late_double_survives_a_clock_set_back_but_no_ended_session(pool: PgPool) {
    let w = World::new(pool).await;
    let first = w.login().await.tokens;
    let second: Tokens = ok(w.refresh(&first.refresh_token).await);
    assert!(w.is_valid(&second.access_token).await);
    w.wait(-600);
    assert_eq!(w.refresh(&first.refresh_token).await, too_early(120));
    assert!(w.is_valid(&second.access_token).await);
    assert_eq!(w.call("POST", "/v1/logout", &second.access_token, Value::Null).await.0, StatusCode::NO_CONTENT);
    for _ in 0..3 {
        assert_eq!(code(w.refresh(&first.refresh_token).await), error(401, "session_revoked"));
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_thief_who_was_first_is_out_once_the_phone_asks_again(pool: PgPool) {
    let w = World::new(pool).await;
    let phone = w.login().await.tokens;
    let thief: Tokens = ok(w.refresh(&phone.refresh_token).await);
    assert!(w.is_valid(&thief.access_token).await);
    w.wait(30);
    assert_eq!(w.refresh(&phone.refresh_token).await, too_early(90));
    w.wait(90);
    assert_eq!(code(w.refresh(&phone.refresh_token).await), error(401, "session_revoked"));
    assert!(!w.is_valid(&thief.access_token).await);
    assert_eq!(code(w.refresh(&thief.refresh_token).await), error(401, "session_revoked"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn asking_too_early_does_not_buy_the_thief_time(pool: PgPool) {
    let w = World::new(pool).await;
    let phone = w.login().await.tokens;
    let mut thief: Tokens = ok(w.refresh(&phone.refresh_token).await);
    assert!(w.is_valid(&thief.access_token).await);
    for left in [90, 60, 30] {
        w.wait(30);
        assert_eq!(w.refresh(&phone.refresh_token).await, too_early(left));
        thief = ok(w.refresh(&thief.refresh_token).await);
    }
    w.wait(30);
    assert_eq!(code(w.refresh(&phone.refresh_token).await), error(401, "session_revoked"));
    assert!(!w.is_valid(&thief.access_token).await);
    assert_eq!(code(w.refresh(&thief.refresh_token).await), error(401, "session_revoked"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn reuse_after_the_new_access_token_was_used_revokes_the_family(pool: PgPool) {
    let w = World::new(pool).await;
    let other = w.login().await.tokens;
    let first = w.login().await.tokens;
    let second: Tokens = ok(w.refresh(&first.refresh_token).await);
    assert!(w.is_valid(&second.access_token).await);
    w.wait(120);
    assert_eq!(code(w.refresh(&first.refresh_token).await), error(401, "session_revoked"));
    assert!(!w.is_valid(&second.access_token).await);
    assert_eq!(code(w.refresh(&second.refresh_token).await), error(401, "session_revoked"));
    assert!(w.is_valid(&other.access_token).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn reuse_after_the_successor_was_used_revokes_the_family(pool: PgPool) {
    let w = World::new(pool).await;
    let first = w.login().await.tokens;
    let second: Tokens = ok(w.refresh(&first.refresh_token).await);
    let third: Tokens = ok(w.refresh(&second.refresh_token).await);
    w.wait(120);
    assert_eq!(code(w.refresh(&first.refresh_token).await), error(401, "session_revoked"));
    assert!(!w.is_valid(&third.access_token).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn two_refreshes_at_once_leave_one_pair(pool: PgPool) {
    let w = World::new(pool).await;
    for lost_before in [false, true] {
        let first = w.login().await.tokens;
        if lost_before {
            ok::<Tokens>(w.refresh(&first.refresh_token).await);
            w.wait(600);
        }
        let (a, b) = tokio::join!(w.refresh(&first.refresh_token), w.refresh(&first.refresh_token));
        let (a, b): (Tokens, Tokens) = (ok(a), ok(b));
        let (alive, dead) = if w.is_valid(&a.access_token).await { (a, b) } else { (b, a) };
        assert!(w.is_valid(&alive.access_token).await);
        assert!(!w.is_valid(&dead.access_token).await);
        ok::<Tokens>(w.refresh(&alive.refresh_token).await);
        assert_eq!(code(w.refresh(&dead.refresh_token).await), error(401, "session_revoked"));
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_running_refresh_does_not_survive_a_password_reset(pool: PgPool) {
    let w = World::new(pool).await;
    let first = w.login().await.tokens;
    let mut tx = w.pool.begin().await.unwrap();
    let user = db::auth::lock_user(&mut tx, EMAIL).await.unwrap().unwrap();
    db::auth::revoke_all(&mut tx, user.id, w.now()).await.unwrap();

    let mut refresh = std::pin::pin!(w.refresh(&first.refresh_token));
    assert!(timeout(Duration::from_millis(300), &mut refresh).await.is_err());
    tx.commit().await.unwrap();
    assert_eq!(code(refresh.await), error(401, "session_revoked"));
    assert_eq!(w.count("refresh_tokens").await, 1);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn refresh_token_lives_90_days_and_is_swept_up(pool: PgPool) {
    let w = World::new(pool).await;
    let mut phone = w.device().await;
    let old = w.login().await.tokens;
    phone.access = old.access_token;
    phone.claim(0).await;
    w.wait(90 * 24 * 60 * 60 - 1);
    ok::<Tokens>(w.refresh(&old.refresh_token).await);
    let new: Tokens = ok(w.refresh(&old.refresh_token).await);
    w.wait(1);
    assert_eq!(code(w.refresh(&old.refresh_token).await), error(401, "refresh_invalid"));
    db::auth::drop_expired_tokens(&w.pool, w.now()).await.unwrap();
    assert_eq!((w.count("refresh_tokens").await, w.count("access_tokens").await), (2, 1));
    ok::<Tokens>(w.refresh(&new.refresh_token).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn logout_ends_only_this_session(pool: PgPool) {
    let w = World::new(pool).await;
    let (a, b) = (w.login().await.tokens, w.login().await.tokens);
    assert_eq!(w.call("POST", "/v1/logout", &a.access_token, Value::Null).await.0, StatusCode::NO_CONTENT);
    assert!(!w.is_valid(&a.access_token).await);
    assert_eq!(code(w.refresh(&a.refresh_token).await), error(401, "session_revoked"));
    assert!(w.is_valid(&b.access_token).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn key_check_is_set_once(pool: PgPool) {
    let w = World::new(pool).await;
    let access = w.login().await.tokens.access_token;
    let put = |access: String, check: &'static str| {
        let w = &w;
        async move { w.call("PUT", "/v1/key_check", &access, json!({"key_check": check})).await }
    };
    assert_eq!(code(put("falsch".into(), KEY_CHECK).await), error(401, "unauthorized"));
    for check in ["", "zu-kurz", "AAEC"] {
        assert_eq!(code(put(access.clone(), check).await), error(400, "bad_request"));
    }
    assert_eq!(put(access.clone(), KEY_CHECK).await.0, StatusCode::NO_CONTENT);
    assert_eq!(code(put(access.clone(), KEY_CHECK).await), error(409, "key_set"));
    assert_eq!(w.login().await.key_check.as_deref(), Some(KEY_CHECK));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_waiting_key_check_does_not_survive_reset_keys(pool: PgPool) {
    let w = World::new(pool).await;
    let access = w.login().await.tokens.access_token;
    let mut tx = w.pool.begin().await.unwrap();
    let user = db::auth::lock_user(&mut tx, EMAIL).await.unwrap().unwrap();

    let mut late = std::pin::pin!(w.call("PUT", "/v1/key_check", &access, json!({"key_check": KEY_CHECK})));
    assert!(timeout(Duration::from_millis(300), &mut late).await.is_err());
    db::records::retire(&mut tx, user.id, w.now()).await.unwrap();
    db::auth::revoke_all(&mut tx, user.id, w.now()).await.unwrap();
    tx.commit().await.unwrap();

    assert_eq!(code(late.await), error(401, "unauthorized"));
    assert_eq!(w.login().await.key_check, None);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn reset_password_signs_everyone_out(pool: PgPool) {
    let w = World::new(pool).await;
    let old = w.login().await.tokens;
    let new = "ganz-neues-passwort";
    let mut ask = w.answers(&["kurz", new, "vertippt-vertippt", new, new]);
    admin::reset_password(&w.server, &mut ask, EMAIL).await.unwrap();
    assert_eq!(ask.said[0], "Das Passwort braucht 12 bis 256 Bytes, Umlaute zählen doppelt.");

    assert!(!w.is_valid(&old.access_token).await);
    assert_eq!(code(w.refresh(&old.refresh_token).await), error(401, "session_revoked"));
    w.wait(30);
    assert_eq!(code(w.try_login(EMAIL, PASSWORD, &w.code()).await), error(401, "bad_login"));
    ok::<SessionResp>(w.try_login(EMAIL, new, &w.code()).await);

    let nobody = admin::reset_password(&w.server, &mut w.answers(&[new, new]), "fremd@example.org").await;
    assert_eq!(nobody.unwrap_err().to_string(), "Zu dieser E-Mail gibt es kein Konto.");
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn reset_totp_replaces_secret_and_recovery_codes(pool: PgPool) {
    let mut w = World::new(pool).await;
    let old = w.login().await.tokens;
    let mut ask = w.answers(&[]);
    admin::reset_totp(&w.server, &mut ask, EMAIL).await.unwrap();
    assert!(!w.is_valid(&old.access_token).await);

    w.wait(30);
    assert_eq!(code(w.try_login(EMAIL, PASSWORD, &w.code()).await), error(401, "bad_login"));
    let with = |code: &str| json!({"email": EMAIL, "password": PASSWORD, "recovery_code": code});
    assert_eq!(code(w.call("POST", "/v1/login", "", with(&w.recovery_codes[0])).await), error(401, "bad_login"));
    ok::<SessionResp>(w.call("POST", "/v1/login", "", with(&ask.recovery_codes()[0])).await);
    w.totp = ask.totp();
    w.login().await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_running_login_does_not_survive_a_password_reset(pool: PgPool) {
    let w = World::new(pool).await;
    w.wait(30);
    let mut tx = w.pool.begin().await.unwrap();
    let user = db::auth::lock_user(&mut tx, EMAIL).await.unwrap().unwrap();

    let totp = w.code();
    let mut login = std::pin::pin!(w.try_login(EMAIL, PASSWORD, &totp));
    assert!(timeout(Duration::from_millis(500), &mut login).await.is_err());
    db::auth::set_password(&mut tx, user.id, "$argon2id$anders").await.unwrap();
    db::auth::revoke_all(&mut tx, user.id, w.now()).await.unwrap();
    tx.commit().await.unwrap();

    assert_eq!(code(login.await), error(401, "bad_login"));
    assert_eq!(w.count("access_tokens").await, 0);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn secrets_are_stored_only_hashed_or_encrypted(pool: PgPool) {
    let w = World::new(pool).await;
    let tokens = w.login().await.tokens;
    let (pw_hash, totp_secret): (String, Vec<u8>) =
        sqlx::query_as("select pw_hash, totp_secret from users").fetch_one(&w.pool).await.unwrap();
    assert!(pw_hash.starts_with("$argon2id$"));
    let plain = w.totp.secret().as_ref();
    assert!(!totp_secret.windows(plain.len()).any(|part| part == plain));
    let stored: Vec<Vec<u8>> = sqlx::query_scalar(
        "select hash from refresh_tokens union all select hash from access_tokens union all select hash from recovery_codes",
    )
    .fetch_all(&w.pool)
    .await
    .unwrap();
    assert_eq!(stored.len(), 12);
    for secret in [&tokens.access_token, &tokens.refresh_token, &w.recovery_codes[0]] {
        assert!(stored.iter().all(|hash| hash.len() == 32 && hash != secret.as_bytes()));
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn errors_keep_the_contract_form(pool: PgPool) {
    let w = World::new(pool).await;
    let get = |path: &str| Request::get(path).body(Body::empty()).unwrap();
    assert_eq!(w.send(get("/health")).await.0, StatusCode::OK);
    assert_eq!(code(w.send(get("/v1/gibt-es-nicht")).await), error(404, "not_found"));
    assert_eq!(code(w.call("POST", "/v1/sync/pull", "", Value::Null).await), error(401, "unauthorized"));
    let access = w.login().await.tokens.access_token;
    assert_eq!(code(w.call("POST", "/v1/sync/pull", &access, json!({"cursor": "x"})).await), error(400, "bad_request"));
    assert_eq!(code(w.call("POST", "/v1/login", "", json!({"email": 1})).await), error(400, "bad_request"));

    w.pool.close().await;
    let down = w.call("GET", "/health", "", Value::Null).await;
    assert_eq!(down.1, json!({"error": "internal"}));
    assert_eq!(code(down), error(500, "internal"));
}
