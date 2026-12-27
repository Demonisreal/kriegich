use std::net::SocketAddr;
use std::sync::Arc;

use api_types::*;
use axum::extract::{ConnectInfo, FromRequestParts, State};
use axum::http::request::Parts;
use axum::http::{HeaderMap, StatusCode};
use axum::{Extension, Json};
use base64::prelude::*;
use chrono::{DateTime, TimeDelta, Utc};
use db::pair::{self, Incoming, Stored};
use db::records;
use uuid::Uuid;

use crate::auth::{Auth, bearer, client_ip, sha256};
use crate::error::{ApiError, Body};
use crate::{Server, Who};

pub const PUSH_BYTES: usize = 300 << 10;

pub struct Mark([u8; 32]);

impl<S: Sync> FromRequestParts<S> for Mark {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, ApiError> {
        Ok(Self(bearer(parts).ok_or(ErrorCode::PairGone)?))
    }
}

pub struct Member(Uuid);

impl FromRequestParts<Arc<Server>> for Member {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, server: &Arc<Server>) -> Result<Self, ApiError> {
        let Mark(hash) = Mark::from_request_parts(parts, server).await?;
        let pair = server.look_up(|pool| async move { pair::pair_of(&pool, &hash).await }).await?;
        let pair = pair.ok_or(ErrorCode::PairGone)?;
        server.pair_limiter.book_mark(hash, server.now()).map_err(ApiError::too_many)?;
        if let Some(who) = parts.extensions.get::<Who>() {
            who.is_pair(pair);
        }
        Ok(Self(pair))
    }
}

