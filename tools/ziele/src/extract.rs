use std::collections::{BTreeSet, HashMap, HashSet};
use std::error::Error;
use std::path::Path;

use chrono::{DateTime, NaiveDate};
use osmpbf::{BlobDecode, BlobReader, Element, ElementReader, RelMemberType, Relation};

use crate::dump::{Article, articles};
use crate::hours::hours;
use crate::region::Region;
use crate::spot::{Kind, Spot, Tags, clean, is, is_sight, says_nothing};

pub type Place = (f64, f64);

pub const METERS_PER_DEGREE: f64 = 111_195.0;
const LOOP_METERS: std::ops::RangeInclusive<f64> = 3_000.0..=15_000.0;
const LOOP_AWAY: f64 = 500.0;
const LOOPS_PER_SPOT: usize = 2;
const LOOKOUT_AWAY: f64 = 300.0;
const SIGHT_AWAY: f64 = 150.0;
const SMALLEST_LAKE: f64 = 300.0;
const SMALLEST_PARK: f64 = 400.0;
const OUTLINE_POINTS: usize = 300;
const BORDER_STEP: f64 = 500.0;
const LONGEST_GAP: f64 = 50_000.0;
const SIDE_WAYS: [&str; 6] = ["alternative", "alternate", "excursion", "approach", "connection", "shortcut"];

pub struct Found {
    pub rows: Vec<String>,
    pub border: Vec<Place>,
}

struct Way {
    nodes: Vec<i64>,
    at_sea: bool,
}

struct Mark {
    spot: Option<Spot>,
    lookout: bool,
    sight: bool,
}

struct Shape {
    mark: Mark,
    nodes: Vec<i64>,
}

struct Round {
    name: String,
    ways: Vec<i64>,
    tagged: Option<f64>,
}

struct Track {
    name: String,
    meters: f64,
    points: Vec<Place>,
    corners: (Place, Place),
}

struct Located {
    spot: Spot,
    mid: Place,
    outline: Vec<Place>,
}

type Segments = Vec<(Place, Place)>;
type Entries = Vec<(Article, Vec<Located>)>;

