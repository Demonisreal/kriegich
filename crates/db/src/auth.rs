use api_types::{ACCESS_SECS, REFRESH_DAYS, UNCLAIMED_DAYS};
use chrono::{DateTime, TimeDelta, Utc};
use sqlx::{Connection, FromRow, PgConnection, PgPool};
use uuid::Uuid;

const LATE_SECS: i64 = 2 * 60;

#[derive(Clone, FromRow)]
pub struct User {
    pub id: Uuid,
    pub email: String,
    pub pw_hash: String,
    pub totp_secret: Vec<u8>,
    pub key_check: Option<String>,
    pub epoch: Uuid,
    pub code_misses: i32,
}

#[derive(Clone, FromRow)]
pub struct Session {
    pub family: Uuid,
    pub user_id: Uuid,
    pub code_at: Option<DateTime<Utc>>,
}

pub struct TokenHashes {
    pub access: [u8; 32],
    pub refresh: [u8; 32],
}

#[derive(Debug, Clone, FromRow)]
pub struct RefreshRow {
    pub issued_at: DateTime<Utc>,
    pub used_at: Option<DateTime<Utc>>,
    pub access_used: bool,
    pub expires_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decision {
    Rotate,
    Again,
    Revoke,
    Late(i64),
    Invalid,
    Revoked,
}

pub fn decide(token: &RefreshRow, child: Option<&RefreshRow>, revoked: bool, now: DateTime<Utc>) -> Decision {
    if token.expires_at <= now {
        return Decision::Invalid;
    }
    if revoked {
        return Decision::Revoked;
    }
    if token.used_at.is_none() {
        return Decision::Rotate;
    }
    let Some(child) = child else { return Decision::Revoke };
    if child.used_at.is_none() && !child.access_used {
        return Decision::Again;
    }
    match LATE_SECS - (now - child.issued_at).num_seconds() {
        left @ 1.. => Decision::Late(left.min(LATE_SECS)),
        _ => Decision::Revoke,
    }
}

pub async fn has_account(pool: &PgPool) -> sqlx::Result<bool> {
    sqlx::query_scalar("select exists (select from users)").fetch_one(pool).await
}

pub async fn user_by_email(pool: &PgPool, email: &str) -> sqlx::Result<Option<User>> {
    sqlx::query_as("select * from users where email = $1").bind(email).fetch_optional(pool).await
}

pub async fn lock_user(tx: &mut PgConnection, email: &str) -> sqlx::Result<Option<User>> {
    sqlx::query_as("select * from users where email = $1 for update").bind(email).fetch_optional(tx).await
}

pub async fn lock_user_by_id(tx: &mut PgConnection, id: Uuid) -> sqlx::Result<Option<User>> {
    sqlx::query_as("select * from users where id = $1 for update").bind(id).fetch_optional(tx).await
}

pub async fn create_user(tx: &mut PgConnection, user: &User, totp_step: i64) -> sqlx::Result<()> {
    sqlx::query(
        "insert into users (id, email, pw_hash, totp_secret, totp_last_step, epoch) values ($1, $2, $3, $4, $5, $6)",
    )
    .bind(user.id)
    .bind(&user.email)
    .bind(&user.pw_hash)
    .bind(&user.totp_secret)
    .bind(totp_step)
    .bind(user.epoch)
    .execute(tx)
    .await?;
    Ok(())
}

pub async fn set_password(tx: &mut PgConnection, user: Uuid, pw_hash: &str) -> sqlx::Result<()> {
    sqlx::query("update users set pw_hash = $2, code_misses = 0 where id = $1")
        .bind(user)
        .bind(pw_hash)
        .execute(tx)
        .await?;
    Ok(())
}

pub async fn set_totp(tx: &mut PgConnection, user: Uuid, secret: &[u8], step: i64) -> sqlx::Result<()> {
    sqlx::query("update users set totp_secret = $2, totp_last_step = $3, code_misses = 0 where id = $1")
        .bind(user)
        .bind(secret)
        .bind(step)
        .execute(tx)
        .await?;
    Ok(())
}

pub async fn replace_recovery_codes(tx: &mut PgConnection, user: Uuid, hashes: &[Vec<u8>]) -> sqlx::Result<()> {
    sqlx::query("delete from recovery_codes where user_id = $1").bind(user).execute(&mut *tx).await?;
    sqlx::query("insert into recovery_codes (user_id, hash) select $1, unnest($2::bytea[])")
        .bind(user)
        .bind(hashes)
        .execute(tx)
        .await?;
    Ok(())
}

pub async fn add_code_misses(tx: &mut PgConnection, user: Uuid, more: i32) -> sqlx::Result<()> {
    // Auf die Platte zu warten dauert nur bei vorhandenem Konto, das wäre von außen messbar
    sqlx::query("set local synchronous_commit = off").execute(&mut *tx).await?;
    sqlx::query("update users set code_misses = code_misses + $2 where id = $1")
        .bind(user)
        .bind(more)
        .execute(tx)
        .await?;
    Ok(())
}

pub async fn clear_code_misses(tx: &mut PgConnection, user: Uuid) -> sqlx::Result<()> {
    sqlx::query("update users set code_misses = 0 where id = $1").bind(user).execute(tx).await?;
    Ok(())
}

pub async fn use_totp_step(tx: &mut PgConnection, user: Uuid, step: i64) -> sqlx::Result<bool> {
    let hit = sqlx::query("update users set totp_last_step = $2 where id = $1 and totp_last_step < $2")
        .bind(user)
        .bind(step)
        .execute(tx)
        .await?;
    Ok(hit.rows_affected() == 1)
}

pub async fn use_recovery_code(
    tx: &mut PgConnection,
    user: Uuid,
    hash: &[u8],
    now: DateTime<Utc>,
) -> sqlx::Result<bool> {
    let hit =
        sqlx::query("update recovery_codes set used_at = $3 where user_id = $1 and hash = $2 and used_at is null")
            .bind(user)
            .bind(hash)
            .bind(now)
            .execute(tx)
            .await?;
    Ok(hit.rows_affected() == 1)
}

pub async fn set_key_check(tx: &mut PgConnection, user: Uuid, key_check: &str) -> sqlx::Result<bool> {
    let hit = sqlx::query("update users set key_check = $2 where id = $1 and key_check is null")
        .bind(user)
        .bind(key_check)
        .execute(tx)
        .await?;
    Ok(hit.rows_affected() == 1)
}

pub async fn open_session(
    tx: &mut PgConnection,
    user: Uuid,
    hashes: &TokenHashes,
    code_at: Option<DateTime<Utc>>,
    now: DateTime<Utc>,
) -> sqlx::Result<()> {
    let family = Uuid::new_v4();
    sqlx::query("insert into sessions (family, user_id, created_at, ends_at, code_at) values ($1, $2, $3, $4, $5)")
        .bind(family)
        .bind(user)
        .bind(now)
        .bind(now + TimeDelta::days(UNCLAIMED_DAYS))
        .bind(code_at)
        .execute(&mut *tx)
        .await?;
    issue(tx, family, None, hashes, now).await
}

pub async fn session(pool: &PgPool, access_hash: &[u8], now: DateTime<Utc>) -> sqlx::Result<Option<Session>> {
    sqlx::query_as(
        "with hit as (
           select s.family, s.user_id, s.code_at, a.refresh_hash from access_tokens a join sessions s using (family)
           where a.hash = $1 and a.expires_at > $2 and s.revoked_at is null and (s.ends_at is null or s.ends_at > $2)
         ), mark as (
           update refresh_tokens set access_used = true
           where hash = (select refresh_hash from hit) and not access_used
         )
         select family, user_id, code_at from hit",
    )
    .bind(access_hash)
    .bind(now)
    .fetch_optional(pool)
    .await
}

