use domain::pair::{self, Shared};

use super::tasks::parse_day;
use super::food::{FoodUnit, unit_in, unit_out};

pub struct PairItem {
    pub name: String,
    pub amount: Option<f32>,
    pub unit: Option<FoodUnit>,
    pub done: bool,
    pub household: bool,
}

/// `Newer` kommt von einer neueren Fassung und bleibt unberührt, `Broken` ist nicht zu lesen.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum PairRead {
    Item,
    Other,
    Newer,
    Broken,
}

/// `body` ist so geschrieben, wie diese Fassung es selbst täte, `item` gibt es nur bei der Einkaufsliste.
pub struct PairBody {
    pub read: PairRead,
    pub body: String,
    pub item: Option<PairItem>,
}

pub struct OpenItem {
    pub id: String,
    pub item: PairItem,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Arrived {
    Link,
    New,
    Later,
    Skip,
}

/// `id` ist bei `Link` die eigene Zeile.
pub struct Arrival {
    pub to: Arrived,
    pub id: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum TheirTick {
    Buy,
    Enough,
    Nothing,
}

pub struct PairBuy {
    pub id: String,
    pub day: String,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Reopen {
    SameRow,
    Unbuy,
    NewRow,
}

fn shared(item: PairItem) -> Option<pair::Item> {
    pair::Item::new(&item.name, item.amount, item.unit.map(unit_in), item.done, item.household)
}

fn readable(body: &str) -> Result<Shared, String> {
    pair::read(body).map_err(|e| format!("Stand nicht lesbar: {e:?}"))
}

#[flutter_rust_bridge::frb(sync)]
pub fn pair_max_rows() -> u32 {
    pair::MAX_ROWS as u32
}

#[flutter_rust_bridge::frb(sync)]
pub fn pair_max_tries() -> u32 {
    pair::MAX_TRIES
}

/// So geht eine Zeile hinaus; ohne lesbaren Namen nichts.
#[flutter_rust_bridge::frb(sync)]
pub fn pair_item_body(item: PairItem) -> Option<String> {
    shared(item).map(|item| pair::write(&Shared::Item(item)))
}

#[flutter_rust_bridge::frb(sync)]
pub fn pair_read(body: String) -> PairBody {
    match pair::read(&body) {
        Ok(known) => {
            let body = pair::write(&known);
            match known {
                Shared::Item(i) => PairBody {
                    read: PairRead::Item,
                    body,
                    item: Some(PairItem {
                        name: i.name,
                        amount: i.amount,
                        unit: i.unit.map(unit_out),
                        done: i.done,
                        household: i.household,
                    }),
                },
                Shared::Task(_) | Shared::Goal(_) | Shared::Step(_) => {
                    PairBody { read: PairRead::Other, body, item: None }
                }
            }
        }
        Err(pair::Unread::Newer) => PairBody { read: PairRead::Newer, body, item: None },
        Err(pair::Unread::Broken) => PairBody { read: PairRead::Broken, body, item: None },
    }
}

/// Woraus `key_id` mit dem Paar-Schlüssel und der Tabelle `item` die ID macht.
#[flutter_rust_bridge::frb(sync)]
pub fn pair_id_parts(item: PairItem) -> Option<Vec<String>> {
    shared(item).map(|item| pair::id_parts(&item).to_vec())
}

#[flutter_rust_bridge::frb(sync)]
pub fn pair_table() -> String {
    pair::TABLE.into()
}

#[flutter_rust_bridge::frb(sync)]
pub fn pair_sealed_id(id: String, version: i64) -> String {
    pair::sealed_id(&id, version as u64)
}

/// Ohne Text heißt: gelöscht oder noch nie da gewesen.
#[flutter_rust_bridge::frb(sync)]
pub fn pair_merge(base: Option<String>, mine: Option<String>, theirs: Option<String>) -> Result<Option<String>, String> {
    let open = |body: Option<String>| body.as_deref().map(readable).transpose();
    let (base, mine, theirs) = (open(base)?, open(mine)?, open(theirs)?);
    Ok(pair::merge(base.as_ref(), mine.as_ref(), theirs.as_ref()).as_ref().map(pair::write))
}

#[flutter_rust_bridge::frb(sync)]
pub fn pair_arrive(theirs: PairItem, open: Vec<OpenItem>, together: u32) -> Arrival {
    let Some(theirs) = shared(theirs) else {
        return Arrival { to: Arrived::Skip, id: None };
    };
    let open: Vec<_> = open.into_iter().filter_map(|own| Some((own.id, shared(own.item)?))).collect();
    let (to, id) = match pair::arrive(&theirs, &open, together as usize) {
        pair::Arrival::Link(id) => (Arrived::Link, Some(id)),
        pair::Arrival::New => (Arrived::New, None),
        pair::Arrival::Later => (Arrived::Later, None),
        pair::Arrival::Skip => (Arrived::Skip, None),
    };
    Arrival { to, id }
}

#[flutter_rust_bridge::frb(sync)]
pub fn pair_their_tick(same_home: bool, back_soon: bool) -> TheirTick {
    match pair::their_tick(same_home, back_soon) {
        pair::TheirTick::Buy => TheirTick::Buy,
        pair::TheirTick::Enough => TheirTick::Enough,
        pair::TheirTick::Nothing => TheirTick::Nothing,
    }
}

#[flutter_rust_bridge::frb(sync)]
pub fn pair_reopen(buys: Vec<PairBuy>, their_buy: Option<String>, today: String) -> Result<Reopen, String> {
    let buys = buys
        .into_iter()
        .map(|buy| Ok(pair::Buy { id: buy.id, day: parse_day(&buy.day)? }))
        .collect::<Result<Vec<_>, String>>()?;
    Ok(match pair::reopen(&buys, their_buy.as_deref(), parse_day(&today)?) {
        pair::Reopen::SameRow => Reopen::SameRow,
        pair::Reopen::Unbuy => Reopen::Unbuy,
        pair::Reopen::NewRow => Reopen::NewRow,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn milk(amount: f32) -> PairItem {
        PairItem { name: "Milch".into(), amount: Some(amount), unit: Some(FoodUnit::Ml), done: false, household: false }
    }

    fn body(amount: f32) -> Option<String> {
        pair_item_body(milk(amount))
    }

    #[test]
    fn die_groessere_menge_gilt() {
        assert_eq!(pair_merge(body(1000.0), body(2000.0), body(3000.0)), Ok(body(3000.0)));
        assert_eq!(pair_merge(None, None, body(1000.0)), Ok(body(1000.0)));
    }

    #[test]
    fn unlesbares_wird_nicht_zusammengefuehrt() {
        let newer = r#"{"v":2,"kind":"item"}"#;
        assert_eq!(pair_read(newer.into()).read, PairRead::Newer);
        assert_eq!(pair_read(newer.into()).body, newer);
        assert_eq!(pair_read("{}".into()).read, PairRead::Broken);
        assert_eq!(pair_merge(None, None, Some(newer.into())), Err("Stand nicht lesbar: Newer".into()));
    }

    #[test]
    fn aufgaben_kommen_ohne_zeile() {
        let task = pair_read(r#"{"v":1,"kind":"task","title":"Altglas","minutes":20}"#.into());
        assert_eq!((task.read, task.item.is_none()), (PairRead::Other, true));
    }

    #[test]
    fn die_kleinere_eigene_menge_wird_verknuepft() {
        let own = |amount| vec![OpenItem { id: "a".into(), item: milk(amount) }];
        let link = pair_arrive(milk(1000.0), own(500.0), 0);
        assert_eq!((link.to, link.id.as_deref()), (Arrived::Link, Some("a")));
        assert_eq!(pair_arrive(milk(1000.0), own(2000.0), 0).to, Arrived::New);
        assert_eq!(pair_arrive(milk(1000.0), vec![], pair_max_rows()).to, Arrived::Later);
    }
}
