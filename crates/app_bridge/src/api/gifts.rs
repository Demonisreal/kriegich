use domain::gifts;

use crate::api::tasks::parse_day;

pub enum GiftDay {
    Birthday,
    Christmas,
    Other,
}

pub enum GiftState {
    Idea,
    Got,
    Given,
}

pub struct PersonFact {
    pub id: String,
    pub birth_month: Option<u32>,
    pub birth_day: Option<u32>,
    pub christmas: bool,
    pub quiet_until: Option<String>,
}

/// Ohne `person_id` ein eigener Wunsch.
pub struct GiftFact {
    pub person_id: Option<String>,
    pub state: GiftState,
    pub occasion: Option<GiftDay>,
    pub feast_day: Option<String>,
    pub cents: Option<i64>,
}

pub struct GiftFeast {
    pub day: String,
    pub occasion: GiftDay,
}

/// `spent` in Cent für `next`; `past` ist vorbei und noch „Besorgt“.
pub struct GiftCard {
    pub person_id: String,
    pub next: Option<GiftFeast>,
    pub past: Option<GiftFeast>,
    pub spent: i64,
}

pub struct GiftHint {
    pub person_ids: Vec<String>,
    pub occasion: GiftDay,
    pub day: String,
    pub ideas: u32,
}

fn from_day(occasion: gifts::Occasion) -> GiftDay {
    match occasion {
        gifts::Occasion::Birthday => GiftDay::Birthday,
        gifts::Occasion::Christmas => GiftDay::Christmas,
        gifts::Occasion::Other => GiftDay::Other,
    }
}

fn from_feast(feast: gifts::Feast) -> GiftFeast {
    GiftFeast { day: feast.on.to_string(), occasion: from_day(feast.occasion) }
}

fn to_person(p: PersonFact) -> Result<gifts::Person, String> {
    Ok(gifts::Person {
        id: p.id,
        birthday: p.birth_month.zip(p.birth_day),
        christmas: p.christmas,
        quiet_until: p.quiet_until.as_deref().map(parse_day).transpose()?,
    })
}

fn to_people(people: Vec<PersonFact>) -> Result<Vec<gifts::Person>, String> {
    people.into_iter().map(to_person).collect()
}

fn to_state(state: GiftState) -> gifts::GiftState {
    match state {
        GiftState::Idea => gifts::GiftState::Idea,
        GiftState::Got => gifts::GiftState::Got,
        GiftState::Given => gifts::GiftState::Given,
    }
}

fn to_gift(g: GiftFact) -> Result<gifts::Gift, String> {
    Ok(gifts::Gift {
        person_id: g.person_id,
        state: to_state(g.state),
        occasion: g.occasion.map(|o| match o {
            GiftDay::Birthday => gifts::Occasion::Birthday,
            GiftDay::Christmas => gifts::Occasion::Christmas,
            GiftDay::Other => gifts::Occasion::Other,
        }),
        feast_day: g.feast_day.as_deref().map(parse_day).transpose()?,
        cents: g.cents,
    })
}

fn to_gifts(rows: Vec<GiftFact>) -> Result<Vec<gifts::Gift>, String> {
    rows.into_iter().map(to_gift).collect()
}

/// Die nächste Person zuerst, ohne Datum am Ende.
#[flutter_rust_bridge::frb(sync)]
pub fn gift_cards(people: Vec<PersonFact>, gifts: Vec<GiftFact>, today: String) -> Result<Vec<GiftCard>, String> {
    let (people, gifts, today) = (to_people(people)?, to_gifts(gifts)?, parse_day(&today)?);
    Ok(gifts::cards(&people, today)
        .into_iter()
        .map(|card| GiftCard {
            spent: card.next.map_or(0, |feast| gifts::spent(&gifts, &card.person_id, feast)),
            next: card.next.map(from_feast),
            past: gifts::late(&gifts, &card.person_id, today).map(from_feast),
            person_id: card.person_id,
        })
        .collect())
}

#[flutter_rust_bridge::frb(sync)]
pub fn gift_hint(people: Vec<PersonFact>, gifts: Vec<GiftFact>, today: String) -> Result<Option<GiftHint>, String> {
    Ok(gifts::hint(&to_people(people)?, &to_gifts(gifts)?, parse_day(&today)?).map(|h| GiftHint {
        person_ids: h.person_ids,
        occasion: from_day(h.occasion),
        day: h.on.to_string(),
        ideas: h.ideas,
    }))
}

