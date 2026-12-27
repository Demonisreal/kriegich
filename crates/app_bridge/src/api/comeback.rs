use domain::comeback;

use crate::api::tasks::parse_day;

/// `traces` sind alle Tage mit einem Eintrag, auch lange vor der Pause. `answered` ist der App-Tag der letzten Antwort.
#[flutter_rust_bridge::frb(sync)]
pub fn comeback(today: String, traces: Vec<String>, answered: Option<String>) -> Result<bool, String> {
    let traces = traces.iter().map(|d| parse_day(d)).collect::<Result<Vec<_>, _>>()?;
    Ok(comeback::comeback(parse_day(&today)?, &traces, answered.as_deref().map(parse_day).transpose()?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn erst_nach_sieben_leeren_tagen() {
        let row = |traces: &[&str], answered: Option<&str>| {
            comeback("2026-12-22".into(), traces.iter().map(|d| d.to_string()).collect(), answered.map(Into::into))
        };
        assert_eq!(row(&["2026-12-14"], None), Ok(true));
        assert_eq!(row(&["2026-12-15"], None), Ok(false));
        assert_eq!(row(&["2026-12-14"], Some("2026-12-22")), Ok(false));
        assert_eq!(row(&["gestern"], None), Err("kein Datum: gestern".into()));
    }
}
