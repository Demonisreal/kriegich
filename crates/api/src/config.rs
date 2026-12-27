use std::path::{Path, PathBuf};
use std::{env, fmt, fs};

use anyhow::{Context, bail};
use axum::http::HeaderName;
use tracing::{Level, Subscriber};
use tracing_subscriber::EnvFilter;
use tracing_subscriber::filter::filter_fn;
use tracing_subscriber::fmt::{MakeWriter, layer};
use tracing_subscriber::layer::SubscriberExt;

use crate::Passkeys;

const CLAUDE_KEY_FILE: &str = "/run/secrets/claude_key";
const CLAUDE_MODEL: &str = "claude-opus-5-6";

pub struct Config {
    pub database_url: String,
    pub bind: String,
    pub secret_key: [u8; 32],
    pub ip_header: Option<HeaderName>,
    pub claude_key_file: PathBuf,
    pub claude_model: String,
    pub passkeys: Option<Passkeys>,
}

pub struct ClaudeKey(pub(crate) String);

impl fmt::Debug for ClaudeKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("ClaudeKey(…)")
    }
}

impl ClaudeKey {
    pub fn from_file(path: &Path) -> anyhow::Result<Self> {
        let key = fs::read_to_string(path).with_context(|| path.display().to_string())?;
        let key = key.trim();
        if key.is_empty() || !key.bytes().all(|b| b.is_ascii_graphic()) {
            bail!("{}: kein Schlüssel darin", path.display());
        }
        Ok(Self(key.to_owned()))
    }
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        Ok(Self {
            database_url: env::var("DATABASE_URL").context("DATABASE_URL fehlt")?,
            bind: env::var("SCHRITT_BIND").unwrap_or_else(|_| "0.0.0.0:8080".into()),
            secret_key: parse_hex("SCHRITT_SECRET_KEY", &env::var("SCHRITT_SECRET_KEY").unwrap_or_default())?,
            ip_header: parse_ip_header(&env::var("SCHRITT_IP_HEADER").unwrap_or_default())?,
            claude_key_file: set("SCHRITT_CLAUDE_KEY_FILE").unwrap_or_else(|| CLAUDE_KEY_FILE.into()).into(),
            claude_model: set("SCHRITT_CLAUDE_MODEL").unwrap_or_else(|| CLAUDE_MODEL.into()),
            passkeys: match (set("SCHRITT_PASSKEY_DOMAIN"), set("SCHRITT_APP_CERT")) {
                (Some(domain), Some(cert)) => Some(Passkeys::new(&domain, &cert)?),
                _ => None,
            },
        })
    }
}

fn set(name: &str) -> Option<String> {
    env::var(name).ok().filter(|v| !v.is_empty())
}

// Fremde Crates schreiben unterhalb von warn ganze Anfragen mit, das darf auch RUST_LOG nicht einschalten
pub fn log_lines<W>(wanted: EnvFilter, to: W) -> impl Subscriber + Send + Sync
where
    W: for<'w> MakeWriter<'w> + Send + Sync + 'static,
{
    let ours = filter_fn(|line| {
        let from = line.target().split("::").next().unwrap_or_default();
        *line.level() <= Level::WARN || ["api", "db", "schritt_server", "sqlx"].contains(&from)
    });
    tracing_subscriber::registry().with(wanted).with(ours).with(layer().with_ansi(false).with_writer(to))
}

pub fn parse_hex(name: &str, hex: &str) -> anyhow::Result<[u8; 32]> {
    if hex.len() != 64 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        bail!("{name} muss 64 Hex-Zeichen haben");
    }
    let mut bytes = [0; 32];
    for (i, byte) in bytes.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&hex[2 * i..2 * i + 2], 16)?;
    }
    Ok(bytes)
}

fn parse_ip_header(name: &str) -> anyhow::Result<Option<HeaderName>> {
    if name.is_empty() {
        return Ok(None);
    }
    Ok(Some(name.parse().context("SCHRITT_IP_HEADER ist kein Header-Name")?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn key_needs_64_hex_digits() {
        assert_eq!(parse_hex("SCHRITT_SECRET_KEY", &"0f".repeat(32)).unwrap(), [15; 32]);
        for wrong in ["", "ersetzen-durch-64-hex-zeichen", &"0f".repeat(31), &"zz".repeat(32), &"ä".repeat(32)] {
            let why = parse_hex("SCHRITT_SECRET_KEY", wrong).unwrap_err().to_string();
            assert_eq!(why, "SCHRITT_SECRET_KEY muss 64 Hex-Zeichen haben");
        }
    }

    #[test]
    fn claude_key_never_shows() {
        let path = env::temp_dir().join(format!("schritt-key-{}", uuid::Uuid::new_v4()));
        assert!(ClaudeKey::from_file(&path).is_err());
        fs::write(&path, "sk-ant-nur-ein-beispiel\n").unwrap();
        let key = ClaudeKey::from_file(&path).unwrap();
        assert_eq!((key.0.as_str(), format!("{key:?} {key:#?}").contains("sk-")), ("sk-ant-nur-ein-beispiel", false));
        for broken in ["", " \n", "sk-ant-zwei\nsk-ant-zeilen", "sk-ant-ä"] {
            fs::write(&path, broken).unwrap();
            let why = format!("{:#}", ClaudeKey::from_file(&path).unwrap_err());
            assert!(why.ends_with("kein Schlüssel darin") && !why.contains("sk-"), "{why}");
        }
        fs::remove_file(&path).unwrap();
    }

    #[test]
    fn ip_header_is_off_unless_named() {
        assert_eq!(parse_ip_header("").unwrap(), None);
        assert_eq!(parse_ip_header("X-Real-IP").unwrap().unwrap(), "x-real-ip");
        assert!(parse_ip_header("x real ip").is_err());
    }
}
