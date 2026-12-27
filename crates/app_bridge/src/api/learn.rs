use domain::learn;

use crate::api::tasks::parse_day;

/// `read` ist der App-Tag, an dem es gelesen wurde.
pub struct Morsel {
    pub id: String,
    pub position: u32,
    pub read: Option<String>,
    pub flagged: bool,
}

pub struct TodaysMorsel {
    pub id: String,
    pub short: bool,
}

/// `morsels`: alle des aktiven Themas und jedes heute gelesene aus anderen.
#[flutter_rust_bridge::frb(sync)]
pub fn todays_morsel(
    morsels: Vec<Morsel>,
    drive: Option<u8>,
    quiet: bool,
    today: String,
) -> Result<Option<TodaysMorsel>, String> {
    let morsels = morsels
        .into_iter()
        .map(|m| {
            Ok(learn::Morsel {
                read: m.read.as_deref().map(parse_day).transpose()?,
                id: m.id,
                position: m.position,
                flagged: m.flagged,
            })
        })
        .collect::<Result<Vec<_>, String>>()?;
    Ok(learn::todays(&morsels, drive, quiet, parse_day(&today)?)
        .map(|(id, portion)| TodaysMorsel { id, short: portion == learn::Portion::Short }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn morsel(id: &str, position: u32, read: Option<&str>) -> Morsel {
        Morsel { id: id.into(), position, read: read.map(Into::into), flagged: false }
    }

    #[test]
    fn haeppchen_mit_tag_als_text() {
        let today = || "2026-12-22".to_string();
        let both = || vec![morsel("b", 2, None), morsel("a", 1, Some("2026-12-21"))];
        let next = todays_morsel(both(), Some(2), false, today()).unwrap().unwrap();
        assert_eq!((next.id.as_str(), next.short), ("b", true));
        assert!(todays_morsel(both(), Some(2), true, today()).unwrap().is_none());
        assert!(todays_morsel(vec![morsel("a", 1, Some("gestern"))], None, false, today()).is_err());
    }
}
