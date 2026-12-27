use seal::*;

const ID: &str = "6c1f0e5a-3b7d-8c42-9e10-5d2a7b8c9f01";
const KEY: Master = [7; 32];

// So setzt domain::pair::sealed_id die ID zusammen
fn row(version: u64, deleted: bool, body: &str) -> SealItem {
    SealItem { table: "pair".into(), id: format!("{ID}:{version}"), deleted, body: body.into() }
}

fn opens(key: &Master, version: u64, deleted: bool, envelope: &str) -> Option<String> {
    let opened = open_many(key, &[row(version, deleted, envelope)]).remove(0);
    opened.ok.then_some(opened.body)
}

#[test]
fn an_old_envelope_does_not_open_as_a_new_version() {
    let old = seal_many(&KEY, &[row(1, false, r#"{"v":1}"#)]).unwrap().remove(0);
    assert_eq!(opens(&KEY, 1, false, &old).as_deref(), Some(r#"{"v":1}"#));
    assert_eq!(opens(&KEY, 2, false, &old), None);
    assert_eq!(opens(&KEY, 1, true, &old), None);
    assert_eq!(opens(&[8; 32], 1, false, &old), None);
}

#[test]
fn a_deletion_is_empty_but_still_sealed() {
    let gone = seal_many(&KEY, &[row(3, true, "")]).unwrap().remove(0);
    assert_eq!(gone.len(), 56);
    assert_eq!(opens(&KEY, 3, true, &gone).as_deref(), Some(""));
    assert_eq!(opens(&KEY, 3, false, &gone), None);
    assert_eq!(opens(&KEY, 4, true, &gone), None);
}