pub fn read(source: &Path, region: &Region, list: &Path) -> Result<Found, Box<dyn Error>> {
    let mut borders: Vec<Vec<i64>> = Vec::new();
    let mut areas: Vec<(Mark, Vec<i64>)> = Vec::new();
    let mut rounds = Vec::new();
    ElementReader::from_path(source)?.for_each(|element| {
        let Element::Relation(relation) = element else { return };
        let tags: Tags = relation.tags().collect();
        if is_border(&tags, region) {
            borders.push(ways_of(&relation));
        } else if let Some(round) = round(&relation, &tags) {
            rounds.push(round);
        } else if let Some(mark) = mark(&tags) {
            areas.push((mark, ways_of(&relation)));
        }
    })?;
    if borders.len() != region.codes.len() {
        return Err(format!("{}: {} von {} Grenzen gefunden", region.name, borders.len(), region.codes.len()).into());
    }

    let members: HashSet<i64> = borders
        .iter()
        .chain(areas.iter().map(|(_, ways)| ways))
        .chain(rounds.iter().map(|r| &r.ways))
        .flatten()
        .copied()
        .collect();
    let mut ways = HashMap::new();
    let mut shapes = Vec::new();
    ElementReader::from_path(source)?.for_each(|element| {
        let Element::Way(way) = element else { return };
        let tags: Tags = way.tags().collect();
        if members.contains(&way.id()) {
            ways.insert(way.id(), Way { nodes: way.refs().collect(), at_sea: is(&tags, "maritime", &["yes"]) });
        }
        if let Some(mark) = mark(&tags) {
            shapes.push(Shape { mark, nodes: way.refs().collect() });
        }
    })?;
    shapes.extend(areas.into_iter().map(|(mark, members)| {
        let nodes = members.iter().filter_map(|id| ways.get(id)).flat_map(|w| w.nodes.iter().copied()).collect();
        Shape { mark, nodes }
    }));
    rounds.retain(|round| round.ways.iter().all(|id| ways.contains_key(id)));

    let needed: HashSet<i64> =
        ways.values().flat_map(|w| &w.nodes).chain(shapes.iter().flat_map(|s| &s.nodes)).copied().collect();
    let mut places: HashMap<i64, Place> = HashMap::with_capacity(needed.len());
    ElementReader::from_path(source)?.for_each(|element| {
        let (id, at, tags): (i64, Place, Tags) = match element {
            Element::Node(node) => (node.id(), (node.lat(), node.lon()), node.tags().collect()),
            Element::DenseNode(node) => (node.id(), (node.lat(), node.lon()), node.tags().collect()),
            _ => return,
        };
        if needed.contains(&id) {
            places.insert(id, at);
        }
        if let Some(mark) = mark(&tags) {
            places.insert(id, at);
            shapes.push(Shape { mark, nodes: vec![id] });
        }
    })?;
    drop(needed);

    let line = |way: &Way| -> Vec<Place> { way.nodes.iter().filter_map(|n| places.get(n).copied()).collect() };
    let mut inside: Vec<Segments> = Vec::new();
    let mut border = Vec::new();
    for members in &borders {
        let mut segments = Segments::new();
        let mut ends: BTreeSet<i64> = BTreeSet::new();
        for way in members.iter().filter_map(|id| ways.get(id)) {
            for end in [way.nodes.first(), way.nodes.last()].into_iter().flatten() {
                if !ends.remove(end) {
                    ends.insert(*end);
                }
            }
            let points = line(way);
            segments.extend(points.windows(2).map(|w| (w[0], w[1])));
            if !way.at_sea {
                border.extend(spaced(&points));
            }
        }
        let ends: Vec<Place> = ends.iter().filter_map(|n| places.get(n).copied()).collect();
        segments.extend(bridges(ends).ok_or_else(|| format!("{}: Die Grenze hat eine Lücke.", region.name))?);
        inside.push(segments);
    }

    let tracks: Vec<Track> =
        rounds.iter().filter_map(|round| track(round, round.ways.iter().map(|id| line(&ways[id])).collect())).collect();

    let (mut lookouts, mut sights) = (Vec::new(), Vec::new());
    let mut located = Vec::new();
    for shape in shapes {
        let outline: Vec<Place> = shape.nodes.iter().filter_map(|n| places.get(n).copied()).collect();
        let Some((low, high)) = corners(&outline) else { continue };
        let mid = ((low.0 + high.0) / 2.0, (low.1 + high.1) / 2.0);
        if shape.mark.lookout {
            lookouts.push(mid);
        }
        if shape.mark.sight {
            sights.push(mid);
        }
        let smallest = match shape.mark.spot {
            Some(Spot { kind: Kind::Lake, .. }) => SMALLEST_LAKE,
            Some(Spot { kind: Kind::Park, .. }) => SMALLEST_PARK,
            _ => 0.0,
        };
        if let Some(spot) = shape.mark.spot
            && distance(low, high) >= smallest
        {
            let step = outline.len().div_ceil(OUTLINE_POINTS);
            located.push(Located { spot, mid, outline: outline.into_iter().step_by(step).collect() });
        }
    }
    located.retain(|l| l.spot.kind != Kind::Peak || lookouts.iter().any(|&at| distance(l.mid, at) <= LOOKOUT_AWAY));

    let rows = with_articles(located, list)?
        .into_iter()
        .filter(|(article, members)| {
            !article.title.is_empty() || members[0].spot.web.is_some() && !says_nothing(&members[0].spot.name)
        })
        .filter(|(_, members)| lets_in(members, &sights) && is_inside(&members[0], &inside))
        .map(|(article, members)| row(&article, &members, &tracks, region))
        .collect();
    Ok(Found { rows, border })
}

