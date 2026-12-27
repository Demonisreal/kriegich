use std::collections::HashMap;

use chrono::{DateTime, NaiveDateTime, Utc};
use csv::ReaderBuilder;

use crate::watch::WatchSession;

const SLEEP: [&str; 3] = [
    "com.samsung.health.sleep.start_time",
    "com.samsung.health.sleep.end_time",
    "com.samsung.health.sleep.datauuid",
];
const STAGES: [&str; 4] = ["start_time", "end_time", "sleep_id", "stage"];
const AWAKE: &str = "40001";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Table {
    Sleep,
    Stages,
}

type Span = (DateTime<Utc>, DateTime<Utc>);

/// Der Fehler nennt die Tabelle, die nicht passt. Ohne `stages` hat keine Nacht Wachzeiten.
pub fn sessions(sleep: &str, stages: Option<&str>) -> Result<Vec<WatchSession>, Table> {
    let mut awake = HashMap::<String, Vec<Span>>::new();
    if let Some(stages) = stages {
        for (span, [_, _, night, stage]) in rows(stages, STAGES).ok_or(Table::Stages)? {
            let wakings = awake.entry(night).or_default();
            if stage == AWAKE {
                wakings.push(span);
            }
        }
    }
    let nights = rows(sleep, SLEEP).ok_or(Table::Sleep)?;
    Ok(nights
        .into_iter()
        .map(|((start, end), [_, _, id])| {
            let awake = awake.remove(&id);
            WatchSession { start, end, staged: awake.is_some(), awake: awake.unwrap_or_default() }
        })
        .collect())
}

/// Die ersten beiden Spalten sind Beginn und Ende. `None`: Spalten fehlen, oder keine einzige Zeile ist lesbar.
fn rows<const N: usize>(table: &str, columns: [&str; N]) -> Option<Vec<(Span, [String; N])>> {
    // jede Wertzeile hat ein Feld mehr als die Kopfzeile
    let reader = ReaderBuilder::new().has_headers(false).flexible(true).from_reader(table.as_bytes());
    let mut lines = reader.into_records().flatten();
    // davor steht nur eine Zeile mit Name und Version
    let head = lines.nth(1)?;
    let mut places = [0; N];
    for (place, column) in places.iter_mut().zip(columns) {
        *place = head.iter().position(|name| name == column)?;
    }
    let lines: Vec<_> = lines.collect();
    let read: Vec<_> = lines
        .iter()
        .filter_map(|line| {
            let own = places.map(|at| line.get(at).unwrap_or_default().to_string());
            Some(((utc(&own[0])?, utc(&own[1])?), own))
        })
        .collect();
    (lines.is_empty() || !read.is_empty()).then_some(read)
}

fn utc(at: &str) -> Option<DateTime<Utc>> {
    NaiveDateTime::parse_from_str(at, "%Y-%m-%d %H:%M:%S%.f").ok().map(|t| t.and_utc())
}

#[cfg(test)]
mod tests {
    use chrono::{NaiveDate, NaiveTime};
    use chrono_tz::Europe::Berlin;

    use super::*;
    use crate::watch::watch_sleep;

    const SLEEP_HEAD: &str = "com.samsung.shealth.sleep,6310049,14\n\
        original_efficiency,com.samsung.health.sleep.start_time,com.samsung.health.sleep.comment,\
        com.samsung.health.sleep.time_offset,com.samsung.health.sleep.end_time,com.samsung.health.sleep.datauuid\n";
    const STAGE_HEAD: &str =
        "com.samsung.health.sleep_stage,6310049,3\nstart_time,sleep_id,custom,stage,time_offset,end_time,datauuid\n";

    fn sleep(rows: &str) -> String {
        format!("{SLEEP_HEAD}{rows}")
    }

    fn stages(rows: &str) -> String {
        format!("{STAGE_HEAD}{rows}")
    }

    fn nights(sleep: &str, stages: Option<&str>) -> Vec<(String, String, u32, u32)> {
        let (four, now) = (NaiveTime::from_hms_opt(4, 0, 0).unwrap(), utc("2026-12-24 12:00:00").unwrap());
        watch_sleep(&sessions(sleep, stages).unwrap(), Berlin, four, NaiveDate::MIN, now)
            .nights
            .into_iter()
            .map(|n| {
                let clock = |at: DateTime<Utc>| at.with_timezone(&Berlin).format("%H:%M").to_string();
                (n.day.to_string(), format!("{} {}", clock(n.bed_at), clock(n.up_at)), n.minutes, n.awake_min)
            })
            .collect()
    }

    fn night(day: &str, clock: &str, minutes: u32, awake: u32) -> (String, String, u32, u32) {
        (day.into(), clock.into(), minutes, awake)
    }

