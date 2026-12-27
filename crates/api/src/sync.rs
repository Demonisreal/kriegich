use std::sync::Arc;

use api_types::*;
use axum::Json;
use axum::extract::State;
use base64::prelude::*;
use db::records::{self, Account, Incoming, Stored};
use uuid::Uuid;

use crate::auth::Auth;
use crate::error::{ApiError, Body};
use crate::{Server, short};

const NO_PANIC: &str = "unter der Sperre läuft nichts, was abbrechen kann";

pub struct Stock {
    of: (Uuid, Uuid, i64),
    count: i64,
    bytes: i64,
}

pub async fn push(
    State(server): State<Arc<Server>>,
    Auth(session): Auth,
    Body(req): Body<PushReq>,
) -> Result<Json<PushResp>, ApiError> {
    if req.changes.len() > PUSH_MAX {
        return Err(ErrorCode::TooLarge.into());
    }
    let user = session.user_id;
    let mut tx = server.pool.begin().await?;
    let account = records::lock_account(&mut tx, user).await?;
    if !db::auth::is_open(&mut tx, session.family).await? {
        return Err(ErrorCode::Unauthorized.into());
    }
    if account.writer.is_some_and(|family| family != session.family) {
        return Err(ErrorCode::TakenOver.into());
    }
    same_state(&account, &req.epoch, &req.key_check)?;
    if req.changes.is_empty() {
        return Ok(Json(PushResp { results: vec![] }));
    }

    // Zählen dauert bei vollem Konto rund 1 s, darum nur, wenn der gemerkte Stand nicht mehr passt
    let of = (user, account.epoch, account.last_seq);
    let counted = server.stock.lock().expect(NO_PANIC).take().filter(|stock| stock.of == of);
    let (mut count, mut bytes) = match counted {
        Some(stock) => (stock.count, stock.bytes),
        None => records::stored(&mut tx, user).await?,
    };
    let mut full = false;
    let mut last_seq = account.last_seq;
    let mut results = Vec::with_capacity(req.changes.len());
    for change in req.changes {
        let Some(incoming) = parse(&change) else {
            results.push(rejected(change.id, Reason::Invalid, None));
            continue;
        };
        let size = incoming.sealed.len() as i64;
        if (count >= ACCOUNT_RECORDS || bytes + size > ACCOUNT_BYTES)
            && !records::needs_no_room(&mut tx, user, &incoming).await?
        {
            full = true;
            results.push(rejected(change.id, Reason::Invalid, None));
            continue;
        }
        let answer = match records::put(&mut tx, user, last_seq + 1, &incoming).await? {
            Some((version, replaced)) => {
                last_seq += 1;
                count += i64::from(replaced.is_none());
                bytes += size - i64::from(replaced.unwrap_or(0));
                PushResult {
                    id: change.id,
                    status: PushStatus::Ok,
                    version: Some(version as u64),
                    reason: None,
                    current: None,
                }
            }
            None => {
                let current = records::get(&mut tx, user, incoming.id).await?;
                rejected(change.id, Reason::Deleted, Some(record(current)))
            }
        };
        results.push(answer);
    }
    records::set_last_seq(&mut tx, user, last_seq).await?;
    tx.commit().await?;
    *server.stock.lock().expect(NO_PANIC) = Some(Stock { of: (user, account.epoch, last_seq), count, bytes });
    if full {
        tracing::warn!(konto = short(user), "Konto voll, Einträge abgelehnt");
    } else if count > ACCOUNT_RECORDS / 5 * 4 || bytes > ACCOUNT_BYTES / 5 * 4 {
        tracing::warn!(konto = short(user), datensaetze = count, mib = bytes >> 20, "Konto zu über 80 % voll");
    }
    Ok(Json(PushResp { results }))
}

pub async fn pull(
    State(server): State<Arc<Server>>,
    Auth(session): Auth,
    Body(req): Body<PullReq>,
) -> Result<Json<PullResp>, ApiError> {
    let account = records::account(&server.pool, session.user_id).await?;
    same_state(&account, &req.epoch, &req.key_check)?;
    let cursor = known(&account, req.cursor)?;

    let limit = req.limit.unwrap_or(PULL_DEFAULT).clamp(1, PULL_MAX);
    let rows = records::after(&server.pool, session.user_id, cursor, limit.into()).await?;
    Ok(Json(PullResp {
        epoch: account.epoch.to_string(),
        epoch_seq: account.epoch_seq as u64,
        cursor: rows.last().map_or(cursor, |r| r.seq) as u64,
        more: rows.last().is_some_and(|r| r.seq < account.last_seq),
        records: rows.into_iter().map(record).collect(),
    }))
}

