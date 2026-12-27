use seal::Master;

/// `body` ist beim Versiegeln der Klartext, beim Öffnen der Umschlag in Base64.
pub struct SealItem {
    pub table: String,
    pub id: String,
    pub deleted: bool,
    pub body: String,
}

/// `ok` ist falsch bei verändertem Umschlag oder anderem Hauptschlüssel.
pub struct Opened {
    pub ok: bool,
    pub body: String,
}

#[flutter_rust_bridge::frb(sync)]
pub fn new_master() -> Result<Vec<u8>, String> {
    Ok(seal::new_master()?.to_vec())
}

/// 14 Vierergruppen mit Bindestrich.
#[flutter_rust_bridge::frb(sync)]
pub fn recovery_text(master: Vec<u8>) -> Result<String, String> {
    Ok(seal::recovery_text(&key(&master)?))
}

/// Der Fehler heißt `typo` oder `format`.
#[flutter_rust_bridge::frb(sync)]
pub fn parse_recovery(text: String) -> Result<Vec<u8>, String> {
    seal::parse_recovery(&text).map(|master| master.to_vec()).map_err(|e| e.to_string())
}

#[flutter_rust_bridge::frb(sync)]
pub fn key_check(master: Vec<u8>) -> Result<String, String> {
    Ok(seal::key_check(&key(&master)?))
}

#[flutter_rust_bridge::frb(sync)]
pub fn table_tag(master: Vec<u8>, table: String) -> Result<String, String> {
    Ok(seal::table_tag(&key(&master)?, &table))
}

#[flutter_rust_bridge::frb(sync)]
pub fn key_id(master: Vec<u8>, table: String, parts: Vec<String>) -> Result<String, String> {
    Ok(seal::key_id(&key(&master)?, &table, &parts))
}

pub fn seal_many(master: Vec<u8>, items: Vec<SealItem>) -> Result<Vec<String>, String> {
    seal::seal_many(&key(&master)?, &rows(items))
}

pub fn open_many(master: Vec<u8>, items: Vec<SealItem>) -> Result<Vec<Opened>, String> {
    let opened = seal::open_many(&key(&master)?, &rows(items));
    Ok(opened.into_iter().map(|o| Opened { ok: o.ok, body: o.body }).collect())
}

// Aus einem Slice, denn der Fehler von Vec trägt die Bytes in sich
fn key(master: &[u8]) -> Result<Master, String> {
    master.try_into().map_err(|_| format!("Hauptschlüssel mit {} statt 32 Bytes", master.len()))
}

fn rows(items: Vec<SealItem>) -> Vec<seal::SealItem> {
    items
        .into_iter()
        .map(|row| seal::SealItem { table: row.table, id: row.id, deleted: row.deleted, body: row.body })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(body: &str) -> SealItem {
        SealItem { table: "tasks".into(), id: "a".into(), deleted: false, body: body.into() }
    }

    #[test]
    fn falsche_laenge_ist_ein_fehler_ohne_die_bytes() {
        for master in [vec![], vec![211; 31], vec![211; 33]] {
            let text = format!("Hauptschlüssel mit {} statt 32 Bytes", master.len());
            assert_eq!(key_check(master.clone()), Err(text.clone()));
            assert_eq!(seal_many(master.clone(), vec![row("{}")]), Err(text.clone()));
            assert_eq!(open_many(master, vec![row("")]).err(), Some(text));
        }
    }

    #[test]
    fn hin_und_zurueck() {
        let master = new_master().unwrap();
        assert_eq!(parse_recovery(recovery_text(master.clone()).unwrap()), Ok(master.clone()));
        let sealed = seal_many(master.clone(), vec![row(r#"{"title":"Wäsche"}"#)]).unwrap();
        let opened = open_many(master, vec![row(&sealed[0]), row("AQID")]).unwrap();
        assert_eq!((opened[0].ok, opened[0].body.as_str()), (true, r#"{"title":"Wäsche"}"#));
        assert_eq!((opened[1].ok, opened[1].body.as_str()), (false, ""));
    }
}
