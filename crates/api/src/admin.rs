use std::io;

use anyhow::{Context, bail};
use api_types::{PASSWORD_MAX, PASSWORD_MIN};
use db::auth::User;
use db::records;
use qrcode::render::unicode::Dense1x2;
use qrcode::{EcLevel, QrCode};
use sqlx::PgConnection;
use totp_rs::Totp;
use uuid::Uuid;

use crate::auth::{hash_password, new_recovery_code, normalize, recovery_hash};
use crate::{Server, short, totp};

const NO_ACCOUNT: &str = "Zu dieser E-Mail gibt es kein Konto.";

pub trait Prompt {
    fn password(&mut self, label: &str) -> io::Result<String>;
    fn line(&mut self, label: &str) -> io::Result<String>;
    fn say(&mut self, text: &str);
}

pub async fn create_account(server: &Server, ask: &mut impl Prompt, email: &str) -> anyhow::Result<()> {
    if db::auth::has_account(&server.pool).await? {
        bail!("Es gibt schon ein Konto.");
    }
    let email = normalize(email);
    let pw_hash = new_password(ask)?;
    let (totp, step) = new_totp(server, ask, &email)?;
    let (codes, hashes) = new_recovery_codes()?;
    let id = Uuid::new_v4();
    let totp_secret = totp::seal(&server.secret_key, id, &totp)?;
    let user = User { id, email, pw_hash, totp_secret, key_check: None, epoch: Uuid::new_v4(), code_misses: 0 };

    let mut tx = server.pool.begin().await?;
    db::auth::create_user(&mut tx, &user, step).await?;
    db::auth::replace_recovery_codes(&mut tx, id, &hashes).await?;
    tx.commit().await?;
    tracing::info!(konto = short(id), "create-account");
    ask.say("Konto angelegt.");
    show_recovery_codes(ask, &codes);
    Ok(())
}

pub async fn reset_password(server: &Server, ask: &mut impl Prompt, email: &str) -> anyhow::Result<()> {
    find(server, email).await?;
    let pw_hash = new_password(ask)?;
    let mut tx = server.pool.begin().await?;
    let user = lock(&mut tx, email).await?;
    db::auth::set_password(&mut tx, user.id, &pw_hash).await?;
    db::passkey::delete_all(&mut tx, user.id).await?;
    let paired = db::pair::delete_of(&mut tx, user.id).await?;
    db::auth::revoke_all(&mut tx, user.id, server.now()).await?;
    tx.commit().await?;
    tracing::info!(konto = short(user.id), "reset-password");
    ask.say("Neues Passwort gespeichert. Alle Geräte sind abgemeldet, Passkeys gelten nicht mehr.");
    say_unpaired(ask, paired);
    Ok(())
}

pub async fn reset_totp(server: &Server, ask: &mut impl Prompt, email: &str) -> anyhow::Result<()> {
    let user = find(server, email).await?;
    let (totp, step) = new_totp(server, ask, &user.email)?;
    let (codes, hashes) = new_recovery_codes()?;
    let secret = totp::seal(&server.secret_key, user.id, &totp)?;

    let mut tx = server.pool.begin().await?;
    lock(&mut tx, email).await?;
    db::auth::set_totp(&mut tx, user.id, &secret, step).await?;
    db::auth::replace_recovery_codes(&mut tx, user.id, &hashes).await?;
    db::passkey::delete_all(&mut tx, user.id).await?;
    let paired = db::pair::delete_of(&mut tx, user.id).await?;
    db::auth::revoke_all(&mut tx, user.id, server.now()).await?;
    tx.commit().await?;
    tracing::info!(konto = short(user.id), "reset-totp");
    ask.say("Neuer Code eingerichtet. Alle Geräte sind abgemeldet, alte Ersatzcodes und Passkeys gelten nicht mehr.");
    say_unpaired(ask, paired);
    show_recovery_codes(ask, &codes);
    Ok(())
}

pub async fn reset_keys(server: &Server, ask: &mut impl Prompt, email: &str) -> anyhow::Result<()> {
    find(server, email).await?;
    ask.say("Alle Einträge auf dem Server kommen in die Ablage, das Konto beginnt leer.");
    confirm(ask, email)?;
    let mut tx = server.pool.begin().await?;
    let user = lock(&mut tx, email).await?;
    let moved = records::retire(&mut tx, user.id, server.now()).await?;
    let paired = db::pair::delete_of(&mut tx, user.id).await?;
    db::auth::revoke_all(&mut tx, user.id, server.now()).await?;
    tx.commit().await?;
    tracing::info!(konto = short(user.id), moved, "reset-keys");
    ask.say(&format!("{moved} Einträge liegen in der Ablage. Alle Geräte sind abgemeldet."));
    say_unpaired(ask, paired);
    Ok(())
}

