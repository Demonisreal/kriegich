#![allow(dead_code)]

use std::collections::VecDeque;
use std::io;
use std::net::SocketAddr;
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};

use api::admin::{self, Prompt};
use api::ai::Claude;
use api::{Passkeys, Server, router};
use api_types::*;
use axum::Router;
use axum::body::Body;
use axum::extract::ConnectInfo;
use axum::http::{HeaderName, Request, StatusCode, header};
use axum::response::Response;
use chrono::{DateTime, Utc};
use db::auth::{TokenHashes, User};
use http_body_util::BodyExt;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use totp_rs::{Builder, Secret, Totp};
use tower::ServiceExt;
use uuid::Uuid;
use webauthn_authenticator_rs::AuthenticatorBackend;
use webauthn_authenticator_rs::prelude::Url;
use webauthn_authenticator_rs::softpasskey::SoftPasskey;

pub const EMAIL: &str = "test@example.org";
pub const PASSWORD: &str = "nur-ein-beispiel";
pub const KEY_CHECK: &str = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=";
pub const TBL: &str = "~Iq938IXVkrfS2sN6";
pub const CERT: &str =
    "00:01:02:03:04:05:06:07:08:09:0A:0B:0C:0D:0E:0F:10:11:12:13:14:15:16:17:18:19:1A:1B:1C:1D:1E:1F";
pub const APP: &str = "android:apk-key-hash:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8";
const HOME: [u8; 4] = [203, 0, 113, 1];

const STRANGER: &str = "zugang-des-fremden-kontos-----------------0";

pub struct World {
    pub pool: PgPool,
    pub server: Arc<Server>,
    pub totp: Totp,
    pub recovery_codes: Vec<String>,
    app: Router,
    clock: Arc<AtomicI64>,
}

/// Beantwortet Fragen nach dem Code selbst, alles andere der Reihe nach aus `answers`
pub struct Answers {
    answers: VecDeque<String>,
    clock: Arc<AtomicI64>,
    pub said: Vec<String>,
}

impl Answers {
    pub fn totp(&self) -> Totp {
        let shown = self.said.iter().find_map(|s| s.strip_prefix("Geheimnis für die Authenticator-App: ")).unwrap();
        Builder::new().with_secret(Secret::try_from_base32(shown).unwrap()).build().unwrap()
    }

    pub fn recovery_codes(&self) -> Vec<String> {
        let from = self.said.iter().position(|s| s.starts_with("Ersatzcodes")).unwrap();
        self.said[from + 1..].to_vec()
    }
}

impl Prompt for Answers {
    fn password(&mut self, _: &str) -> io::Result<String> {
        self.answers.pop_front().ok_or(io::ErrorKind::UnexpectedEof.into())
    }

    fn line(&mut self, label: &str) -> io::Result<String> {
        if self.said.last().is_some_and(|text| text == "Der Code stimmt nicht.") {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        if label.starts_with("Code") && self.answers.is_empty() {
            let code = self.totp().generate(self.clock.load(Ordering::SeqCst) as u64).to_string();
            // so zeigen ihn manche Apps an
            return Ok(format!("{} {}", &code[..3], &code[3..]));
        }
        self.password(label)
    }

    fn say(&mut self, text: &str) {
        self.said.push(text.to_owned());
    }
}

fn passkeys() -> Passkeys {
    Passkeys::new("schritt.example.org", CERT).unwrap()
}

impl World {
    pub async fn new(pool: PgPool) -> Self {
        Self::with(pool, None, None, None).await
    }

    pub async fn behind_proxy(pool: PgPool) -> Self {
        Self::with(pool, Some(HeaderName::from_static("x-real-ip")), None, Some(passkeys())).await
    }

    pub async fn with_claude(pool: PgPool, claude: Claude) -> Self {
        Self::with(pool, None, Some(claude), None).await
    }

    pub async fn with_passkeys(pool: PgPool) -> Self {
        Self::with(pool, None, None, Some(passkeys())).await
    }

    async fn with(
        pool: PgPool,
        ip_header: Option<HeaderName>,
        claude: Option<Claude>,
        passkeys: Option<Passkeys>,
    ) -> Self {
        let start: DateTime<Utc> = "2026-12-09T12:00:00Z".parse().unwrap();
        let clock = Arc::new(AtomicI64::new(start.timestamp()));
        let hands = clock.clone();
        let now = move || DateTime::from_timestamp(hands.load(Ordering::SeqCst), 0).unwrap();
        let server = Server::new(pool.clone(), [7; 32], Arc::new(now), ip_header).unwrap();
        let server = Arc::new(server.with_claude(claude).with_passkeys(passkeys));

        let mut ask =
            Answers { answers: [PASSWORD, PASSWORD].map(String::from).into(), clock: clock.clone(), said: vec![] };
        admin::create_account(&server, &mut ask, EMAIL).await.unwrap();
        let (totp, recovery_codes) = (ask.totp(), ask.recovery_codes());
        Self { pool, app: router(server.clone()), server, totp, recovery_codes, clock }
    }

