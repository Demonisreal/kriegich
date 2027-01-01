use std::collections::{HashMap, HashSet};

use chrono::{DateTime, NaiveDate, Utc};
use chrono_tz::Tz;

use crate::{clock, local_day};

mod care;
mod names;
pub mod search;
pub mod sums;
mod time;
mod words;

use care::{Care, care};
use names::{ENDINGS, Slip};
use names::{Fit, Level, Own, Token, among, compound, fit, fold, numbered, own, same, slip, split, tokens};
use words::{Frame, Names, When};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Want {
    Last,
    Next,
    Count,
    Sum,
    Stock,
    Average,
    List,
    LongAgo,
    Taken,
    Since,
    Whereabouts,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Topic {
    Barber,
    Tasks,
    TaskNotes,
    Rooms,
    Bath,
    Meals,
    MealPlan,
    Recipes,
    Calories,
    Stash,
    Shopping,
    Purchases,
    Prices,
    FoodMoney,
    Spending,
    Shops,
    Money,
    Meds,
    DoseChanges,
    SideEffects,
    Appointments,
    Checkups,
    Shots,
    Labs,
    Diagnoses,
    Sleep,
    SleepPlan,
    Anxiety,
    Mood,
    Weight,
    Symptoms,
    Consumption,
    Forms,
    Therapy,
    Situations,
    DiaryCard,
    Signs,
    SafetyPlan,
    Wardrobe,
    Laundry,
    Plants,
    Gifts,
    Birthdays,
    Journeys,
    Leaving,
    Map,
    Alarms,
    Visits,
    Watched,
    Wishes,
    Ideas,
    Activities,
    Learn,
    WeekPlan,
    Month,
    History,
    Settings,
}

impl Topic {
    pub fn delicate(self) -> bool {
        use Topic::*;
        matches!(
            self,
            Meds | DoseChanges
                | SideEffects
                | Checkups
                | Shots
                | Labs
                | Diagnoses
                | Anxiety
                | Mood
                | Weight
                | Symptoms
                | Consumption
                | Forms
                | Therapy
                | Situations
                | DiaryCard
                | Signs
                | SafetyPlan
        )
    }

    fn by_calendar(self) -> bool {
        matches!(self, Topic::FoodMoney | Topic::Spending | Topic::Shops | Topic::Money)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Span {
    pub from: NaiveDate,
    pub to: NaiveDate,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Name {
    pub text: String,
    pub topic: Topic,
    pub ids: Vec<String>,
    pub delicate: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ask {
    pub want: Want,
    pub topic: Topic,
    pub names: Vec<Name>,
    pub span: Option<Span>,
    pub misread: Vec<(String, String)>,
    pub negated: bool,
    pub compared: bool,
}

impl Ask {
    pub fn delicate(&self) -> bool {
        self.topic.delicate() || self.names.iter().any(|n| n.delicate)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Read {
    Sure(Ask),
    Pick(Vec<Ask>),
    Search { words: Vec<String>, left: Option<String>, delicate: bool },
    NoAdvice(Option<Ask>),
    OnlyLooks(Option<Topic>),
    Off(Topic),
    Help,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Reply {
    pub read: Read,
    pub hint: bool,
}

const MAX_PICKS: usize = 3;
const MIN_VOCAB: usize = 6;
const MAX_CHARS: usize = 200;
const MAX_WORDS: usize = 8;

struct Meant {
    nr: u8,
    built: bool,
    level: Level,
    ask: Ask,
}

enum Grasp {
    Asks(Vec<Meant>),
    Other(Read, bool),
}

pub fn read(text: &str, now: DateTime<Utc>, tz: Tz, day_start_min: u16, names: &[Name], on: &[Topic]) -> Reply {
    match care(text, names) {
        Care::Only => Reply { read: Read::Help, hint: false },
        level => {
            let (read, remark) = answer(text, now, tz, day_start_min, names, on);
            Reply { read, hint: remark || level == Care::Hint }
        }
    }
}

fn answer(text: &str, now: DateTime<Utc>, tz: Tz, day_start_min: u16, names: &[Name], on: &[Topic]) -> (Read, bool) {
    let days = (local_day(now, tz, clock(day_start_min)), now.with_timezone(&tz).date_naive());
    let (words, mut asks) = match grasp(text, days, names, on) {
        (_, Grasp::Other(read, remark)) => return (read, remark),
        (words, Grasp::Asks(asks)) => (words, asks),
    };
    if asks.iter().any(|m| !m.built) || asks.len() > MAX_PICKS {
        let delicate = asks.iter().any(|m| m.ask.delicate()) || words.iter().any(|w| touchy(&fold(w)));
        return (Read::Search { words, left: None, delicate }, false);
    }
    let read = match asks.len() {
        1 => Read::Sure(asks.remove(0).ask),
        _ => Read::Pick(asks.into_iter().map(|m| m.ask).collect()),
    };
    (read, false)
}

fn grasp(text: &str, days: (NaiveDate, NaiveDate), names: &[Name], on: &[Topic]) -> (Vec<String>, Grasp) {
    let cut: String = text.chars().take(MAX_CHARS).collect();
    let mut said = tokens(&cut);
    drop_leads(&mut said);
    let own = own(names);
    let misread = respell(&mut said, &own);
    let parted = || {
        let mut parts = split(&said);
        respell(&mut parts, &own);
        parts
    };
    let remark = !text.trim_end().ends_with('?') && !asked(&said) && !asked(&parted());
    if seeks_advice(&said) {
        return (vec![], Grasp::Other(Read::NoAdvice(last_dose(&split(&said), &misread, &own, on)), true));
    }
    if is_order(&said) {
        let topic = said.iter().find_map(|t| area(t, words::ORDER_AREAS).or_else(|| area(t, words::AREAS)));
        return (vec![], Grasp::Other(Read::OnlyLooks(topic.filter(|t| on.contains(t))), remark && topic.is_none()));
    }

    let unsure = cut.len() < text.len() || speaks_of_others(&said);
    let ours = plainly(&mut said);
    let sited = says(&said, "wo sind meine");
    let casual = said.iter().any(|t| among(words::CASUAL, &t.key));
    let mut rest = split(&said);
    let compared = drop_comparison(&mut rest, days.0);
    let time = time::find(&rest, days.0);
    let money_time = time::find(&rest, days.1);
    if let Some(time) = &time {
        rest.drain(time.at.clone());
    }
    let mut rest = joined(rest);
    rest.retain(|t| !t.filler());
    let search = search_words(&rest);

    let fits: Vec<(&Name, Fit)> = own.iter().filter_map(|o| Some((o.name, fit(o, &rest)?))).collect();
    let delicate = said.iter().any(|t| touchy(&t.key)) || fits.iter().any(|(n, _)| n.delicate || n.topic.delicate());
    if unsure {
        return (vec![], Grasp::Other(Read::Search { words: search, left: None, delicate }, remark));
    }
    let mut asks = Vec::<Meant>::new();
    let mut left: Option<Vec<String>> = None;
    for frame in words::FRAMES {
        let time = if frame.topic.by_calendar() { &money_time } else { &time };
        if ours && (frame.topic.delicate() || frame.topic == Topic::Sleep) {
            continue;
        }
        let Some(span) = span_for(frame, time.as_ref(), casual, days.0) else { continue };
        if compared && (span.is_none() || !matches!(frame.want, Want::Sum | Want::Count | Want::Average)) {
            continue;
        }
        let named = |of: &'static [Topic]| fits.iter().filter(move |(n, _)| of.contains(&n.topic)).map(Some);
        let tries: Vec<Option<&(&Name, Fit)>> = match frame.names {
            Names::None => vec![None],
            Names::May(of) => named(of).chain([None]).collect(),
            Names::Must(of) => named(of).collect(),
        };
        for named in tries {
            let Some(over) = leftover(frame, &rest, named.map(|(_, fit)| fit)) else { continue };
            if !over.is_empty() {
                let own = fits.iter().filter(|(n, _)| n.topic == frame.topic).flat_map(|(_, fit)| &fit.used);
                let own: Vec<&str> = own.map(|i| &*rest[*i].raw).collect();
                let mut over = content(&over);
                over.retain(|raw| !own.contains(&&**raw));
                if frame.built && !over.is_empty() && left.as_ref().is_none_or(|l| over.len() < l.len()) {
                    left = Some(over);
                }
                continue;
            }
            let mut misread = misread.clone();
            misread.extend(named.and_then(|(_, fit)| fit.misread.clone()));
            let ask = Ask {
                want: frame.want,
                topic: frame.topic,
                names: named.map(|(n, _)| (*n).clone()).into_iter().collect(),
                span,
                misread,
                negated: frame.want == Want::Count && rest.iter().any(|t| t.key == "nicht"),
                compared,
            };
            let level = named.map_or(Level::Exact, |(_, fit)| fit.level);
            asks.push(Meant { nr: frame.nr, built: frame.built, level, ask });
        }
    }
    if time.is_none() && !compared {
        asks.extend(whereabouts(&rest, sited, &misread));
    }

    let off = asks.first().map(|m| m.ask.topic);
    asks.retain(|m| on.contains(&m.ask.topic));
    let Some(best) = asks.iter().map(|m| m.level).min() else {
        let left = left.filter(|l| l.len() == 1).map(|mut l| l.remove(0));
        let read = off.map_or(Read::Search { words: search, left, delicate }, Read::Off);
        return (vec![], Grasp::Other(read, remark && off.is_none()));
    };
    asks.retain(|m| m.level == best);
    (search, Grasp::Asks(merged(asks)))
}

fn starts(said: &[Token], phrase: &str) -> bool {
    let mut said = said.iter();
    phrase.split_whitespace().all(|w| said.next().is_some_and(|t| t.key == fold(w)))
}

fn says(said: &[Token], phrase: &str) -> bool {
    (0..said.len()).any(|at| starts(&said[at..], phrase))
}

fn drop_leads(said: &mut Vec<Token>) {
    while let Some(lead) = words::LEADS.iter().find(|lead| starts(said, lead)) {
        said.drain(..lead.split_whitespace().count());
    }
}

fn respell(said: &mut [Token], own: &[Own]) -> Vec<(String, String)> {
    let mut lists: Vec<&str> = words::FRAMES.iter().flat_map(|f| f.need.iter().copied().chain([f.may])).collect();
    lists.extend(words::AREAS.iter().chain(words::ORDER_AREAS).map(|(_, list)| *list));
    lists.push(words::TIMES);
    let meant: Vec<(&str, String)> = lists
        .iter()
        .flat_map(|list| list.split_whitespace())
        .map(|w| (w, names::low(w)))
        .filter(|(_, low)| low.chars().count() >= MIN_VOCAB)
        .collect();
    lists.extend([
        words::FILLERS,
        words::PLAIN,
        words::DEEDS,
        words::VERBS,
        words::SEEK,
        words::PILLS,
        words::ORDERS,
        words::ORDER_ENDS,
    ]);
    let known: HashSet<String> = lists.iter().flat_map(|list| list.split_whitespace()).map(fold).collect();
    let nouns = lists.iter().flat_map(|list| list.split_whitespace()).filter(|w| w.starts_with(char::is_uppercase));
    let nouns: HashSet<String> = nouns.map(fold).collect();

    let mut misread = Vec::new();
    for token in said {
        token.vocab = known.contains(&token.key);
        token.noun = nouns.contains(&token.key);
        let theirs = || own.iter().flat_map(|o| &o.words);
        token.owned = theirs().any(|t| same(token, t).is_some());
        if token.vocab || token.owned || numbered(&token.key) || token.low.chars().count() < MIN_VOCAB - 1 {
            continue;
        }
        let bent = |low: &str| token.low.strip_prefix(low).is_some_and(|end| ENDINGS.contains(&end));
        let near = |low: &str| slip(&token.low, low).is_some_and(|s| s != Slip::NextKey) && !bent(low);
        if let Some((word, low)) = meant.iter().find(|(_, low)| near(low))
            && !theirs().any(|t| compound(&token.low, &t.low, true))
        {
            misread.push((token.raw.clone(), (*word).to_owned()));
            let noun = word.starts_with(char::is_uppercase);
            *token =
                Token { raw: (*word).into(), low: low.clone(), key: fold(word), vocab: true, noun, ..token.clone() };
        }
    }
    misread
}

fn asked(said: &[Token]) -> bool {
    let known = |t: &Token| t.noun || t.owned && !t.filler() && !among(words::PLAIN, &t.key) || digits(&t.key);
    let keyword = |t: &&Token| known(t) || among(words::TIMES, &t.key) || among(words::KEYWORDS, &t.key);
    let Some(at) = said.iter().position(|t| !keyword(&t)) else { return true };
    if among(words::ASKING, &said[at].key) {
        return true;
    }
    let (first, Some(next)) = (&said[0].key, said.get(1)) else { return false };
    let subject = matches!(&*next.key, "ich" | "wir") && !among(words::LINKS, first);
    let past = among("war hatte", first) && among(words::TIMES, &next.key);
    subject || among(words::ASKING_VERBS, first) && !past && !among(words::NO_SUBJECT, &next.key)
}

fn touchy(key: &str) -> bool {
    words::DELICATE.split_whitespace().any(|stem| key.starts_with(stem)) || key.ends_with("arzt")
}

fn speaks_of_others(said: &[Token]) -> bool {
    let mine = said.iter().any(|t| among(words::MINE, &t.key));
    let stands = said.iter().any(|t| among("hatte war waren ist is sind", &t.key));
    let ranks = |t: &Token| among(LATEST, &t.key) || among(COMING, &t.key);
    said.iter().enumerate().filter(|(_, t)| among(words::ARTICLES, &t.key)).any(|(at, _)| {
        let Some(next) = said.get(at + 1) else { return true };
        let named = next.noun || next.owned || !next.vocab || ranks(next) || digits(&next.key);
        let placed = at > 0 && among(words::PREPOSITIONS, &said[at - 1].key);
        let event = ranks(next) && said.get(at + 2).is_some_and(|t| !among(words::TIMES, &t.key) && !digits(&t.key));
        !named || !mine && stands && !placed && !event
    })
}

fn plainly(said: &mut Vec<Token>) -> bool {
    for token in said.iter_mut().filter(|t| t.key == "is") {
        token.key = "ist".into();
    }
    let ours = ["haben wir", "wir haben", "hatten wir", "wir hatten"].iter().any(|p| says(said, p));
    if ours {
        said.retain(|t| !matches!(&*t.key, "wir" | "haben"));
        for token in said.iter_mut().filter(|t| t.key == "hatten") {
            token.key = "hatte".into();
        }
    }
    if ours || said.iter().any(|t| matches!(&*t.key, "habe" | "hab")) {
        for token in said.iter_mut().filter(|t| t.key == "ausgeben") {
            token.key = "ausgegeben".into();
        }
    }
    ours
}

fn seeks_advice(said: &[Token]) -> bool {
    words::ADVICE.iter().any(|p| says(said, p)) || words::ADVICE_STARTS.iter().any(|p| starts(said, p))
}

fn last_dose(said: &[Token], misread: &[(String, String)], own: &[Own], on: &[Topic]) -> Option<Ask> {
    if !on.contains(&Topic::Meds) {
        return None;
    }
    let meds = own.iter().filter(|o| o.name.topic == Topic::Meds);
    let fits: Vec<(&Name, Fit)> = meds.filter_map(|o| Some((o.name, fit(o, said)?))).collect();
    let best = fits.iter().map(|(_, fit)| fit.level).min();
    if best.is_none() && !said.iter().any(|t| among(words::PILLS, &t.key)) {
        return None;
    }
    let meant: Vec<_> = fits.into_iter().filter(|(_, fit)| Some(fit.level) == best).collect();
    let mut misread = misread.to_vec();
    misread.extend(meant.iter().filter_map(|(_, fit)| fit.misread.clone()));
    let names = meant.into_iter().map(|(n, _)| n.clone()).collect();
    Some(Ask { want: Want::Last, topic: Topic::Meds, names, span: None, misread, negated: false, compared: false })
}

fn is_order(said: &[Token]) -> bool {
    let asks_me = said.get(1).is_some_and(|t| t.key == "ich");
    let polite = starts(said, "kannst du") || starts(said, "könntest du");
    said.first().is_some_and(|t| among(words::ORDERS, &t.key) && !asks_me)
        || polite && said.last().is_some_and(|t| among(words::ORDER_ENDS, &t.key))
}

fn area(token: &Token, areas: &[(Topic, &str)]) -> Option<Topic> {
    let key = fold(&token.raw);
    areas.iter().find(|(_, list)| among(list, &key)).map(|(topic, _)| *topic)
}

fn drop_comparison(rest: &mut Vec<Token>, today: NaiveDate) -> bool {
    let Some(more) = rest.iter().position(|t| among("mehr weniger öfter häufiger", &t.key)) else { return false };
    let Some(than) = rest.iter().rposition(|t| t.key == "als").filter(|than| *than > more) else { return false };
    let Some(time) = time::find(&rest[than + 1..], today).filter(|t| t.at.start == 0) else { return false };
    rest.drain(than..than + 1 + time.at.end);
    let often = among("öfter häufiger", &rest[more].key);
    rest[more].key = if often { "wieoft" } else { "wieviel" }.into();
    true
}

const LATEST: &str = "letzte letzten letzter letztes letztem";
const COMING: &str = "nächste nächsten nächster nächstes nächstem";
const PAIRS: [(&str, &str, &str); 8] = [
    ("wie", "viel viele", "wieviel"),
    ("wie", "oft häufig", "wieoft"),
    ("wie", "lange lang", "wielange"),
    ("seit", "wann", "seitwann"),
    ("bis", "wann", "biswann"),
    (LATEST, "Mal", "zuletzt"),
    (COMING, "Mal", "nachst"),
    ("wieviel", "Mal", "wieoft"),
];

fn joined(rest: Vec<Token>) -> Vec<Token> {
    let mut out: Vec<Token> = Vec::with_capacity(rest.len());
    for mut token in rest {
        if let Some(last) = out.last_mut()
            && let Some((_, _, key)) = PAIRS
                .iter()
                .find(|(a, b, _)| among(b, &token.key) && (last.key == fold(a) || among(a, &fold(&last.raw))))
        {
            last.key = (*key).into();
            continue;
        }
        let single = match &*token.key {
            "wieviele" => Some("wieviel"),
            "gibts" | "gabs" => {
                let verb = token.key.trim_end_matches('s').to_owned();
                out.push(Token { key: verb, ..token.clone() });
                Some("es")
            }
            key if among(LATEST, key) => Some("zuletzt"),
            key if among(COMING, key) => Some("nachst"),
            _ => None,
        };
        if let Some(key) = single {
            token.key = key.into();
        }
        out.push(token);
    }
    out
}

fn span_for(frame: &Frame, time: Option<&time::Time>, casual: bool, today: NaiveDate) -> Option<Option<Span>> {
    let Some(time) = time else {
        return match frame.when {
            When::Never | When::May => Some(None),
            When::OneDay if !casual => Some(Some(Span { from: today, to: today })),
            When::OneDay | When::Must | When::Night => None,
        };
    };
    let span = if frame.ahead { time.ahead } else { time.back }?;
    let fits = match frame.when {
        When::Never => false,
        When::May | When::Must => !time.night,
        When::OneDay => !time.night && span.from == span.to,
        When::Night => time.night || span.from == today,
    };
    fits.then_some(Some(span))
}

fn leftover<'a>(frame: &Frame, rest: &'a [Token], fit: Option<&Fit>) -> Option<Vec<&'a Token>> {
    let used = fit.map_or(&[][..], |f| &f.used);
    let free: Vec<&Token> = rest.iter().enumerate().filter(|(i, _)| !used.contains(i)).map(|(_, t)| t).collect();
    let has = |list: &str| free.iter().any(|t| among(list, &t.key));
    let done = fit.is_some_and(|f| f.past) || has(words::DEEDS);
    let met = frame.need.iter().all(|need| has(need) || *need == "zuletzt" && done && has("wann"));
    let known = |t: &Token| frame.need.iter().any(|need| among(need, &t.key)) || among(frame.may, &t.key);
    met.then(|| free.into_iter().filter(|t| !known(t)).collect())
}

fn content(over: &[&Token]) -> Vec<String> {
    let lists = [words::PLAIN, words::DEEDS, words::VERBS, words::TIMES];
    let telling = over.iter().filter(|t| !lists.iter().any(|list| among(list, &t.key)) && !digits(&t.key));
    let mut raws: Vec<String> = telling.map(|t| t.raw.clone()).collect();
    raws.dedup();
    raws
}

fn digits(key: &str) -> bool {
    key.chars().all(|c| c.is_ascii_digit())
}

fn search_words(rest: &[Token]) -> Vec<String> {
    let mut nouns = Vec::new();
    let mut verbs = Vec::new();
    for t in rest {
        if among(words::PLAIN, &t.key) || among(words::TIMES, &t.key) || digits(&t.key) {
            continue;
        }
        let list = if among(words::DEEDS, &t.key) || among(words::VERBS, &t.key) { &mut verbs } else { &mut nouns };
        if !list.contains(&t.raw) {
            list.push(t.raw.clone());
        }
    }
    let mut words = if nouns.is_empty() { verbs } else { nouns };
    words.truncate(MAX_WORDS);
    words
}

fn whereabouts(rest: &[Token], sited: bool, misread: &[(String, String)]) -> Option<Meant> {
    let has = |list: &str| rest.iter().any(|t| among(list, &t.key));
    let mut topics: Vec<Option<Topic>> =
        rest.iter().filter(|t| !among(words::SEEK, &t.key)).map(|t| area(t, words::AREAS)).collect();
    topics.dedup();
    let [Some(topic)] = topics[..] else { return None };
    let ask = Ask {
        want: Want::Whereabouts,
        topic,
        names: vec![],
        span: None,
        misread: misread.to_vec(),
        negated: false,
        compared: false,
    };
    let meant = Meant { nr: words::WHEREABOUTS, built: true, level: Level::Exact, ask };
    (has("wo") && (sited || has(words::SOUGHT))).then_some(meant)
}

fn merged(asks: Vec<Meant>) -> Vec<Meant> {
    let mut places = HashMap::new();
    let mut out: Vec<Meant> = Vec::new();
    for meant in asks {
        let key = (meant.nr, meant.ask.names.first().map(|n| fold(&n.text)));
        match places.get(&key) {
            Some(at) => {
                let first: &mut Meant = &mut out[*at];
                let more = meant.ask.names.into_iter().filter(|n| !first.ask.names.contains(n)).collect::<Vec<_>>();
                first.ask.names.extend(more);
            }
            None => {
                places.insert(key, out.len());
                out.push(meant);
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use chrono_tz::Europe::Berlin;
    use serde::Deserialize;

    use super::*;
    use crate::cabinet::{BASICS, shop_word};
    use crate::motivation::tests::{day, local};

    #[derive(Deserialize)]
    struct Case {
        frage: String,
        art: String,
        nr: String,
        namen: String,
        von: String,
        bis: String,
        gelesen: String,
        hinweis: String,
    }

    const OWN: &[(Topic, &str)] = &[
        (Topic::Meals, "Lasagne|Gemüselasagne|Pizza|Reis|Nudelauflauf|Linsensuppe|Kartoffelsuppe|Muffins ohne Nüsse"),
        (Topic::Purchases, "Kaffee|Reis|Butter|Feta|Milchreis|Toilettenpapier|Apfel|Eis|Kohle|Erdnussbutter"),
        (Topic::Tasks, "Müll rausbringen|Staubsaugen|Wäsche waschen|Joggen|Fenster putzen|Oma anrufen|Aspirin kaufen"),
        (Topic::Rooms, "Bad|Küche"),
        (Topic::Wardrobe, "blaue Jacke|grauer Pullover"),
        (Topic::Plants, "Monstera|Efeutute"),
        (Topic::Gifts, "Mira|Mai"),
        (Topic::Journeys, "Hannover|Kassel|Kino|Freiberg|Hagenbeck|Hallenbad|Bad Nauheim"),
        (Topic::Watched, "Dark"),
        (Topic::Shops, "Rewe|Edeka"),
        (
            Topic::Meds,
            "Candesartan 20 mg|Ibuprofen 400 mg|Desloratadin 5 mg|Levocetirizin 5 mg|Esomeprazol 20 mg|\
             Hydrocortison 10 mg|Metformin 100mg|Eisen 50 mg",
        ),
        (Topic::Money, "Handyvertrag|Fitnessstudio|Miete"),
        (Topic::Checkups, "Zahnarzt"),
        (Topic::Shots, "Tetanus|Grippe"),
        (Topic::Labs, "Eisen|Cholesterin"),
        (Topic::Forms, "PHQ-9|GAD-7"),
        (Topic::Ideas, "Bouldern|Minigolf"),
        (Topic::Learn, "Vulkane|Römer"),
    ];

    fn names() -> Vec<Name> {
        let name = |topic: Topic, text: &str| Name {
            text: text.into(),
            topic,
            ids: vec![format!("{topic:?} {text}")],
            delicate: topic.delicate(),
        };
        OWN.iter().flat_map(|(topic, list)| list.split('|').map(move |text| name(*topic, text))).collect()
    }

    fn shelved(kind: &str, text: &str) -> Name {
        Name { text: text.into(), topic: Topic::Meds, ids: vec![format!("schrank:{kind}{text}")], delicate: false }
    }

    fn with(shelf: impl IntoIterator<Item = Name>) -> Vec<Name> {
        names().into_iter().chain(shelf).collect()
    }

    fn basics() -> Vec<Name> {
        BASICS.map(|b| shelved("verband:", shop_word(b))).into()
    }

    fn everything() -> Vec<Topic> {
        words::FRAMES.iter().map(|f| f.topic).chain(words::AREAS.iter().map(|(t, _)| *t)).collect()
    }

    fn cases() -> Vec<Case> {
        let table = include_str!("../../fixtures/ask.csv");
        let mut reader = csv::ReaderBuilder::new().delimiter(b';').from_reader(table.as_bytes());
        reader.deserialize().map(|c| c.unwrap()).collect()
    }

    fn noon(text: &str, names: &[Name], on: &[Topic]) -> Read {
        read(text, local(Berlin, "2026-12-25T12:00"), Berlin, 240, names, on).read
    }

    fn at_noon(text: &str) -> Read {
        noon(text, &names(), &everything())
    }

    fn sure(read: Read) -> Ask {
        match read {
            Read::Sure(ask) => ask,
            other => panic!("nicht sicher: {other:?}"),
        }
    }

    fn list(texts: impl Iterator<Item = String>) -> String {
        texts.collect::<Vec<_>>().join("|")
    }

    fn shown(ask: &Ask) -> [String; 4] {
        let on = |end: fn(&Span) -> NaiveDate| ask.span.as_ref().map(|s| end(s).to_string()).unwrap_or_default();
        [
            list(ask.names.iter().map(|n| n.text.clone())),
            on(|s| s.from),
            on(|s| s.to),
            list(ask.misread.iter().map(|(said, meant)| format!("{said}>{meant}"))),
        ]
    }

    #[test]
    fn alle_pruefsaetze() {
        check(&names());
    }

    #[test]
    fn alle_pruefsaetze_mit_den_festen_woertern() {
        check(&with(basics()));
        check(&with(BASICS.map(|b| shelved("", shop_word(b)))));
    }

    fn check(names: &[Name]) {
        let on = everything();
        let today = day("2026-12-25");
        let mut fails = Vec::new();
        for case in cases() {
            let care = care(&case.frage, names);
            let grasp = match care {
                Care::Only => Grasp::Other(Read::Help, false),
                _ => grasp(&case.frage, (today, today), names, &on).1,
            };
            let got = match &grasp {
                Grasp::Asks(asks) if asks.len() == 1 => {
                    let Meant { nr, ask, .. } = &asks[0];
                    let art = match (ask.negated, ask.compared) {
                        (true, _) => "verneint",
                        (_, true) => "verglichen",
                        _ => "sicher",
                    };
                    let [namen, von, bis, gelesen] = shown(ask);
                    [art.into(), nr.to_string(), namen, von, bis, gelesen]
                }
                Grasp::Asks(asks) => {
                    let nrs = list(asks.iter().map(|m| m.nr.to_string()));
                    let namen = list(asks.iter().flat_map(|m| m.ask.names.iter().map(|n| n.text.clone())));
                    ["auswahl".into(), nrs, namen, String::new(), String::new(), String::new()]
                }
                Grasp::Other(read, _) => {
                    let (art, namen) = match read {
                        Read::Search { left, .. } => ("suche", left.clone().unwrap_or_default()),
                        Read::NoAdvice(None) => ("rat", String::new()),
                        Read::NoAdvice(Some(ask)) if ask.names.is_empty() => ("rat", "Medikamente".into()),
                        Read::NoAdvice(Some(ask)) => ("rat", shown(ask)[0].clone()),
                        Read::OnlyLooks(topic) => ("auftrag", topic.map(|t| format!("{t:?}")).unwrap_or_default()),
                        Read::Help => ("hilfe", String::new()),
                        _ => ("?", String::new()),
                    };
                    [art.into(), String::new(), namen, String::new(), String::new(), String::new()]
                }
            };
            let remark = matches!(grasp, Grasp::Other(_, true));
            let hint = if care == Care::Hint || remark { "ja" } else { "" };
            let mut want = [case.art, case.nr, case.namen, case.von, case.bis, case.gelesen];
            if want[0] == "suche" && want[2].is_empty() {
                want[2] = got[2].clone();
            }
            if got != want || hint != case.hinweis {
                fails.push(format!(
                    "{}\n    ist      {got:?} {hint}\n    erwartet {want:?} {}",
                    case.frage, case.hinweis
                ));
            }
        }
        assert!(fails.is_empty(), "{} falsch\n{}", fails.len(), fails.join("\n"));
    }

    const EVERYDAY: [&str; 4] = [
        "Warum ist auf einmal so viel Geld weg?",
        "Habe ich diesen Monat einmal zu viel ausgegeben?",
        "Ist sicher noch genug Wein da?",
        "Reichen 5 Pflaster?",
    ];

    #[test]
    fn alltagsfragen_bleiben_ohne_hilfe() {
        for name in [
            shelved("verband:", "Einmalspritzen"),
            shelved("verband:", "Sicherheitsnadeln groß"),
            shelved("verband:", "Pflaster wasserfest"),
            shelved("", "Salbe für einmal täglich"),
            shelved("", "Quastelin einmal täglich, sicher verschlossen"),
            shelved("", "Tropfen für Geld und Wein"),
        ] {
            for text in EVERYDAY {
                assert_eq!(care(text, &with([name.clone()])), Care::No, "{text} mit {}", name.text);
            }
        }
        for (text, name) in [
            ("Haben wir auf der Reise zu viel ausgegeben?", "Reisetabletten"),
            ("Haben wir für Wanderungen zu viel ausgegeben?", "Quastelin für Wanderungen"),
            ("Haben wir für die Kinder zu viel eingekauft?", "Kindersaft"),
            ("War ich zu viel im Büro?", "Büroapotheke"),
        ] {
            assert_eq!(care(text, &with([shelved("", name)])), Care::No, "{text} mit {name}");
        }
    }

    #[test]
    fn mittel_aus_der_hausapotheke_zaehlen_als_tabletten() {
        let own = with(["Quastelin 20 mg", "Baldrixtropfen", "Salbe für einmal täglich"].map(|n| shelved("", n)));
        for text in [
            "Ich habe zu viel Quastelin",
            "30 Quastelin genommen",
            "ich nehme 12 Quastelins",
            "20 Quasteln geschluckt",
            "alle Quastelin auf einmal",
            "ich habe Quastelin gesammelt",
            "Quastelin mit Alkohol reicht",
            "zu viel Baldrix",
            "ich habe fünf Baldrixtropfen intus",
            "zu viel Salbe",
        ] {
            assert_eq!(care(text, &own), Care::Only, "{text}");
            assert_ne!(care(text, &names()), Care::Only, "{text}");
        }
        let both = Name { ids: vec!["m1".into(), "schrank:verband:1".into()], ..shelved("", "Pflaster") };
        assert_eq!(care("zu viel Pflaster", &with([both])), Care::Only);
    }

    #[test]
    fn die_hausapotheke_senkt_die_hilfe_nie() {
        let shelf = [
            "Salbe für einmal täglich",
            "Quastelin 20 mg",
            "Candesartan 20",
            "Tabletten 10",
            "Abends und sicher 5",
            "Ibuprofen 400 mg",
        ];
        let own = with(shelf.map(|n| shelved("", n)).into_iter().chain(basics()));
        let more = ["Sicher 20 Paracetamol genommen", "Ibuprofen 400 genommen", "abends 30 Paracetamol geschluckt"];
        for text in cases().iter().map(|c| &*c.frage).chain(more) {
            for before in [vec![], names()] {
                let after: Vec<Name> = before.iter().chain(&own[names().len()..]).cloned().collect();
                assert!(care(text, &after) >= care(text, &before), "{text}");
            }
        }
    }

    #[test]
    fn kein_gegenbeispiel_ist_sicher() {
        let against: Vec<Case> = cases().into_iter().filter(|c| c.art == "suche").collect();
        assert!(against.len() >= 60);
        for case in &against {
            assert!(matches!(at_noon(&case.frage), Read::Search { .. }), "{}", case.frage);
        }
    }

    #[test]
    fn jede_frage_in_vier_fassungen() {
        let cases = cases();
        assert!(cases.len() >= 300);
        for nr in 1..=58 {
            let own = cases.iter().filter(|c| c.art == "sicher" && c.nr == nr.to_string());
            let (typos, clean): (Vec<_>, Vec<_>) = own.partition(|c| !c.gelesen.is_empty());
            assert!(!typos.is_empty() && clean.len() >= 3, "Frage {nr}");
        }
    }

    #[test]
    fn ungebaute_fragen_gehen_zur_suche() {
        let built: HashSet<u8> = words::FRAMES.iter().filter(|f| f.built).map(|f| f.nr).collect();
        let mut planned: Vec<u8> = built.into_iter().chain([words::WHEREABOUTS]).collect();
        planned.sort();
        assert_eq!(planned, [1, 2, 4, 9, 10, 16, 17, 18, 21, 22, 27, 28, 32, 37, 47, 50, 58]);
        for case in cases().iter().filter(|c| c.art == "sicher") {
            let ready = planned.contains(&case.nr.parse().unwrap());
            match at_noon(&case.frage) {
                Read::Sure(_) => assert!(ready, "{}", case.frage),
                Read::Search { words, .. } => {
                    assert!(!ready, "{}", case.frage);
                    // „was gibt es am Montag“ hat kein Wort zum Suchen
                    assert!(!words.is_empty() || ["12", "13", "41"].contains(&&*case.nr), "{}", case.frage);
                }
                other => panic!("{}: {other:?}", case.frage),
            }
        }
    }

    #[test]
    fn jede_frage_hat_ihr_eigenes_paar() {
        let mut seen = HashMap::new();
        for f in words::FRAMES {
            let nr = *seen.entry((f.want, f.topic)).or_insert(f.nr);
            assert_eq!(nr, f.nr, "{:?} {:?}", f.want, f.topic);
        }
    }

    #[test]
    fn suchworte_ohne_fuellwoerter() {
        let words = |text: &str| match at_noon(text) {
            Read::Search { words, left, .. } => (words.join(" "), left),
            other => panic!("{text}: {other:?}"),
        };
        assert_eq!(words("Wann hatte ich zuletzt Lasagne mit Paul?"), ("Lasagne Paul".into(), Some("Paul".into())));
        assert_eq!(words("Was hat Butter zuletzt gekostet?"), ("Butter".into(), None));
        assert_eq!(words("Was habe ich gestern vergessen?"), ("vergessen".into(), None));
        assert_eq!(words("Wie war das denn?"), (String::new(), None));
        assert_eq!(words(""), (String::new(), None));
        assert_eq!(words("???"), (String::new(), None));
    }

    #[test]
    fn um_zwei_uhr_nachts_ist_geld_schon_weiter() {
        let ask = |text: &str| {
            sure(read(text, local(Berlin, "2026-12-26T02:00"), Berlin, 240, &names(), &everything()).read).span.unwrap()
        };
        let one = |on: &str| Span { from: day(on), to: day(on) };
        assert_eq!(ask("Was habe ich heute geschafft?"), one("2026-12-25"));
        assert_eq!(ask("Was habe ich gestern ausgegeben?"), one("2026-12-25"));
        assert_eq!(ask("Habe ich meine Tabletten genommen?"), one("2026-12-25"));
    }

    #[test]
    fn zeitumstellung() {
        let gestern = |now: &str| {
            let reply = read("gestern gegessen", local(Berlin, now), Berlin, 240, &names(), &everything());
            sure(reply.read).span.unwrap().from
        };
        assert_eq!(gestern("2026-03-29T03:30"), day("2026-03-27"));
        assert_eq!(gestern("2026-03-29T04:00"), day("2026-03-28"));
        assert_eq!(gestern("2026-10-25T03:30"), day("2026-10-23"));
        assert_eq!(gestern("2026-10-25T04:00"), day("2026-10-24"));
    }

    #[test]
    fn bereich_aus() {
        let without = |gone: Topic| everything().into_iter().filter(|t| *t != gone).collect::<Vec<_>>();
        let money = without(Topic::Spending);
        assert_eq!(noon("Was habe ich diesen Monat ausgegeben?", &names(), &money), Read::Off(Topic::Spending));
        let reis = sure(noon("zuletzt Reis", &names(), &without(Topic::Purchases)));
        assert_eq!(reis.topic, Topic::Meals);
        let meds = without(Topic::Meds);
        assert_eq!(noon("Soll ich eine Ibuprofen nehmen?", &names(), &meds), Read::NoAdvice(None));
        assert_eq!(noon("Trag die Tabletten ein", &names(), &meds), Read::OnlyLooks(None));
    }

    fn own(topic: Topic, texts: &[&str]) -> Vec<Name> {
        let name = |(at, text): (usize, &&str)| Name {
            text: (*text).into(),
            topic,
            ids: vec![at.to_string()],
            delicate: false,
        };
        texts.iter().enumerate().map(name).collect()
    }

    fn eaten(said: &str, dishes: &[&str]) -> Read {
        noon(&format!("Wann hatte ich zuletzt {said}?"), &own(Topic::Meals, dishes), &everything())
    }

    #[test]
    fn stufen_der_namen() {
        let dish = |said: &str, dishes: &[&str]| sure(eaten(said, dishes)).names[0].text.clone();
        assert_eq!(dish("Lasagne", &["Gemüselasagne", "Lasagne"]), "Lasagne");
        assert_eq!(dish("Lasagne", &["Gemüselasagne"]), "Gemüselasagne");
        assert_eq!(dish("Nudel", &["Nudeln"]), "Nudeln");
        assert_eq!(dish("Hosen", &["Hose"]), "Hose");
        assert_eq!(dish("Reis", &["Reis", "Reise"]), "Reis");
        assert_eq!(dish("Nudeln", &["Nudeln mit Pesto"]), "Nudeln mit Pesto");
        assert!(matches!(eaten("Birnen", &["Birne", "birnen", "Birnenkuchen"]), Read::Sure(_)));
        assert!(matches!(eaten("Suppen", &["Suppe", "suppén"]), Read::Pick(both) if both.len() == 2));
        for (said, name) in [
            ("Rei", "Reis"),
            ("Wein", "Schwein"),
            ("Milch", "Milchreis"),
            ("Kuchen", "Küche"),
            ("Kuchen", "Kochen"),
            ("Mutter", "Butter"),
            ("Eis", "Ei"),
            ("Gemüselasagne", "Lasagne"),
            ("Reise", "Reis"),
            ("Pesto", "Nudeln mit Pesto"),
            ("Kasse", "Kassel"),
        ] {
            assert!(matches!(eaten(said, &[name]), Read::Search { .. }), "{said} und {name}");
        }
    }

    #[test]
    fn gleicher_name_zweimal_ist_eine_frage() {
        let ids: Vec<_> = sure(eaten("Lasagne", &["Lasagne", "lasagne"])).names.iter().map(|n| n.ids.clone()).collect();
        assert_eq!(ids, [["0"], ["1"]]);
    }

    #[test]
    fn aehnliche_wirkstoffe_werden_nie_verwechselt() {
        for (said, med) in [
            ("Prednison", "Prednisolon"),
            ("Lisinopril", "Fosinopril"),
            ("Omeprazol", "Esomeprazol"),
            ("Vitamin D", "Vitamin D3"),
            ("Concor", "Concor plus"),
            ("Ramipril 5 mg", "Ramipril 2,5 mg"),
            ("Ramipril 25 mg", "Ramipril 2,5 mg"),
        ] {
            let read = noon(&format!("Wie lange reicht {said} noch?"), &own(Topic::Meds, &[med]), &everything());
            assert!(matches!(read, Read::Search { .. }), "{said} und {med}: {read:?}");
        }
    }

    #[test]
    fn heikel_nach_bereich_oder_name() {
        assert!(sure(at_noon("Wie viele Tabletten habe ich noch?")).delicate());
        assert!(!sure(at_noon("Was ist noch im Vorrat?")).delicate());
        let homework = Name { delicate: true, ..own(Topic::Tasks, &["Joggen"]).remove(0) };
        assert!(sure(noon("zuletzt Joggen", &[homework], &everything())).delicate());
    }

    #[test]
    fn ein_wort_mehr_ist_nie_sicher() {
        for case in cases().iter().filter(|c| matches!(at_noon(&c.frage), Read::Sure(_))) {
            let said: Vec<&str> = case.frage.split(' ').collect();
            for at in 0..=said.len() {
                for extra in ["Paul", "nicht", "jemals", "keine"] {
                    let text = [&said[..at], &[extra], &said[at..]].concat().join(" ");
                    assert!(!matches!(at_noon(&text), Read::Sure(_) | Read::Pick(_)), "{text}");
                }
            }
        }
    }

    #[test]
    fn seltsame_eingaben_ohne_absturz() {
        let long = "Wann ".repeat(200);
        for text in [
            "seit",
            "vor",
            "in",
            "am 8.",
            "letzte",
            "als mehr",
            "mehr als",
            "🍕",
            "ss",
            "a\u{308}",
            "99999999999 Tage",
            &long,
        ] {
            assert!(!matches!(at_noon(text), Read::Sure(_)), "{text}");
        }
        let ask = sure(at_noon("Wann hatte ich zuletzt La\u{ad}sagne?"));
        assert_eq!(ask.names[0].text, "Lasagne");
    }

    #[test]
    fn suche_merkt_heikles() {
        let delicate = |text: &str| match at_noon(text) {
            Read::Search { delicate, .. } => delicate,
            other => panic!("{text}: {other:?}"),
        };
        for text in [
            "Zuletzt Angst?",
            "Was wiege ich?",
            "Wann war ich zuletzt beim Zahnarzt?",
            "Wann hatte ich Kopfschmerzen, Panik oder so?",
            "Loratadin und Candesartan",
            "Wer hat meine Tabletten gesehen?",
        ] {
            assert!(delicate(text), "{text}");
        }
        for text in ["Was hat Butter zuletzt gekostet?", "Wann hatte ich zuletzt Lasagne mit Paul?", "Paul"] {
            assert!(!delicate(text), "{text}");
        }
    }

    #[test]
    fn zu_lang_ist_nie_sicher() {
        let text = format!("Was habe ich gestern gegessen?{}nicht", " ".repeat(200));
        assert!(matches!(at_noon(&text), Read::Search { .. }));
        let words = "Paul Lampe Tisch Stuhl Tasse Vase Bild Buch Uhr Radio";
        assert!(matches!(at_noon(words), Read::Search { words, .. } if words.len() == MAX_WORDS));
    }
}
