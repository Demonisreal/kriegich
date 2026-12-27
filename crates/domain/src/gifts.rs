use chrono::{Datelike, Days, NaiveDate};

const HINT_DAYS: i64 = 21;
const LATE_DAYS: u64 = 28;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Occasion {
    Birthday,
    Christmas,
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GiftState {
    Idea,
    Got,
    Given,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Person {
    pub id: String,
    pub birthday: Option<(u32, u32)>,
    pub christmas: bool,
    pub quiet_until: Option<NaiveDate>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Gift {
    pub person_id: Option<String>,
    pub state: GiftState,
    pub occasion: Option<Occasion>,
    pub feast_day: Option<NaiveDate>,
    pub cents: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct Feast {
    pub on: NaiveDate,
    pub occasion: Occasion,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hint {
    pub person_ids: Vec<String>,
    pub occasion: Occasion,
    pub on: NaiveDate,
    pub ideas: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Card {
    pub person_id: String,
    pub next: Option<Feast>,
}

pub fn next_date(month: u32, day: u32, today: NaiveDate) -> Option<NaiveDate> {
    let on = |year| {
        let day = if (month, day) == (2, 29) && NaiveDate::from_ymd_opt(year, 2, 29).is_none() { 28 } else { day };
        NaiveDate::from_ymd_opt(year, month, day)
    };
    [today.year(), today.year() + 1].into_iter().filter_map(on).find(|d| *d >= today)
}

fn feasts(person: &Person, today: NaiveDate) -> impl Iterator<Item = Feast> {
    let birthday = person.birthday.map(|date| (date, Occasion::Birthday));
    let christmas = person.christmas.then_some(((12, 24), Occasion::Christmas));
    birthday
        .into_iter()
        .chain(christmas)
        .filter_map(move |((month, day), occasion)| Some(Feast { on: next_date(month, day, today)?, occasion }))
}

pub fn cards(people: &[Person], today: NaiveDate) -> Vec<Card> {
    let mut cards: Vec<Card> = people
        .iter()
        .map(|p| Card {
            person_id: p.id.clone(),
            next: feasts(p, today).min(),
        })
        .collect();
    cards.sort_by(|a, b| (a.next.is_none(), a.next, &a.person_id).cmp(&(b.next.is_none(), b.next, &b.person_id)));
    cards
}

fn close(feast: Feast, today: NaiveDate) -> bool {
    (feast.on - today).num_days() <= HINT_DAYS
}

fn given_for(person: &Person, today: NaiveDate) -> Option<Feast> {
    let past = |ago: u64| {
        let day = today.checked_sub_days(Days::new(ago))?;
        feasts(person, day).filter(|f| f.on == day).min()
    };
    let soon = feasts(person, today).min().filter(|f| close(*f, today));
    past(0).or_else(|| past(1)).or(soon).or_else(|| (2..=LATE_DAYS).find_map(past))
}

impl Gift {
    fn feast(&self) -> Option<Feast> {
        Some(Feast { on: self.feast_day?, occasion: self.occasion? })
    }
}

/// Der Anlass, der mit dem neuen Stand gespeichert wird; Besorgtes behält ihn, auch wenn er vorbei ist.
pub fn book(gift: &Gift, person: &Person, to: GiftState, today: NaiveDate) -> Option<Feast> {
    let kept = gift.feast().filter(|f| f.occasion != Occasion::Other);
    match to {
        GiftState::Idea => None,
        GiftState::Got => kept.or_else(|| feasts(person, today).min()),
        // für nächstes Jahr besorgt und kurz nach dem Anlass verschenkt war ein Nachzügler
        GiftState::Given => kept
            .filter(|f| close(*f, today))
            .or_else(|| given_for(person, today))
            .or(kept)
            .or(Some(Feast { on: today, occasion: Occasion::Other })),
    }
}

/// Nach neuem Geburtstag oder Weihnachtsschalter: was noch kommt, wandert mit.
pub fn rebook(gift: &Gift, person: &Person, today: NaiveDate) -> Option<Feast> {
    let old = gift.feast();
    if gift.state == GiftState::Idea || old.is_some_and(|f| f.on < today || f.occasion == Occasion::Other) {
        return old;
    }
    let same = old.and_then(|old| feasts(person, today).find(|f| f.occasion == old.occasion));
    same.or_else(|| if gift.state == GiftState::Got { feasts(person, today).min() } else { old })
}

/// Vorbei und noch „Besorgt“; nach vier Wochen fragt die Karte nicht mehr.
pub fn late(gifts: &[Gift], person: &str, today: NaiveDate) -> Option<Feast> {
    gifts
        .iter()
        .filter(|g| g.state == GiftState::Got && g.person_id.as_deref() == Some(person))
        .filter_map(Gift::feast)
        .filter(|f| (1..=LATE_DAYS as i64).contains(&(today - f.on).num_days()))
        .max()
}

fn covers(gift: &Gift, person: &str, feast: Feast) -> bool {
    gift.state != GiftState::Idea && gift.person_id.as_deref() == Some(person) && gift.feast() == Some(feast)
}

pub fn hint(people: &[Person], gifts: &[Gift], today: NaiveDate) -> Option<Hint> {
    let mut open: Vec<(Feast, &String)> = Vec::new();
    for p in people {
        let wanted = feasts(p, today).filter(|f| {
            (1..=HINT_DAYS).contains(&(f.on - today).num_days())
                && p.quiet_until.is_none_or(|until| until < f.on)
                && !gifts.iter().any(|g| covers(g, &p.id, *f))
        });
        open.extend(wanted.map(|f| (f, &p.id)));
    }
    open.sort_unstable();
    let feast = open.first()?.0;
    let person_ids: Vec<String> = open.iter().take_while(|(f, _)| *f == feast).map(|(_, id)| id.to_string()).collect();
    let ideas = gifts
        .iter()
        .filter(|g| g.state == GiftState::Idea && g.person_id.as_ref().is_some_and(|id| person_ids.contains(id)))
        .count();
    Some(Hint { person_ids, occasion: feast.occasion, on: feast.on, ideas: ideas as u32 })
}

pub fn spent(gifts: &[Gift], person: &str, feast: Feast) -> i64 {
    gifts.iter().filter(|g| covers(g, person, feast)).filter_map(|g| g.cents).fold(0, i64::saturating_add)
}

pub fn price(text: &str) -> Option<i64> {
    let text = text.trim().trim_end_matches('€').trim_end();
    let (euros, cents) = text.split_once([',', '.']).unwrap_or((text, "00"));
    let digits = |part: &str| !part.is_empty() && part.bytes().all(|b| b.is_ascii_digit());
    if !digits(euros) || !digits(cents) || cents.len() > 2 {
        return None;
    }
    format!("{euros}{cents:0<2}").parse().ok()
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde_json::{Value, json};

    use super::*;
    use crate::motivation::tests::day;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        #[serde(flatten)]
        call: Call,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(tag = "call", content = "args", rename_all = "snake_case")]
    enum Call {
        NextDate(DateArgs),
        Cards(CardArgs),
        Hint(HintArgs),
        Spent(SpentArgs),
        Price(Vec<String>),
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct DateArgs {
        month: u32,
        day: u32,
        today: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CardArgs {
        today: String,
        people: Vec<CasePerson>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct HintArgs {
        today: String,
        people: Vec<CasePerson>,
        #[serde(default)]
        gifts: Vec<CaseGift>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct SpentArgs {
        person: String,
        occasion: String,
        on: String,
        gifts: Vec<CaseGift>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CasePerson {
        id: String,
        birthday: Option<(u32, u32)>,
        #[serde(default)]
        christmas: bool,
        quiet_until: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CaseGift {
        #[serde(rename = "for")]
        person: Option<String>,
        state: String,
        occasion: Option<String>,
        feast_day: Option<String>,
        cents: Option<i64>,
    }

    fn occasion(s: &str) -> Occasion {
        match s {
            "birthday" => Occasion::Birthday,
            "christmas" => Occasion::Christmas,
            "other" => Occasion::Other,
            _ => panic!("kein Anlass: {s}"),
        }
    }

    fn name(occasion: Occasion) -> &'static str {
        match occasion {
            Occasion::Birthday => "birthday",
            Occasion::Christmas => "christmas",
            Occasion::Other => "other",
        }
    }

    impl CasePerson {
        fn to_person(&self) -> Person {
            Person {
                id: self.id.clone(),
                birthday: self.birthday,
                christmas: self.christmas,
                quiet_until: self.quiet_until.as_deref().map(day),
            }
        }
    }

    impl CaseGift {
        fn to_gift(&self) -> Gift {
            Gift {
                person_id: self.person.clone(),
                state: match self.state.as_str() {
                    "idea" => GiftState::Idea,
                    "got" => GiftState::Got,
                    "given" => GiftState::Given,
                    other => panic!("kein Stand: {other}"),
                },
                occasion: self.occasion.as_deref().map(occasion),
                feast_day: self.feast_day.as_deref().map(day),
                cents: self.cents,
            }
        }
    }

    fn run(call: Call) -> Value {
        match call {
            Call::NextDate(a) => next_date(a.month, a.day, day(&a.today)).map(|d| d.to_string()).into(),
            Call::Cards(a) => {
                let people: Vec<Person> = a.people.iter().map(CasePerson::to_person).collect();
                let feast = |f: Feast| json!([name(f.occasion), f.on.to_string()]);
                cards(&people, day(&a.today))
                    .into_iter()
                    .map(|Card { person_id, next }| json!({ "id": person_id, "next": next.map(feast) }))
                    .collect()
            }
            Call::Hint(a) => {
                let people: Vec<Person> = a.people.iter().map(CasePerson::to_person).collect();
                let gifts: Vec<Gift> = a.gifts.iter().map(CaseGift::to_gift).collect();
                hint(&people, &gifts, day(&a.today))
                    .map(|h| {
                        json!({
                            "people": h.person_ids,
                            "occasion": name(h.occasion),
                            "on": h.on.to_string(),
                            "ideas": h.ideas,
                        })
                    })
                    .into()
            }
            Call::Spent(a) => {
                let gifts: Vec<Gift> = a.gifts.iter().map(CaseGift::to_gift).collect();
                let feast = Feast { on: day(&a.on), occasion: occasion(&a.occasion) };
                spent(&gifts, &a.person, feast).into()
            }
            Call::Price(texts) => texts.iter().map(|t| price(t)).collect(),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/gifts");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 57);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let Case { fall, call, expect } = serde_json::from_str(&fs::read_to_string(path).unwrap())
                .unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(call);
            if got != expect {
                fails.push(format!("{name} ({fall}): ist {got}, erwartet {expect}"));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    fn person(id: &str, birthday: (u32, u32)) -> Person {
        Person { id: id.into(), birthday: Some(birthday), christmas: true, quiet_until: None }
    }

    #[test]
    fn nein_danke_gilt_bis_nach_dem_anlass_und_im_jahr_darauf_nicht_mehr() {
        let mut anna = Person { christmas: false, ..person("anna", (1, 14)) };
        let on = hint(std::slice::from_ref(&anna), &[], day("2026-12-24")).unwrap().on;
        anna.quiet_until = Some(on);
        let again = day("2026-12-24").iter_days().find(|d| hint(std::slice::from_ref(&anna), &[], *d).is_some());
        assert_eq!(again, Some(day("2027-12-24")));
    }

    #[test]
    fn verschenkt_gehoert_zum_letzten_oder_nahen_anlass() {
        let anna = Person { christmas: false, ..person("anna", (1, 14)) };
        for (today, on) in [
            ("2026-12-23", None),
            ("2026-12-24", Some("2027-01-14")),
            ("2027-01-14", Some("2027-01-14")),
            ("2027-01-15", Some("2027-01-14")),
            ("2027-02-11", Some("2027-01-14")),
            ("2027-02-12", None),
        ] {
            let feast = on.map(|on| Feast { on: day(on), occasion: Occasion::Birthday });
            assert_eq!(given_for(&anna, day(today)), feast, "{today}");
        }
        // Geburtstag am 20.12.: am Tag danach zählt er noch, dann Weihnachten
        let ben = person("ben", (12, 20));
        let occasion = |today| given_for(&ben, day(today)).map(|f| f.occasion);
        assert_eq!(occasion("2026-12-21"), Some(Occasion::Birthday));
        // heute ist näher als gestern
        let cleo = person("cleo", (12, 23));
        assert_eq!(given_for(&cleo, day("2026-12-24")).map(|f| f.occasion), Some(Occasion::Christmas));
        assert_eq!(occasion("2026-12-22"), Some(Occasion::Christmas));
        assert_eq!(occasion("2026-12-27"), Some(Occasion::Christmas));
        assert_eq!(given_for(&Person { birthday: None, christmas: false, ..ben }, day("2026-12-24")), None);
    }

    fn gift(state: GiftState, feast: Option<Feast>) -> Gift {
        Gift {
            person_id: Some("anna".into()),
            state,
            occasion: feast.map(|f| f.occasion),
            feast_day: feast.map(|f| f.on),
            cents: None,
        }
    }

    fn feast(occasion: Occasion, on: &str) -> Option<Feast> {
        Some(Feast { on: day(on), occasion })
    }

    #[test]
    fn besorgt_fuer_weihnachten_laesst_den_geburtstag_offen() {
        let anna = person("anna", (1, 14));
        let eve = book(&gift(GiftState::Idea, None), &anna, GiftState::Got, day("2026-12-20"));
        assert_eq!(eve, feast(Occasion::Christmas, "2026-12-24"));
        let mut got = gift(GiftState::Got, eve);
        for today in ["2026-12-25", "2027-01-13"] {
            let hint = hint(std::slice::from_ref(&anna), std::slice::from_ref(&got), day(today)).unwrap();
            assert_eq!(hint.occasion, Occasion::Birthday, "{today}");
            assert_eq!(late(std::slice::from_ref(&got), "anna", day(today)), eve, "{today}");
            assert_eq!(book(&got, &anna, GiftState::Given, day(today)), eve, "{today}");
        }
        let asks = |today| late(&[gift(GiftState::Got, eve)], "anna", day(today));
        assert_eq!((asks("2026-12-24"), asks("2027-01-21"), asks("2027-01-22")), (None, eve, None));
        got.state = GiftState::Given;
        assert_eq!(late(&[got], "anna", day("2026-12-25")), None);
    }

    #[test]
    fn verschenkt_nimmt_den_gemerkten_anlass() {
        let anna = Person { christmas: false, ..person("anna", (1, 14)) };
        let next = feast(Occasion::Birthday, "2028-01-14");
        let given = |stand, today| book(&gift(GiftState::Got, stand), &anna, GiftState::Given, day(today));
        // früh verschenkt stillt den Hinweis zu dem Tag, für den es besorgt war
        assert_eq!(given(next, "2027-10-01"), next);
        // am 16.1. nachgekauft und gleich übergeben
        assert_eq!(given(next, "2027-01-17"), feast(Occasion::Birthday, "2027-01-14"));
        // einfach so geschenkt, ohne vorher „Besorgt“
        let plain = book(&gift(GiftState::Idea, None), &anna, GiftState::Given, day("2027-10-01"));
        assert_eq!(plain, feast(Occasion::Other, "2027-10-01"));
        // versehentlich verschenkt, wieder besorgt
        let back = |stand, today| book(&gift(GiftState::Given, stand), &anna, GiftState::Got, day(today));
        let past = feast(Occasion::Birthday, "2027-01-14");
        assert_eq!(back(past, "2027-01-16"), past);
        assert_eq!(back(plain, "2027-10-02"), next);
        assert_eq!(book(&gift(GiftState::Got, next), &anna, GiftState::Idea, day("2027-10-01")), None);
    }

    #[test]
    fn neues_datum_nimmt_mit_was_noch_kommt() {
        let anna = person("anna", (1, 15));
        let today = day("2027-01-10");
        let moved = |state, stand| rebook(&gift(state, stand), &anna, today);
        let (old, new) = (feast(Occasion::Birthday, "2027-01-14"), feast(Occasion::Birthday, "2027-01-15"));
        assert_eq!(moved(GiftState::Got, old), new);
        assert_eq!(moved(GiftState::Given, old), new);
        assert_eq!(moved(GiftState::Got, None), new);
        assert_eq!(moved(GiftState::Idea, None), None);
        for stays in [feast(Occasion::Birthday, "2026-01-14"), feast(Occasion::Other, "2027-01-10")] {
            assert_eq!(moved(GiftState::Given, stays), stays);
        }
        // Weihnachten abgeschaltet: Besorgtes gilt dem nächsten Anlass, Verschenktes bleibt stehen
        let anna = Person { christmas: false, ..anna };
        let eve = feast(Occasion::Christmas, "2027-12-24");
        assert_eq!(rebook(&gift(GiftState::Got, eve), &anna, today), new);
        assert_eq!(rebook(&gift(GiftState::Given, eve), &anna, today), eve);
    }

    #[test]
    fn reihenfolge_der_eingabe_ist_egal() {
        let mut people = [person("c", (12, 24)), person("a", (12, 24)), person("b", (2, 29))];
        let today = day("2026-12-10");
        let (hinted, order) = (hint(&people, &[], today), cards(&people, today));
        assert_eq!(hinted.as_ref().unwrap().person_ids, ["a", "c"]);
        people.reverse();
        assert_eq!((hint(&people, &[], today), cards(&people, today)), (hinted, order));
    }

    #[test]
    fn kaputte_werte_ohne_absturz() {
        let people = [person("a", (0, 0)), person("b", (13, 1)), person("c", (u32::MAX, u32::MAX))];
        let dear = Gift {
            person_id: Some("a".into()),
            state: GiftState::Got,
            occasion: Some(Occasion::Christmas),
            feast_day: Some(day("2026-12-24")),
            cents: Some(i64::MAX),
        };
        for today in [NaiveDate::MIN, day("2028-02-29"), NaiveDate::MAX] {
            hint(&people, std::slice::from_ref(&dear), today);
            late(std::slice::from_ref(&dear), "a", today);
            people.iter().for_each(|p| assert!(rebook(&dear, p, today).is_some()));
            people.iter().for_each(|p| assert!(given_for(p, today).is_none_or(|f| f.occasion == Occasion::Christmas)));
            assert_eq!(cards(&people, today).len(), 3);
        }
        let eve = Feast { on: day("2026-12-24"), occasion: Occasion::Christmas };
        assert_eq!(spent(&[dear.clone(), dear], "a", eve), i64::MAX);
    }
}
