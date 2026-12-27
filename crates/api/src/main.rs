use std::io::{self, Write};
use std::net::SocketAddr;
use std::path::Path;
use std::process::ExitCode;
use std::sync::Arc;
use std::time::Duration;

use anyhow::Context;
use api::admin::{self, Prompt};
use api::ai::Claude;
use api::config::{ClaudeKey, Config, log_lines};
use api::{Server, router};
use chrono::Utc;
use clap::{Parser, Subcommand};
use sqlx::PgPool;
use tokio::net::TcpListener;
use tokio::signal::unix::{SignalKind, signal};
use tracing_subscriber::EnvFilter;
use tracing_subscriber::util::SubscriberInitExt;

#[derive(Parser)]
#[command(name = "schritt-server")]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Migrationen anwenden und HTTP starten
    Serve,
    /// Das eine Konto anlegen
    CreateAccount { email: String },
    /// Neues Passwort, meldet alle Geräte ab
    ResetPassword { email: String },
    /// Neues TOTP-Geheimnis und neue Ersatzcodes, meldet alle Geräte ab
    ResetTotp { email: String },
    /// Alle Einträge in die Ablage verschieben, wenn der Wiederherstellungsschlüssel verloren ist
    ResetKeys { email: String },
    /// Die Ablage endgültig löschen
    PurgeRetired { email: String },
    /// Nach dem Zurückspielen eines Backups aufrufen
    NewEpoch { email: String },
}

struct Terminal;

impl Prompt for Terminal {
    fn password(&mut self, label: &str) -> io::Result<String> {
        rpassword::prompt_password(label)
    }

    fn line(&mut self, label: &str) -> io::Result<String> {
        print!("{label}");
        io::stdout().flush()?;
        let mut line = String::new();
        match io::stdin().read_line(&mut line)? {
            0 => Err(io::ErrorKind::UnexpectedEof.into()),
            _ => Ok(line.trim().to_owned()),
        }
    }

    fn say(&mut self, text: &str) {
        println!("{text}");
    }
}

#[tokio::main]
async fn main() -> ExitCode {
    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info"));
    log_lines(filter, io::stderr).init();
    match run(Cli::parse().command).await {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("{e:#}");
            ExitCode::FAILURE
        }
    }
}

async fn run(command: Command) -> anyhow::Result<()> {
    let config = Config::from_env()?;
    let pool = db::connect(&config.database_url).await.context("Keine Verbindung zu Postgres")?;
    // Nach dem Zurückspielen läuft new-epoch vor serve, dann ist die Datenbank womöglich älter als das Programm
    db::MIGRATOR.run(&pool).await?;
    let server = Server::new(pool.clone(), config.secret_key, Arc::new(Utc::now), config.ip_header.clone())?;
    let ask = &mut Terminal;
    match command {
        Command::Serve => {
            if config.ip_header.is_none() {
                tracing::warn!("SCHRITT_IP_HEADER ist leer, hinter einem Proxy zählen alle als eine IP");
            }
            if config.passkeys.is_none() {
                tracing::info!("Passkeys aus: SCHRITT_PASSKEY_DOMAIN oder SCHRITT_APP_CERT ist leer");
            }
            let server = server.with_claude(claude(&config.claude_key_file, config.claude_model));
            let server = server.with_passkeys(config.passkeys);
            serve(pool, server, &config.bind).await
        }
        Command::CreateAccount { email } => admin::create_account(&server, ask, &email).await,
        Command::ResetPassword { email } => admin::reset_password(&server, ask, &email).await,
        Command::ResetTotp { email } => admin::reset_totp(&server, ask, &email).await,
        Command::ResetKeys { email } => admin::reset_keys(&server, ask, &email).await,
        Command::PurgeRetired { email } => admin::purge_retired(&server, ask, &email).await,
        Command::NewEpoch { email } => admin::new_epoch(&server, ask, &email).await,
    }
}

fn claude(key_file: &Path, model: String) -> Option<Claude> {
    let opened = ClaudeKey::from_file(key_file).and_then(|key| Ok(Claude::new(key, model)?));
    opened.inspect_err(|e| tracing::warn!("KI-Wege aus: {e:#}")).ok()
}

async fn serve(pool: PgPool, server: Server, bind: &str) -> anyhow::Result<()> {
    tokio::spawn(drop_expired_tokens(pool));
    let listener = TcpListener::bind(bind).await.with_context(|| format!("{bind} ist nicht frei"))?;
    tracing::info!("hört auf {bind}");
    let app = router(Arc::new(server)).into_make_service_with_connect_info::<SocketAddr>();
    let mut stop = signal(SignalKind::terminate())?;
    let stopped = async move {
        stop.recv().await;
        tracing::info!("hört auf, laufende Anfragen werden noch fertig");
    };
    axum::serve(listener, app).with_graceful_shutdown(stopped).await?;
    Ok(())
}

async fn drop_expired_tokens(pool: PgPool) {
    let mut daily = tokio::time::interval(Duration::from_secs(24 * 60 * 60));
    loop {
        daily.tick().await;
        if let Err(e) = db::auth::drop_expired_tokens(&pool, Utc::now()).await {
            tracing::error!("Alte Tokens nicht gelöscht: {e}");
        }
    }
}