pub fn as_of(source: &Path) -> Result<NaiveDate, Box<dyn Error>> {
    let first = BlobReader::from_path(source)?.next().ok_or("Der Auszug ist leer.")??;
    let BlobDecode::OsmHeader(head) = first.decode()? else { return Err("Dem Auszug fehlt der Kopf.".into()) };
    let stamp = head.osmosis_replication_timestamp().and_then(|s| DateTime::from_timestamp(s, 0));
    Ok(stamp.ok_or("Dem Auszug fehlt der Stand.")?.date_naive())
}

fn mark(tags: &Tags) -> Option<Mark> {
    if tags.is_empty() {
        return None;
    }
    let lookout = is(tags, "tourism", &["viewpoint"]) && tags.contains_key("name")
        || is(tags, "man_made", &["tower"]) && is(tags, "tower:type", &["observation"]);
    let mark = Mark { spot: Spot::from_tags(tags), lookout, sight: is_sight(tags) };
    (mark.spot.is_some() || mark.lookout || mark.sight).then_some(mark)
}

fn lets_in(members: &[Located], sights: &[Place]) -> bool {
    !matches!(members[0].spot.kind, Kind::Castle | Kind::Palace)
        || members.iter().any(|l| l.spot.open_to_visitors)
        || sights.iter().any(|&at| distance(members[0].mid, at) <= SIGHT_AWAY)
}

fn is_border(tags: &Tags, region: &Region) -> bool {
    is(tags, "boundary", &["administrative"])
        && (is(tags, "ISO3166-2", region.codes)
            || is(tags, "admin_level", &["2"]) && is(tags, "ISO3166-1", region.codes)
            || is(tags, "admin_level", &["6"]) && is(tags, "ref:INSEE", region.codes))
}

fn ways_of(relation: &Relation) -> Vec<i64> {
    relation.members().filter(|m| m.member_type == RelMemberType::Way).map(|m| m.member_id).collect()
}

fn round(relation: &Relation, tags: &Tags) -> Option<Round> {
    if !is(tags, "route", &["hiking", "foot"]) || !is(tags, "roundtrip", &["yes"]) {
        return None;
    }
    let name = clean(tags.get("name")?);
    if name.chars().filter(|c| c.is_alphabetic()).count() < 4
        || relation.members().any(|m| m.member_type == RelMemberType::Relation)
    {
        return None;
    }
    let ways = relation
        .members()
        .filter(|m| m.member_type == RelMemberType::Way && !m.role().is_ok_and(|role| SIDE_WAYS.contains(&role)))
        .map(|m| m.member_id)
        .collect();
    let tagged = tags.get("distance").and_then(|d| d.trim_end_matches("km").trim().replace(',', ".").parse().ok());
    Some(Round { name, ways, tagged })
}

fn track(round: &Round, lines: Vec<Vec<Place>>) -> Option<Track> {
    let meters: f64 = lines.iter().flat_map(|l| l.windows(2)).map(|w| distance(w[0], w[1])).sum();
    let agrees = round.tagged.is_none_or(|km| (meters / 1000.0 - km).abs() <= km / 4.0);
    let points = lines.concat();
    let corners = corners(&points)?;
    (LOOP_METERS.contains(&meters) && agrees).then(|| Track { name: round.name.clone(), meters, points, corners })
}