    #[test]
    fn zeiten_sind_weltzeit_auch_in_der_sommerzeit() {
        let table = sleep(
            "88,2026-01-10 22:10:00.000,,UTC+0100,2026-01-11 05:40:00.000,a,\n\
             91,2019-07-01 21:10:00.000,,UTC+0200,2019-07-02 04:40:00.000,b,\n\
             90,2021-03-27 22:00:00.000,,UTC+0100,2021-03-28 05:00:00.000,c,\n",
        );
        assert_eq!(
            nights(&table, None),
            [
                night("2019-07-02", "23:10 06:40", 450, 0),
                night("2021-03-28", "23:00 07:00", 420, 0),
                night("2026-01-11", "23:10 06:40", 450, 0),
            ]
        );
    }

    #[test]
    fn wach_gelegen_kommt_aus_den_phasen_der_eigenen_nacht() {
        let table = sleep(
            "88,2026-01-10 22:00:00.000,,UTC+0100,2026-01-11 06:00:00.000,a,\n\
             88,2026-01-11 22:00:00.000,,UTC+0100,2026-01-12 06:00:00.000,b,\n",
        );
        let phases = stages(
            "2026-01-10 22:00:00.000,a,,40002,UTC+0100,2026-01-11 02:00:00.000,p1,\n\
             2026-01-11 02:00:00.000,a,,40001,UTC+0100,2026-01-11 02:25:00.000,p2,\n\
             2026-01-11 02:25:00.000,a,,40004,UTC+0100,2026-01-11 06:00:00.000,p3,\n\
             2026-01-11 03:00:00.000,fremd,,40001,UTC+0100,2026-01-11 05:00:00.000,p4,\n",
        );
        assert_eq!(
            nights(&table, Some(&phases)),
            [night("2026-01-11", "23:00 07:00", 455, 25), night("2026-01-12", "23:00 07:00", 480, 0)]
        );
        let staged: Vec<_> = sessions(&table, Some(&phases)).unwrap().iter().map(|s| s.staged).collect();
        assert_eq!(staged, [true, false]);
        assert_eq!(nights(&table, None)[0], night("2026-01-11", "23:00 07:00", 480, 0));
        assert_eq!(nights(&table, Some(&stages("")))[0].2, 480);
    }

    #[test]
    fn spalten_nach_namen_mit_bom_und_kommas_im_text() {
        let table = "\u{feff}com.samsung.shealth.sleep,6310049,14\n\
            com.samsung.health.sleep.datauuid,com.samsung.health.sleep.comment,com.samsung.health.sleep.end_time,\
            com.samsung.health.sleep.start_time\n\
            a,\"spät, mit \"\"Tee\"\"\nund Buch\",2026-01-11 05:40:00.000,2026-01-10 22:10:00.000,\n";
        assert_eq!(nights(table, None), [night("2026-01-11", "23:10 06:40", 450, 0)]);
        assert_eq!(nights(&table.replace('\n', "\r\n"), None).len(), 1);
    }

    #[test]
    fn eine_kaputte_zeile_kostet_nur_sich_selbst() {
        let table = sleep(
            "Müll\n\
             88,gestern,,UTC+0100,2026-01-10 05:40:00.000,x,\n\
             88,2026-01-10 22:10:00.000,,UTC+0100,2026-01-11 05:40:00.000,a,\n\
             88,2026-01-12 22:10:00.000\n\
             88,2026-01-14 06:00:00.000,,UTC+0100,2026-01-13 22:00:00.000,y,\n",
        );
        let phases = stages("Müll\n2026-01-11 02:00:00.000,a,,40001,UTC+0100,2026-01-11 02:25:00.000,p,\n");
        assert_eq!(nights(&table, Some(&phases)), [night("2026-01-11", "23:10 06:40", 425, 25)]);
    }

    #[test]
    fn eine_falsche_tabelle_wird_beim_namen_genannt() {
        let good = sleep("88,2026-01-10 22:10:00.000,,UTC+0100,2026-01-11 05:40:00.000,a,\n");
        assert_eq!(sessions(&good, Some(&good)), Err(Table::Stages));
        assert_eq!(sessions(&stages(""), None), Err(Table::Sleep));
        assert_eq!(sessions("", None), Err(Table::Sleep));
        assert_eq!(sessions(&good, Some("")), Err(Table::Stages));
        // andere Schreibweise der Zeiten: lieber nichts als ein stilles „nichts Neues“
        assert_eq!(sessions(&sleep("88,1768083000000,,UTC+0100,1768110000000,a,\n"), None), Err(Table::Sleep));
        assert_eq!(sessions(&sleep(""), None), Ok(vec![]));
    }

    #[test]
    fn dieselben_regeln_wie_von_der_uhr() {
        let table = sleep(
            "88,2026-01-10 22:00:00.000,,UTC+0100,2026-01-11 02:00:00.000,a,\n\
             88,2026-01-11 03:00:00.000,,UTC+0100,2026-01-11 06:00:00.000,b,\n\
             88,2026-01-11 13:00:00.000,,UTC+0100,2026-01-11 14:00:00.000,mittag,\n\
             88,2026-01-10 22:00:00.000,,UTC+0100,2026-01-11 01:55:00.000,handy,\n",
        );
        assert_eq!(nights(&table, None), [night("2026-01-11", "23:00 07:00", 420, 60)]);
    }
}
