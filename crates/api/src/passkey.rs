use std::collections::{HashMap, VecDeque};
use std::fmt::Display;
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use anyhow::Context;
use api_types::*;
use axum::extract::{ConnectInfo, FromRequestParts, State};
use axum::http::request::Parts;
use axum::http::{HeaderMap, StatusCode};
use axum::{Extension, Json};
use base64::prelude::*;
use chrono::{DateTime, TimeDelta, Utc};
use serde::Serialize;
use serde_json::{Value, json};
use uuid::Uuid;
use webauthn_rs::prelude::*;

use crate::auth::{Auth, client_ip, start_session};
use crate::config::parse_hex;
use crate::error::{ApiError, Body};
use crate::{Server, Who, random, short};

pub const SAVE_BYTES: usize = 64 << 10;
const APP: &str = "de.schritt.schritt";
const PASSKEYS_MAX: usize = 5;
const CREATE_WITHIN: TimeDelta = TimeDelta::minutes(10);
const SAVE_WITHIN: TimeDelta = TimeDelta::minutes(12);
const TICKET_SECS: u32 = 5 * 60;
const ASKING_MAX: usize = 10_000;

pub struct Passkeys {
    webauthn: Webauthn,
    asset_links: Value,
    creating: Mutex<HashMap<Uuid, Open<PasskeyRegistration>>>,
    asking: Mutex<VecDeque<Open<DiscoverableAuthentication>>>,
}

struct Open<S> {
    ticket: String,
    until: DateTime<Utc>,
    state: S,
}

impl<S> Open<S> {
    fn new(state: S, now: DateTime<Utc>) -> Result<Self, ApiError> {
        let ticket = BASE64_URL_SAFE_NO_PAD.encode(random::<32>()?);
        Ok(Self { ticket, until: now + TimeDelta::seconds(TICKET_SECS.into()), state })
    }
}

impl Passkeys {
    pub fn new(domain: &str, cert: &str) -> anyhow::Result<Self> {
        let cert = parse_hex("SCHRITT_APP_CERT", &cert.replace(':', ""))?;
        let no_host = "SCHRITT_PASSKEY_DOMAIN ist kein Hostname";
        let server = Url::parse(&format!("https://{domain}")).context(no_host)?;
        let app = Url::parse(&format!("android:apk-key-hash:{}", BASE64_URL_SAFE_NO_PAD.encode(cert)))?;
        let webauthn = WebauthnBuilder::new(domain, &server).context(no_host)?;
        let webauthn = webauthn.append_allowed_origin(&app).rp_name("Kriegich");
        let webauthn = webauthn.timeout(Duration::from_secs(TICKET_SECS.into())).build()?;
        let asset_links = json!([{
            "relation": ["delegate_permission/common.handle_all_urls", "delegate_permission/common.get_login_creds"],
            "target": {
                "namespace": "android_app",
                "package_name": APP,
                "sha256_cert_fingerprints": [cert.map(|byte| format!("{byte:02X}")).join(":")],
            },
        }]);
        Ok(Self { webauthn, asset_links, creating: Mutex::default(), asking: Mutex::default() })
    }

    fn open_new(&self, family: Uuid, state: PasskeyRegistration, now: DateTime<Utc>) -> Result<String, ApiError> {
        let open = Open::new(state, now)?;
        let ticket = open.ticket.clone();
        let mut creating = locked(&self.creating);
        creating.retain(|_, open| open.until > now);
        creating.insert(family, open);
        Ok(ticket)
    }

    fn take_new(&self, family: Uuid, ticket: &str, now: DateTime<Utc>) -> Option<PasskeyRegistration> {
        let open = locked(&self.creating).remove(&family)?;
        (open.ticket == ticket && open.until > now).then_some(open.state)
    }

    fn open_ask(&self, state: DiscoverableAuthentication, now: DateTime<Utc>) -> Result<String, ApiError> {
        let open = Open::new(state, now)?;
        let ticket = open.ticket.clone();
        let mut asking = locked(&self.asking);
        while asking.len() >= ASKING_MAX || asking.front().is_some_and(|open| open.until <= now) {
            asking.pop_front();
        }
        asking.push_back(open);
        Ok(ticket)
    }

    fn take_ask(&self, ticket: &str, now: DateTime<Utc>) -> Option<DiscoverableAuthentication> {
        let mut asking = locked(&self.asking);
        let i = asking.iter().position(|open| open.ticket == ticket)?;
        asking.remove(i).filter(|open| open.until > now).map(|open| open.state)
    }
}

