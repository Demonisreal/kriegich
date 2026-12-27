use domain::day;

use crate::api::tasks::parse_day;

pub struct OneThing {
    pub id: String,
    /// ob „Etwas anderes“ eine andere zeigen kann
    pub more: bool,
}

/// `open` in der Reihenfolge der Liste, `skipped` die heute übersprungenen IDs.
#[flutter_rust_bridge::frb(sync)]
pub fn one_thing(open: Vec<String>, skipped: Vec<String>) -> Option<OneThing> {
    day::one_thing(&open, &skipped).map(|t| OneThing { id: t.id, more: t.more })
}

/// Ersetzt `skipped` ganz.
#[flutter_rust_bridge::frb(sync)]
pub fn one_thing_skip(open: Vec<String>, skipped: Vec<String>, current: String) -> Vec<String> {
    day::one_thing_skip(&open, &skipped, &current)
}

/// Eigene Aktivität, der Name `Activity` ist in Dart schon die Tabellenzeile.
pub struct OwnActivity {
    pub id: String,
    pub name: String,
}

#[flutter_rust_bridge::frb(sync)]
pub fn idea(own: Vec<OwnActivity>, ideas: Vec<String>, day: String) -> Result<Option<String>, String> {
    let own: Vec<_> = own.into_iter().map(|a| day::Activity { id: a.id, name: a.name }).collect();
    Ok(day::idea(&own, &ideas, parse_day(&day)?).map(String::from))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ids(names: &[&str]) -> Vec<String> {
        names.iter().map(|n| n.to_string()).collect()
    }

    #[test]
    fn eine_sache_und_die_naechste() {
        let first = one_thing(ids(&["a", "b"]), vec![]).unwrap();
        assert_eq!((first.id.as_str(), first.more), ("a", true));
        let skipped = one_thing_skip(ids(&["a", "b"]), vec![], first.id);
        assert_eq!(one_thing(ids(&["a", "b"]), skipped).unwrap().id, "b");
        assert!(one_thing(vec![], ids(&["a"])).is_none());
    }

    #[test]
    fn idee_erst_aus_den_eigenen() {
        let own = || vec![OwnActivity { id: "1".into(), name: "Angeln".into() }];
        let ideas = || ids(&["Spazieren", "Lesen"]);
        assert_eq!(idea(own(), ideas(), "2026-01-02".into()), Ok(Some("Angeln".into())));
        assert_eq!(idea(vec![], ideas(), "2026-01-02".into()), Ok(Some("Lesen".into())));
        assert_eq!(idea(vec![], vec![], "2026-01-02".into()), Ok(None));
        assert_eq!(idea(own(), ideas(), "heute".into()), Err("kein Datum: heute".into()));
    }
}
