use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use axum::Router;
use axum::extract::{DefaultBodyLimit, MatchedPath, Request, State};
use axum::http::header::CACHE_CONTROL;
use axum::http::{HeaderName, HeaderValue, Method};
use axum::middleware::{Next, from_fn};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use chrono::{DateTime, Utc};
use sqlx::PgPool;
use tokio::sync::Semaphore;
use tokio::time::timeout;
use uuid::Uuid;

use ai::Claude;
use api_types::{ErrorCode, PUSH_BYTES};
use error::ApiError;
use limit::Limiter;
pub use passkey::Passkeys;
use sync::Stock;

pub mod admin;
pub mod ai;
mod auth;
pub mod config;
mod error;
pub mod limit;
mod pair;
mod passkey;
mod sync;
mod totp;

const BODY_MAX: usize = 16 << 10;
const ANSWER_MAX: Duration = Duration::from_secs(30);
const SIGN_IN_MAX: Duration = Duration::from_secs(10);
const LOOKUPS_MAX: usize = 5;

pub type Clock = Arc<dyn Fn() -> DateTime<Utc> + Send + Sync>;

pub struct Server {
    pool: PgPool,
    secret_key: [u8; 32],
    clock: Clock,
    ip_header: Option<HeaderName>,
    limiter: Limiter,
    pair_limiter: Limiter,
    stock: Mutex<Option<Stock>>,
    argon: Arc<Semaphore>,
    dummy_hash: String,
    claude: Option<Claude>,
    passkeys: Option<Arc<Passkeys>>,
    ai_places: Arc<Semaphore>,
    lookups: Arc<Semaphore>,
}

impl Server {
    pub fn new(
        pool: PgPool,
        secret_key: [u8; 32],
        clock: Clock,
        ip_header: Option<HeaderName>,
    ) -> anyhow::Result<Self> {
        let nobody: [u8; 32] = random()?;
        Ok(Self {
            pool,
            secret_key,
            clock,
            ip_header,
            limiter: Limiter::default(),
            pair_limiter: Limiter::default(),
            stock: Mutex::default(),
            argon: Arc::new(Semaphore::new(2)),
            dummy_hash: auth::hash_password(&nobody)?,
            claude: None,
            passkeys: None,
            ai_places: Arc::new(Semaphore::new(2)),
            lookups: Arc::new(Semaphore::new(LOOKUPS_MAX)),
        })
    }

    pub fn with_claude(self, claude: Option<Claude>) -> Self {
        Self { claude, ..self }
    }

    pub fn with_passkeys(self, passkeys: Option<Passkeys>) -> Self {
        Self { passkeys: passkeys.map(Arc::new), ..self }
    }

    fn now(&self) -> DateTime<Utc> {
        (self.clock)()
    }

    async fn look_up<T, Q>(&self, query: impl FnOnce(PgPool) -> Q) -> Result<T, ApiError>
    where
        T: Send + 'static,
        Q: Future<Output = sqlx::Result<T>> + Send + 'static,
    {
        let place = self.lookups.clone().acquire_owned().await.map_err(ApiError::internal)?;
        let query = query(self.pool.clone());
        let found = tokio::spawn(async move {
            let _place = place;
            query.await
        });
        Ok(found.await.map_err(ApiError::internal)??)
    }
}

#[derive(Clone, Default)]
struct Who {
    user: Arc<OnceLock<Uuid>>,
    pair: Arc<OnceLock<Uuid>>,
}

impl Who {
    fn is(&self, user: Uuid) {
        let _ = self.user.set(user);
    }

    fn is_pair(&self, pair: Uuid) {
        let _ = self.pair.set(pair);
    }
}

