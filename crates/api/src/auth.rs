use std::net::{IpAddr, SocketAddr};
use std::sync::Arc;

use api_types::*;
use argon2::Argon2;
use argon2::password_hash::phc::PasswordHash;
use argon2::password_hash::{PasswordHasher, PasswordVerifier};
use axum::extract::{ConnectInfo, FromRequestParts, State};
use axum::http::header::AUTHORIZATION;
use axum::http::request::Parts;
use axum::http::{HeaderMap, StatusCode};
use axum::{Extension, Json};
use base64::prelude::*;
use chrono::{DateTime, Utc};
use db::auth::{Decision, Session, TokenHashes, User};
use sha2::{Digest, Sha256};
use sqlx::{Connection, PgTransaction};
use tokio::task::spawn_blocking;
use uuid::Uuid;

use crate::error::{ApiError, Body};
use crate::{Server, Who, random, short, totp};

const EMAIL_MAX: usize = 254;
const CODE_MISSES_MAX: i32 = 20;
const CROCKFORD: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

pub struct Auth(pub Session);

impl FromRequestParts<Arc<Server>> for Auth {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, server: &Arc<Server>) -> Result<Self, ApiError> {
        let hash = bearer(parts).ok_or(ErrorCode::Unauthorized)?;
        let now = server.now();
        let session = server.look_up(|pool| async move { db::auth::session(&pool, &hash, now).await }).await?;
        let session = session.ok_or(ErrorCode::Unauthorized)?;
        if let Some(who) = parts.extensions.get::<Who>() {
            who.is(session.user_id);
        }
        Ok(Self(session))
    }
}

pub fn bearer(parts: &Parts) -> Option<[u8; 32]> {
    token_hash(parts.headers.get(AUTHORIZATION)?.to_str().ok()?.strip_prefix("Bearer ")?)
}

fn token_hash(token: &str) -> Option<[u8; 32]> {
    let fits = BASE64_URL_SAFE_NO_PAD.decode(token).is_ok_and(|bytes| bytes.len() == 32);
    fits.then(|| sha256(token))
}

pub async fn login(
    State(server): State<Arc<Server>>,
    ConnectInfo(from): ConnectInfo<SocketAddr>,
    Extension(who): Extension<Who>,
    headers: HeaderMap,
    Body(req): Body<LoginReq>,
) -> Result<Json<SessionResp>, ApiError> {
    let email = normalize(&req.email);
    if req.password.len() > PASSWORD_MAX || email.len() > EMAIL_MAX || email.contains('\0') {
        return Err(ErrorCode::BadLogin.into());
    }
    let now = server.now();
    let ip = client_ip(&server, &headers, from);
    // Vor argon2 buchen, sonst laufen parallele Versuche am Limit vorbei
    let booking = server.limiter.book(&email, ip, req.code.is_some(), now).map_err(|secs| {
        tracing::warn!(%ip, "Anmeldung gesperrt, zu viele Versuche");
        ApiError::too_many(secs)
    })?;
    let outcome = open_session(&server, &email, &req, now).await;
    match &outcome {
        Err(e) if e.0.error == ErrorCode::BadLogin => tracing::warn!(%ip, "Anmeldung fehlgeschlagen"),
        _ => server.limiter.refund(booking),
    }
    let session = outcome?;
    who.is(session.user_id.parse().map_err(ApiError::internal)?);
    Ok(Json(session))
}

pub fn client_ip(server: &Server, headers: &HeaderMap, from: SocketAddr) -> IpAddr {
    let Some(name) = &server.ip_header else { return from.ip() };
    let sent = headers.get(name).and_then(|ip| ip.to_str().ok()?.parse().ok());
    sent.unwrap_or_else(|| {
        tracing::error!("{name} fehlt oder ist keine IP, es zählt die Verbindung");
        from.ip()
    })
}

