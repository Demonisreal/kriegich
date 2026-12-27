#![cfg(feature = "pg")]

mod common;

use std::pin::pin;
use std::time::Duration;

use api::admin;
use api_types::*;
use axum::http::StatusCode;
use base64::prelude::*;
use common::*;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use tokio::time::timeout;
use uuid::Uuid;

const MINE: &str = "marke-von-platz-1-------------------------0";
const THEIRS: &str = "marke-von-platz-2-------------------------0";
const OTHER: &str = "eine-andere-marke-------------------------0";
const UNKNOWN: &str = "eine-erfundene-marke----------------------0";
const SECRET: &str = "geheimnis-im-code";
const ROUTES: &str = include_str!("../src/lib.rs");

fn digest(text: &str) -> String {
    BASE64_STANDARD.encode(Sha256::digest(text))
}

fn pair_gone() -> (u16, String) {
    error(410, "pair_gone")
}

fn invite_invalid() -> (u16, String) {
    error(403, "invite_invalid")
}

async fn post(w: &World, path: &str, mark: &str, body: Value) -> (u16, String) {
    code(w.call("POST", path, mark, body).await)
}

async fn new(w: &World, access: &str, mark: &str) -> (u16, String) {
    post(w, "/v1/pair/new", access, json!({"token_hash": digest(mark)})).await
}

async fn invite(w: &World, mark: &str, secret: &str) -> (u16, String) {
    post(w, "/v1/pair/invite", mark, json!({"secret_hash": digest(secret)})).await
}

async fn join(w: &World, secret: &str, mark: &str) -> (u16, String) {
    post(w, "/v1/pair/join", "", json!({"secret": secret, "token_hash": digest(mark)})).await
}

async fn leave(w: &World, mark: &str) -> (u16, String) {
    post(w, "/v1/pair/leave", mark, Value::Null).await
}

async fn try_push(w: &World, mark: &str, changes: &[PairChange]) -> (StatusCode, Value) {
    w.call("POST", "/v1/pair/push", mark, json!({"changes": changes})).await
}

async fn push(w: &World, mark: &str, change: PairChange) -> PairResult {
    ok::<PairPushResp>(try_push(w, mark, &[change]).await).results.remove(0)
}

async fn try_pull(w: &World, mark: &str, cursor: u64) -> (StatusCode, Value) {
    w.call("POST", "/v1/pair/pull", mark, json!({"cursor": cursor})).await
}

async fn pull(w: &World, mark: &str, cursor: u64) -> PairPullResp {
    ok(try_pull(w, mark, cursor).await)
}

fn row(id: Uuid, base: u64, sealed: &str) -> PairChange {
    PairChange { id: id.to_string(), base, deleted: false, sealed: sealed.into() }
}

async fn paired(w: &World) -> String {
    let access = w.login().await.tokens.access_token;
    let done = error(204, "");
    assert_eq!(new(w, &access, MINE).await, done);
    assert_eq!(invite(w, MINE, SECRET).await, done);
    assert_eq!(join(w, SECRET, THEIRS).await, done);
    access
}

