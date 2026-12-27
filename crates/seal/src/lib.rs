use std::fmt;

use base64::prelude::*;
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};

pub type Master = [u8; 32];

const CROCKFORD: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
const ENVELOPE_V1: u8 = 1;
const NONCE_LEN: usize = 24;
const PAD: usize = 256;

#[derive(Debug, Clone, PartialEq)]
pub struct SealItem {
    pub table: String,
    pub id: String,
    pub deleted: bool,
    pub body: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Opened {
    pub ok: bool,
    pub body: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RecoveryError {
    Typo,
    Format,
}

impl fmt::Display for RecoveryError {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str(match self {
            Self::Typo => "typo",
            Self::Format => "format",
        })
    }
}

impl std::error::Error for RecoveryError {}

pub fn new_master() -> Result<Master, String> {
    random()
}

pub fn recovery_text(master: &Master) -> String {
    let mut bits = master.to_vec();
    let sum = Sha256::digest(master);
    bits.extend([sum[0] >> 4, sum[0] << 4 | sum[1] >> 4, sum[1] << 4 | sum[2] >> 4]);
    let chars: Vec<u8> = bits
        .chunks(5)
        .flat_map(|five| {
            let n = five.iter().fold(0u64, |n, b| n << 8 | u64::from(*b));
            (0..8).rev().map(move |i| CROCKFORD[(n >> (5 * i) & 31) as usize])
        })
        .collect();
    chars.chunks(4).map(|group| String::from_utf8_lossy(group)).collect::<Vec<_>>().join("-")
}

pub fn parse_recovery(text: &str) -> Result<Master, RecoveryError> {
    let digits = text
        .chars()
        .filter(|c| !c.is_whitespace() && *c != '-')
        .map(|c| {
            let c = match c.to_ascii_uppercase() {
                'O' => '0',
                'I' | 'L' => '1',
                c => c,
            };
            CROCKFORD.iter().position(|d| char::from(*d) == c).map(|n| n as u64)
        })
        .collect::<Option<Vec<_>>>()
        .filter(|d| d.len() == 56)
        .ok_or(RecoveryError::Format)?;

    let mut bytes = digits.chunks(8).flat_map(|eight| {
        let n = eight.iter().fold(0, |n, d| n << 5 | d);
        (0..5).rev().map(move |i| (n >> (8 * i)) as u8)
    });
    let master: Master = std::array::from_fn(|_| bytes.next().expect("56 Zeichen sind 35 Bytes"));
    let given = digits.iter().map(|d| CROCKFORD[*d as usize]);
    if recovery_text(&master).bytes().filter(|b| *b != b'-').eq(given) { Ok(master) } else { Err(RecoveryError::Typo) }
}

pub fn key_check(master: &Master) -> String {
    BASE64_STANDARD.encode(mac(&derive(master, "check"), &[b"schritt"]))
}

pub fn table_tag(master: &Master, table: &str) -> String {
    let tag = mac(&derive(master, "index"), &[b"tbl|", table.as_bytes()]);
    format!("~{}", BASE64_URL_SAFE_NO_PAD.encode(&tag[..12]))
}

pub fn key_id(master: &Master, table: &str, parts: &[String]) -> String {
    let hash = mac(&derive(master, "index"), &[b"id|", table.as_bytes(), b"|", parts.join("\u{1f}").as_bytes()]);
    let mut n = u128::from_be_bytes(hash[..16].try_into().expect("16 von 32 Bytes"));
    n = n & !(0xf << 76) | 8 << 76;
    n = n & !(0b11 << 62) | 0b10 << 62;
    let hex = format!("{n:032x}");
    [&hex[..8], &hex[8..12], &hex[12..16], &hex[16..20], &hex[20..]].join("-")
}

pub fn seal_many(master: &Master, items: &[SealItem]) -> Result<Vec<String>, String> {
    let cipher = cipher(master);
    items.iter().map(|row| seal_with(&cipher, random()?, row)).collect()
}

pub fn open_many(master: &Master, items: &[SealItem]) -> Vec<Opened> {
    let cipher = cipher(master);
    items
        .iter()
        .map(|row| match open(&cipher, row) {
            Some(body) => Opened { ok: true, body },
            None => Opened { ok: false, body: String::new() },
        })
        .collect()
}

fn seal_with(cipher: &XChaCha20Poly1305, nonce: [u8; NONCE_LEN], row: &SealItem) -> Result<String, String> {
    let aad = aad(row);
    let mut padded = row.body.clone().into_bytes();
    padded.resize(padded.len().next_multiple_of(PAD), b' ');
    let sealed = cipher
        .encrypt(&XNonce::from(nonce), Payload { msg: &padded, aad: aad.as_bytes() })
        .map_err(|_| format!("{} lässt sich nicht versiegeln", row.table))?;
    Ok(BASE64_STANDARD.encode([&[ENVELOPE_V1], &nonce[..], &sealed].concat()))
}

fn open(cipher: &XChaCha20Poly1305, row: &SealItem) -> Option<String> {
    let envelope = BASE64_STANDARD.decode(&row.body).ok()?;
    let (nonce, sealed) = envelope.strip_prefix(&[ENVELOPE_V1])?.split_first_chunk::<NONCE_LEN>()?;
    let aad = aad(row);
    let plain = cipher.decrypt(&XNonce::from(*nonce), Payload { msg: sealed, aad: aad.as_bytes() }).ok()?;
    Some(String::from_utf8(plain).ok()?.trim_end_matches(' ').to_owned())
}

fn aad(row: &SealItem) -> String {
    format!("schritt/v1|{}|{}|d{}", row.table, row.id, u8::from(row.deleted))
}

fn cipher(master: &Master) -> XChaCha20Poly1305 {
    XChaCha20Poly1305::new(&derive(master, "seal").into())
}

fn derive(master: &Master, purpose: &str) -> [u8; 32] {
    let mut key = [0; 32];
    Hkdf::<Sha256>::new(None, master)
        .expand(format!("schritt/{purpose}/v1").as_bytes(), &mut key)
        .expect("32 Bytes sind für HKDF-SHA256 erlaubt");
    key
}

fn mac(key: &[u8; 32], parts: &[&[u8]]) -> [u8; 32] {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("HMAC nimmt jede Schlüssellänge");
    parts.iter().for_each(|p| mac.update(p));
    mac.finalize().into_bytes().into()
}

fn random<const N: usize>() -> Result<[u8; N], String> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).map_err(|e| format!("Kein Zufall vom Betriebssystem: {e}"))?;
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unhex<const N: usize>(hex: &str) -> [u8; N] {
        std::array::from_fn(|i| u8::from_str_radix(&hex[2 * i..2 * i + 2], 16).unwrap())
    }

    #[derive(serde::Deserialize)]
    struct Sealed {
        table: String,
        id: String,
        deleted: bool,
        nonce: String,
        body: String,
        envelope: String,
    }

    #[test]
    fn fixed_nonce_gives_the_same_envelope_as_python() {
        let vectors: serde_json::Value = serde_json::from_str(include_str!("../fixtures/vectors.json")).unwrap();
        let master = unhex(vectors["master"].as_str().unwrap());
        for purpose in ["seal", "index", "check"] {
            assert_eq!(derive(&master, purpose), unhex(vectors["hkdf"][purpose].as_str().unwrap()), "{purpose}");
        }
        let sealed: Vec<Sealed> = serde_json::from_value(vectors["seal"].clone()).unwrap();
        for s in sealed {
            let row = SealItem { table: s.table, id: s.id, deleted: s.deleted, body: s.body };
            assert_eq!(seal_with(&cipher(&master), unhex(&s.nonce), &row).unwrap(), s.envelope);
        }
    }

    // draft-irtf-cfrg-xchacha, Anhang A.3
    #[test]
    fn xchacha20poly1305_draft_vector() {
        let key: [u8; 32] = std::array::from_fn(|i| 0x80 + i as u8);
        let nonce: [u8; 24] = std::array::from_fn(|i| 0x40 + i as u8);
        let aad: [u8; 12] = unhex("50515253c0c1c2c3c4c5c6c7");
        let msg = b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";
        let expected: [u8; 130] = unhex(concat!(
            "bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb",
            "731c7f1b0b4aa6440bf3a82f4eda7e39ae64c6708c54c216cb96b72e1213b452",
            "2f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff9",
            "21f9664c97637da9768812f615c68b13b52e",
            "c0875924c1c7987947deafd8780acf49"
        ));
        let cipher = XChaCha20Poly1305::new(&key.into());
        let sealed = cipher.encrypt(&XNonce::from(nonce), Payload { msg, aad: &aad }).unwrap();
        assert_eq!(sealed, expected);
    }
}