    pub fn restart(&mut self) {
        let hands = self.clock.clone();
        let now = move || DateTime::from_timestamp(hands.load(Ordering::SeqCst), 0).unwrap();
        self.server = Arc::new(Server::new(self.pool.clone(), [7; 32], Arc::new(now), None).unwrap());
        self.app = router(self.server.clone());
    }

    pub fn answers(&self, answers: &[&str]) -> Answers {
        Answers { answers: answers.iter().map(|a| a.to_string()).collect(), clock: self.clock.clone(), said: vec![] }
    }

    pub fn now(&self) -> DateTime<Utc> {
        DateTime::from_timestamp(self.clock.load(Ordering::SeqCst), 0).unwrap()
    }

    pub fn wait(&self, secs: i64) {
        self.clock.fetch_add(secs, Ordering::SeqCst);
    }

    pub fn code(&self) -> String {
        self.totp.generate(self.now().timestamp() as u64).to_string()
    }

    pub async fn answer(&self, req: Request<Body>) -> Response {
        self.app.clone().oneshot(req).await.unwrap()
    }

    pub async fn send(&self, req: Request<Body>) -> (StatusCode, Value) {
        let answer = self.answer(req).await;
        let status = answer.status();
        let bytes = answer.into_body().collect().await.unwrap().to_bytes();
        (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
    }

    pub async fn call_from(
        &self,
        ip: [u8; 4],
        method: &str,
        path: &str,
        bearer: &str,
        body: Value,
    ) -> (StatusCode, Value) {
        let req = Request::builder()
            .method(method)
            .uri(path)
            .header(header::AUTHORIZATION, format!("Bearer {bearer}"))
            .header(header::CONTENT_TYPE, "application/json")
            .extension(ConnectInfo(SocketAddr::from((ip, 40000))))
            .body(Body::from(body.to_string()))
            .unwrap();
        self.send(req).await
    }

    pub async fn call(&self, method: &str, path: &str, bearer: &str, body: Value) -> (StatusCode, Value) {
        self.call_from(HOME, method, path, bearer, body).await
    }

    pub async fn try_login(&self, email: &str, password: &str, code: &str) -> (StatusCode, Value) {
        self.call("POST", "/v1/login", "", json!({"email": email, "password": password, "code": code})).await
    }

    /// Meldet sich mit einem frischen Code an und dreht dafür die Uhr einen Schritt weiter.
    pub async fn login(&self) -> SessionResp {
        self.wait(30);
        ok(self.try_login(EMAIL, PASSWORD, &self.code()).await)
    }

    pub async fn refresh(&self, token: &str) -> (StatusCode, Value) {
        self.call("POST", "/v1/refresh", "", json!({"refresh_token": token})).await
    }

    /// Ein Access-Token gilt, solange der Abmelde-Pfad es kennt; `key_check` prüft das ohne Nebenwirkung.
    pub async fn is_valid(&self, access: &str) -> bool {
        let (status, _) = self.call("PUT", "/v1/key_check", access, json!({"key_check": ""})).await;
        assert!(matches!(status, StatusCode::BAD_REQUEST | StatusCode::UNAUTHORIZED), "{status}");
        status == StatusCode::BAD_REQUEST
    }

    pub async fn device(&self) -> Device<'_> {
        let session = self.login().await;
        if session.key_check.is_none() {
            let (status, _) =
                self.call("PUT", "/v1/key_check", &session.tokens.access_token, json!({"key_check": KEY_CHECK})).await;
            assert_eq!(status, StatusCode::NO_CONTENT);
        }
        Device { world: self, access: session.tokens.access_token, epoch: session.epoch, key_check: KEY_CHECK.into() }
    }

    /// Zweites Konto an `create-account` vorbei, das nur eines erlaubt
    pub async fn stranger(&self) -> Device<'_> {
        let id = Uuid::new_v4();
        let user = User {
            id,
            email: "fremd@example.org".into(),
            pw_hash: String::new(),
            totp_secret: vec![],
            key_check: None,
            epoch: Uuid::new_v4(),
            code_misses: 0,
        };
        let hashes = TokenHashes { access: Sha256::digest(STRANGER).into(), refresh: Sha256::digest("fremd2").into() };
        let mut tx = self.pool.begin().await.unwrap();
        db::auth::create_user(&mut tx, &user, 0).await.unwrap();
        db::auth::open_session(&mut tx, id, &hashes, None, self.now()).await.unwrap();
        assert!(db::auth::set_key_check(&mut tx, id, KEY_CHECK).await.unwrap());
        tx.commit().await.unwrap();
        Device { world: self, access: STRANGER.into(), epoch: user.epoch.to_string(), key_check: KEY_CHECK.into() }
    }