pub async fn purge_retired(server: &Server, ask: &mut impl Prompt, email: &str) -> anyhow::Result<()> {
    let user = find(server, email).await?;
    ask.say("Die Ablage wird endgültig gelöscht.");
    confirm(ask, email)?;
    let gone = records::purge_retired(&server.pool, user.id).await?;
    tracing::info!(konto = short(user.id), gone, "purge-retired");
    ask.say(&format!("{gone} Einträge gelöscht."));
    ask.say("In älteren Sicherungen stehen sie womöglich noch.");
    Ok(())
}

pub async fn new_epoch(server: &Server, ask: &mut impl Prompt, email: &str) -> anyhow::Result<()> {
    let mut tx = server.pool.begin().await?;
    let user = lock(&mut tx, email).await?;
    records::new_epoch(&mut tx, user.id).await?;
    db::passkey::delete_all(&mut tx, user.id).await?;
    let paired = db::pair::delete_of(&mut tx, user.id).await?;
    db::auth::revoke_all(&mut tx, user.id, server.now()).await?;
    tx.commit().await?;
    tracing::info!(konto = short(user.id), "new-epoch");
    ask.say("Neue Epoche gesetzt. Alle Geräte sind abgemeldet und gleichen nach der Anmeldung vollständig ab.");
    ask.say(
        "Nach einem Backup gelten auch altes Passwort, altes TOTP-Geheimnis und schon benutzte Ersatzcodes wieder. \
         Wurde seitdem etwas davon geändert, jetzt reset-password und reset-totp aufrufen.",
    );
    ask.say("Passkeys gelten nicht mehr. Den alten im Passwortmanager löschen und in der App einen neuen anlegen.");
    say_unpaired(ask, paired);
    Ok(())
}

fn say_unpaired(ask: &mut impl Prompt, paired: bool) {
    if paired {
        ask.say("„Zu zweit“ ist beendet. Zum Teilen müssen sich beide Handys neu verbinden.");
    }
}

async fn find(server: &Server, email: &str) -> anyhow::Result<User> {
    db::auth::user_by_email(&server.pool, &normalize(email)).await?.context(NO_ACCOUNT)
}

async fn lock(tx: &mut PgConnection, email: &str) -> anyhow::Result<User> {
    db::auth::lock_user(tx, &normalize(email)).await?.context(NO_ACCOUNT)
}

fn confirm(ask: &mut impl Prompt, email: &str) -> anyhow::Result<()> {
    if normalize(&ask.line("Zur Bestätigung die E-Mail eingeben: ")?) != normalize(email) {
        bail!("Die E-Mail stimmt nicht überein. Es wurde nichts geändert.");
    }
    Ok(())
}

fn new_password(ask: &mut impl Prompt) -> anyhow::Result<String> {
    loop {
        let password = ask.password("Neues Passwort: ")?;
        if !(PASSWORD_MIN..=PASSWORD_MAX).contains(&password.len()) {
            ask.say(&format!("Das Passwort braucht {PASSWORD_MIN} bis {PASSWORD_MAX} Bytes, Umlaute zählen doppelt."));
        } else if ask.password("Noch einmal: ")? != password {
            ask.say("Die beiden Eingaben sind verschieden.");
        } else {
            return hash_password(password.as_bytes());
        }
    }
}

fn new_totp(server: &Server, ask: &mut impl Prompt, email: &str) -> anyhow::Result<(Totp, i64)> {
    let totp = totp::new(email)?;
    ask.say(&format!("Geheimnis für die Authenticator-App: {}", totp.secret().to_base32()));
    let url = totp.to_url()?;
    ask.say(&url);
    ask.say(&qr(&url)?);
    loop {
        // manche Apps zeigen ihn als 123 456
        let code = ask.line("Code aus der App: ")?.replace(' ', "");
        if let Some(step) = totp::step(&totp, &code, server.now()) {
            return Ok((totp, step));
        }
        ask.say("Der Code stimmt nicht.");
    }
}

// schwarz auf weiß, manche Scanner lesen ihn im dunklen Terminal sonst nicht
fn qr(url: &str) -> anyhow::Result<String> {
    let code = QrCode::with_error_correction_level(url, EcLevel::L)?.render::<Dense1x2>().build();
    Ok(code.lines().map(|line| format!("\x1b[30;107m{line}\x1b[0m")).collect::<Vec<_>>().join("\n"))
}

fn new_recovery_codes() -> anyhow::Result<(Vec<String>, Vec<Vec<u8>>)> {
    let codes = (0..10).map(|_| new_recovery_code()).collect::<Result<Vec<_>, _>>()?;
    let hashes = codes.iter().map(|code| recovery_hash(code).to_vec()).collect();
    Ok((codes, hashes))
}

fn show_recovery_codes(ask: &mut impl Prompt, codes: &[String]) {
    ask.say("Ersatzcodes, jeder gilt einmal:");
    codes.iter().for_each(|code| ask.say(code));
}