fn locked<T>(tickets: &Mutex<T>) -> MutexGuard<'_, T> {
    tickets.lock().expect("unter der Sperre läuft nichts, was abbrechen kann")
}

pub struct On(Arc<Passkeys>);

impl FromRequestParts<Arc<Server>> for On {
    type Rejection = ApiError;

    async fn from_request_parts(_: &mut Parts, server: &Arc<Server>) -> Result<Self, ApiError> {
        Ok(Self(server.passkeys.clone().ok_or(ErrorCode::NotFound)?))
    }
}

pub async fn asset_links(On(passkeys): On) -> Json<Value> {
    Json(passkeys.asset_links.clone())
}

pub async fn new(
    State(server): State<Arc<Server>>,
    On(passkeys): On,
    Auth(session): Auth,
) -> Result<Json<PasskeyTask<impl Serialize>>, ApiError> {
    let now = server.now();
    if session.code_at.is_none_or(|at| now - at > CREATE_WITHIN) {
        return Err(ErrorCode::LoginAgain.into());
    }
    let mut tx = server.pool.begin().await?;
    let user = db::auth::lock_user_by_id(&mut tx, session.user_id).await?.ok_or(ErrorCode::Unauthorized)?;
    let known = db::passkey::cred_ids(&mut tx, user.id).await?;
    tx.commit().await?;
    if known.len() >= PASSKEYS_MAX {
        tracing::warn!(konto = short(user.id), "Passkey abgelehnt: schon {PASSKEYS_MAX} angelegt");
        return Err(ErrorCode::PasskeysFull.into());
    }
    // Der allgemeine Weg der Crate verlangt keinen auffindbaren Passkey, ohne den fragt Android vergeblich
    let (asked, state) = passkeys
        .webauthn
        .start_google_passkey_in_google_password_manager_only_registration(
            user.id,
            &user.email,
            &user.email,
            Some(known),
        )
        .map_err(ApiError::internal)?;
    let ticket = passkeys.open_new(session.family, state, now)?;
    Ok(Json(PasskeyTask { ticket, options: asked.public_key }))
}

pub async fn save(
    State(server): State<Arc<Server>>,
    On(passkeys): On,
    Auth(session): Auth,
    Body(req): Body<PasskeyAnswer<RegisterPublicKeyCredential>>,
) -> Result<StatusCode, ApiError> {
    let konto = short(session.user_id);
    let refused = |why: &dyn Display| {
        tracing::warn!(konto, "Passkey abgelehnt: {why}");
        ApiError::from(ErrorCode::BadPasskey)
    };
    let now = server.now();
    if session.code_at.is_none_or(|at| now - at > SAVE_WITHIN) {
        return Err(ErrorCode::LoginAgain.into());
    }
    let state = passkeys.take_new(session.family, &req.ticket, now);
    let state = state.ok_or_else(|| refused(&"Ticket gilt nicht"))?;
    let made = passkeys.webauthn.finish_passkey_registration(&req.credential, &state).map_err(|e| refused(&e))?;
    let passkey = serde_json::to_value(&made).map_err(ApiError::internal)?;

    let mut tx = server.pool.begin().await?;
    db::records::lock_account(&mut tx, session.user_id).await?;
    if !db::auth::is_open(&mut tx, session.family).await? {
        return Err(ErrorCode::Unauthorized.into());
    }
    if db::passkey::cred_ids(&mut tx, session.user_id).await?.len() >= PASSKEYS_MAX {
        tracing::warn!(konto, "Passkey abgelehnt: schon {PASSKEYS_MAX} angelegt");
        return Err(ErrorCode::PasskeysFull.into());
    }
    if !db::passkey::add(&mut tx, session.user_id, made.cred_id(), &passkey).await? {
        return Err(refused(&"gibt es schon"));
    }
    tx.commit().await?;
    tracing::info!(konto, "Passkey angelegt");
    Ok(StatusCode::NO_CONTENT)
}

pub async fn ask(
    State(server): State<Arc<Server>>,
    On(passkeys): On,
    ConnectInfo(from): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
) -> Result<Json<PasskeyTask<impl Serialize>>, ApiError> {
    let now = server.now();
    let ip = client_ip(&server, &headers, from);
    server.limiter.book_ask(ip, now).map_err(|secs| {
        tracing::warn!(%ip, "Passkey gesperrt, zu viele Anfragen");
        ApiError::too_many(secs)
    })?;
    let (asked, state) = passkeys.webauthn.start_discoverable_authentication().map_err(ApiError::internal)?;
    let ticket = passkeys.open_ask(state, now)?;
    Ok(Json(PasskeyTask { ticket, options: asked.public_key }))
}

