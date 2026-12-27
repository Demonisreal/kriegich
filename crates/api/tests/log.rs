#![cfg(feature = "pg")]

mod common;

use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};

use api::config::log_lines;
use api_types::{PushStatus, Tokens};
use axum::body::Body;
use axum::http::Request;
use base64::prelude::*;
use common::*;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use sqlx::{ConnectOptions, PgPool};
use tracing_subscriber::EnvFilter;
use tracing_subscriber::fmt::MakeWriter;
use tracing_subscriber::util::SubscriberInitExt;
use uuid::Uuid;

const ONE: &str = "marke-eins--------------------------------0";
const TWO: &str = "marke-zwei--------------------------------0";

#[derive(Clone, Default)]
struct Lines(Arc<Mutex<Vec<u8>>>);

impl Write for Lines {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0.lock().unwrap().write(bytes)
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl<'a> MakeWriter<'a> for Lines {
    type Writer = Self;

    fn make_writer(&'a self) -> Self {
        self.clone()
    }
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn the_log_shows_what_happened_but_no_secrets(pool: PgPool) {
    // Nacheinander, denn ein zweiter Empfänger im selben Prozess verdeckt verschluckte Zeilen
    for wanted in ["info", "trace"] {
        the_log_at(wanted, pool.clone()).await;
        sqlx::query("truncate users cascade").execute(&pool).await.unwrap();
    }
}

async fn the_log_at(wanted: &str, pool: PgPool) {
    let lines = Lines::default();
    let _guard = log_lines(EnvFilter::new(wanted), lines.clone()).set_default();

    let w = World::behind_proxy(pool).await;
    let device = w.device().await;
    let totp = w.code();
    w.try_login(EMAIL, "falsches-passwort", &totp).await;
    w.try_login(EMAIL, PASSWORD, "geraten").await;
    device.push(vec![change(Uuid::now_v7(), "bGVzYmFy")]).await;
    device.pull(0).await;
    let first = w.login().await.tokens;
    let second: Tokens = ok(w.refresh(&first.refresh_token).await);
    w.is_valid(&second.access_token).await;
    w.wait(120);
    w.refresh(&first.refresh_token).await;
    let access = w.login().await.tokens.access_token;
    let create: Value = ok(w.call("POST", "/v1/passkey/new", &access, Value::Null).await);
    let mut manager = Manager::new();
    let made = json!({"ticket": create["ticket"], "credential": manager.create(APP, &create)});
    for _ in 0..2 {
        w.call("POST", "/v1/passkey/save", &access, made.clone()).await;
    }
    let enter: Value = ok(w.call("POST", "/v1/passkey/ask", "", Value::Null).await);
    let signed = json!({"ticket": enter["ticket"], "credential": manager.sign(APP, &enter)});
    for _ in 0..2 {
        w.call("POST", "/v1/passkey/login", "", signed.clone()).await;
    }
    for _ in 0..6 {
        w.try_login("fremd@example.org", PASSWORD, "000000").await;
    }
    let digest = |text: &str| BASE64_STANDARD.encode(Sha256::digest(text));
    let pair = async |path: &str, mark: &str, body: Value| {
        let (status, _) = w.call("POST", path, mark, body).await;
        assert!(status.is_success(), "{path}: {status}");
    };
    pair("/v1/pair/new", &access, json!({"token_hash": digest(ONE)})).await;
    pair("/v1/pair/invite", ONE, json!({"secret_hash": digest("geheimnis")})).await;
    let joining = json!({"secret": "geheimnis", "token_hash": digest(TWO)});
    pair("/v1/pair/join", "", joining).await;
    let shared = json!({"id": Uuid::now_v7(), "base": 0, "deleted": false, "sealed": "bGVzYmFy"});
    pair("/v1/pair/push", TWO, json!({"changes": [shared]})).await;
    let id: Uuid = sqlx::query_scalar("select id from pairs").fetch_one(&w.pool).await.unwrap();
    pair("/v1/pair/leave", TWO, Value::Null).await;
    // erst der zweite Umschlag geht über 80 % von 512 MiB
    sqlx::query(
        "insert into records (user_id, id, tbl, version, seq, deleted, sealed)
         select id, gen_random_uuid(), $1, 1, n, false, decode(repeat('00', 65536), 'hex')
         from users, generate_series(2, 6553) n",
    )
    .bind(TBL)
    .execute(&w.pool)
    .await
    .unwrap();
    sqlx::query("update users set last_seq = 6553").execute(&w.pool).await.unwrap();
    for _ in 0..2 {
        let pushed = device.push(vec![change(Uuid::now_v7(), &"AAAA".repeat(21_845))]).await;
        assert_eq!(pushed[0].status, PushStatus::Ok);
    }
    let long = "x".repeat(60_000);
    w.send(Request::get(format!("/{long}")).body(Body::empty()).unwrap()).await;
    w.send(Request::builder().method(long.as_str()).uri("/health").body(Body::empty()).unwrap()).await;

    let log = String::from_utf8(lines.0.lock().unwrap().clone()).unwrap();
    for line in [
        "create-account",
        "Anmeldung fehlgeschlagen",
        "Anmeldung gesperrt",
        "Refresh-Token mehrfach benutzt",
        "method=\"POST\" path=\"/v1/sync/pull\" status=200",
        "path=\"-\" status=404",
        "x-real-ip fehlt",
        "Passkey angelegt",
        "Anmeldung per Passkey",
        "Passkey abgelehnt: Ticket gilt nicht",
    ] {
        assert!(log.contains(line), "{line}\n{log}");
    }
    let times = |line| log.matches(line).count();
    assert_eq!((times("Anmeldung fehlgeschlagen"), times("Anmeldung gesperrt")), (7, 1), "{log}");
    assert_eq!(times("Passwort bekannt, Code falsch"), 1, "{log}");
    assert_eq!(times("Refresh-Token mehrfach benutzt"), 1, "{log}");
    assert_eq!(times("Passkey abgelehnt"), 2, "{log}");
    assert_eq!(times("Konto zu über 80 % voll"), 1, "{log}");
    let id = id.simple().to_string();
    assert_eq!((times(&format!("paar=\"{}\"", &id[..8])), times(&id)), (4, 0), "{log}");
    let secret = w.totp.secret().to_base32();
    let hidden = [
        EMAIL,
        "fremd@example.org",
        PASSWORD,
        "falsches-passwort",
        "geraten",
        KEY_CHECK,
        "bGVzYmFy",
        ONE,
        TWO,
        "geheimnis",
        &digest(ONE),
        &digest(TWO),
        &digest("geheimnis"),
        &secret,
        &w.recovery_codes[0],
        &device.access,
        &device.epoch,
        &second.access_token,
        &second.refresh_token,
        &first.refresh_token,
        "xxxxxxxxxx",
        manager.cred.as_str().unwrap(),
        manager.user.as_str().unwrap(),
        create["ticket"].as_str().unwrap(),
        enter["ticket"].as_str().unwrap(),
        enter["options"]["challenge"].as_str().unwrap(),
    ];
    for secret in hidden {
        assert!(!log.contains(secret), "{secret}\n{log}");
    }
    assert!(!log.contains(&format!("\"{totp}\"")), "{log}");
}

fn serve(pool: &PgPool, bind: String, ip_header: &str) -> Command {
    let mut serve = Command::new(env!("CARGO_BIN_EXE_schritt-server"));
    serve
        .arg("serve")
        .env("DATABASE_URL", pool.connect_options().to_url_lossy().as_str())
        .env("SCHRITT_BIND", bind)
        .env("SCHRITT_SECRET_KEY", "07".repeat(32))
        .env("SCHRITT_IP_HEADER", ip_header)
        .env("SCHRITT_CLAUDE_KEY_FILE", "/gibt/es/nicht")
        .env("RUST_LOG", "info");
    serve
}

// Der Port ist belegt, deshalb hört der Server nach dem Start gleich wieder auf
fn start_lines(pool: &PgPool, ip_header: &str) -> String {
    let taken = TcpListener::bind("127.0.0.1:0").unwrap();
    let ended = serve(pool, taken.local_addr().unwrap().to_string(), ip_header).output().unwrap();
    String::from_utf8(ended.stderr).unwrap()
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn a_start_without_an_ip_header_is_called_out(pool: PgPool) {
    let (without, with) = (start_lines(&pool, ""), start_lines(&pool, "x-real-ip"));
    assert!(without.contains("WARN schritt_server: SCHRITT_IP_HEADER ist leer"), "{without}");
    assert!(with.contains("ist nicht frei") && !with.contains("SCHRITT_IP_HEADER"), "{with}");
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn stopping_lets_a_running_request_finish(pool: PgPool) {
    let at = TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap();
    let mut server = serve(&pool, at.to_string(), "x-real-ip").stderr(Stdio::piped()).spawn().unwrap();
    let mut lines = BufReader::new(server.stderr.take().unwrap()).lines();
    assert!(lines.any(|line| line.unwrap().contains("hört auf 127")));

    let mut line = TcpStream::connect(at).unwrap();
    let head = "POST /v1/refresh HTTP/1.1\r\nhost: x\r\nx-real-ip: 203.0.113.1\r\ncontent-type: application/json\r\n";
    write!(line, "{head}content-length: 2\r\nexpect: 100-continue\r\n\r\n").unwrap();
    let mut early = [0; 12];
    line.read_exact(&mut early).unwrap();
    assert_eq!(&early, b"HTTP/1.1 100");

    assert!(Command::new("kill").arg(server.id().to_string()).status().unwrap().success());
    assert!(lines.any(|line| line.unwrap().contains("laufende Anfragen")));
    line.write_all(b"{}").unwrap();
    let mut answer = String::new();
    line.read_to_string(&mut answer).unwrap();
    assert!(answer.contains("HTTP/1.1 4"), "{answer}");
    assert!(answer.contains("cache-control: no-store"), "{answer}");
    assert!(server.wait().unwrap().success());
}

#[sqlx::test(migrator = "db::MIGRATOR")]
async fn the_database_gives_up_on_endless_queries(pool: PgPool) {
    let pool = db::connect(pool.connect_options().to_url_lossy().as_str()).await.unwrap();
    for limit in ["statement_timeout", "idle_in_transaction_session_timeout"] {
        let set: String = sqlx::query_scalar("select current_setting($1)").bind(limit).fetch_one(&pool).await.unwrap();
        assert_eq!(set, "1min", "{limit}");
    }
}