pub fn router(server: Arc<Server>) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/v1/login", post(auth::login))
        .route("/v1/refresh", post(auth::refresh))
        .route("/v1/logout", post(auth::logout))
        .route("/v1/key_check", put(auth::key_check))
        .route("/v1/passkey/new", post(passkey::new))
        .route("/v1/passkey/save", post(passkey::save).layer(DefaultBodyLimit::max(passkey::SAVE_BYTES)))
        .route("/v1/passkey/ask", post(passkey::ask))
        .route("/v1/passkey/login", post(passkey::login))
        .route("/.well-known/assetlinks.json", get(passkey::asset_links))
        .route("/v1/sync/push", post(sync::push).layer(DefaultBodyLimit::max(PUSH_BYTES)))
        .route("/v1/sync/pull", post(sync::pull))
        .route("/v1/sync/claim", post(sync::claim))
        .route("/v1/pair/new", post(pair::new))
        .route("/v1/pair/invite", post(pair::invite))
        .route("/v1/pair/join", post(pair::join))
        .route("/v1/pair/push", post(pair::push).layer(DefaultBodyLimit::max(pair::PUSH_BYTES)))
        .route("/v1/pair/pull", post(pair::pull))
        .route("/v1/pair/leave", post(pair::leave))
        .route("/v1/ai/recipe", post(ai::recipe).layer(DefaultBodyLimit::max(ai::RECIPE_BYTES)))
        .route("/v1/ai/meal", post(ai::meal).layer(DefaultBodyLimit::max(ai::PHOTO_BYTES)))
        .route("/v1/ai/receipt", post(ai::receipt).layer(DefaultBodyLimit::max(ai::RECEIPT_BYTES)))
        .route("/v1/ai/garment", post(ai::garment).layer(DefaultBodyLimit::max(ai::PHOTO_BYTES)))
        .route("/v1/ai/care-label", post(ai::care_label).layer(DefaultBodyLimit::max(ai::PHOTO_BYTES)))
        .route("/v1/ai/pack", post(ai::pack).layer(DefaultBodyLimit::max(ai::PHOTO_BYTES)))
        .route("/v1/ai/plant", post(ai::plant).layer(DefaultBodyLimit::max(ai::PHOTO_BYTES)))
        .route("/v1/ai/outfits", post(ai::outfits).layer(DefaultBodyLimit::max(ai::OUTFITS_BYTES)))
        .route("/v1/ai/outfit-check", post(ai::outfit_check).layer(DefaultBodyLimit::max(ai::OUTFITS_BYTES)))
        .route("/v1/ai/fridge", post(ai::fridge).layer(DefaultBodyLimit::max(ai::RECEIPT_BYTES)))
        .route("/v1/ai/dishes", post(ai::dishes).layer(DefaultBodyLimit::max(ai::RECIPE_BYTES)))
        .route("/v1/ai/flyer", post(ai::flyer).layer(DefaultBodyLimit::max(ai::RECEIPT_BYTES)))
        .fallback(async || ApiError::from(ErrorCode::NotFound))
        .layer(DefaultBodyLimit::max(BODY_MAX))
        .layer(from_fn(log))
        .with_state(server)
}

async fn health(State(server): State<Arc<Server>>) -> Result<&'static str, ApiError> {
    server.look_up(|pool| async move { sqlx::query("select 1").execute(&pool).await }).await?;
    Ok("ok")
}

async fn log(mut req: Request, next: Next) -> Response {
    let who = Who::default();
    req.extensions_mut().insert(who.clone());
    let start = Instant::now();
    let method = Some(req.method().clone()).filter(|m| [Method::GET, Method::POST, Method::PUT].contains(m));
    let method = method.as_ref().map_or("-", Method::as_str);
    let path = req.extensions().get::<MatchedPath>().cloned();
    let path = path.as_ref().map_or("-", MatchedPath::as_str);
    let max = match path {
        "/v1/login" | "/v1/refresh" | "/v1/passkey/ask" | "/v1/passkey/login" | "/v1/pair/join" => SIGN_IN_MAX,
        _ => ai::answer_max(path).unwrap_or(ANSWER_MAX),
    };
    let answer = timeout(max, next.run(req)).await;
    let cut_off = |_| ApiError::internal(format_args!("Anfrage nach {} s abgebrochen", max.as_secs())).into_response();
    let mut answer = answer.unwrap_or_else(cut_off);
    answer.headers_mut().entry(CACHE_CONTROL).or_insert(HeaderValue::from_static("no-store"));
    let (konto, paar) = (who.user.get().map(|id| short(*id)), who.pair.get().map(|id| short(*id)));
    let ms = start.elapsed().as_millis() as u64;
    tracing::info!(method, path, status = answer.status().as_u16(), ms, konto, paar);
    answer
}

fn short(id: Uuid) -> String {
    id.simple().to_string()[..8].to_owned()
}

fn random<const N: usize>() -> Result<[u8; N], getrandom::Error> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes)?;
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use std::net::SocketAddr;

    use axum::body::{Body, Bytes};
    use axum::extract::ConnectInfo;
    use axum::http::StatusCode;
    use http_body_util::Channel;
    use tower::ServiceExt;

    use super::*;

    #[tokio::test(start_paused = true)]
    async fn half_a_body_is_cut_off() {
        let signing_in = ["/v1/login", "/v1/refresh", "/v1/passkey/login", "/v1/pair/join"].map(|path| (path, 10));
        for (path, secs) in signing_in.into_iter().chain([("/v1/halb", 30)]) {
            let pool = PgPool::connect_lazy("postgres://localhost/unbenutzt").unwrap();
            let server = Server::new(pool, [7; 32], Arc::new(Utc::now), None).unwrap();
            let passkeys = Passkeys::new("schritt.example.org", &"0f".repeat(32)).unwrap();
            let server = server.with_passkeys(Some(passkeys));
            let other = Router::new().route("/v1/halb", post(async |_: Bytes| ())).layer(from_fn(log));
            let app = router(Arc::new(server)).merge(other);
            let (_sender, never_ends) = Channel::<Bytes, axum::Error>::new(1);
            let req = Request::post(path).header("content-type", "application/json").body(Body::new(never_ends));
            let mut req = req.unwrap();
            req.extensions_mut().insert(ConnectInfo(SocketAddr::from(([203, 0, 113, 1], 40000))));

            let start = tokio::time::Instant::now();
            let answer = timeout(Duration::from_secs(60), app.oneshot(req)).await.expect("hängt").unwrap();
            let waited = start.elapsed().as_secs();
            assert_eq!((answer.status(), waited), (StatusCode::INTERNAL_SERVER_ERROR, secs), "{path}");
        }
    }
}