pub async fn login(
    State(server): State<Arc<Server>>,
    On(passkeys): On,
    ConnectInfo(from): ConnectInfo<SocketAddr>,
    Extension(who): Extension<Who>,
    headers: HeaderMap,
    Body(req): Body<PasskeyAnswer<PublicKeyCredential>>,
) -> Result<Json<PasskeySessionResp>, ApiError> {
    let now = server.now();
    let ip = client_ip(&server, &headers, from);
    let booking = server.limiter.book_ip(ip, now).map_err(|secs| {
        tracing::warn!(%ip, "Anmeldung gesperrt, zu viele Versuche");
        ApiError::too_many(secs)
    })?;
    let outcome = open_session(&server, &passkeys, &req, ip, now).await;
    if !matches!(&outcome, Err(e) if e.0.error == ErrorCode::BadLogin) {
        server.limiter.refund(booking);
    }
    let signed_in = outcome?;
    let user = signed_in.session.user_id.parse().map_err(ApiError::internal)?;
    who.is(user);
    tracing::info!(konto = short(user), "Anmeldung per Passkey");
    Ok(Json(signed_in))
}

async fn open_session(
    server: &Server,
    passkeys: &Passkeys,
    req: &PasskeyAnswer<PublicKeyCredential>,
    ip: IpAddr,
    now: DateTime<Utc>,
) -> Result<PasskeySessionResp, ApiError> {
    let refused = |why: &dyn Display| {
        tracing::warn!(%ip, "Passkey abgelehnt: {why}");
        ApiError::from(ErrorCode::BadLogin)
    };
    let state = passkeys.take_ask(&req.ticket, now).ok_or_else(|| refused(&"Ticket gilt nicht"))?;
    let signed = &req.credential;
    let (id, cred_id) = passkeys.webauthn.identify_discoverable_authentication(signed).map_err(|e| refused(&e))?;

    let mut tx = server.pool.begin().await?;
    let user = db::auth::lock_user_by_id(&mut tx, id).await?;
    let stored = db::passkey::stored(&mut tx, id, cred_id).await?;
    let (Some(user), Some(stored)) = (user, stored) else { return Err(refused(&"unbekannt")) };
    let mut passkey: Passkey = serde_json::from_value(stored).map_err(ApiError::internal)?;
    let proof = passkeys.webauthn.finish_discoverable_authentication_v2(signed, state, &passkey);
    passkey.update_credential(&proof.map_err(|e| refused(&e))?);
    db::passkey::update(&mut tx, cred_id, &serde_json::to_value(&passkey).map_err(ApiError::internal)?).await?;
    // Die Fehlversuche mit Code bleiben stehen, sonst hilft jede Anmeldung per Passkey einem, der Codes rät
    let email = user.email.clone();
    Ok(PasskeySessionResp { session: start_session(tx, user, None, now).await?, email })
}

#[cfg(test)]
mod tests {
    use super::*;

    const CERT: &str = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f";

    #[test]
    fn domain_and_certificate_must_make_sense() {
        assert!(Passkeys::new("schritt.example.org", CERT).is_ok());
        for wrong in ["https://schritt.example.org", "schritt.example.org:8443", "192.0.2.1", " "] {
            let why = Passkeys::new(wrong, CERT).err().unwrap().to_string();
            assert_eq!(why, "SCHRITT_PASSKEY_DOMAIN ist kein Hostname", "{wrong}");
        }
        for wrong in [&CERT[2..], "zz", &CERT.replace('6', "ä")] {
            let why = Passkeys::new("schritt.example.org", wrong).err().unwrap().to_string();
            assert_eq!(why, "SCHRITT_APP_CERT muss 64 Hex-Zeichen haben", "{wrong}");
        }
    }

    #[test]
    fn the_oldest_question_makes_room() {
        let passkeys = Passkeys::new("schritt.example.org", CERT).unwrap();
        let now = "2026-12-09T12:00:00Z".parse().unwrap();
        let ask = || {
            let (_, state) = passkeys.webauthn.start_discoverable_authentication().unwrap();
            passkeys.open_ask(state, now).unwrap()
        };
        let (first, second) = (ask(), ask());
        for _ in 0..ASKING_MAX - 1 {
            ask();
        }
        assert!(passkeys.take_ask(&first, now).is_none());
        assert!(passkeys.take_ask(&second, now).is_some());
    }
}
