use domain::receipt;

use crate::api::tasks::parse_day;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum LineKind {
    Goods,
    Deposit,
    DepositReturn,
    Discount,
    Other,
}

/// Eine Zeile, wie der Server sie gelesen hat. `for_line` zählt ab 0.
pub struct ScanLine {
    pub raw: String,
    pub kind: LineKind,
    pub qty: Option<i64>,
    pub unit_cents: Option<i64>,
    pub weight_g: Option<i64>,
    pub cents: i64,
    pub for_line: Option<i64>,
    pub guess: Option<String>,
    pub household: bool,
}

/// `for_line` ist der Platz in dieser Liste. `key` ist der Bon-Name, unter dem gelernt wird.
pub struct SettledLine {
    pub raw: String,
    pub key: String,
    pub kind: LineKind,
    pub packs: u32,
    pub weight_g: Option<u32>,
    pub cents: i64,
    pub for_line: Option<u32>,
    pub guess: Option<String>,
    pub household: bool,
    pub check: bool,
}

pub struct LearnedName {
    pub shop_key: String,
    pub raw_key: String,
    pub grocery_id: Option<String>,
    pub skip: bool,
}

pub struct KnownGrocery {
    pub id: String,
    pub name: String,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum MatchKind {
    Known,
    Skip,
    Suggest,
    None,
}

/// `ids` bei `Known` genau eine, bei `Suggest` bis zu drei, sonst leer.
pub struct LineMatch {
    pub kind: MatchKind,
    pub ids: Vec<String>,
}

pub struct ReceiptHead {
    pub shop_key: String,
    pub day: String,
    pub time_min: Option<u16>,
    pub number: Option<String>,
    pub total_cents: i64,
}

pub struct SavedReceipt {
    pub id: String,
    pub head: ReceiptHead,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum SeenKind {
    Same,
    Maybe,
    New,
}

pub struct Seen {
    pub kind: SeenKind,
    pub id: Option<String>,
}

pub struct BoughtLine {
    pub position: u32,
    pub grocery_id: String,
}

pub struct Ticked {
    pub id: String,
    pub grocery_id: String,
    pub day: String,
    pub linked: bool,
}

/// Ohne `purchase_id` ist es ein neuer Kauf.
pub struct Booking {
    pub position: u32,
    pub purchase_id: Option<String>,
    pub day: String,
}

/// `printed` ist falsch, wenn auf dem Bon kein brauchbarer Tag stand.
pub struct ReceiptDay {
    pub day: String,
    pub printed: bool,
}

pub(crate) fn to_line_kind(kind: LineKind) -> receipt::LineKind {
    match kind {
        LineKind::Goods => receipt::LineKind::Goods,
        LineKind::Deposit => receipt::LineKind::Deposit,
        LineKind::DepositReturn => receipt::LineKind::DepositReturn,
        LineKind::Discount => receipt::LineKind::Discount,
        LineKind::Other => receipt::LineKind::Other,
    }
}

fn from_line_kind(kind: receipt::LineKind) -> LineKind {
    match kind {
        receipt::LineKind::Goods => LineKind::Goods,
        receipt::LineKind::Deposit => LineKind::Deposit,
        receipt::LineKind::DepositReturn => LineKind::DepositReturn,
        receipt::LineKind::Discount => LineKind::Discount,
        receipt::LineKind::Other => LineKind::Other,
    }
}

fn to_head(head: ReceiptHead) -> Result<receipt::ReceiptHead, String> {
    Ok(receipt::ReceiptHead {
        shop_key: head.shop_key,
        day: parse_day(&head.day)?,
        time_min: head.time_min,
        number: head.number,
        total_cents: head.total_cents,
    })
}

#[flutter_rust_bridge::frb(sync)]
pub fn shop_key(shop: String) -> String {
    receipt::shop_key(&shop)
}

/// Nur zum Anzeigen, gelernt wird unter `SettledLine.key`.
#[flutter_rust_bridge::frb(sync)]
pub fn receipt_title(raw: String, cents: i64) -> String {
    receipt::title(&raw, cents)
}

#[flutter_rust_bridge::frb(sync)]
pub fn receipt_settle(lines: Vec<ScanLine>) -> Vec<SettledLine> {
    let scanned: Vec<_> = lines
        .into_iter()
        .map(|l| receipt::ScanLine {
            raw: l.raw,
            kind: to_line_kind(l.kind),
            qty: l.qty,
            unit_cents: l.unit_cents,
            weight_g: l.weight_g,
            cents: l.cents,
            for_line: l.for_line,
            guess: l.guess,
            household: l.household,
        })
        .collect();
    receipt::settle(&scanned)
        .into_iter()
        .map(|l| SettledLine {
            key: receipt::raw_key(&l.raw, l.cents),
            raw: l.raw,
            kind: from_line_kind(l.kind),
            packs: l.packs,
            weight_g: l.weight_g,
            cents: l.cents,
            for_line: l.for_line.map(|n| n as u32),
            guess: l.guess,
            household: l.household,
            check: l.check,
        })
        .collect()
}

/// Über null fehlt etwas zur gedruckten Summe, unter null ist es zu viel.
#[flutter_rust_bridge::frb(sync)]
pub fn receipt_diff(cents: Vec<i64>, total: i64) -> i64 {
    receipt::balance(&cents, total).diff
}

/// Je Bon-Name aus `keys` ein Treffer, in derselben Reihenfolge.
#[flutter_rust_bridge::frb(sync)]
pub fn receipt_match(
    keys: Vec<String>,
    shop_key: String,
    names: Vec<LearnedName>,
    groceries: Vec<KnownGrocery>,
) -> Vec<LineMatch> {
    let names: Vec<_> = names
        .into_iter()
        .map(|n| receipt::LearnedName {
            shop_key: n.shop_key,
            raw_key: n.raw_key,
            grocery_id: n.grocery_id,
            skip: n.skip,
        })
        .collect();
    let groceries: Vec<_> = groceries.into_iter().map(|g| receipt::Grocery { id: g.id, name: g.name }).collect();
    keys.iter()
        .map(|key| match receipt::match_line(key, &shop_key, &names, &groceries) {
            receipt::LineMatch::Known(id) => LineMatch { kind: MatchKind::Known, ids: vec![id] },
            receipt::LineMatch::Skip => LineMatch { kind: MatchKind::Skip, ids: vec![] },
            receipt::LineMatch::Suggest(ids) => LineMatch { kind: MatchKind::Suggest, ids },
            receipt::LineMatch::None => LineMatch { kind: MatchKind::None, ids: vec![] },
        })
        .collect()
}

#[flutter_rust_bridge::frb(sync)]
pub fn receipt_seen(head: ReceiptHead, saved: Vec<SavedReceipt>) -> Result<Seen, String> {
    let saved = saved
        .into_iter()
        .map(|s| Ok(receipt::SavedReceipt { id: s.id, head: to_head(s.head)? }))
        .collect::<Result<Vec<_>, String>>()?;
    Ok(match receipt::same_receipt(&to_head(head)?, &saved) {
        receipt::Seen::Same(id) => Seen { kind: SeenKind::Same, id: Some(id) },
        receipt::Seen::Maybe(id) => Seen { kind: SeenKind::Maybe, id: Some(id) },
        receipt::Seen::New => Seen { kind: SeenKind::New, id: None },
    })
}

/// `taken` ist der Kalendertag des Fotos, danach kann der Bon nicht gedruckt sein.
#[flutter_rust_bridge::frb(sync)]
pub fn receipt_day(printed: Option<String>, taken: String) -> Result<ReceiptDay, String> {
    let taken = parse_day(&taken)?;
    let printed = printed.and_then(|day| parse_day(&day).ok()).filter(|day| *day <= taken);
    Ok(ReceiptDay { day: printed.unwrap_or(taken).to_string(), printed: printed.is_some() })
}

/// `day` ist der Kalendertag auf dem Bon, gebucht wird am App-Tag. `lines` nur Waren mit Lebensmittel.
#[flutter_rust_bridge::frb(sync)]
pub fn receipt_bookings(
    lines: Vec<BoughtLine>,
    ticked: Vec<Ticked>,
    day: String,
    time_min: Option<u16>,
    day_start_min: u16,
) -> Result<Vec<Booking>, String> {
    let lines: Vec<_> = lines
        .into_iter()
        .map(|l| receipt::BoughtLine { position: l.position as usize, grocery_id: l.grocery_id })
        .collect();
    let ticked = ticked
        .into_iter()
        .map(|t| Ok(receipt::Ticked { id: t.id, grocery_id: t.grocery_id, day: parse_day(&t.day)?, linked: t.linked }))
        .collect::<Result<Vec<_>, String>>()?;
    let day = receipt::app_day(parse_day(&day)?, time_min, day_start_min);
    Ok(receipt::link_purchases(&lines, &ticked, day)
        .into_iter()
        .map(|b| Booking { position: b.position as u32, purchase_id: b.purchase_id, day: b.day.to_string() })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(raw: &str, kind: LineKind, cents: i64) -> ScanLine {
        ScanLine {
            raw: raw.into(),
            kind,
            qty: None,
            unit_cents: None,
            weight_g: None,
            cents,
            for_line: None,
            guess: None,
            household: false,
        }
    }

    #[test]
    fn leere_zeile_faellt_weg_und_pfand_findet_sein_getraenk() {
        let mut deposit = line("PFAND 0,25", LineKind::Deposit, 25);
        deposit.for_line = Some(1);
        let settled =
            receipt_settle(vec![line("", LineKind::Other, 0), line("COLA 1,25L", LineKind::Goods, 149), deposit]);
        assert_eq!(settled.len(), 2);
        assert_eq!((settled[1].kind, settled[1].for_line), (LineKind::Deposit, Some(0)));
        assert_eq!(receipt_diff(settled.iter().map(|l| l.cents).collect(), 200), 26);
    }

    #[test]
    fn gelernt_vorgeschlagen_und_uebergangen() {
        let learned = |raw: &str, id: Option<&str>| LearnedName {
            shop_key: "REWE".into(),
            raw_key: raw.into(),
            grocery_id: id.map(String::from),
            skip: id.is_none(),
        };
        let seen = receipt_match(
            vec!["KAFFEE GEM".into(), "TRAGETASCHE".into(), "HACKFL GEM".into(), "XY".into()],
            "REWE".into(),
            vec![learned("KAFFEE GEM", Some("k")), learned("TRAGETASCHE", None)],
            vec![
                KnownGrocery { id: "k".into(), name: "Kaffee".into() },
                KnownGrocery { id: "h".into(), name: "Hackfleisch gemischt".into() },
            ],
        );
        assert_eq!(
            seen.iter().map(|m| (m.kind, m.ids.join(","))).collect::<Vec<_>>(),
            [
                (MatchKind::Known, "k".into()),
                (MatchKind::Skip, String::new()),
                (MatchKind::Suggest, "h".into()),
                (MatchKind::None, String::new()),
            ]
        );
    }

    #[test]
    fn tag_auf_dem_bon_oder_der_vom_foto() {
        let day = |printed: Option<&str>| {
            let seen = receipt_day(printed.map(String::from), "2026-12-22".into()).unwrap();
            (seen.day, seen.printed)
        };
        assert_eq!(day(Some("2026-12-21")), ("2026-12-21".into(), true));
        assert_eq!(day(Some("2062-12-21")), ("2026-12-22".into(), false));
        assert_eq!(day(Some("21.12.26")), ("2026-12-22".into(), false));
        assert_eq!(day(None), ("2026-12-22".into(), false));
    }

    #[test]
    fn haken_vom_selben_app_tag_wird_verbunden() {
        let booked = receipt_bookings(
            vec![
                BoughtLine { position: 0, grocery_id: "k".into() },
                BoughtLine { position: 3, grocery_id: "m".into() },
            ],
            vec![Ticked { id: "kauf".into(), grocery_id: "k".into(), day: "2026-12-20".into(), linked: false }],
            "2026-12-22".into(),
            Some(30),
            240,
        )
        .unwrap();
        assert_eq!((booked[0].purchase_id.as_deref(), booked[0].day.as_str()), (Some("kauf"), "2026-12-20"));
        assert_eq!((booked[1].purchase_id.as_deref(), booked[1].day.as_str()), (None, "2026-12-21"));
    }

    #[test]
    fn derselbe_bon() {
        let head = |time_min| ReceiptHead {
            shop_key: "REWE".into(),
            day: "2026-12-21".into(),
            time_min,
            number: None,
            total_cents: 3417,
        };
        let seen = |new, old| {
            let seen = receipt_seen(head(new), vec![SavedReceipt { id: "a".into(), head: head(old) }]).unwrap();
            (seen.kind, seen.id)
        };
        assert_eq!(seen(Some(1062), Some(1062)), (SeenKind::Same, Some("a".into())));
        assert_eq!(seen(None, Some(1062)), (SeenKind::Maybe, Some("a".into())));
        assert_eq!(seen(Some(600), Some(1062)), (SeenKind::New, None));
    }
}
