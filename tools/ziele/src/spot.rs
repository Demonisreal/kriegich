use std::collections::HashMap;

use crate::dump::Article;

pub type Tags<'a> = HashMap<&'a str, &'a str>;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Kind {
    Zoo,
    AnimalHouse,
    Cave,
    Castle,
    Palace,
    Museum,
    Waterfall,
    Garden,
    Tower,
    View,
    Peak,
    Lake,
    Park,
}

impl Kind {
    pub fn word(self) -> &'static str {
        match self {
            Kind::Zoo => "tiere",
            Kind::AnimalHouse => "tierhaus",
            Kind::Cave => "hoehle",
            Kind::Castle => "burg",
            Kind::Palace => "schloss",
            Kind::Museum => "museum",
            Kind::Waterfall => "wasserfall",
            Kind::Garden => "garten",
            Kind::Tower => "turm",
            Kind::View | Kind::Peak => "aussicht",
            Kind::Lake => "see",
            Kind::Park => "park",
        }
    }

    pub fn noun(self) -> &'static str {
        match self {
            Kind::Zoo => "Tierpark",
            Kind::AnimalHouse => "Tierhaus",
            Kind::Cave => "Höhle",
            Kind::Castle => "Burg",
            Kind::Palace => "Schloss",
            Kind::Museum => "Museum",
            Kind::Waterfall => "Wasserfall",
            Kind::Garden => "Garten",
            Kind::Tower => "Turm",
            Kind::View => "Aussicht",
            Kind::Peak => "Berg mit Aussicht",
            Kind::Lake => "See",
            Kind::Park => "Park",
        }
    }

    fn short_article_is_enough(self) -> bool {
        matches!(self, Kind::Zoo | Kind::AnimalHouse | Kind::Cave | Kind::Waterfall | Kind::Garden | Kind::Tower | Kind::View)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Spot {
    pub kind: Kind,
    pub name: String,
    pub id: Option<u64>,
    pub title: Option<String>,
    pub picture: bool,
    pub open_to_visitors: bool,
    pub entry: &'static str,
    pub hours: Option<String>,
    pub web: Option<String>,
}

impl Spot {
    pub fn from_tags(tags: &Tags) -> Option<Spot> {
        let name = clean(tags.get("name:de").or(tags.get("name"))?);
        let kind = kind(tags, &name.to_lowercase())?;
        if name.is_empty() || closed(tags, &name) {
            return None;
        }
        let id = tags.get("wikidata").and_then(|id| id.split(';').next()?.trim().strip_prefix('Q')?.parse().ok());
        let title = tags.get("wikipedia").and_then(|page| page.strip_prefix("de:")).map(|page| page.replace('_', " "));
        if id.is_none() && title.is_none() {
            return None;
        }
        let web = ["website", "contact:website", "url"].iter().find_map(|key| tags.get(key));
        Some(Spot {
            kind,
            name,
            id,
            title,
            picture: tags.contains_key("wikimedia_commons") || tags.contains_key("image"),
            open_to_visitors: ["fee", "opening_hours", "charge", "museum"].iter().any(|key| tags.contains_key(key))
                || is_sight(tags)
                || tags.get("ruins").is_some_and(|ruins| *ruins != "no"),
            entry: entry(tags),
            hours: tags.get("opening_hours").map(|hours| hours.to_string()),
            web: web
                .map(|web| web.split(';').next().unwrap_or_default().trim().to_owned())
                .filter(|web| web.starts_with("http") && !web.contains(char::is_whitespace)),
        })
    }

    pub fn rank(&self, article: Option<&Article>) -> Option<u8> {
        let long = article.filter(|a| a.picture).map_or(0, |a| a.bytes);
        match long {
            20_000.. => Some(3),
            12_000.. => Some(2),
            8_000.. => Some(1),
            _ => (self.kind.short_article_is_enough() && (self.picture || article.is_some_and(|a| a.picture))).then_some(1),
        }
    }
}

pub fn is_sight(tags: &Tags) -> bool {
    is(tags, "tourism", &["museum", "attraction", "viewpoint"])
}

pub fn says_nothing(name: &str) -> bool {
    const PLAIN: [&str; 33] = [
        "Alter Botanischer Garten", "Altes Schloss", "Aussicht", "Aussichtsplattform", "Aussichtspunkt",
        "Aussichtsturm", "Bismarckturm", "Botanischer Garten", "Burg", "Burgruine", "Heimatmuseum", "Jagdschloss",
        "Klostergarten", "Kurpark", "Museum", "Panoramablick", "Park", "Residenzschloss", "Ruine", "Schloss", "Schlossgarten", "Schlosspark", "Schloß",
        "Stadtmuseum", "Stadtpark", "Stadtschloss", "Tiergarten", "Tierpark", "Turm", "Wasserfall", "Wildpark", "Zitadelle", "Zoo",
    ];
    PLAIN.contains(&name)
}

pub fn no_day_out(kind: &str, name: &str, title: &str) -> bool {
    const MOURNING: [&str; 10] = [
        "gedenkstätte", "gedenkort", "gedenk-", "erinnerungsort", "kz ", "kz-", "konzentrationslager", "zwangsarbeit",
        "friedhof", "gefängnis",
    ];
    const GONE: [&str; 4] = ["burgstall", "burgsstall", "ehem.", "ehemalig"];
    let (name, title) = (name.to_lowercase(), title.to_lowercase());
    let any = |words: &[&str]| words.iter().any(|word| name.contains(word) || title.contains(word));
    any(&MOURNING)
        || title.starts_with("liste ")
        || name.contains("geschlossen")
        || matches!(kind, "burg" | "schloss") && any(&GONE)
}

pub fn clean(name: &str) -> String {
    name.replace(['|', ';'], " ").split_whitespace().collect::<Vec<_>>().join(" ")
}

pub fn is(tags: &Tags, key: &str, wanted: &[&str]) -> bool {
    tags.get(key).is_some_and(|word| wanted.contains(word))
}

fn closed(tags: &Tags, name: &str) -> bool {
    let gone = |text: &str| text.to_lowercase().contains("abgegangen");
    is(tags, "access", &["private", "no"])
        || is(tags, "disused", &["yes"])
        || is(tags, "abandoned", &["yes"])
        || tags.contains_key("end_date")
        || gone(name)
        || tags.get("description").is_some_and(|text| gone(text))
}

fn entry(tags: &Tags) -> &'static str {
    match tags.get("fee") {
        Some(&"no") => "frei",
        Some(fee) if *fee == "yes" || fee.starts_with(|c: char| c.is_ascii_digit()) => "kostet",
        None if tags.contains_key("charge") => "kostet",
        _ => "",
    }
}