async fn lock(w: &World) -> sqlx::PgTransaction<'static> {
    let mut tx = w.pool.begin().await.unwrap();
    sqlx::query("select from pairs for update").execute(&mut *tx).await.unwrap();
    tx
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn what_one_writes_the_other_reads(pool: PgPool) {
    let w = World::new(pool).await;
    let access = w.login().await.tokens.access_token;
    assert_eq!(new(&w, &access, MINE).await, error(204, ""));
    assert!(!pull(&w, MINE, 0).await.joined);
    assert_eq!(invite(&w, MINE, SECRET).await, error(204, ""));
    assert_eq!(join(&w, SECRET, THEIRS).await, error(204, ""));

    let id = Uuid::now_v7();
    let first = push(&w, MINE, row(id, 0, "AQID")).await;
    assert_eq!((first.status, first.version), (PairStatus::Ok, Some(1)));
    let there = pull(&w, THEIRS, 0).await;
    let record = PairRecord { id: id.to_string(), version: 1, seq: 1, deleted: false, sealed: "AQID".into() };
    assert_eq!(there, PairPullResp { cursor: 1, more: false, joined: true, records: vec![record] });

    push(&w, THEIRS, PairChange { deleted: true, ..row(id, 1, "BAUG") }).await;
    let back = pull(&w, MINE, 1).await;
    let gone = &back.records[0];
    assert_eq!((gone.version, gone.seq, gone.deleted, gone.sealed.as_str()), (2, 2, true, "BAUG"));
    let nothing_new = pull(&w, MINE, 2).await;
    assert_eq!((nothing_new.cursor, nothing_new.records.len()), (2, 0));
    assert_eq!(push(&w, MINE, row(id, 2, "BwgJ")).await.version, Some(3));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn an_outdated_change_gets_the_current_row(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    let (id, other) = (Uuid::now_v7(), Uuid::now_v7());
    push(&w, MINE, row(id, 0, "AQID")).await;
    for base in [0, 2, 9] {
        let late = push(&w, THEIRS, row(id, base, "BAUG")).await;
        let current = late.current.unwrap();
        assert_eq!((late.status, late.version, current.version), (PairStatus::Conflict, None, 1));
        assert_eq!(current.sealed, "AQID");
    }
    let unknown = push(&w, THEIRS, row(other, 1, "BAUG")).await;
    assert_eq!((unknown.status, unknown.current), (PairStatus::Conflict, None));

    let both = [row(id, 0, "BAUG"), row(other, 0, "BAUG"), row(other, 1, "BwgJ")];
    let answer: PairPushResp = ok(try_push(&w, THEIRS, &both).await);
    let seen: Vec<_> = answer.results.iter().map(|r| (r.status, r.version)).collect();
    assert_eq!(seen, [(PairStatus::Conflict, None), (PairStatus::Ok, Some(1)), (PairStatus::Ok, Some(2))]);
    assert_eq!(pull(&w, MINE, 0).await.records.iter().map(|r| r.seq).collect::<Vec<_>>(), [1, 3]);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn of_two_writers_at_once_one_gets_a_conflict(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    let id = Uuid::now_v7();
    for base in 0..10 {
        let (a, b) = tokio::join!(push(&w, MINE, row(id, base, "AQID")), push(&w, THEIRS, row(id, base, "BAUG")));
        let won = [&a, &b].iter().filter(|r| r.status == PairStatus::Ok).count();
        let lost = [&a, &b].iter().filter(|r| r.status == PairStatus::Conflict).count();
        assert_eq!((won, lost), (1, 1));
    }
    assert_eq!(pull(&w, MINE, 0).await.records[0].version, 10);
}

// Neue Wege in lib.rs prüft das ohne Zutun mit
#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_pair_mark_opens_nothing_else(pool: PgPool) {
    let w = World::with_passkeys(pool).await;
    paired(&w).await;
    let open = ["/v1/login", "/v1/refresh", "/v1/passkey/ask", "/v1/passkey/login"];
    let mut tried = 0;
    for route in ROUTES.split(".route(\"").skip(1) {
        let (path, rest) = route.split_once('"').unwrap();
        let ours = path.starts_with("/v1/pair/") && path != "/v1/pair/new";
        if !path.starts_with("/v1/") || ours || open.contains(&path) || path == "/v1/halb" {
            continue;
        }
        let method = if rest.starts_with(", put(") { "PUT" } else { "POST" };
        for mark in [MINE, THEIRS] {
            let answer = code(w.call(method, path, mark, json!({})).await);
            assert_eq!(answer, error(401, "unauthorized"), "{path}");
        }
        tried += 1;
    }
    assert_eq!(tried, 20);
    assert_eq!(code(w.refresh(MINE).await), error(401, "refresh_invalid"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn an_account_token_opens_no_pair(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    let tokens = w.login().await.tokens;
    for mark in [&tokens.access_token, &tokens.refresh_token, SECRET, "", &digest(MINE)] {
        assert_eq!(code(try_push(&w, mark, &[]).await), pair_gone());
        assert_eq!(code(try_pull(&w, mark, 0).await), pair_gone());
        assert_eq!(invite(&w, mark, "neu").await, pair_gone());
        assert_eq!(leave(&w, mark).await, pair_gone());
    }
    assert_eq!(w.count("pairs").await, 1);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn of_two_joins_at_once_exactly_one_wins(pool: PgPool) {
    let w = World::new(pool).await;
    let access = w.login().await.tokens.access_token;
    for _ in 0..5 {
        new(&w, &access, MINE).await;
        invite(&w, MINE, SECRET).await;
        let held = lock(&w).await;
        let mut both = pin!(async { tokio::join!(join(&w, SECRET, "a"), join(&w, SECRET, "b")) });
        assert!(timeout(Duration::from_millis(100), &mut both).await.is_err());
        held.commit().await.unwrap();
        let mut answers: [_; 2] = both.await.into();
        answers.sort();
        assert_eq!(answers, [error(204, ""), invite_invalid()]);
        assert_eq!(w.count("pair_members").await, 2);
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn joining_again_with_the_same_mark_is_fine(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    assert_eq!(join(&w, SECRET, THEIRS).await, error(204, ""));
    w.wait(INVITE_SECS + 1);
    assert_eq!(join(&w, SECRET, THEIRS).await, error(204, ""));
    assert_eq!(join(&w, SECRET, "dritte").await, invite_invalid());
    assert_eq!(join(&w, "geraten", THEIRS).await, invite_invalid());
    assert_eq!(join(&w, SECRET, MINE).await, invite_invalid());
    assert_eq!(w.count("pair_members").await, 2);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn an_invite_lasts_ten_minutes_and_the_next_replaces_it(pool: PgPool) {
    let w = World::new(pool).await;
    let access = w.login().await.tokens.access_token;
    new(&w, &access, MINE).await;
    invite(&w, MINE, "erstes").await;
    invite(&w, MINE, "zweites").await;
    assert_eq!(w.count("pair_invites").await, 1);
    assert_eq!(join(&w, "erstes", THEIRS).await, invite_invalid());
    w.wait(INVITE_SECS);
    assert_eq!(join(&w, "zweites", THEIRS).await, invite_invalid());
    invite(&w, MINE, "drittes").await;
    w.wait(INVITE_SECS - 1);
    let same_mark = json!({"secret": "drittes", "token_hash": digest(MINE)});
    assert_eq!(post(&w, "/v1/pair/join", "", same_mark).await, invite_invalid());
    let no_hash = json!({"secret": "drittes", "token_hash": "kein-hash"});
    assert_eq!(post(&w, "/v1/pair/join", "", no_hash).await, invite_invalid());
    assert_eq!(join(&w, "drittes", THEIRS).await, error(204, ""));
    for mark in [MINE, THEIRS] {
        assert_eq!(invite(&w, mark, "viertes").await, error(409, "pair_taken"));
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn an_invite_replaced_while_joining_does_not_count(pool: PgPool) {
    let w = World::new(pool).await;
    let access = w.login().await.tokens.access_token;
    new(&w, &access, MINE).await;
    invite(&w, MINE, SECRET).await;
    let mut held = lock(&w).await;
    let mut late = pin!(join(&w, SECRET, THEIRS));
    assert!(timeout(Duration::from_millis(100), &mut late).await.is_err());
    sqlx::query("update pair_invites set secret_hash = 'neu'").execute(&mut *held).await.unwrap();
    held.commit().await.unwrap();
    assert_eq!(late.await, invite_invalid());
    assert_eq!(w.count("pair_members").await, 1);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_new_pair_replaces_the_old_one(pool: PgPool) {
    let w = World::new(pool).await;
    let access = paired(&w).await;
    push(&w, MINE, row(Uuid::now_v7(), 0, "AQID")).await;
    assert_eq!(new(&w, &access, OTHER).await, error(204, ""));
    for mark in [MINE, THEIRS] {
        assert_eq!(code(try_pull(&w, mark, 0).await), pair_gone());
    }
    assert_eq!(join(&w, SECRET, THEIRS).await, invite_invalid());
    assert!(pull(&w, OTHER, 0).await.records.is_empty());
    assert_eq!((w.count("pairs").await, w.count("pair_records").await), (1, 0));
    assert_eq!(new(&w, &access, OTHER).await, error(204, ""));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn only_the_writing_phone_opens_a_pair(pool: PgPool) {
    let w = World::new(pool).await;
    let (old, mut phone) = (w.device().await, w.device().await);
    phone.claim(0).await;
    let again = w.device().await;
    assert_eq!(new(&w, &again.access, MINE).await, error(409, "taken_over"));
    assert_eq!(new(&w, &old.access, MINE).await, error(401, "unauthorized"));
    assert_eq!(new(&w, &phone.access, MINE).await, error(204, ""));
    let broken = json!({"token_hash": "kein-hash"});
    assert_eq!(post(&w, "/v1/pair/new", &phone.access, broken).await, error(400, "bad_request"));
    assert_eq!(w.count("pairs").await, 1);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn either_side_ends_it_for_both(pool: PgPool) {
    let w = World::new(pool).await;
    for leaving in [MINE, THEIRS] {
        paired(&w).await;
        push(&w, MINE, row(Uuid::now_v7(), 0, "AQID")).await;
        assert_eq!(leave(&w, leaving).await, error(204, ""));
        for mark in [MINE, THEIRS] {
            assert_eq!(code(try_push(&w, mark, &[]).await), pair_gone());
            assert_eq!(leave(&w, mark).await, pair_gone());
        }
        for table in ["pairs", "pair_members", "pair_invites", "pair_records"] {
            assert_eq!(w.count(table).await, 0, "{table}");
        }
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn two_pairs_with_the_same_record_stay_apart(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    let stranger = w.stranger().await;
    assert_eq!(new(&w, &stranger.access, MINE).await, error(400, "bad_request"));
    assert_eq!(new(&w, &stranger.access, OTHER).await, error(204, ""));
    let id = Uuid::now_v7();
    push(&w, MINE, row(id, 0, "AQID")).await;
    assert_eq!(push(&w, OTHER, row(id, 0, "BAUG")).await.version, Some(1));
    let sealed = async |mark| pull(&w, mark, 0).await.records.into_iter().map(|r| r.sealed).collect::<Vec<_>>();
    assert_eq!((sealed(THEIRS).await, sealed(OTHER).await), (vec!["AQID".into()], vec!["BAUG".into()]));
    leave(&w, OTHER).await;
    assert_eq!(sealed(MINE).await, ["AQID"]);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn four_commands_end_the_pair(pool: PgPool) {
    let w = World::new(pool).await;
    let told = |said: &[String]| said.iter().filter(|text| text.contains("Zu zweit")).count();
    for command in ["reset-password", "reset-totp", "reset-keys", "new-epoch"] {
        let mut ask = w.answers(&[]);
        paired(&w).await;
        let totp: Vec<u8> = sqlx::query_scalar("select totp_secret from users").fetch_one(&w.pool).await.unwrap();
        match command {
            "reset-password" => {
                ask = w.answers(&[PASSWORD, PASSWORD]);
                admin::reset_password(&w.server, &mut ask, EMAIL).await.unwrap();
            }
            "reset-totp" => {
                admin::reset_totp(&w.server, &mut ask, EMAIL).await.unwrap();
                // `w.code()` rechnet weiter mit dem alten Geheimnis
                sqlx::query("update users set totp_secret = $1").bind(totp).execute(&w.pool).await.unwrap();
            }
            "reset-keys" => {
                ask = w.answers(&[EMAIL]);
                admin::reset_keys(&w.server, &mut ask, EMAIL).await.unwrap();
            }
            _ => admin::new_epoch(&w.server, &mut ask, EMAIL).await.unwrap(),
        }
        assert_eq!((w.count("pairs").await, told(&ask.said)), (0, 1), "{command}");
        assert_eq!(code(try_pull(&w, THEIRS, 0).await), pair_gone(), "{command}");
    }
    let mut ask = w.answers(&[]);
    admin::new_epoch(&w.server, &mut ask, EMAIL).await.unwrap();
    assert_eq!(told(&ask.said), 0);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn no_pair_survives_a_reset_that_runs_meanwhile(pool: PgPool) {
    let w = World::new(pool).await;
    let access = w.login().await.tokens.access_token;
    let mut tx = w.pool.begin().await.unwrap();
    let user = db::auth::lock_user(&mut tx, EMAIL).await.unwrap().unwrap();
    let mut late = pin!(new(&w, &access, MINE));
    assert!(timeout(Duration::from_millis(100), &mut late).await.is_err());
    db::pair::delete_of(&mut tx, user.id).await.unwrap();
    db::auth::revoke_all(&mut tx, user.id, w.now()).await.unwrap();
    tx.commit().await.unwrap();
    assert_eq!(late.await, error(401, "unauthorized"));
    assert_eq!(w.count("pairs").await, 0);

    paired(&w).await;
    let mut tx = w.pool.begin().await.unwrap();
    db::pair::delete_of(&mut tx, user.id).await.unwrap();
    let change = [row(Uuid::now_v7(), 0, "AQID")];
    let mut late = pin!(try_push(&w, THEIRS, &change));
    assert!(timeout(Duration::from_millis(100), &mut late).await.is_err());
    tx.commit().await.unwrap();
    assert_eq!(code(late.await), pair_gone());
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn push_has_limits(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    let widest = BASE64_STANDARD.encode(vec![1; PAIR_SEALED_MAX]);
    let many = |n: usize, sealed: &str| (0..n).map(|_| row(Uuid::now_v7(), 0, sealed)).collect::<Vec<_>>();
    assert_eq!(code(try_push(&w, MINE, &many(51, "AQID")).await), error(413, "too_large"));
    let too_wide = BASE64_STANDARD.encode(vec![1; PAIR_SEALED_MAX + 1]);
    let upper = PairChange { id: Uuid::now_v7().to_string().to_uppercase(), ..row(Uuid::now_v7(), 0, "AQID") };
    let broken = [row(Uuid::now_v7(), 0, &too_wide), row(Uuid::now_v7(), u64::MAX, "AQID"), upper];
    for (n, bad) in (1..).zip(broken) {
        let mixed = [bad.clone(), row(Uuid::now_v7(), 0, "AQID")];
        let answer: Value = ok(try_push(&w, MINE, &mixed).await);
        assert_eq!(answer["results"][0], json!({"id": bad.id, "status": "invalid"}));
        assert_eq!(answer["results"][1]["status"], "ok");
        assert_eq!(w.count("pair_records").await, n);
    }
    assert_eq!(code(try_push(&w, MINE, &many(90, &widest)).await), error(413, "too_large"));
    assert_eq!(w.count("pair_records").await, 3);
    ok::<PairPushResp>(try_push(&w, MINE, &many(50, &widest)).await);
    assert_eq!(code(try_pull(&w, MINE, u64::MAX).await), error(400, "bad_request"));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_full_pair_still_changes_what_it_has(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    let old = Uuid::now_v7();
    push(&w, MINE, row(old, 0, "AQID")).await;
    sqlx::query(
        "insert into pair_records (pair_id, id, version, seq, deleted, sealed)
         select id, gen_random_uuid(), 1, n, n % 2 = 0, 'x' from pairs, generate_series(2, 1999) n",
    )
    .execute(&w.pool)
    .await
    .unwrap();
    sqlx::query("update pairs set last_seq = 1999").execute(&w.pool).await.unwrap();

    let sent = [row(Uuid::now_v7(), 0, "AQID"), row(Uuid::now_v7(), 0, "AQID"), row(old, 1, "BAUG")];
    let answer: PairPushResp = ok(try_push(&w, THEIRS, &sent).await);
    let seen: Vec<_> = answer.results.iter().map(|r| r.status).collect();
    assert_eq!(seen, [PairStatus::Ok, PairStatus::Full, PairStatus::Ok]);

    let (mut cursor, mut pages) = (0, vec![]);
    loop {
        let page = pull(&w, MINE, cursor).await;
        assert!(page.records.iter().all(|r| r.seq > cursor));
        pages.push(page.records.len());
        cursor = page.cursor;
        if !page.more {
            break;
        }
    }
    assert_eq!((pages, cursor), (vec![500, 500, 500, 500], 2001));
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn wide_rows_come_in_smaller_pages(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    sqlx::query(
        "insert into pair_records (pair_id, id, version, seq, deleted, sealed)
         select id, gen_random_uuid(), 1, n, false, convert_to(repeat('x', $1), 'UTF8') from pairs, generate_series(1, 100) n",
    )
    .bind(PAIR_SEALED_MAX as i32)
    .execute(&w.pool)
    .await
    .unwrap();
    sqlx::query("update pairs set last_seq = 100").execute(&w.pool).await.unwrap();

    let (mut cursor, mut pages, mut seen) = (0, vec![], vec![]);
    loop {
        let page = pull(&w, MINE, cursor).await;
        pages.push(page.records.len());
        seen.extend(page.records.iter().map(|r| r.seq));
        cursor = page.cursor;
        if !page.more {
            break;
        }
    }
    assert_eq!(pages, [32, 32, 32, 4]);
    assert_eq!(seen, (1..=100).collect::<Vec<_>>());
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn one_side_cannot_lock_out_the_other(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    for _ in 0..240 {
        pull(&w, THEIRS, 0).await;
    }
    let (status, body) = try_pull(&w, THEIRS, 0).await;
    assert_eq!((status, &body["error"]), (StatusCode::TOO_MANY_REQUESTS, &json!("too_many")));
    assert!(body["retry_after"].as_u64().is_some_and(|secs| secs <= 900));
    for n in 0..300 {
        assert_eq!(code(try_pull(&w, &format!("eine-erfundene-marke-{n:0>21}0"), 0).await), pair_gone());
        assert_eq!(code(try_pull(&w, UNKNOWN, 0).await), pair_gone());
    }
    for _ in 0..20 {
        assert_eq!(join(&w, "geraten", "x").await, invite_invalid());
    }
    assert_eq!(join(&w, SECRET, THEIRS).await, error(429, "too_many"));

    pull(&w, MINE, 0).await;
    w.login().await;
    assert_eq!(leave(&w, THEIRS).await, error(204, ""));
}

// 100.000 erfundene Marken aus abgebrochenen Anfragen sperrten sonst jedes Paar
#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_dropped_call_with_an_unknown_mark_leaves_no_trace(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    let mut held = vec![];
    for _ in 0..w.pool.options().get_max_connections() {
        held.push(w.pool.acquire().await.unwrap());
    }
    for _ in 0..240 {
        assert!(timeout(Duration::ZERO, try_pull(&w, UNKNOWN, 0)).await.is_err());
    }
    drop(held);
    assert_eq!(code(try_pull(&w, UNKNOWN, 0).await), pair_gone());
    pull(&w, MINE, 0).await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn only_failed_joins_count(pool: PgPool) {
    let w = World::new(pool).await;
    paired(&w).await;
    for _ in 0..30 {
        assert_eq!(join(&w, SECRET, THEIRS).await, error(204, ""));
    }
    for _ in 0..20 {
        assert_eq!(code(w.try_login("fremd@example.org", "x", "000000").await).0 / 100, 4);
    }
    assert_eq!(join(&w, SECRET, THEIRS).await, error(204, ""));
}