pub async fn new(
    State(server): State<Arc<Server>>,
    Auth(session): Auth,
    Body(req): Body<PairNewReq>,
) -> Result<StatusCode, ApiError> {
    let mark = hash(&req.token_hash).ok_or(ErrorCode::BadRequest)?;
    let user = session.user_id;
    let mut tx = server.pool.begin().await?;
    let account = records::lock_account(&mut tx, user).await?;
    if !db::auth::is_open(&mut tx, session.family).await? {
        return Err(ErrorCode::Unauthorized.into());
    }
    if account.writer.is_some_and(|family| family != session.family) {
        return Err(ErrorCode::TakenOver.into());
    }
    pair::delete_of(&mut tx, user).await?;
    let pair = pair::open(&mut tx, user, server.now()).await?;
    if !pair::add_member(&mut tx, pair, 1, &mark).await? {
        return Err(ErrorCode::BadRequest.into());
    }
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn invite(
    State(server): State<Arc<Server>>,
    Member(pair): Member,
    Body(req): Body<PairInviteReq>,
) -> Result<StatusCode, ApiError> {
    let secret = hash(&req.secret_hash).ok_or(ErrorCode::BadRequest)?;
    let mut tx = server.pool.begin().await?;
    pair::lock(&mut tx, pair).await?.ok_or(ErrorCode::PairGone)?;
    if pair::partner(&mut tx, pair).await?.is_some() {
        return Err(ErrorCode::PairTaken.into());
    }
    pair::invite(&mut tx, pair, &secret, server.now() + TimeDelta::seconds(INVITE_SECS)).await?;
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn join(
    State(server): State<Arc<Server>>,
    ConnectInfo(from): ConnectInfo<SocketAddr>,
    Extension(who): Extension<Who>,
    headers: HeaderMap,
    Body(req): Body<PairJoinReq>,
) -> Result<StatusCode, ApiError> {
    let now = server.now();
    let booking = server.pair_limiter.book_ip(client_ip(&server, &headers, from), now).map_err(ApiError::too_many)?;
    let joined = take_place(&server, &req, now).await;
    if !matches!(&joined, Err(e) if e.0.error == ErrorCode::InviteInvalid) {
        server.pair_limiter.refund(booking);
    }
    who.is_pair(joined?);
    Ok(StatusCode::NO_CONTENT)
}

async fn take_place(server: &Server, req: &PairJoinReq, now: DateTime<Utc>) -> Result<Uuid, ApiError> {
    let mark = hash(&req.token_hash).ok_or(ErrorCode::InviteInvalid)?;
    let secret = sha256(&req.secret);
    let mut tx = server.pool.begin().await?;
    let pair = pair::invited(&mut tx, &secret).await?.ok_or(ErrorCode::InviteInvalid)?.pair_id;
    pair::lock(&mut tx, pair).await?.ok_or(ErrorCode::InviteInvalid)?;
    let invite = pair::invited(&mut tx, &secret).await?.ok_or(ErrorCode::InviteInvalid)?;
    match pair::partner(&mut tx, pair).await? {
        Some(there) if there == mark => return Ok(pair),
        None if invite.expires_at > now && pair::add_member(&mut tx, pair, 2, &mark).await? => {}
        _ => return Err(ErrorCode::InviteInvalid.into()),
    }
    tx.commit().await?;
    Ok(pair)
}

pub async fn push(
    State(server): State<Arc<Server>>,
    Member(pair): Member,
    Body(req): Body<PairPushReq>,
) -> Result<Json<PairPushResp>, ApiError> {
    if req.changes.len() > PAIR_PUSH_MAX {
        return Err(ErrorCode::TooLarge.into());
    }
    let mut tx = server.pool.begin().await?;
    let mut last_seq = pair::lock(&mut tx, pair).await?.ok_or(ErrorCode::PairGone)?;
    let mut count = pair::count(&mut tx, pair).await?;
    let mut results = Vec::with_capacity(req.changes.len());
    for sent in req.changes {
        let Some(change) = parse(&sent) else {
            results.push(PairResult { id: sent.id, status: PairStatus::Invalid, version: None, current: None });
            continue;
        };
        let id = sent.id;
        let current = pair::get(&mut tx, pair, change.id).await?;
        if change.base != current.as_ref().map_or(0, |row| row.version) {
            let current = current.map(record);
            results.push(PairResult { id, status: PairStatus::Conflict, version: None, current });
            continue;
        }
        if current.is_none() && count >= PAIR_RECORDS {
            results.push(PairResult { id, status: PairStatus::Full, version: None, current: None });
            continue;
        }
        count += i64::from(current.is_none());
        last_seq += 1;
        pair::put(&mut tx, pair, last_seq, &change).await?;
        let version = Some(change.base as u64 + 1);
        results.push(PairResult { id, status: PairStatus::Ok, version, current: None });
    }
    pair::set_last_seq(&mut tx, pair, last_seq).await?;
    tx.commit().await?;
    Ok(Json(PairPushResp { results }))
}

pub async fn pull(
    State(server): State<Arc<Server>>,
    Member(pair): Member,
    Body(req): Body<PairPullReq>,
) -> Result<Json<PairPullResp>, ApiError> {
    let cursor = i64::try_from(req.cursor).map_err(|_| ErrorCode::BadRequest)?;
    let (last_seq, joined) = pair::state(&server.pool, pair).await?.ok_or(ErrorCode::PairGone)?;
    let rows = pair::after(&server.pool, pair, cursor).await?;
    Ok(Json(PairPullResp {
        cursor: rows.last().map_or(cursor, |r| r.seq) as u64,
        more: rows.last().is_some_and(|r| r.seq < last_seq),
        joined,
        records: rows.into_iter().map(record).collect(),
    }))
}

pub async fn leave(
    State(server): State<Arc<Server>>,
    Extension(who): Extension<Who>,
    Mark(hash): Mark,
) -> Result<StatusCode, ApiError> {
    let pair = server.look_up(|pool| async move { pair::leave(&pool, &hash).await }).await?;
    let pair = pair.ok_or(ErrorCode::PairGone)?;
    who.is_pair(pair);
    Ok(StatusCode::NO_CONTENT)
}

fn hash(text: &str) -> Option<[u8; 32]> {
    BASE64_STANDARD.decode(text).ok()?.try_into().ok()
}

fn parse(change: &PairChange) -> Option<Incoming> {
    let id = Uuid::parse_str(&change.id).ok().filter(|id| id.to_string() == change.id)?;
    let sealed = BASE64_STANDARD.decode(&change.sealed).ok().filter(|s| s.len() <= PAIR_SEALED_MAX)?;
    let base = i64::try_from(change.base).ok().filter(|base| *base < i64::MAX)?;
    Some(Incoming { id, base, deleted: change.deleted, sealed })
}

fn record(row: Stored) -> PairRecord {
    PairRecord {
        id: row.id.to_string(),
        version: row.version as u64,
        seq: row.seq as u64,
        deleted: row.deleted,
        sealed: BASE64_STANDARD.encode(row.sealed),
    }
}
