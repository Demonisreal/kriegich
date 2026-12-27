use api_types::PULL_BYTES;
use chrono::{DateTime, Utc};
use sqlx::{FromRow, PgConnection, PgPool};
use uuid::Uuid;

#[derive(FromRow)]
pub struct Account {
    pub epoch: Uuid,
    pub epoch_seq: i64,
    pub key_check: Option<String>,
    pub last_seq: i64,
    pub writer: Option<Uuid>,
}

pub struct Incoming {
    pub id: Uuid,
    pub tbl: String,
    pub base: i64,
    pub keyed: bool,
    pub deleted: bool,
    pub sealed: Vec<u8>,
}

#[derive(FromRow)]
pub struct Stored {
    pub id: Uuid,
    pub tbl: String,
    pub version: i64,
    pub seq: i64,
    pub deleted: bool,
    pub sealed: Vec<u8>,
}

pub async fn account(pool: &PgPool, user: Uuid) -> sqlx::Result<Account> {
    sqlx::query_as("select epoch, epoch_seq, key_check, last_seq, writer from users where id = $1")
        .bind(user)
        .fetch_one(pool)
        .await
}

// Sperre bis zum Commit, sonst wird eine höhere seq vor einer kleineren sichtbar
pub async fn lock_account(tx: &mut PgConnection, user: Uuid) -> sqlx::Result<Account> {
    sqlx::query_as("select epoch, epoch_seq, key_check, last_seq, writer from users where id = $1 for update")
        .bind(user)
        .fetch_one(tx)
        .await
}

pub async fn stored(tx: &mut PgConnection, user: Uuid) -> sqlx::Result<(i64, i64)> {
    sqlx::query_as("select count(*), coalesce(sum(octet_length(sealed)), 0) from records where user_id = $1")
        .bind(user)
        .fetch_one(tx)
        .await
}

pub async fn needs_no_room(tx: &mut PgConnection, user: Uuid, change: &Incoming) -> sqlx::Result<bool> {
    sqlx::query_scalar(
        "select exists (select from records where user_id = $1 and id = $2 and octet_length(sealed) >= $3)",
    )
    .bind(user)
    .bind(change.id)
    .bind(change.sealed.len() as i32)
    .fetch_one(tx)
    .await
}

// Fassung und die Größe dessen, was ersetzt wurde
pub async fn put(
    tx: &mut PgConnection,
    user: Uuid,
    seq: i64,
    change: &Incoming,
) -> sqlx::Result<Option<(i64, Option<i32>)>> {
    sqlx::query_as(
        "insert into records (user_id, id, tbl, version, seq, deleted, sealed) values ($1, $2, $3, 1, $4, $5, $6)
         on conflict (user_id, id) do update
         set tbl = excluded.tbl, deleted = excluded.deleted, sealed = excluded.sealed,
             version = records.version + 1, seq = excluded.seq
         where not (records.deleted and not excluded.deleted and not $7 and $8 < records.version)
         returning version, octet_length(old.sealed)",
    )
    .bind(user)
    .bind(change.id)
    .bind(&change.tbl)
    .bind(seq)
    .bind(change.deleted)
    .bind(&change.sealed)
    .bind(change.keyed)
    .bind(change.base)
    .fetch_optional(tx)
    .await
}

pub async fn set_last_seq(tx: &mut PgConnection, user: Uuid, seq: i64) -> sqlx::Result<()> {
    sqlx::query("update users set last_seq = $2 where id = $1").bind(user).bind(seq).execute(tx).await?;
    Ok(())
}

pub async fn get(tx: &mut PgConnection, user: Uuid, id: Uuid) -> sqlx::Result<Stored> {
    sqlx::query_as("select * from records where user_id = $1 and id = $2").bind(user).bind(id).fetch_one(tx).await
}

pub async fn after(pool: &PgPool, user: Uuid, cursor: i64, limit: i64) -> sqlx::Result<Vec<Stored>> {
    sqlx::query_as(
        "select * from (
           select *, sum(octet_length(sealed)) over (order by seq) - octet_length(sealed) as before
           from (select * from records where user_id = $1 and seq > $2 order by seq limit $3) page
         ) sized where before < $4 order by seq",
    )
    .bind(user)
    .bind(cursor)
    .bind(limit)
    .bind(PULL_BYTES)
    .fetch_all(pool)
    .await
}

pub async fn any_after(tx: &mut PgConnection, user: Uuid, cursor: i64) -> sqlx::Result<bool> {
    sqlx::query_scalar("select exists (select from records where user_id = $1 and seq > $2)")
        .bind(user)
        .bind(cursor)
        .fetch_one(tx)
        .await
}

pub async fn claim(tx: &mut PgConnection, user: Uuid, family: Uuid) -> sqlx::Result<Uuid> {
    sqlx::query("update users set writer = $2 where id = $1").bind(user).bind(family).execute(&mut *tx).await?;
    new_epoch(tx, user).await
}

pub async fn new_epoch(tx: &mut PgConnection, user: Uuid) -> sqlx::Result<Uuid> {
    let epoch = Uuid::new_v4();
    sqlx::query("update users set epoch = $2, epoch_seq = last_seq where id = $1")
        .bind(user)
        .bind(epoch)
        .execute(tx)
        .await?;
    Ok(epoch)
}

pub async fn retire(tx: &mut PgConnection, user: Uuid, now: DateTime<Utc>) -> sqlx::Result<u64> {
    let moved = sqlx::query(
        "insert into records_retired (user_id, id, tbl, version, seq, deleted, sealed, key_check, retired_at)
         select r.user_id, r.id, r.tbl, r.version, r.seq, r.deleted, r.sealed, u.key_check, $2
         from records r join users u on u.id = r.user_id where r.user_id = $1",
    )
    .bind(user)
    .bind(now)
    .execute(&mut *tx)
    .await?;
    sqlx::query("delete from records where user_id = $1").bind(user).execute(&mut *tx).await?;
    sqlx::query("update users set key_check = null, epoch = $2 where id = $1")
        .bind(user)
        .bind(Uuid::new_v4())
        .execute(tx)
        .await?;
    Ok(moved.rows_affected())
}

pub async fn purge_retired(pool: &PgPool, user: Uuid) -> sqlx::Result<u64> {
    let gone = sqlx::query("delete from records_retired where user_id = $1").bind(user).execute(pool).await?;
    Ok(gone.rows_affected())
}