fn kind(tags: &Tags, name: &str) -> Option<Kind> {
    let named = |words: &[&str]| words.iter().any(|word| name.contains(word));
    let is = |key, wanted: &[&str]| is(tags, key, wanted);
    let view = is("tourism", &["viewpoint"]);
    Some(if is("tourism", &["zoo"]) {
        if named(&["aquarium", "vivarium", "terrarium", "schmetterling"]) { Kind::AnimalHouse } else { Kind::Zoo }
    } else if is("tourism", &["aquarium"]) {
        Kind::AnimalHouse
    } else if is("natural", &["cave_entrance"]) {
        let visitors = ["fee", "opening_hours", "charge"].iter().any(|key| tags.contains_key(key));
        return (visitors || is("tourism", &["attraction"]) || is("show_cave", &["yes"])).then_some(Kind::Cave);
    } else if is("historic", &["castle", "manor", "fortress"]) || is("ruins", &["castle"]) {
        return castle(tags, name);
    } else if is("tourism", &["museum"]) {
        Kind::Museum
    } else if is("waterway", &["waterfall"]) || is("natural", &["waterfall"]) {
        Kind::Waterfall
    } else if is("man_made", &["tower"]) && (view || is("tower:type", &["observation"])) {
        Kind::Tower
    } else if view || is("tourism", &["attraction"]) && named(&["skywalk", "wipfelpfad", "baumkronen", "aussichts"]) {
        Kind::View
    } else if is("natural", &["peak"]) {
        Kind::Peak
    } else if is("leisure", &["garden"]) {
        Kind::Garden
    } else if is("landuse", &["reservoir"])
        || is("natural", &["water"]) && tags.get("water").is_none_or(|kind| ["lake", "reservoir", "pond", "lagoon", "oxbow"].contains(kind))
    {
        Kind::Lake
    } else if is("leisure", &["park"]) {
        Kind::Park
    } else {
        return None;
    })
}