pub async fn is_open(tx: &mut PgConnection, family: Uuid) -> sqlx::Result<bool> {
    sqlx::query_scalar("select revoked_at is null from sessions where family = $1").bind(family).fetch_one(tx).await
}

pub async fn revoke(pool: &PgPool, family: Uuid, now: DateTime<Utc>) -> sqlx::Result<()> {
    sqlx::query("update sessions set revoked_at = $2 where family = $1 and revoked_at is null")
        .bind(family)
        .bind(now)
        .execute(pool)
        .await?;
    Ok(())
}

pub async fn revoke_all(tx: &mut PgConnection, user: Uuid, now: DateTime<Utc>) -> sqlx::Result<()> {
    sqlx::query("update sessions set revoked_at = $2 where user_id = $1 and revoked_at is null")
        .bind(user)
        .bind(now)
        .execute(tx)
        .await?;
    Ok(())
}

pub async fn claim_sessions(
    tx: &mut PgConnection,
    user: Uuid,
    family: Uuid,
    writer: Option<Uuid>,
    now: DateTime<Utc>,
) -> sqlx::Result<()> {
    sqlx::query(
        "update sessions set revoked_at = $4
         where user_id = $1 and revoked_at is null and family <> $2 and family is distinct from $3",
    )
    .bind(user)
    .bind(family)
    .bind(writer)
    .bind(now)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "update sessions set ends_at = case when family = $1 then null else least(ends_at, $3) end
         where family = $1 or family = $2",
    )
    .bind(family)
    .bind(writer)
    .bind(now + TimeDelta::days(UNCLAIMED_DAYS))
    .execute(tx)
    .await?;
    Ok(())
}