async fn open_session(
    server: &Server,
    email: &str,
    req: &LoginReq,
    now: DateTime<Utc>,
) -> Result<SessionResp, ApiError> {
    let known = db::auth::user_by_email(&server.pool, email).await?;
    let hash = known.map_or_else(|| server.dummy_hash.clone(), |user| user.pw_hash);
    let fits = verify_password(server, req.password.clone(), hash.clone()).await?;

    let mut tx = server.pool.begin().await?;
    let user = db::auth::lock_user(&mut tx, email).await?;
    // Während argon2 lief, kann das Passwort zurückgesetzt worden sein
    let fits = fits && user.as_ref().is_some_and(|user| user.pw_hash == hash);
    // Ab hier läuft immer dasselbe, sonst verrät die Dauer, ob Konto und Passwort stimmen
    let id = user.as_ref().map_or(Uuid::nil(), |user| user.id);
    let step = match (&user, &req.code) {
        (Some(user), Some(code)) if user.code_misses < CODE_MISSES_MAX => {
            match totp::open(&server.secret_key, id, email, &user.totp_secret) {
                Ok(totp) => totp::step(&totp, code, now),
                Err(e) if fits => return Err(ApiError::internal(e)),
                Err(_) => None,
            }
        }
        _ => None,
    };
    let mut attempt = tx.begin().await?;
    let code_ok = match (&req.code, &req.recovery_code) {
        (None, Some(code)) => db::auth::use_recovery_code(&mut attempt, id, &recovery_hash(code), now).await?,
        _ => db::auth::use_totp_step(&mut attempt, id, step.unwrap_or(0)).await?,
    };
    let Some(user) = user.filter(|_| fits && code_ok) else {
        attempt.rollback().await?;
        db::auth::add_code_misses(&mut tx, id, i32::from(fits && req.code.is_some())).await?;
        tx.commit().await?;
        if fits {
            tracing::warn!(konto = short(id), "Passwort bekannt, Code falsch");
        }
        return Err(ErrorCode::BadLogin.into());
    };
    attempt.commit().await?;
    db::auth::clear_code_misses(&mut tx, id).await?;
    start_session(tx, user, Some(now), now).await
}

pub async fn start_session(
    mut tx: PgTransaction<'_>,
    user: User,
    code_at: Option<DateTime<Utc>>,
    now: DateTime<Utc>,
) -> Result<SessionResp, ApiError> {
    let (tokens, hashes) = new_tokens()?;
    db::auth::open_session(&mut tx, user.id, &hashes, code_at, now).await?;
    tx.commit().await?;
    Ok(SessionResp { user_id: user.id.to_string(), key_check: user.key_check, epoch: user.epoch.to_string(), tokens })
}

pub async fn refresh(
    State(server): State<Arc<Server>>,
    Extension(who): Extension<Who>,
    Body(req): Body<RefreshReq>,
) -> Result<Json<Tokens>, ApiError> {
    let hash = token_hash(&req.refresh_token).ok_or(ErrorCode::RefreshInvalid)?;
    let (tokens, hashes) = new_tokens()?;
    let mut conn = server.look_up(|pool| async move { pool.acquire().await }).await?;
    let (decision, user) = db::auth::refresh(&mut conn, &hash, &hashes, server.now()).await?;
    if let Some(user) = user {
        who.is(user);
    }
    match decision {
        Decision::Rotate | Decision::Again => Ok(Json(tokens)),
        Decision::Late(left) => Err(ApiError::too_many(left as u64)),
        Decision::Invalid => Err(ErrorCode::RefreshInvalid.into()),
        Decision::Revoked => Err(ErrorCode::SessionRevoked.into()),
        Decision::Revoke => {
            tracing::warn!(konto = user.map(short), "Refresh-Token mehrfach benutzt, Sitzung widerrufen");
            Err(ErrorCode::SessionRevoked.into())
        }
    }
}