fn castle(tags: &Tags, name: &str) -> Option<Kind> {
    let built = tags.get("castle_type").copied().unwrap_or_default();
    if ["hillfort", "ringfort", "motte", "archaeological"].iter().any(|old| built.contains(old)) {
        return None;
    }
    let palace = ["schloss", "schloß", "schlösschen", "schlößchen", "palais", "château", "chateau", "zámek", "pałac"];
    Some(if palace.iter().any(|word| name.contains(word)) {
        Kind::Palace
    } else if name.contains("burg ") || name.contains("burgruine") || name.starts_with("ruine") {
        Kind::Castle
    } else if ["stately", "palace", "manor"].contains(&built) || is(tags, "historic", &["manor"]) {
        Kind::Palace
    } else {
        Kind::Castle
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spot(tags: &[(&'static str, &'static str)]) -> Option<Spot> {
        Spot::from_tags(&[("name", "Beispiel"), ("wikidata", "Q7")].iter().chain(tags).copied().collect())
    }

    #[test]
    fn arten() {
        for (tags, want) in [
            (&[("tourism", "zoo")][..], Some(Kind::Zoo)),
            (&[("tourism", "zoo"), ("name", "Vivarium")], Some(Kind::AnimalHouse)),
            (&[("tourism", "aquarium")], Some(Kind::AnimalHouse)),
            (&[("natural", "cave_entrance")], None),
            (&[("natural", "cave_entrance"), ("fee", "yes")], Some(Kind::Cave)),
            (&[("historic", "castle"), ("name", "Burg Ahorn"), ("tourism", "museum")], Some(Kind::Castle)),
            (&[("historic", "castle"), ("name", "Schloss Ahorn")], Some(Kind::Palace)),
            (&[("historic", "castle"), ("castle_type", "stately")], Some(Kind::Palace)),
            (&[("historic", "castle"), ("castle_type", "hillfort")], None),
            (&[("tourism", "museum")], Some(Kind::Museum)),
            (&[("waterway", "waterfall")], Some(Kind::Waterfall)),
            (&[("man_made", "tower"), ("tower:type", "observation")], Some(Kind::Tower)),
            (&[("man_made", "tower"), ("tower:type", "communication")], None),
            (&[("tourism", "viewpoint")], Some(Kind::View)),
            (&[("natural", "peak")], Some(Kind::Peak)),
            (&[("leisure", "garden")], Some(Kind::Garden)),
            (&[("natural", "water")], Some(Kind::Lake)),
            (&[("natural", "water"), ("water", "river")], None),
            (&[("natural", "water"), ("water", "pond")], Some(Kind::Lake)),
            (&[("tourism", "attraction"), ("name", "Skywalk Ahorn")], Some(Kind::View)),
            (&[("tourism", "attraction")], None),
            (&[("landuse", "reservoir")], Some(Kind::Lake)),
            (&[("leisure", "park")], Some(Kind::Park)),
            (&[("amenity", "bench")], None),
        ] {
            assert_eq!(spot(tags).map(|s| s.kind), want, "{tags:?}");
        }
    }

    #[test]
    fn die_app_kennt_jede_art() {
        let kinds = [
            Kind::Zoo, Kind::AnimalHouse, Kind::Cave, Kind::Castle, Kind::Palace, Kind::Museum, Kind::Waterfall,
            Kind::Garden, Kind::Tower, Kind::View, Kind::Peak, Kind::Lake, Kind::Park,
        ];
        let head = "1\t2026-12-20\n";
        for kind in kinds {
            let file = format!("{head}Q1\tBeispiel\t{}\t10\t20\t1\t\t\t\t\t\t\tDE\n", kind.word());
            assert!(domain::outing::spots(&file).is_ok(), "{kind:?}");
        }
    }

    #[test]
    fn was_zu_ist_faellt_raus() {
        for tag in [
            ("access", "private"),
            ("access", "no"),
            ("disused", "yes"),
            ("abandoned", "yes"),
            ("end_date", "1971"),
            ("description", "Abgegangene Burg"),
            ("name", "Ahorn (abgegangen)"),
            ("name", " "),
            ("wikidata", "7"),
        ] {
            assert_eq!(spot(&[("tourism", "viewpoint"), tag]), None, "{tag:?}");
        }
    }

    #[test]
    fn kein_ausflug_dem_namen_nach() {
        for (kind, name, title) in [
            ("museum", "Gedenkstätte Ahorn", ""),
            ("garten", "Rosengarten", "KZ Ahorn"),
            ("park", "Alter Nordfriedhof", ""),
            ("museum", "Museum Ahorn (geschlossen)", ""),
            ("burg", "Schlossberg", "Burgstall Schlossberg"),
            ("burg", "Ehem. Burg Ahorn", ""),
            ("schloss", "Haus Ahorn", "Liste der Baudenkmäler in Ahorn"),
        ] {
            assert!(no_day_out(kind, name, title), "{name}");
        }
        assert!(!no_day_out("museum", "Ehemalige Mühle", "Mühle Ahorn"));
        assert!(!no_day_out("turm", "Ahornturm", "Burgstall Ahorn"));
        assert!(!no_day_out("burg", "Burg Ahorn", "Burg Ahorn"));
    }

    #[test]
    fn angaben() {
        let found = spot(&[
            ("tourism", "zoo"),
            ("name", "Am|Teich;\tLinks"),
            ("name:de", "Am|Teich;\tRechts"),
            ("wikidata", "Q7;Q8"),
            ("wikipedia", "de:Am_Teich"),
            ("fee", "yes"),
            ("contact:website", "https://example.org/a;https://example.org/b"),
        ]);
        let found = found.unwrap();
        assert_eq!((found.name.as_str(), found.id, found.title.as_deref()), ("Am Teich Rechts", Some(7), Some("Am Teich")));
        assert_eq!((found.entry, found.web.as_deref()), ("kostet", Some("https://example.org/a")));
        for (fee, want) in [("no", "frei"), ("4 EUR", "kostet"), ("donation", ""), ("unknown", "")] {
            assert_eq!(spot(&[("tourism", "zoo"), ("fee", fee)]).unwrap().entry, want, "{fee}");
        }
        assert_eq!(spot(&[("tourism", "zoo"), ("website", "example.org")]).unwrap().web, None);
    }

    #[test]
    fn guete_nach_laenge() {
        let article = |bytes, picture| Some(Article { id: 7, bytes, picture, title: "Beispiel".into() });
        let rank = |tags: &[_], article: Option<Article>| spot(tags).unwrap().rank(article.as_ref());
        let lake = [("natural", "water")];
        for (bytes, want) in [(20_000, Some(3)), (19_999, Some(2)), (12_000, Some(2)), (8_000, Some(1)), (7_999, None)] {
            assert_eq!(rank(&lake, article(bytes, true)), want, "{bytes}");
        }
        assert_eq!(rank(&lake, article(30_000, false)), None);
        assert_eq!(rank(&lake, None), None);
        assert_eq!(rank(&[("natural", "peak"), ("image", "x")], article(500, true)), None);
        assert_eq!(rank(&[("tourism", "viewpoint")], article(500, true)), Some(1));
        assert_eq!(rank(&[("tourism", "viewpoint")], article(500, false)), None);
        assert_eq!(rank(&[("tourism", "viewpoint"), ("wikimedia_commons", "File:X.jpg")], None), Some(1));
    }
}