fn with_articles(located: Vec<Located>, list: &Path) -> Result<Entries, Box<dyn Error>> {
    let mut by_title: HashMap<&str, Option<Article>> =
        located.iter().filter(|l| l.spot.id.is_none()).filter_map(|l| Some((l.spot.title.as_deref()?, None))).collect();
    let mut by_id: HashMap<u64, Option<Article>> = located.iter().filter_map(|l| Some((l.spot.id?, None))).collect();
    articles(list, |article| {
        if let Some(known) = by_title.get_mut(article.title.as_str()) {
            *known = Some(article.clone());
        }
        if let Some(known) = by_id.get_mut(&article.id) {
            *known = Some(article);
        }
    })?;

    let mut spots: HashMap<u64, (Article, Vec<Located>)> = HashMap::new();
    let numbers: Vec<Option<u64>> = located
        .iter()
        .map(|l| l.spot.id.or_else(|| Some(by_title.get(l.spot.title.as_deref()?)?.as_ref()?.id)))
        .collect();
    let titled: HashMap<u64, Article> = by_title.into_values().flatten().map(|a| (a.id, a)).collect();
    for (id, located) in numbers.into_iter().zip(located) {
        let Some(id) = id else { continue };
        let article = by_id.get(&id).cloned().flatten().or_else(|| titled.get(&id).cloned());
        let article = article.unwrap_or(Article { id, bytes: 0, picture: false, title: String::new() });
        spots.entry(id).or_insert_with(|| (article, Vec::new())).1.push(located);
    }
    let mut spots: Entries = spots.into_values().collect();
    for (_, members) in &mut spots {
        members.sort_by_key(|l| (l.spot.kind, std::cmp::Reverse(l.outline.len())));
    }
    spots.retain(|(article, members)| members[0].spot.rank(Some(article)).is_some());
    spots.sort_by_key(|(article, _)| article.id);
    Ok(spots)
}

fn row(article: &Article, members: &[Located], tracks: &[Track], region: &Region) -> String {
    let Located { spot, mid, outline } = &members[0];
    let spots = || members.iter().map(|l| &l.spot);
    let name = if says_nothing(&spot.name) { clean(&article.title) } else { spot.name.clone() };
    let entry = spots().map(|s| s.entry).find(|entry| !entry.is_empty()).unwrap_or_default();
    let open = spots().find_map(|s| s.hours.as_deref()).map(hours).unwrap_or_default();
    let web = spots().find_map(|s| s.web.as_deref()).unwrap_or_default();
    let loops: Vec<String> =
        near(tracks, outline).iter().map(|t| format!("{}|{:.1}", t.name, t.meters / 1000.0)).collect();
    [
        &format!("Q{}", article.id),
        &name,
        spot.kind.word(),
        &format!("{:.4}", mid.0),
        &format!("{:.4}", mid.1),
        &spot.rank(Some(article)).unwrap_or(1).to_string(),
        &format!("{} {}", spot.kind.noun(), region.place),
        entry,
        &open,
        web,
        &article.title,
        &loops.join(";"),
        region.country,
    ]
    .join("\t")
}

fn near<'a>(tracks: &'a [Track], outline: &[Place]) -> Vec<&'a Track> {
    let Some((low, high)) = corners(outline) else { return Vec::new() };
    let north = LOOP_AWAY / METERS_PER_DEGREE;
    let east = north / high.0.to_radians().cos();
    let mut found: Vec<(f64, &Track)> = tracks
        .iter()
        .filter(|t| {
            let (from, to) = t.corners;
            from.0 <= high.0 + north && to.0 >= low.0 - north && from.1 <= high.1 + east && to.1 >= low.1 - east
        })
        .map(|t| {
            let away = |&at: &Place| outline.iter().map(|&o| distance(o, at)).fold(f64::INFINITY, f64::min);
            (t.points.iter().map(away).fold(f64::INFINITY, f64::min), t)
        })
        .filter(|(away, _)| *away <= LOOP_AWAY)
        .collect();
    found.sort_by(|a, b| a.0.total_cmp(&b.0).then_with(|| a.1.name.cmp(&b.1.name)));
    found.dedup_by(|b, a| a.1.name == b.1.name);
    found.into_iter().take(LOOPS_PER_SPOT).map(|(_, t)| t).collect()
}

pub fn distance(a: Place, b: Place) -> f64 {
    let squeeze = a.0.to_radians().cos();
    f64::hypot((b.1 - a.1) * squeeze, b.0 - a.0) * METERS_PER_DEGREE
}