pub async fn logout(State(server): State<Arc<Server>>, Auth(session): Auth) -> Result<StatusCode, ApiError> {
    db::auth::revoke(&server.pool, session.family, server.now()).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn key_check(
    State(server): State<Arc<Server>>,
    Auth(session): Auth,
    Body(req): Body<KeyCheckReq>,
) -> Result<StatusCode, ApiError> {
    if !BASE64_STANDARD.decode(&req.key_check).is_ok_and(|hmac| hmac.len() == 32) {
        return Err(ErrorCode::BadRequest.into());
    }
    let mut tx = server.pool.begin().await?;
    db::records::lock_account(&mut tx, session.user_id).await?;
    if !db::auth::is_open(&mut tx, session.family).await? {
        return Err(ErrorCode::Unauthorized.into());
    }
    if !db::auth::set_key_check(&mut tx, session.user_id, &req.key_check).await? {
        return Err(ErrorCode::KeySet.into());
    }
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

pub fn normalize(email: &str) -> String {
    email.trim().to_lowercase()
}

pub fn hash_password(password: &[u8]) -> anyhow::Result<String> {
    Ok(Argon2::default().hash_password(password)?.to_string())
}

async fn verify_password(server: &Server, password: String, hash: String) -> Result<bool, ApiError> {
    let permit = server.argon.clone().acquire_owned().await.map_err(ApiError::internal)?;
    let fits = spawn_blocking(move || {
        // Der Platz bleibt belegt, auch wenn der Client auflegt
        let _permit = permit;
        let hash = PasswordHash::new(&hash)?;
        Ok::<_, argon2::password_hash::phc::Error>(
            Argon2::default().verify_password(password.as_bytes(), &hash).is_ok(),
        )
    });
    fits.await.map_err(ApiError::internal)?.map_err(ApiError::internal)
}

pub fn new_recovery_code() -> Result<String, getrandom::Error> {
    let mut bits = [0; 16];
    bits[6..].copy_from_slice(&random::<10>()?);
    let n = u128::from_be_bytes(bits);
    let chars: String = (0..16).rev().map(|i| char::from(CROCKFORD[(n >> (5 * i) & 31) as usize])).collect();
    Ok([&chars[..4], &chars[4..8], &chars[8..12], &chars[12..]].join("-"))
}

pub fn recovery_hash(code: &str) -> [u8; 32] {
    let typed = code.chars().filter(|c| !c.is_whitespace() && *c != '-').map(|c| match c.to_ascii_uppercase() {
        'O' => '0',
        'I' | 'L' => '1',
        c => c,
    });
    sha256(&typed.collect::<String>())
}

fn new_tokens() -> Result<(Tokens, TokenHashes), getrandom::Error> {
    let access_token = BASE64_URL_SAFE_NO_PAD.encode(random::<32>()?);
    let refresh_token = BASE64_URL_SAFE_NO_PAD.encode(random::<32>()?);
    let hashes = TokenHashes { access: sha256(&access_token), refresh: sha256(&refresh_token) };
    Ok((Tokens { access_token, access_expires_in: ACCESS_SECS, refresh_token }, hashes))
}

pub fn sha256(text: &str) -> [u8; 32] {
    Sha256::digest(text).into()
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use tokio::time::timeout;

    use super::*;

    #[test]
    fn recovery_codes_forgive_how_they_are_typed() {
        let code = new_recovery_code().unwrap();
        assert_eq!(code.len(), 19);
        assert_eq!(recovery_hash(&code), recovery_hash(&code.to_lowercase().replace('-', " ")));
        assert_eq!(recovery_hash("0011-0000-0000-0000"), recovery_hash("oOiL 0000 0000 0000"));
        assert_ne!(recovery_hash(&code), recovery_hash(&new_recovery_code().unwrap()));
    }

    #[test]
    fn argon2id_with_at_least_19_mib_and_two_passes() {
        let hash = hash_password(b"nur-ein-beispiel").unwrap();
        assert!(hash.starts_with("$argon2id$v=19$m=19456,t=2,p=1$"), "{hash}");
    }

    #[tokio::test]
    async fn argon2_has_two_places_and_keeps_them_when_the_client_hangs_up() {
        let pool = sqlx::PgPool::connect_lazy("postgres://localhost/unbenutzt").unwrap();
        let server = Server::new(pool, [7; 32], Arc::new(Utc::now), None).unwrap();
        let hash = hash_password(b"nur-ein-beispiel").unwrap();
        let verify = || verify_password(&server, "nur-ein-beispiel".into(), hash.clone());

        assert_eq!(server.argon.available_permits(), 2);
        assert!(timeout(Duration::ZERO, verify()).await.is_err());
        assert_eq!(server.argon.available_permits(), 1);

        let both = server.argon.acquire_many(2).await.unwrap();
        assert!(timeout(Duration::from_millis(200), verify()).await.is_err());
        drop(both);
        assert!(verify().await.unwrap());
    }
}