/// Anlass, der mit dem neuen Stand gespeichert wird.
#[flutter_rust_bridge::frb(sync)]
pub fn book_gift(gift: GiftFact, person: PersonFact, to: GiftState, today: String) -> Result<Option<GiftFeast>, String> {
    let (gift, person, today) = (to_gift(gift)?, to_person(person)?, parse_day(&today)?);
    Ok(gifts::book(&gift, &person, to_state(to), today).map(from_feast))
}

/// Anlass nach einer Änderung an der Person.
#[flutter_rust_bridge::frb(sync)]
pub fn rebook_gift(gift: GiftFact, person: PersonFact, today: String) -> Result<Option<GiftFeast>, String> {
    Ok(gifts::rebook(&to_gift(gift)?, &to_person(person)?, parse_day(&today)?).map(from_feast))
}

/// Leer, wenn es den Tag in keinem Jahr gibt, etwa den 31. April.
#[flutter_rust_bridge::frb(sync)]
pub fn next_birthday(month: u32, day: u32, today: String) -> Result<Option<String>, String> {
    Ok(gifts::next_date(month, day, parse_day(&today)?).map(|d| d.to_string()))
}

/// Cent, leer bei allem, was kein Preis ist.
#[flutter_rust_bridge::frb(sync)]
pub fn gift_price(text: String) -> Option<i64> {
    gifts::price(&text)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn person(id: &str, month: u32, day: u32) -> PersonFact {
        PersonFact {
            id: id.into(),
            birth_month: Some(month),
            birth_day: Some(day),
            christmas: false,
            quiet_until: None,
        }
    }

    fn gift(state: GiftState, cents: Option<i64>) -> GiftFact {
        let (occasion, feast_day) = match state {
            GiftState::Idea => (None, None),
            _ => (Some(GiftDay::Birthday), Some("2027-01-14".into())),
        };
        GiftFact { person_id: Some("a".into()), state, occasion, feast_day, cents }
    }

    #[test]
    fn karte_mit_anlass_und_summe() {
        let nobody = PersonFact { birth_month: None, ..person("z", 1, 1) };
        let gifts = vec![gift(GiftState::Got, Some(3500)), gift(GiftState::Idea, Some(900))];
        let cards = gift_cards(vec![nobody, person("a", 1, 14)], gifts, "2026-12-24".into()).unwrap();
        assert_eq!(cards.iter().map(|c| c.person_id.as_str()).collect::<Vec<_>>(), ["a", "z"]);
        assert_eq!(cards[0].next.as_ref().unwrap().day, "2027-01-14");
        assert!(cards[0].past.is_none());
        assert_eq!((cards[0].spent, cards[1].spent), (3500, 0));
        assert!(cards[1].next.is_none());
    }

    #[test]
    fn anlass_buchen_und_nachziehen() {
        let today = || "2026-12-24".to_string();
        let got = book_gift(gift(GiftState::Idea, None), person("a", 1, 14), GiftState::Got, today()).unwrap();
        assert_eq!(got.unwrap().day, "2027-01-14");
        let moved = rebook_gift(gift(GiftState::Got, None), person("a", 1, 15), today()).unwrap();
        assert_eq!(moved.unwrap().day, "2027-01-15");
        let cards = gift_cards(vec![person("a", 1, 14)], vec![gift(GiftState::Got, None)], "2027-01-15".into());
        assert_eq!(cards.unwrap()[0].past.as_ref().unwrap().day, "2027-01-14");
    }

    #[test]
    fn hinweis_und_kaputter_tag() {
        let ask = |quiet: Option<&str>| {
            let anna = PersonFact { quiet_until: quiet.map(Into::into), ..person("a", 1, 14) };
            gift_hint(vec![anna], vec![gift(GiftState::Idea, None)], "2026-12-24".into())
        };
        let hint = ask(None).unwrap().unwrap();
        assert_eq!((hint.day.as_str(), hint.ideas), ("2027-01-14", 1));
        assert!(ask(Some("2027-01-14")).unwrap().is_none());
        assert_eq!(ask(Some("bald")).err().unwrap(), "kein Datum: bald");
    }
}
