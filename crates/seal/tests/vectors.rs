use base64::prelude::*;
use seal::*;
use serde::Deserialize;

#[derive(Deserialize)]
struct Vectors {
    master: String,
    key_check: String,
    table_tag: Vec<Tag>,
    key_id: Vec<KeyId>,
    seal: Vec<Sealed>,
    recovery: Recovery,
}

#[derive(Deserialize)]
struct Tag {
    table: String,
    tag: String,
}

#[derive(Deserialize)]
struct KeyId {
    table: String,
    parts: Vec<String>,
    id: String,
}

#[derive(Deserialize)]
struct Sealed {
    table: String,
    id: String,
    deleted: bool,
    body: String,
    envelope: String,
}

#[derive(Deserialize)]
struct Recovery {
    text: String,
    typos: Vec<Typo>,
}

#[derive(Deserialize)]
struct Typo {
    text: String,
    error: String,
}

fn vectors() -> (Master, Vectors) {
    let v: Vectors = serde_json::from_str(include_str!("../fixtures/vectors.json")).unwrap();
    let master = std::array::from_fn(|i| u8::from_str_radix(&v.master[2 * i..2 * i + 2], 16).unwrap());
    (master, v)
}

fn row(body: &str) -> SealItem {
    SealItem {
        table: "tasks".into(),
        id: "01976f2e-5b10-7c3d-a1b2-c3d4e5f60718".into(),
        deleted: false,
        body: body.into(),
    }
}

fn opens(master: &Master, sealed: SealItem) -> bool {
    open_many(master, &[sealed])[0].ok
}

#[test]
fn ids_tags_and_key_check() {
    let (master, v) = vectors();
    assert_eq!(key_check(&master), v.key_check);
    for t in v.table_tag {
        assert_eq!(table_tag(&master, &t.table), t.tag);
        assert_eq!(t.tag.len(), 17);
    }
    for k in v.key_id {
        assert_eq!(key_id(&master, &k.table, &k.parts), k.id, "{}", k.table);
        assert_eq!(&k.id[14..15], "8");
    }
}

#[test]
fn envelopes_open() {
    let (master, v) = vectors();
    for s in v.seal {
        let item = SealItem { table: s.table, id: s.id, deleted: s.deleted, body: s.envelope };
        assert_eq!(open_many(&master, &[item]), [Opened { ok: true, body: s.body }]);
    }
}

#[test]
fn recovery_text_and_typos() {
    let (master, v) = vectors();
    let text = &v.recovery.text;
    assert_eq!(&recovery_text(&master), text);
    assert_eq!(parse_recovery(text), Ok(master));
    assert_eq!(parse_recovery(&text.to_lowercase().replace('-', " ")), Ok(master));
    let lookalikes = text.replace('0', "O").replacen('1', "I", 1).replace('1', "l");
    assert_ne!(&lookalikes, text);
    assert_eq!(parse_recovery(&lookalikes), Ok(master));
    for t in v.recovery.typos {
        assert_eq!(parse_recovery(&t.text).unwrap_err().to_string(), t.error, "{}", t.text);
    }
}

#[test]
fn seals_and_opens_in_order() {
    let master = new_master().unwrap();
    let rows = ["{}", "{\"title\":\"Müll\"}", ""].map(row);
    let sealed = seal_many(&master, &rows).unwrap();
    let opened = open_many(&master, &sealed.iter().map(|s| row(s)).collect::<Vec<_>>());
    assert!(opened.iter().all(|o| o.ok));
    assert!(opened.iter().zip(&rows).all(|(o, r)| o.body == r.body));
    assert_ne!(seal_many(&master, &rows).unwrap(), sealed);
}

#[test]
fn length_shows_only_steps_of_256_bytes() {
    let master = new_master().unwrap();
    let note = |len: usize| row(&format!("{{\"note\":\"{}  \"}}", "x".repeat(len - 13)));
    let rows = [row("{}"), note(13), note(256), note(257), note(65_280)];
    let sealed = seal_many(&master, &rows).unwrap();
    let steps: Vec<_> = sealed.iter().map(|s| (BASE64_STANDARD.decode(s).unwrap().len() - 41) as f64 / 256.0).collect();
    assert_eq!(steps, [1.0, 1.0, 1.0, 2.0, 255.0]);
    let opened = open_many(&master, &sealed.iter().map(|s| row(s)).collect::<Vec<_>>());
    assert!(opened.iter().zip(&rows).all(|(o, r)| o.ok && o.body == r.body));
}

#[test]
fn every_change_to_the_envelope_or_its_place_is_noticed() {
    let master = new_master().unwrap();
    let envelope = seal_many(&master, &[row("{\"title\":\"Wäsche\"}")]).unwrap().remove(0);
    assert!(opens(&master, row(&envelope)));

    assert!(!opens(&master, SealItem { table: "meds".into(), ..row(&envelope) }));
    assert!(!opens(&master, SealItem { id: "01976f2e-5b10-7c3d-a1b2-c3d4e5f60719".into(), ..row(&envelope) }));
    assert!(!opens(&master, SealItem { deleted: true, ..row(&envelope) }));
    assert!(!opens(&new_master().unwrap(), row(&envelope)));
    for broken in ["", "AQ==", "kein base64", &envelope[..envelope.len() - 4]] {
        assert!(!opens(&master, row(broken)), "{broken}");
    }

    // Je ein Zeichen aus Fassung, Nonce, Chiffrat und Tag
    for at in [0, 10, 40, envelope.len() - 6] {
        let mut chars = envelope.clone().into_bytes();
        chars[at] = if chars[at] == b'A' { b'B' } else { b'A' };
        assert!(!opens(&master, row(&String::from_utf8(chars).unwrap())), "Zeichen {at}");
    }
}

#[test]
fn two_masters_never_share_ids() {
    let parts = ["2026-12-09".to_string()];
    let (a, b) = (new_master().unwrap(), new_master().unwrap());
    assert_ne!(key_id(&a, "moods", &parts), key_id(&b, "moods", &parts));
    assert_ne!(table_tag(&a, "moods"), table_tag(&b, "moods"));
    assert_ne!(key_check(&a), key_check(&b));
}
