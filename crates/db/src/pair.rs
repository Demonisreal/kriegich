use api_types::{PAIR_PULL_BYTES, PAIR_PULL_MAX};
use chrono::{DateTime, Utc};
use sqlx::{FromRow, PgConnection, PgPool};
use uuid::Uuid;

#[derive(FromRow)]
pub struct Invite {
    pub pair_id: Uuid,
    pub expires_at: DateTime<Utc>,
}

pub struct Incoming {
    pub id: Uuid,
    pub base: i64,
    pub deleted: bool,
    pub sealed: Vec<u8>,
}

#[derive(FromRow)]
pub struct Stored {
    pub id: Uuid,
    pub version: i64,
    pub seq: i64,
    pub deleted: bool,
    pub sealed: Vec<u8>,
}

pub async fn open(tx: &mut PgConnection, owner: Uuid, now: DateTime<Utc>) -> sqlx::Result<Uuid> {
    let pair = Uuid::new_v4();
    sqlx::query("insert into pairs (id, owner, created_at) values ($1, $2, $3)")
        .bind(pair)
        .bind(owner)
        .bind(now)
        .execute(tx)
        .await?;
    Ok(pair)
}

pub async fn delete_of(tx: &mut PgConnection, owner: Uuid) -> sqlx::Result<bool> {
    let gone = sqlx::query("delete from pairs where owner = $1").bind(owner).execute(tx).await?;
    Ok(gone.rows_affected() == 1)
}

pub async fn leave(pool: &PgPool, token_hash: &[u8]) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar(
        "delete from pairs where id = (select pair_id from pair_members where token_hash = $1) returning id",
    )
    .bind(token_hash)
    .fetch_optional(pool)
    .await
}

pub async fn add_member(tx: &mut PgConnection, pair: Uuid, place: i16, token_hash: &[u8]) -> sqlx::Result<bool> {
    let hit = sqlx::query(
        "insert into pair_members (token_hash, pair_id, place) values ($1, $2, $3) on conflict do nothing",
    )
    .bind(token_hash)
    .bind(pair)
    .bind(place)
    .execute(tx)
    .await?;
    Ok(hit.rows_affected() == 1)
}

pub async fn pair_of(pool: &PgPool, token_hash: &[u8]) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar("select pair_id from pair_members where token_hash = $1")
        .bind(token_hash)
        .fetch_optional(pool)
        .await
}

pub async fn partner(tx: &mut PgConnection, pair: Uuid) -> sqlx::Result<Option<Vec<u8>>> {
    sqlx::query_scalar("select token_hash from pair_members where pair_id = $1 and place = 2")
        .bind(pair)
        .fetch_optional(tx)
        .await
}

pub async fn lock(tx: &mut PgConnection, pair: Uuid) -> sqlx::Result<Option<i64>> {
    sqlx::query_scalar("select last_seq from pairs where id = $1 for update").bind(pair).fetch_optional(tx).await
}

pub async fn invite(
    tx: &mut PgConnection,
    pair: Uuid,
    secret_hash: &[u8],
    expires_at: DateTime<Utc>,
) -> sqlx::Result<()> {
    sqlx::query(
        "insert into pair_invites (secret_hash, pair_id, expires_at) values ($1, $2, $3)
         on conflict (pair_id) do update set secret_hash = excluded.secret_hash, expires_at = excluded.expires_at",
    )
    .bind(secret_hash)
    .bind(pair)
    .bind(expires_at)
    .execute(tx)
    .await?;
    Ok(())
}

pub async fn invited(tx: &mut PgConnection, secret_hash: &[u8]) -> sqlx::Result<Option<Invite>> {
    sqlx::query_as("select pair_id, expires_at from pair_invites where secret_hash = $1")
        .bind(secret_hash)
        .fetch_optional(tx)
        .await
}

pub async fn count(tx: &mut PgConnection, pair: Uuid) -> sqlx::Result<i64> {
    sqlx::query_scalar("select count(*) from pair_records where pair_id = $1").bind(pair).fetch_one(tx).await
}

pub async fn get(tx: &mut PgConnection, pair: Uuid, id: Uuid) -> sqlx::Result<Option<Stored>> {
    sqlx::query_as("select id, version, seq, deleted, sealed from pair_records where pair_id = $1 and id = $2")
        .bind(pair)
        .bind(id)
        .fetch_optional(tx)
        .await
}

pub async fn put(tx: &mut PgConnection, pair: Uuid, seq: i64, change: &Incoming) -> sqlx::Result<()> {
    sqlx::query(
        "insert into pair_records (pair_id, id, version, seq, deleted, sealed) values ($1, $2, $3, $4, $5, $6)
         on conflict (pair_id, id) do update
         set version = excluded.version, seq = excluded.seq, deleted = excluded.deleted, sealed = excluded.sealed",
    )
    .bind(pair)
    .bind(change.id)
    .bind(change.base + 1)
    .bind(seq)
    .bind(change.deleted)
    .bind(&change.sealed)
    .execute(tx)
    .await?;
    Ok(())
}

pub async fn set_last_seq(tx: &mut PgConnection, pair: Uuid, seq: i64) -> sqlx::Result<()> {
    sqlx::query("update pairs set last_seq = $2 where id = $1").bind(pair).bind(seq).execute(tx).await?;
    Ok(())
}

pub async fn state(pool: &PgPool, pair: Uuid) -> sqlx::Result<Option<(i64, bool)>> {
    sqlx::query_as(
        "select last_seq, exists (select from pair_members where pair_id = pairs.id and place = 2)
         from pairs where id = $1",
    )
    .bind(pair)
    .fetch_optional(pool)
    .await
}

pub async fn after(pool: &PgPool, pair: Uuid, cursor: i64) -> sqlx::Result<Vec<Stored>> {
    sqlx::query_as(
        "select id, version, seq, deleted, sealed from (
           select *, sum(octet_length(sealed)) over (order by seq) - octet_length(sealed) as before
           from (select * from pair_records where pair_id = $1 and seq > $2 order by seq limit $3) page
         ) sized where before < $4 order by seq",
    )
    .bind(pair)
    .bind(cursor)
    .bind(PAIR_PULL_MAX)
    .bind(PAIR_PULL_BYTES)
    .fetch_all(pool)
    .await
}