fn corners(points: &[Place]) -> Option<(Place, Place)> {
    let first = *points.first()?;
    Some(points.iter().fold((first, first), |(low, high), at| {
        ((low.0.min(at.0), low.1.min(at.1)), (high.0.max(at.0), high.1.max(at.1)))
    }))
}

fn is_inside(located: &Located, borders: &[Segments]) -> bool {
    let within = |at: Place| borders.iter().any(|segments| contains(segments, at));
    let across = matches!(located.spot.kind, Kind::Lake | Kind::Park);
    within(located.mid)
        || across && located.outline.iter().step_by(located.outline.len().div_ceil(10)).any(|&at| within(at))
}

fn contains(segments: &Segments, at: Place) -> bool {
    let crossed = segments.iter().filter(|(a, b)| {
        (a.0 > at.0) != (b.0 > at.0) && at.1 < a.1 + (at.0 - a.0) / (b.0 - a.0) * (b.1 - a.1)
    });
    crossed.count() % 2 == 1
}

fn bridges(mut ends: Vec<Place>) -> Option<Segments> {
    let mut found = Segments::new();
    while let Some(end) = ends.pop() {
        let next = (0..ends.len()).min_by(|&a, &b| distance(end, ends[a]).total_cmp(&distance(end, ends[b])))?;
        let next = ends.swap_remove(next);
        if distance(end, next) > LONGEST_GAP {
            return None;
        }
        found.push((end, next));
    }
    Some(found)
}

