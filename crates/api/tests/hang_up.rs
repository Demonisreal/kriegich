#![cfg(feature = "pg")]

mod common;

use std::collections::BTreeSet;
use std::future::poll_fn;
use std::pin::pin;
use std::task::Poll;
use std::time::Duration;

use api_types::Tokens;
use axum::http::StatusCode;
use common::*;
use serde_json::{Value, json};
use sqlx::PgPool;
use sqlx::pool::PoolConnection;
use sqlx::postgres::{PgPoolOptions, Postgres};
use tokio::runtime::Handle;
use tokio::time::{sleep, timeout};

const UNKNOWN: &str = "ein-erfundenes-token-in-richtiger-form----0";
const ROUTES: [(&str, &str, StatusCode); 5] = [
    ("POST", "/v1/sync/pull", StatusCode::UNAUTHORIZED),
    ("POST", "/v1/pair/pull", StatusCode::GONE),
    ("POST", "/v1/pair/leave", StatusCode::GONE),
    ("POST", "/v1/refresh", StatusCode::UNAUTHORIZED),
    ("GET", "/health", StatusCode::OK),
];

async fn call(w: &World, method: &str, path: &str, token: &str) -> (StatusCode, Value) {
    w.call(method, path, token, json!({"refresh_token": token})).await
}

async fn all_connections(pool: &PgPool) -> Vec<PoolConnection<Postgres>> {
    let mut held = vec![];
    for _ in 0..pool.options().get_max_connections() {
        held.push(pool.acquire().await.unwrap());
    }
    held
}

async fn backends(pool: &PgPool) -> BTreeSet<i32> {
    let mut pids = BTreeSet::new();
    for conn in &mut all_connections(pool).await {
        pids.insert(sqlx::query_scalar("select pg_backend_pid()").fetch_one(&mut **conn).await.unwrap());
    }
    pids
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn hanging_up_costs_no_connection(pool: PgPool) {
    let w = World::new(pool).await;
    let before = backends(&w.pool).await;
    for (method, path, _) in ROUTES {
        for wait in [0, 0, 0, 1, 1, 2] {
            sleep(Duration::from_millis(5)).await;
            let _ = timeout(Duration::from_millis(wait), call(&w, method, path, UNKNOWN)).await;
        }
        assert_eq!(backends(&w.pool).await, before, "{path}");
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn hanging_up_leaves_no_pile_of_tasks(pool: PgPool) {
    let w = World::new(pool).await;
    let held = all_connections(&w.pool).await;
    let before = Handle::current().metrics().num_alive_tasks();
    for (method, path, _) in ROUTES {
        for _ in 0..200 {
            assert!(timeout(Duration::ZERO, call(&w, method, path, UNKNOWN)).await.is_err(), "{path}");
        }
    }
    assert!(Handle::current().metrics().num_alive_tasks() <= before + 5);
    drop(held);
    for (method, path, status) in ROUTES {
        assert_eq!(call(&w, method, path, UNKNOWN).await.0, status, "{path}");
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_token_of_the_wrong_form_never_reaches_the_database(pool: PgPool) {
    let w = World::new(pool).await;
    let _held = all_connections(&w.pool).await;
    let long = "A".repeat(4000);
    for token in ["", "erfunden", &UNKNOWN[1..], &UNKNOWN.replace("--", "=="), &UNKNOWN.replace("--", "++"), &long] {
        for (method, path, status) in &ROUTES[..4] {
            let answer = timeout(Duration::from_millis(500), call(&w, method, path, token)).await;
            assert_eq!(answer.expect("wartet auf die Datenbank").0, *status, "{path} {token}");
        }
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn an_abandoned_refresh_does_not_undo_the_next_one(pool: PgPool) {
    let mut w = World::new(pool).await;
    let first = w.login().await.tokens.refresh_token;
    let held = all_connections(&w.pool).await;
    assert!(timeout(Duration::from_millis(50), w.refresh(&first)).await.is_err());

    // Der zweite Versuch überholt, weil er nicht auf die belegten Verbindungen warten muss
    let slow = w.pool.clone();
    w.pool = PgPoolOptions::new().max_connections(2).connect_with((*slow.connect_options()).clone()).await.unwrap();
    w.restart();
    let phone: Tokens = ok(w.refresh(&first).await);
    drop(held);
    backends(&slow).await;

    assert!(w.is_valid(&phone.access_token).await);
    let _: Tokens = ok(w.refresh(&phone.refresh_token).await);
    w.pool.close().await;
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn an_abandoned_refresh_is_rolled_back(pool: PgPool) {
    let w = World::new(pool).await;
    let first = w.login().await.tokens.refresh_token;
    let before = backends(&w.pool).await;
    let mut held = w.pool.begin().await.unwrap();
    sqlx::query("select from sessions for update").execute(&mut *held).await.unwrap();
    assert!(timeout(Duration::from_millis(100), w.refresh(&first)).await.is_err());
    held.commit().await.unwrap();
    assert_eq!(backends(&w.pool).await, before);
    assert_eq!(w.count("refresh_tokens").await, 1);
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_refresh_may_be_cut_off_at_every_step(pool: PgPool) {
    let w = World::new(pool).await;
    let first = w.login().await.tokens.refresh_token;
    let before = backends(&w.pool).await;
    let mut steps = 0;
    let mut answered = false;
    while !answered {
        steps += 1;
        {
            let mut call = pin!(w.refresh(&first));
            for _ in 0..steps {
                answered = poll_fn(|cx| Poll::Ready(call.as_mut().poll(cx).is_ready())).await;
                if answered {
                    break;
                }
                sleep(Duration::from_millis(5)).await;
            }
        }
        assert_eq!(backends(&w.pool).await, before, "nach {steps} Schritten");
        let open = "select count(*) from pg_stat_activity
                    where datname = current_database() and state like 'idle in transaction%'";
        assert_eq!(sqlx::query_scalar::<_, i64>(open).fetch_one(&w.pool).await.unwrap(), 0, "nach {steps} Schritten");
    }
    let again: Tokens = ok(w.refresh(&first).await);
    assert!(w.is_valid(&again.access_token).await);
}