    pub async fn count(&self, table: &'static str) -> i64 {
        let sql = match table {
            "records" => "select count(*) from records",
            "records_retired" => "select count(*) from records_retired",
            "refresh_tokens" => "select count(*) from refresh_tokens",
            "passkeys" => "select count(*) from passkeys",
            "access_tokens" => "select count(*) from access_tokens",
            "pairs" => "select count(*) from pairs",
            "pair_members" => "select count(*) from pair_members",
            "pair_invites" => "select count(*) from pair_invites",
            "pair_records" => "select count(*) from pair_records",
            _ => panic!("{table}"),
        };
        sqlx::query_scalar(sql).fetch_one(&self.pool).await.unwrap()
    }
}

pub struct Device<'w> {
    pub world: &'w World,
    pub access: String,
    pub epoch: String,
    pub key_check: String,
}

impl Device<'_> {
    pub async fn try_push(&self, changes: Vec<Change>) -> (StatusCode, Value) {
        let req = PushReq { epoch: self.epoch.clone(), key_check: self.key_check.clone(), changes };
        self.world.call("POST", "/v1/sync/push", &self.access, serde_json::to_value(req).unwrap()).await
    }

    pub async fn push(&self, changes: Vec<Change>) -> Vec<PushResult> {
        ok::<PushResp>(self.try_push(changes).await).results
    }

    pub async fn try_pull(&self, cursor: u64, limit: u32) -> (StatusCode, Value) {
        let req =
            PullReq { epoch: self.epoch.clone(), key_check: self.key_check.clone(), cursor, limit: Some(limit) };
        self.world.call("POST", "/v1/sync/pull", &self.access, serde_json::to_value(req).unwrap()).await
    }

    pub async fn pull(&self, cursor: u64) -> PullResp {
        ok(self.try_pull(cursor, 500).await)
    }

    pub async fn try_claim(&self, cursor: u64) -> (StatusCode, Value) {
        let req = ClaimReq { epoch: self.epoch.clone(), key_check: self.key_check.clone(), cursor };
        self.world.call("POST", "/v1/sync/claim", &self.access, serde_json::to_value(req).unwrap()).await
    }

    pub async fn claim(&mut self, cursor: u64) {
        self.epoch = ok::<ClaimResp>(self.try_claim(cursor).await).epoch;
    }
}

/// Passwortmanager mit einem Passkey
pub struct Manager {
    key: SoftPasskey,
    pub cred: Value,
    pub user: Value,
}

impl Manager {
    pub fn new() -> Self {
        Self { key: SoftPasskey::new(true), cred: Value::Null, user: Value::Null }
    }

    pub fn create(&mut self, origin: &str, task: &Value) -> Value {
        let mut options = task["options"].clone();
        // Beides lehnt der Software-Schlüssel ab, unterschrieben wird es nicht
        let choice = options["authenticatorSelection"].as_object_mut().unwrap();
        choice.remove("authenticatorAttachment");
        choice.insert("requireResidentKey".into(), false.into());
        self.user = options["user"]["id"].clone();
        let options = serde_json::from_value(options).unwrap();
        let made = self.key.perform_register(Url::parse(origin).unwrap(), options, 60_000).unwrap();
        let made = serde_json::to_value(made).unwrap();
        self.cred = made["rawId"].clone();
        made
    }

    pub fn sign(&mut self, origin: &str, task: &Value) -> Value {
        let mut options = task["options"].clone();
        options["allowCredentials"] = json!([{"type": "public-key", "id": self.cred}]);
        let options = serde_json::from_value(options).unwrap();
        let signed = self.key.perform_auth(Url::parse(origin).unwrap(), options, 60_000).unwrap();
        let mut signed = serde_json::to_value(signed).unwrap();
        signed["response"]["userHandle"] = self.user.clone();
        signed
    }
}

pub fn change(id: Uuid, sealed: &str) -> Change {
    Change { tbl: TBL.into(), id: id.to_string(), base: 0, keyed: false, deleted: false, sealed: sealed.into() }
}

pub fn ok<T: DeserializeOwned>((status, body): (StatusCode, Value)) -> T {
    assert_eq!(status, StatusCode::OK, "{body}");
    serde_json::from_value(body).unwrap()
}

pub fn code((status, body): (StatusCode, Value)) -> (u16, String) {
    (status.as_u16(), body["error"].as_str().unwrap_or_default().to_owned())
}

pub fn error(status: u16, code: &str) -> (u16, String) {
    (status, code.to_owned())
}
