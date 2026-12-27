use sqlx::PgConnection;
use sqlx::types::JsonValue;
use uuid::Uuid;

pub async fn cred_ids(tx: &mut PgConnection, user: Uuid) -> sqlx::Result<Vec<Vec<u8>>> {
    sqlx::query_scalar("select cred_id from passkeys where user_id = $1 order by created_at")
        .bind(user)
        .fetch_all(tx)
        .await
}

pub async fn stored(tx: &mut PgConnection, user: Uuid, cred_id: &[u8]) -> sqlx::Result<Option<JsonValue>> {
    sqlx::query_scalar("select passkey from passkeys where user_id = $1 and cred_id = $2")
        .bind(user)
        .bind(cred_id)
        .fetch_optional(tx)
        .await
}

pub async fn add(tx: &mut PgConnection, user: Uuid, cred_id: &[u8], passkey: &JsonValue) -> sqlx::Result<bool> {
    let hit =
        sqlx::query("insert into passkeys (cred_id, user_id, passkey) values ($1, $2, $3) on conflict do nothing")
            .bind(cred_id)
            .bind(user)
            .bind(passkey)
            .execute(tx)
            .await?;
    Ok(hit.rows_affected() == 1)
}

pub async fn update(tx: &mut PgConnection, cred_id: &[u8], passkey: &JsonValue) -> sqlx::Result<()> {
    sqlx::query("update passkeys set passkey = $2 where cred_id = $1").bind(cred_id).bind(passkey).execute(tx).await?;
    Ok(())
}

pub async fn delete_all(tx: &mut PgConnection, user: Uuid) -> sqlx::Result<()> {
    sqlx::query("delete from passkeys where user_id = $1").bind(user).execute(tx).await?;
    Ok(())
}