pub async fn refresh(
    conn: &mut PgConnection,
    hash: &[u8],
    next: &TokenHashes,
    now: DateTime<Utc>,
) -> sqlx::Result<(Decision, Option<Uuid>)> {
    let mut tx = conn.begin().await?;
    let family: Option<Uuid> = sqlx::query_scalar("select family from refresh_tokens where hash = $1")
        .bind(hash)
        .fetch_optional(&mut *tx)
        .await?;
    let Some(family) = family else { return Ok((Decision::Invalid, None)) };
    let (user, revoked): (Uuid, bool) = sqlx::query_as(
        "select user_id, revoked_at is not null or coalesce(ends_at <= $2, false)
         from sessions where family = $1 for update",
    )
    .bind(family)
    .bind(now)
    .fetch_one(&mut *tx)
    .await?;

    // Erst unter der Sperre lesen, ein zweiter Refresh kann den Token schon verbraucht haben
    let token: Option<RefreshRow> =
        sqlx::query_as("select issued_at, used_at, access_used, expires_at from refresh_tokens where hash = $1")
            .bind(hash)
            .fetch_optional(&mut *tx)
            .await?;
    let Some(token) = token else { return Ok((Decision::Invalid, Some(user))) };
    let child: Option<RefreshRow> = sqlx::query_as(
        "select issued_at, used_at, access_used, expires_at from refresh_tokens
         where family = $1 and parent = $2 for update",
    )
    .bind(family)
    .bind(hash)
    .fetch_optional(&mut *tx)
    .await?;

    let decision = decide(&token, child.as_ref(), revoked, now);
    match decision {
        Decision::Rotate => {
            sqlx::query("update refresh_tokens set used_at = $2 where hash = $1")
                .bind(hash)
                .bind(now)
                .execute(&mut *tx)
                .await?;
            issue(&mut tx, family, Some(hash), next, now).await?;
        }
        Decision::Again => {
            sqlx::query(
                "with replaced as (
                   update refresh_tokens set used_at = 'epoch', parent = null
                   where family = $1 and parent = $2 returning hash
                 )
                 delete from access_tokens where refresh_hash in (select hash from replaced)",
            )
            .bind(family)
            .bind(hash)
            .execute(&mut *tx)
            .await?;
            issue(&mut tx, family, Some(hash), next, now).await?;
        }
        Decision::Revoke => {
            sqlx::query("update sessions set revoked_at = $2 where family = $1")
                .bind(family)
                .bind(now)
                .execute(&mut *tx)
                .await?;
        }
        Decision::Late(_) | Decision::Invalid | Decision::Revoked => {}
    }
    tx.commit().await?;
    Ok((decision, Some(user)))
}

pub async fn drop_expired_tokens(pool: &PgPool, now: DateTime<Utc>) -> sqlx::Result<()> {
    sqlx::query("delete from access_tokens where expires_at <= $1").bind(now).execute(pool).await?;
    sqlx::query("delete from refresh_tokens where expires_at <= $1").bind(now).execute(pool).await?;
    Ok(())
}

