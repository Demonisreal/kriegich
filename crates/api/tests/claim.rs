#![cfg(feature = "pg")]

mod common;

use std::time::Duration;

use api::admin;
use api_types::*;
use axum::http::StatusCode;
use common::*;
use db::records::{self, Incoming};
use serde_json::json;
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use tokio::time::timeout;
use uuid::Uuid;

fn one() -> Vec<Change> {
    vec![change(Uuid::now_v7(), "AQID")]
}

async fn state(w: &World) -> (Uuid, i64) {
    sqlx::query_as("select epoch, last_seq from users where email = $1").bind(EMAIL).fetch_one(&w.pool).await.unwrap()
}

async fn user(w: &World) -> Uuid {
    sqlx::query_scalar("select id from users where email = $1").bind(EMAIL).fetch_one(&w.pool).await.unwrap()
}

const DAY: i64 = 24 * 60 * 60;

async fn phone(w: &World) -> (Device<'_>, String) {
    if w.login().await.key_check.is_none() {
        w.device().await;
    }
    let session = w.login().await;
    let tokens = session.tokens;
    (
        Device { world: w, access: tokens.access_token, epoch: session.epoch, key_check: KEY_CHECK.into() },
        tokens.refresh_token,
    )
}

async fn ends_in(w: &World, refresh: &str, secs: i64) {
    w.wait(secs - 1);
    let last: Tokens = ok(w.refresh(refresh).await);
    assert!(w.is_valid(&last.access_token).await);
    w.wait(1);
    assert!(!w.is_valid(&last.access_token).await);
    assert_eq!(code(w.refresh(&last.refresh_token).await), error(401, "session_revoked"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn the_old_phone_stops_when_a_new_one_takes_over(pool: PgPool) {
    let w = World::new(pool).await;
    let mut old = w.device().await;
    let before = old.epoch.clone();
    old.claim(0).await;
    assert_ne!(old.epoch, before);
    old.push(one()).await;

    let mut new = w.device().await;
    assert_eq!(code(new.try_push(one()).await), error(409, "taken_over"));
    new.claim(new.pull(0).await.cursor).await;

    assert_eq!(code(old.try_push(one()).await), error(409, "taken_over"));
    assert_eq!(code(old.try_push(vec![]).await), error(409, "taken_over"));
    assert_eq!(code(old.try_pull(0, 10).await), error(409, "resync"));
    old.epoch = new.epoch.clone();
    assert_eq!(code(old.try_push(one()).await), error(409, "taken_over"));
    assert_eq!(w.count("records").await, 1);

    assert!(new.push(vec![]).await.is_empty());
    assert_eq!(new.push(one()).await[0].status, PushStatus::Ok);

    old.claim(2).await;
    assert_eq!(old.push(one()).await[0].status, PushStatus::Ok);
    assert_eq!(code(new.try_push(vec![]).await), error(409, "taken_over"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_change_after_reading_stops_the_claim(pool: PgPool) {
    let w = World::new(pool).await;
    let mut old = w.device().await;
    old.claim(0).await;
    let mut new = w.device().await;
    let sent = one();
    old.push(sent.clone()).await;
    let read = new.pull(0).await.cursor;

    old.push(sent).await;
    let before = state(&w).await;
    assert_eq!(code(new.try_claim(read).await), error(409, "behind"));
    assert_eq!(state(&w).await, before);
    assert_eq!(old.push(one()).await[0].status, PushStatus::Ok);

    let rest = new.pull(read).await;
    assert_eq!(rest.records.len(), 2);
    new.claim(rest.cursor).await;
    assert_eq!(new.push(one()).await[0].status, PushStatus::Ok);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_fresh_start_after_reset_keys(pool: PgPool) {
    let w = World::new(pool).await;
    let mut old = w.device().await;
    old.claim(0).await;
    old.push((0..3).map(|_| change(Uuid::now_v7(), "AQID")).collect()).await;
    admin::reset_keys(&w.server, &mut w.answers(&[EMAIL]), EMAIL).await.unwrap();

    let mut new = w.device().await;
    assert_eq!(code(new.try_push(one()).await), error(409, "taken_over"));
    assert_eq!(state(&w).await.1, 3);
    new.claim(0).await;
    assert_eq!(new.push(one()).await[0].status, PushStatus::Ok);
    assert_eq!(new.pull(0).await.records[0].seq, 4);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn signing_out_frees_nothing_for_others(pool: PgPool) {
    let w = World::new(pool).await;
    let mut phone = w.device().await;
    phone.claim(0).await;
    let other = w.device().await;
    let (status, _) = w.call("POST", "/v1/logout", &phone.access, json!({})).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    assert_eq!(code(other.try_push(one()).await), error(409, "taken_over"));

    for command in ["login", "reset-password", "new-epoch"] {
        let stored = phone.epoch.clone();
        match command {
            "reset-password" => {
                admin::reset_password(&w.server, &mut w.answers(&[PASSWORD, PASSWORD]), EMAIL).await.unwrap()
            }
            "new-epoch" => admin::new_epoch(&w.server, &mut w.answers(&[]), EMAIL).await.unwrap(),
            _ => {}
        }
        phone = w.device().await;
        assert_eq!(phone.epoch == stored, command != "new-epoch", "{command}");
        assert_eq!(code(phone.try_push(one()).await), error(409, "taken_over"), "{command}");
        phone.claim(0).await;
        assert!(phone.push(vec![]).await.is_empty(), "{command}");
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_refresh_keeps_the_right_to_write(pool: PgPool) {
    let w = World::new(pool).await;
    w.device().await;
    let session = w.login().await;
    let tokens = session.tokens;
    let mut phone =
        Device { world: &w, access: tokens.access_token, epoch: session.epoch, key_check: KEY_CHECK.into() };
    phone.claim(0).await;
    phone.access = ok::<Tokens>(w.refresh(&tokens.refresh_token).await).access_token;
    assert_eq!(phone.push(one()).await[0].status, PushStatus::Ok);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn of_two_claims_at_once_only_one_wins(pool: PgPool) {
    let w = World::new(pool).await;
    let (a, b) = (w.device().await, w.device().await);
    let mut tx = w.pool.begin().await.unwrap();
    records::lock_account(&mut tx, user(&w).await).await.unwrap();
    let mut both = std::pin::pin!(async { tokio::join!(a.try_claim(0), b.try_claim(0)) });
    assert!(timeout(Duration::from_millis(300), &mut both).await.is_err());
    tx.commit().await.unwrap();

    let (first, second) = both.await;
    let (won, lost, winner, loser) =
        if first.0 == StatusCode::OK { (first, second, &a, &b) } else { (second, first, &b, &a) };
    assert_eq!(code(lost), error(401, "unauthorized"));
    let epoch = ok::<ClaimResp>(won).epoch;
    let send = async |phone: &Device<'_>| {
        let phone =
            Device { world: &w, access: phone.access.clone(), epoch: epoch.clone(), key_check: KEY_CHECK.into() };
        phone.try_push(one()).await
    };
    assert_eq!(ok::<PushResp>(send(winner).await).results[0].status, PushStatus::Ok);
    assert_eq!(code(send(loser).await), error(401, "unauthorized"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn the_writer_loses_to_a_claim_it_waited_for(pool: PgPool) {
    let w = World::new(pool).await;
    let mut old = w.device().await;
    old.claim(0).await;
    let new = w.device().await;
    let mut tx = w.pool.begin().await.unwrap();
    let id = user(&w).await;
    records::lock_account(&mut tx, id).await.unwrap();
    let family = db::auth::session(&w.pool, &Sha256::digest(&new.access), w.now()).await.unwrap().unwrap().family;
    let mut late = std::pin::pin!(old.try_claim(0));
    assert!(timeout(Duration::from_millis(300), &mut late).await.is_err());
    records::claim(&mut tx, id, family).await.unwrap();
    tx.commit().await.unwrap();
    assert_eq!(code(late.await), error(409, "resync"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_claim_ends_all_sessions_but_the_last_two_writers(pool: PgPool) {
    let w = World::new(pool).await;
    let mut first = w.device().await;
    let forgotten = w.login().await.tokens;
    first.claim(0).await;
    assert!(!w.is_valid(&forgotten.access_token).await);
    assert_eq!(code(w.refresh(&forgotten.refresh_token).await), error(401, "session_revoked"));

    let (mut second, idle, mut third) = (w.device().await, w.login().await.tokens, w.device().await);
    second.claim(0).await;
    assert_eq!(code(first.try_push(vec![]).await), error(409, "taken_over"));
    assert!(!w.is_valid(&idle.access_token).await);
    assert!(!w.is_valid(&third.access).await);

    third = w.device().await;
    third.claim(0).await;
    assert_eq!(code(second.try_push(vec![]).await), error(409, "taken_over"));
    assert_eq!(code(first.try_push(vec![]).await), error(401, "unauthorized"));

    let mut back = w.device().await;
    back.claim(0).await;
    assert_eq!(back.push(one()).await[0].status, PushStatus::Ok);
    assert_eq!(code(third.try_push(vec![]).await), error(409, "taken_over"));
    assert_eq!(code(second.try_push(vec![]).await), error(401, "unauthorized"));

    back.claim(1).await;
    assert_eq!(code(third.try_push(vec![]).await), error(401, "unauthorized"));
    assert!(back.push(vec![]).await.is_empty());
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_refused_claim_ends_no_session(pool: PgPool) {
    let w = World::new(pool).await;
    let mut old = w.device().await;
    old.claim(0).await;
    old.push(one()).await;
    let (idle, mut new) = (w.login().await.tokens, w.device().await);
    assert_eq!(code(new.try_claim(0).await), error(409, "behind"));
    assert_eq!(code(new.try_claim(2).await), error(409, "resync"));
    new.key_check = KEY_CHECK.replace('B', "C");
    assert_eq!(code(new.try_claim(1).await), error(409, "key_mismatch"));
    assert!(w.is_valid(&idle.access_token).await);
    assert!(w.is_valid(&new.access).await);
    assert_eq!(old.push(one()).await[0].status, PushStatus::Ok);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_refresh_racing_a_claim_does_not_survive(pool: PgPool) {
    let w = World::new(pool).await;
    let mut phone = w.device().await;
    for round in 0..10 {
        let idle = w.login().await.tokens;
        let (claimed, refreshed) = if round % 2 == 0 {
            tokio::join!(phone.try_claim(0), w.refresh(&idle.refresh_token))
        } else {
            let (refreshed, claimed) = tokio::join!(w.refresh(&idle.refresh_token), phone.try_claim(0));
            (claimed, refreshed)
        };
        phone.epoch = ok::<ClaimResp>(claimed).epoch;
        if refreshed.0 == StatusCode::OK {
            let late: Tokens = ok(refreshed);
            assert!(!w.is_valid(&late.access_token).await);
            assert_eq!(code(w.refresh(&late.refresh_token).await), error(401, "session_revoked"));
        } else {
            assert_eq!(code(refreshed), error(401, "session_revoked"));
        }
        assert!(phone.push(vec![]).await.is_empty());
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_claim_waits_for_a_running_push(pool: PgPool) {
    let w = World::new(pool).await;
    let new = w.device().await;
    let user = user(&w).await;
    let mut tx = w.pool.begin().await.unwrap();
    let account = records::lock_account(&mut tx, user).await.unwrap();
    let mut claim = std::pin::pin!(new.try_claim(0));
    assert!(timeout(Duration::from_millis(300), &mut claim).await.is_err());

    let late = Incoming {
        id: Uuid::now_v7(),
        tbl: TBL.into(),
        base: 0,
        keyed: true,
        deleted: false,
        sealed: vec![1],
    };
    records::put(&mut tx, user, account.last_seq + 1, &late).await.unwrap();
    records::set_last_seq(&mut tx, user, account.last_seq + 1).await.unwrap();
    tx.commit().await.unwrap();
    assert_eq!(code(claim.await), error(409, "behind"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_push_racing_a_claim_is_either_seen_or_refused(pool: PgPool) {
    let w = World::new(pool).await;
    let mut writer = w.device().await;
    writer.claim(0).await;
    let mut other = w.device().await;
    let (mut seen, mut refused) = (0, 0);
    for round in 0..40 {
        other.epoch = writer.epoch.clone();
        let read = state(&w).await.1 as u64;
        let (pushed, claimed) = if round % 2 == 0 {
            tokio::join!(writer.try_push(one()), other.try_claim(read))
        } else {
            let (claimed, pushed) = tokio::join!(other.try_claim(read), writer.try_push(one()));
            (pushed, claimed)
        };
        if claimed.0 == StatusCode::OK {
            assert_eq!(code(pushed), error(409, "taken_over"));
            assert_eq!(state(&w).await.1 as u64, read);
            other.epoch = ok::<ClaimResp>(claimed).epoch;
            std::mem::swap(&mut writer, &mut other);
            refused += 1;
        } else {
            assert_eq!(code(claimed), error(409, "behind"));
            assert_eq!(ok::<PushResp>(pushed).results[0].status, PushStatus::Ok);
            seen += 1;
        }
    }
    assert_eq!((seen + refused, w.count("records").await), (40, seen));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_claim_needs_the_right_state(pool: PgPool) {
    let w = World::new(pool).await;
    let session = w.login().await;
    let unset =
        Device { world: &w, access: session.tokens.access_token, epoch: session.epoch, key_check: KEY_CHECK.into() };
    assert_eq!(code(unset.try_claim(0).await), error(409, "key_mismatch"));

    let mut phone = w.device().await;
    phone.push(one()).await;
    let before = state(&w).await;
    phone.key_check = KEY_CHECK.replace('B', "C");
    assert_eq!(code(phone.try_claim(1).await), error(409, "key_mismatch"));
    phone.key_check = "A".repeat(17 << 10);
    assert_eq!(code(phone.try_claim(1).await), error(413, "too_large"));
    phone.key_check = KEY_CHECK.into();
    assert_eq!(code(phone.try_claim(2).await), error(409, "resync"));
    assert_eq!(code(phone.try_claim(u64::MAX).await), error(409, "resync"));
    let epoch = std::mem::replace(&mut phone.epoch, Uuid::new_v4().to_string());
    assert_eq!(code(phone.try_claim(1).await), error(409, "resync"));
    phone.epoch = epoch;

    let mut tx = w.pool.begin().await.unwrap();
    let account = db::auth::lock_user(&mut tx, EMAIL).await.unwrap().unwrap();
    let mut late = std::pin::pin!(phone.try_claim(1));
    assert!(timeout(Duration::from_millis(300), &mut late).await.is_err());
    db::auth::revoke_all(&mut tx, account.id, w.now()).await.unwrap();
    tx.commit().await.unwrap();
    assert_eq!(code(late.await), error(401, "unauthorized"));
    assert_eq!(code(phone.try_claim(1).await), error(401, "unauthorized"));

    assert_eq!(state(&w).await, before);
    assert_eq!(w.device().await.push(one()).await[0].status, PushStatus::Ok);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_claim_only_concerns_its_own_account(pool: PgPool) {
    let w = World::new(pool).await;
    let (mut mine, theirs) = (w.device().await, w.stranger().await);
    theirs.push(one()).await;
    mine.claim(0).await;
    assert_eq!(theirs.push(one()).await[0].status, PushStatus::Ok);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn the_former_writer_has_30_days_to_hear_it(pool: PgPool) {
    let w = World::new(pool).await;
    let (mut old, old_refresh) = phone(&w).await;
    old.claim(0).await;
    w.wait(40 * DAY);
    old.access = ok::<Tokens>(w.refresh(&old_refresh).await).access_token;
    assert!(old.push(vec![]).await.is_empty());

    let (mut old, old_refresh) = phone(&w).await;
    old.claim(0).await;
    let (mut new, new_refresh) = phone(&w).await;
    new.claim(0).await;
    w.wait(30 * DAY - 1);
    let last: Tokens = ok(w.refresh(&old_refresh).await);
    old.access = last.access_token;
    assert_eq!(code(old.try_push(vec![]).await), error(409, "taken_over"));
    w.wait(1);
    assert_eq!(code(old.try_push(vec![]).await), error(401, "unauthorized"));
    assert_eq!(code(w.refresh(&last.refresh_token).await), error(401, "session_revoked"));
    new.access = ok::<Tokens>(w.refresh(&new_refresh).await).access_token;
    assert!(new.push(vec![]).await.is_empty());
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_login_without_a_claim_ends_after_30_days(pool: PgPool) {
    let w = World::new(pool).await;
    let (_, idle) = phone(&w).await;
    ends_in(&w, &idle, 30 * DAY).await;

    let (_, idle) = phone(&w).await;
    w.wait(20 * DAY);
    let next: Tokens = ok(w.refresh(&idle).await);
    ends_in(&w, &next.refresh_token, 10 * DAY).await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn signing_in_again_on_the_same_phone_ends_the_old_session(pool: PgPool) {
    let w = World::new(pool).await;
    let (mut before, before_refresh) = phone(&w).await;
    before.claim(0).await;
    let (mut again, again_refresh) = phone(&w).await;
    w.wait(10 * DAY);
    let next: Tokens = ok(w.refresh(&again_refresh).await);
    again.access = next.access_token;
    again.claim(0).await;
    ends_in(&w, &before_refresh, 30 * DAY).await;
    again.access = ok::<Tokens>(w.refresh(&next.refresh_token).await).access_token;
    assert!(again.push(vec![]).await.is_empty());
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_claim_never_moves_an_earlier_end(pool: PgPool) {
    let w = World::new(pool).await;
    let (mut old, old_refresh) = phone(&w).await;
    old.claim(0).await;
    sqlx::query("update sessions set ends_at = $1 where family = (select writer from users)")
        .bind(w.now() + chrono::TimeDelta::days(5))
        .execute(&w.pool)
        .await
        .unwrap();
    let mut new = w.device().await;
    w.device().await;
    w.wait(60);
    assert_eq!(code(new.try_claim(9).await), error(409, "resync"));
    new.claim(0).await;
    ends_in(&w, &old_refresh, 5 * DAY - 120).await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn sessions_from_before_have_no_end(pool: PgPool) {
    let w = World::new(pool).await;
    let (_, idle) = phone(&w).await;
    sqlx::query("update sessions set ends_at = null").execute(&w.pool).await.unwrap();
    w.wait(80 * DAY);
    let next: Tokens = ok(w.refresh(&idle).await);
    assert!(w.is_valid(&next.access_token).await);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn after_new_epoch_only_a_claim_lasts(pool: PgPool) {
    let w = World::new(pool).await;
    let (mut old, old_refresh) = phone(&w).await;
    old.claim(0).await;
    admin::new_epoch(&w.server, &mut w.answers(&[]), EMAIL).await.unwrap();
    assert_eq!(code(w.refresh(&old_refresh).await), error(401, "session_revoked"));

    let (_, idle) = phone(&w).await;
    ends_in(&w, &idle, 30 * DAY).await;
    let (mut new, new_refresh) = phone(&w).await;
    new.claim(0).await;
    w.wait(31 * DAY);
    ok::<Tokens>(w.refresh(&new_refresh).await);
}
