use std::time::Duration;

use sqlx::PgPool;
use sqlx::migrate::Migrator;
use sqlx::postgres::{PgConnectOptions, PgPoolOptions};

pub mod ai;
pub mod auth;
pub mod pair;
pub mod passkey;
pub mod records;

pub static MIGRATOR: Migrator = sqlx::migrate!();

pub async fn connect(url: &str) -> sqlx::Result<PgPool> {
    let limits = [("statement_timeout", "60s"), ("idle_in_transaction_session_timeout", "60s")];
    let options = url.parse::<PgConnectOptions>()?.options(limits);
    PgPoolOptions::new().max_connections(10).acquire_timeout(Duration::from_secs(5)).connect_with(options).await
}