fn spaced(line: &[Place]) -> Vec<Place> {
    let mut kept: Vec<Place> = Vec::new();
    for &at in line {
        if kept.last().is_none_or(|&last| distance(last, at) >= BORDER_STEP) {
            kept.push(at);
        }
    }
    kept
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{env, fs, mem};

    type Words = &'static [(&'static str, &'static str)];

    const BORDER: &[i64] = &[1, 2, 3, 4, 1];
    const HERE: Region = Region { name: "hier", country: "DE", place: "in Hessen", codes: &["DE-HE"] };

    fn varint(mut n: u64) -> Vec<u8> {
        let mut bytes = Vec::new();
        while n >= 128 {
            bytes.push(n as u8 | 128);
            n >>= 7;
        }
        bytes.push(n as u8);
        bytes
    }

    fn number(field: u64, n: u64) -> Vec<u8> {
        [varint(field << 3), varint(n)].concat()
    }

    fn block(field: u64, inside: &[u8]) -> Vec<u8> {
        [varint(field << 3 | 2), varint(inside.len() as u64), inside.to_vec()].concat()
    }

    fn blob(kind: &str, inside: &[u8]) -> Vec<u8> {
        let blob = block(1, inside);
        let head = [block(1, kind.as_bytes()), number(3, blob.len() as u64)].concat();
        [(head.len() as u32).to_be_bytes().to_vec(), head, blob].concat()
    }

    fn deltas(numbers: impl Iterator<Item = i64>) -> Vec<u8> {
        let mut before = 0;
        numbers
            .map(|n| n - mem::replace(&mut before, n))
            .flat_map(|n| varint(((n << 1) ^ (n >> 63)) as u64))
            .collect()
    }

    struct Pbf {
        table: Vec<&'static str>,
        content: Vec<u8>,
    }

    impl Pbf {
        fn word(&mut self, word: &'static str) -> Vec<u8> {
            let at = self.table.iter().position(|w| *w == word).unwrap_or_else(|| {
                self.table.push(word);
                self.table.len() - 1
            });
            varint(at as u64)
        }

        fn tags(&mut self, tags: Words) -> Vec<u8> {
            let keys: Vec<u8> = tags.iter().flat_map(|t| self.word(t.0)).collect();
            let vals: Vec<u8> = tags.iter().flat_map(|t| self.word(t.1)).collect();
            [block(2, &keys), block(3, &vals)].concat()
        }

        fn nodes(&mut self, nodes: &[(i64, f64, f64, Words)]) {
            let nano = |degrees: f64| (degrees * 1e7).round() as i64;
            let tags: Vec<u8> = nodes
                .iter()
                .flat_map(|n| {
                    let mut pairs: Vec<u8> = n.3.iter().flat_map(|t| [self.word(t.0), self.word(t.1)].concat()).collect();
                    pairs.push(0);
                    pairs
                })
                .collect();
            let dense = [
                block(1, &deltas(nodes.iter().map(|n| n.0))),
                block(8, &deltas(nodes.iter().map(|n| nano(n.1)))),
                block(9, &deltas(nodes.iter().map(|n| nano(n.2)))),
                block(10, &tags),
            ];
            self.content.extend(block(2, &block(2, &dense.concat())));
        }

        fn way(&mut self, id: u64, tags: Words, refs: &[i64]) {
            let way = [number(1, id), self.tags(tags), block(8, &deltas(refs.iter().copied()))].concat();
            self.content.extend(block(2, &block(3, &way)));
        }

        fn relation(&mut self, id: u64, tags: Words, ways: &[i64]) {
            let roles: Vec<u8> = ways.iter().flat_map(|_| self.word("")).collect();
            let relation = [
                number(1, id),
                self.tags(tags),
                block(8, &roles),
                block(9, &deltas(ways.iter().copied())),
                block(10, &vec![1; ways.len()]),
            ];
            self.content.extend(block(2, &block(4, &relation.concat())));
        }

        fn file(self) -> Vec<u8> {
            let table: Vec<u8> = self.table.iter().flat_map(|w| block(1, w.as_bytes())).collect();
            let head = [block(4, b"OsmSchema-V0.6"), number(32, 1_797_768_000)].concat();
            [blob("OSMHeader", &head), blob("OSMData", &[block(1, &table), self.content].concat())].concat()
        }
    }

    fn land(border: &[i64]) -> Vec<u8> {
        let mut pbf = Pbf { table: vec![""], content: Vec::new() };
        pbf.nodes(&[
            (1, 10.0, 20.0, &[]),
            (2, 10.1, 20.0, &[]),
            (3, 10.1, 20.1, &[]),
            (4, 10.0, 20.1, &[]),
            (11, 10.02, 20.02, &[("name", "Ahornblick"), ("tourism", "viewpoint"), ("wikidata", "Q11"), ("image", "x"), ("url", "https://example.org")]),
            (12, 10.021, 20.02, &[("name", "Ahornberg"), ("natural", "peak"), ("wikidata", "Q12")]),
            (13, 10.08, 20.02, &[("name", "Haselberg"), ("natural", "peak"), ("wikidata", "Q13")]),
            (14, 10.02, 20.2, &[("name", "Fernblick"), ("tourism", "viewpoint"), ("wikidata", "Q14"), ("image", "x")]),
            (15, 10.03, 20.03, &[("name", "Aussichtsturm"), ("tourism", "viewpoint"), ("wikidata", "Q99"), ("image", "x"), ("url", "https://example.org")]),
            (16, 10.05, 20.08, &[("name", "Schloss Linde"), ("historic", "castle"), ("wikidata", "Q16")]),
            (17, 10.07, 20.08, &[("name", "Schloss"), ("historic", "castle"), ("wikidata", "Q17")]),
            (18, 10.0701, 20.08, &[("tourism", "museum")]),
            (21, 10.05, 20.05, &[]),
            (22, 10.06, 20.05, &[]),
            (23, 10.06, 20.06, &[]),
            (24, 10.05, 20.06, &[]),
            (31, 10.04, 20.05, &[]),
            (32, 10.0401, 20.05, &[]),
        ]);
        pbf.way(100, &[], border);
        pbf.way(101, &[], &[21, 22, 23]);
        pbf.way(102, &[], &[23, 24, 21]);
        pbf.way(103, &[("name", "Teich"), ("natural", "water"), ("wikidata", "Q18")], &[31, 32]);
        pbf.way(104, &[("name", "Am See"), ("natural", "water"), ("wikidata", "Q19"), ("fee", "no")], &[31, 32]);
        pbf.relation(200, &[("boundary", "administrative"), ("ISO3166-2", "DE-HE")], &[100]);
        pbf.relation(201, &[("name", "Am See"), ("natural", "water"), ("wikipedia", "de:Am_See")], &[101, 102]);
        const ROUND: Words = &[("route", "hiking"), ("roundtrip", "yes"), ("name", "Seerunde")];
        pbf.relation(202, ROUND, &[101, 102]);
        pbf.relation(203, &[("route", "hiking"), ("roundtrip", "yes"), ("name", "Halbe Runde")], &[101, 102, 999]);
        let wrong: Words = &[("route", "hiking"), ("roundtrip", "yes"), ("name", "Lange Runde"), ("distance", "9 km")];
        pbf.relation(204, wrong, &[101, 102]);
        pbf.relation(205, &[("route", "hiking"), ("name", "Hin und weg")], &[101, 102]);
        pbf.file()
    }

    fn found(name: &str, border: &[i64]) -> (Result<Found, String>, NaiveDate) {
        let source = env::temp_dir().join(format!("ziele-{}-{name}.osm.pbf", std::process::id()));
        let list = source.with_extension("tsv");
        fs::write(&source, land(border)).unwrap();
        let long = [(12, "Ahornberg"), (13, "Haselberg"), (14, "Fernblick"), (16, "Schloss Linde"), (17, "Schloss Ulme"), (18, "Teich"), (19, "Am See")];
        fs::write(&list, long.map(|(id, title)| format!("{id}\t21000\t1\t{title}\n")).concat()).unwrap();
        let found = read(&source, &HERE, &list).map_err(|e| e.to_string());
        let stand = as_of(&source).unwrap();
        fs::remove_file(source).unwrap();
        fs::remove_file(list).unwrap();
        (found, stand)
    }

    #[test]
    fn aus_dem_auszug_werden_zeilen() {
        let (found, stand) = found("ganz", BORDER);
        let found = found.unwrap();
        assert_eq!(stand.to_string(), "2026-12-20");
        assert_eq!(found.rows, [
            "Q11\tAhornblick\taussicht\t10.0200\t20.0200\t1\tAussicht in Hessen\t\t\thttps://example.org\t\t\tDE",
            "Q12\tAhornberg\taussicht\t10.0210\t20.0200\t3\tBerg mit Aussicht in Hessen\t\t\t\tAhornberg\t\tDE",
            "Q17\tSchloss Ulme\tschloss\t10.0700\t20.0800\t3\tSchloss in Hessen\t\t\t\tSchloss Ulme\t\tDE",
            "Q19\tAm See\tsee\t10.0550\t20.0550\t3\tSee in Hessen\t\t\t\tAm See\tSeerunde|4.4\tDE",
        ]);
        assert_eq!(found.border.len(), 5);
    }

    #[test]
    fn kleine_luecke_in_der_grenze_wird_geschlossen() {
        assert_eq!(found("luecke", &BORDER[..4]).0.unwrap().rows.len(), 4);
        assert_eq!(bridges(vec![(10.0, 20.0), (10.5, 20.0)]), None);
        assert_eq!(bridges(vec![(10.0, 20.0)]), None);
    }

    #[test]
    fn ohne_grenze_kein_land() {
        assert!(contains(&vec![((0.0, 1.0), (1.0, 1.0)), ((1.0, 0.0), (0.0, 0.0))], (0.5, 0.5)));
        let (source, list) = (env::temp_dir().join(format!("ziele-{}-ohne.osm.pbf", std::process::id())), "/dev/null");
        fs::write(&source, land(BORDER)).unwrap();
        let elsewhere = Region { codes: &["DE-TH"], ..HERE };
        let lost = read(&source, &elsewhere, Path::new(list)).err().unwrap().to_string();
        fs::remove_file(source).unwrap();
        assert_eq!(lost, "hier: 0 von 1 Grenzen gefunden");
    }
}