pub async fn claim(
    State(server): State<Arc<Server>>,
    Auth(session): Auth,
    Body(req): Body<ClaimReq>,
) -> Result<Json<ClaimResp>, ApiError> {
    let user = session.user_id;
    let mut tx = server.pool.begin().await?;
    let account = records::lock_account(&mut tx, user).await?;
    if !db::auth::is_open(&mut tx, session.family).await? {
        return Err(ErrorCode::Unauthorized.into());
    }
    same_state(&account, &req.epoch, &req.key_check)?;
    let cursor = known(&account, req.cursor)?;
    if records::any_after(&mut tx, user, cursor).await? {
        return Err(ErrorCode::Behind.into());
    }
    let epoch = records::claim(&mut tx, user, session.family).await?;
    db::auth::claim_sessions(&mut tx, user, session.family, account.writer, server.now()).await?;
    tx.commit().await?;
    Ok(Json(ClaimResp { epoch: epoch.to_string() }))
}

fn known(account: &Account, cursor: u64) -> Result<i64, ErrorCode> {
    i64::try_from(cursor).ok().filter(|c| *c <= account.last_seq).ok_or(ErrorCode::Resync)
}

fn same_state(account: &Account, epoch: &str, key_check: &str) -> Result<(), ErrorCode> {
    if account.epoch.to_string() != epoch {
        return Err(ErrorCode::Resync);
    }
    if account.key_check.as_deref() != Some(key_check) {
        return Err(ErrorCode::KeyMismatch);
    }
    Ok(())
}

fn parse(change: &Change) -> Option<Incoming> {
    // Die ID steckt als Text in den Zusatzdaten, andere Schreibweisen ließen sich nicht mehr öffnen
    let id = Uuid::parse_str(&change.id).ok().filter(|id| id.to_string() == change.id)?;
    let mark = change.tbl.strip_prefix('~')?;
    if mark.len() != 16 || !mark.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-') {
        return None;
    }
    let sealed = BASE64_STANDARD.decode(&change.sealed).ok().filter(|s| s.len() <= SEALED_MAX)?;
    Some(Incoming {
        id,
        tbl: change.tbl.clone(),
        base: change.base.try_into().ok()?,
        keyed: change.keyed,
        deleted: change.deleted,
        sealed,
    })
}

fn rejected(id: String, reason: Reason, current: Option<Record>) -> PushResult {
    PushResult { id, status: PushStatus::Rejected, version: None, reason: Some(reason), current }
}

fn record(row: Stored) -> Record {
    Record {
        tbl: row.tbl,
        id: row.id.to_string(),
        version: row.version as u64,
        seq: row.seq as u64,
        deleted: row.deleted,
        sealed: BASE64_STANDARD.encode(row.sealed),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn change() -> Change {
        Change {
            tbl: "~Iq938IXVkrfS2sN6".into(),
            id: "01976f2e-5b10-7c3d-a1b2-c3d4e5f60718".into(),
            base: 0,
            keyed: false,
            deleted: false,
            sealed: "AQID".into(),
        }
    }

    #[test]
    fn only_well_formed_changes_pass() {
        assert!(parse(&change()).is_some());
        assert!(parse(&Change { sealed: BASE64_STANDARD.encode(vec![1; SEALED_MAX]), ..change() }).is_some());

        for tbl in ["tasks", "~Iq938IXVkrfS2sN", "~Iq938IXVkrfS2sN6x", "~Iq938IXVkrfS2sN+", "~Iq938IXVkrfS2sä", ""] {
            assert!(parse(&Change { tbl: tbl.into(), ..change() }).is_none(), "{tbl}");
        }
        for id in ["", "x", "01976F2E-5B10-7C3D-A1B2-C3D4E5F60718", "01976f2e5b107c3da1b2c3d4e5f60718"] {
            assert!(parse(&Change { id: id.into(), ..change() }).is_none(), "{id}");
        }
        assert!(parse(&Change { sealed: "kein base64".into(), ..change() }).is_none());
        assert!(parse(&Change { sealed: BASE64_STANDARD.encode(vec![1; SEALED_MAX + 1]), ..change() }).is_none());
        assert!(parse(&Change { base: u64::MAX, ..change() }).is_none());
    }
}
