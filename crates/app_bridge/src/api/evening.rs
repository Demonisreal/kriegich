use domain::evening;

/// `Unseen` und `Seen` sind Filme, die niemand angefangen hat.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum TvSource {
    Resume,
    NextUp,
    Unseen,
    Seen,
}

pub enum TvMood {
    Any,
    Light,
    Funny,
    Tense,
    Familiar,
    New,
}

/// `left` in Minuten, siehe `tv_minutes_left`; Folgen tragen die Genres ihrer Serie.
pub struct TvOffer {
    pub id: String,
    pub source: TvSource,
    pub left: u16,
    pub genres: Vec<String>,
}

/// Ohne `minutes` gibt es keine Obergrenze.
pub struct TvWish {
    pub minutes: Option<u16>,
    pub mood: TvMood,
}

/// Aus den Ticks von Jellyfin, aufgerundet. `None` heißt, daraus wird kein Angebot.
#[flutter_rust_bridge::frb(sync)]
pub fn tv_minutes_left(runtime_ticks: Option<i64>, position_ticks: i64) -> Option<u16> {
    evening::minutes_left(runtime_ticks, position_ticks)
}

/// Höchstens drei IDs, die beste zuerst. `turn` blättert weiter und beginnt nach den letzten von vorn.
#[flutter_rust_bridge::frb(sync)]
pub fn tv_tonight(offers: Vec<TvOffer>, wish: TvWish, turn: u32) -> Vec<String> {
    let offers: Vec<_> = offers
        .into_iter()
        .map(|o| evening::Offer {
            id: o.id,
            source: match o.source {
                TvSource::Resume => evening::Source::Resume,
                TvSource::NextUp => evening::Source::NextUp,
                TvSource::Unseen => evening::Source::Unseen,
                TvSource::Seen => evening::Source::Seen,
            },
            left: o.left,
            genres: o.genres,
        })
        .collect();
    let wish = evening::Wish {
        minutes: wish.minutes,
        mood: to_mood(wish.mood),
    };
    evening::tonight(&offers, &wish, turn)
}

pub(crate) fn to_mood(mood: TvMood) -> evening::MoodPick {
    match mood {
        TvMood::Any => evening::MoodPick::Any,
        TvMood::Light => evening::MoodPick::Light,
        TvMood::Funny => evening::MoodPick::Funny,
        TvMood::Tense => evening::MoodPick::Tense,
        TvMood::Familiar => evening::MoodPick::Familiar,
        TvMood::New => evening::MoodPick::New,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tonight(minutes: Option<u16>, mood: TvMood, turn: u32) -> String {
        let offer = |id: &str, source, left, genres: &[&str]| TvOffer {
            id: id.into(),
            source,
            left,
            genres: genres.iter().map(|g| g.to_string()).collect(),
        };
        let offers = vec![
            offer("A", TvSource::NextUp, 42, &["Drama"]),
            offer("B", TvSource::Resume, 40, &["Krimi"]),
            offer("C", TvSource::Unseen, 110, &["Drama"]),
            offer("D", TvSource::Unseen, 49, &["Komödie", "Horror"]),
            offer("E", TvSource::Unseen, 51, &["Comedy"]),
            offer("F", TvSource::Seen, 30, &["Komödie"]),
        ];
        tv_tonight(offers, TvWish { minutes, mood }, turn).concat()
    }

    #[test]
    fn jede_laune_kommt_richtig_an() {
        assert_eq!(tonight(Some(45), TvMood::Any, 0), "BAD");
        assert_eq!(tonight(Some(45), TvMood::Familiar, 0), "BAF");
        assert_eq!(tonight(Some(45), TvMood::Funny, 0), "D");
        assert_eq!(tonight(Some(45), TvMood::Light, 0), "");
        assert_eq!(tonight(Some(45), TvMood::New, 0), "D");
        assert_eq!(tonight(Some(45), TvMood::Tense, 0), "BD");
    }

    #[test]
    fn ohne_zeit_und_weiterblaettern() {
        assert_eq!(tonight(None, TvMood::Any, 0), "BAC");
        assert_eq!(tonight(None, TvMood::Any, 1), "ED");
        assert_eq!(tonight(None, TvMood::Any, 2), "BAC");
    }

    #[test]
    fn restzeit_aufgerundet_oder_keine() {
        assert_eq!(tv_minutes_left(Some(25_200_000_000), 600_000_001), Some(41));
        assert_eq!(tv_minutes_left(None, 0), None);
        assert_eq!(tv_minutes_left(Some(600_000_000), 600_000_000), None);
    }
}
