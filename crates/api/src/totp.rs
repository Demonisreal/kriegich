use anyhow::{Context, anyhow};
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use chrono::{DateTime, Utc};
use totp_rs::{Builder, Totp};
use uuid::Uuid;

use crate::random;

const NONCE_LEN: usize = 24;

pub fn new(email: &str) -> anyhow::Result<Totp> {
    let secret: [u8; 20] = random()?;
    build(secret.to_vec(), email)
}

fn build(secret: Vec<u8>, email: &str) -> anyhow::Result<Totp> {
    Ok(Builder::new().with_secret(secret).with_account_name(email).with_issuer(Some("Kriegich")).build()?)
}

pub fn step(totp: &Totp, code: &str, now: DateTime<Utc>) -> Option<i64> {
    totp.check(code, now.timestamp() as u64).map(|step| step as i64)
}

pub fn seal(key: &[u8; 32], user: Uuid, totp: &Totp) -> anyhow::Result<Vec<u8>> {
    let nonce: [u8; NONCE_LEN] = random()?;
    let sealed = XChaCha20Poly1305::new(key.into())
        .encrypt(&XNonce::from(nonce), Payload { msg: totp.secret().as_ref(), aad: user.as_bytes() })
        .map_err(|_| anyhow!("TOTP-Geheimnis lässt sich nicht verschlüsseln"))?;
    Ok([&nonce[..], &sealed].concat())
}

pub fn open(key: &[u8; 32], user: Uuid, email: &str, sealed: &[u8]) -> anyhow::Result<Totp> {
    let (nonce, cipher) = sealed.split_first_chunk::<NONCE_LEN>().context("TOTP-Geheimnis ist zu kurz")?;
    let secret = XChaCha20Poly1305::new(key.into())
        .decrypt(&XNonce::from(*nonce), Payload { msg: cipher, aad: user.as_bytes() })
        .map_err(|_| anyhow!("SCHRITT_SECRET_KEY passt nicht zum gespeicherten TOTP-Geheimnis"))?;
    build(secret, email)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn secret_opens_only_for_its_account_and_key() {
        let (user, totp) = (Uuid::new_v4(), new("test@example.org").unwrap());
        let sealed = seal(&[7; 32], user, &totp).unwrap();
        let opened = open(&[7; 32], user, "test@example.org", &sealed).unwrap();
        assert_eq!(opened.secret().as_ref(), totp.secret().as_ref());
        assert!(open(&[7; 32], Uuid::new_v4(), "test@example.org", &sealed).is_err());
        assert!(open(&[8; 32], user, "test@example.org", &sealed).is_err());
    }
}
