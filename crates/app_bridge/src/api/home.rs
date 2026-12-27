use chrono_tz::Tz;
use domain::home;

use crate::api::motivation::at;

#[derive(Debug, PartialEq)]
pub enum HomeFrame {
    Start,
    Half,
    Wake,
    Leave,
    Dim,
}

/// `at_ms` fehlt beim Losgehen, `brightness` in Prozent.
pub struct HomeRow {
    pub at_ms: Option<i64>,
    pub frame: HomeFrame,
    pub brightness: u8,
}

pub struct HomeTrial {
    pub example: bool,
    pub rows: Vec<HomeRow>,
}

/// Ein Tag mit Licht zur Ansicht, geschaltet wird nichts.
#[flutter_rust_bridge::frb(sync)]
pub fn home_trial(wake_ms: Option<i64>, now_ms: i64, time_zone: String) -> Result<HomeTrial, String> {
    let tz: Tz = time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {time_zone}"))?;
    let home::Trial { example, rows } = home::trial(wake_ms.map(at).transpose()?, at(now_ms)?, tz);
    Ok(HomeTrial {
        example,
        rows: rows
            .into_iter()
            .map(|r| HomeRow {
                at_ms: r.at.map(|at| at.timestamp_millis()),
                frame: match r.frame {
                    home::Frame::Start => HomeFrame::Start,
                    home::Frame::Half => HomeFrame::Half,
                    home::Frame::Wake => HomeFrame::Wake,
                    home::Frame::Leave => HomeFrame::Leave,
                    home::Frame::Dim => HomeFrame::Dim,
                },
                brightness: r.brightness,
            })
            .collect(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const MIN: i64 = 60_000;
    // 26.12.2026 12:00 in Berlin
    const NOW: i64 = 1_798_282_800_000;

    #[test]
    fn morgen_vor_dem_wecker() {
        let wake = NOW + 19 * 60 * MIN;
        let day = home_trial(Some(wake), NOW, "Europe/Berlin".into()).unwrap();
        assert!(!day.example);
        let rows: Vec<_> = day.rows.iter().map(|r| (r.at_ms.map(|ms| (ms - wake) / MIN), r.brightness)).collect();
        assert_eq!(rows, [(Some(-20), 1), (Some(-10), 50), (Some(0), 100), (None, 0), (Some(13 * 60), 40)]);
        assert_eq!(day.rows[3].frame, HomeFrame::Leave);
    }

    #[test]
    fn beispiel_und_unbekannte_zone() {
        let day = home_trial(None, NOW, "Europe/Berlin".into()).unwrap();
        assert!(day.example);
        assert_eq!(day.rows[2].at_ms, Some(NOW + 19 * 60 * MIN));
        assert!(home_trial(None, NOW, "Mond/Krater".into()).is_err());
    }
}