async fn issue(
    tx: &mut PgConnection,
    family: Uuid,
    parent: Option<&[u8]>,
    hashes: &TokenHashes,
    now: DateTime<Utc>,
) -> sqlx::Result<()> {
    sqlx::query("insert into refresh_tokens (hash, family, parent, issued_at, expires_at) values ($1, $2, $3, $4, $5)")
        .bind(&hashes.refresh[..])
        .bind(family)
        .bind(parent)
        .bind(now)
        .bind(now + TimeDelta::days(REFRESH_DAYS))
        .execute(&mut *tx)
        .await?;
    sqlx::query("insert into access_tokens (hash, family, refresh_hash, expires_at) values ($1, $2, $3, $4)")
        .bind(&hashes.access[..])
        .bind(family)
        .bind(&hashes.refresh[..])
        .bind(now + TimeDelta::seconds(ACCESS_SECS))
        .execute(tx)
        .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn now() -> DateTime<Utc> {
        "2026-12-09T12:00:00Z".parse().unwrap()
    }

    fn row(used_secs_ago: Option<i64>) -> RefreshRow {
        RefreshRow {
            issued_at: now() - TimeDelta::days(1),
            used_at: used_secs_ago.map(|s| now() - TimeDelta::seconds(s)),
            access_used: false,
            expires_at: now() + TimeDelta::days(1),
        }
    }

    fn decided(token: &RefreshRow, child: Option<&RefreshRow>, revoked: bool) -> Decision {
        decide(token, child, revoked, now())
    }

    #[test]
    fn current_token_rotates() {
        assert_eq!(decided(&row(None), None, false), Decision::Rotate);
    }

    #[test]
    fn lost_answer_gets_a_second_chance_until_the_successor_was_used() {
        let child = row(None);
        for secs in [0, 600, 2 * 24 * 60 * 60] {
            assert_eq!(decided(&row(Some(secs)), Some(&child), false), Decision::Again);
        }
        let called = RefreshRow { access_used: true, ..child };
        assert_eq!(decided(&row(Some(0)), Some(&called), false), Decision::Revoke);
    }

    #[test]
    fn a_double_within_two_minutes_is_only_late() {
        let used = row(Some(5));
        let called = RefreshRow { access_used: true, ..row(None) };
        for child in [used, called] {
            for (millis, wanted) in [
                (-600_000, Decision::Late(120)),
                (0, Decision::Late(120)),
                (30_000, Decision::Late(90)),
                (119_000, Decision::Late(1)),
                (119_999, Decision::Late(1)),
                (120_000, Decision::Revoke),
                (121_000, Decision::Revoke),
            ] {
                let child = RefreshRow { issued_at: now() - TimeDelta::milliseconds(millis), ..child.clone() };
                assert_eq!(decided(&row(Some(0)), Some(&child), false), wanted, "{millis}");
                assert_eq!(decided(&row(Some(0)), Some(&child), true), Decision::Revoked, "{millis}");
            }
        }
    }

    #[test]
    fn a_replaced_successor_is_never_late() {
        let replaced = RefreshRow { issued_at: now(), used_at: Some(DateTime::UNIX_EPOCH), ..row(None) };
        assert_eq!(decided(&replaced, None, false), Decision::Revoke);
    }

    #[test]
    fn used_successor_means_reuse() {
        assert_eq!(decided(&row(Some(10)), Some(&row(Some(5))), false), Decision::Revoke);
        assert_eq!(decided(&row(Some(10)), None, false), Decision::Revoke);
    }

    #[test]
    fn revoked_family_stays_revoked() {
        assert_eq!(decided(&row(None), None, true), Decision::Revoked);
        assert_eq!(decided(&row(Some(10)), Some(&row(None)), true), Decision::Revoked);
    }

    #[test]
    fn expired_is_invalid_even_when_revoked() {
        let old = RefreshRow { expires_at: now(), ..row(None) };
        let used = RefreshRow { used_at: Some(now()), ..old.clone() };
        assert_eq!(decided(&old, None, false), Decision::Invalid);
        assert_eq!(decided(&old, None, true), Decision::Invalid);
        assert_eq!(decided(&used, Some(&row(None)), false), Decision::Invalid);
    }
}
