use domain::ideas;

use crate::api::tasks::parse_day;

pub enum IdeaKind {
    Watch,
    Play,
    Place,
    People,
    Hobby,
}

pub enum Company {
    Alone,
    Together,
    Any,
}

/// `energy` 1 bis 3, `span` und `cost` 0 bis 2.
pub struct IdeaFact {
    pub id: String,
    pub kind: IdeaKind,
    pub energy: u8,
    pub span: u8,
    pub cost: u8,
    pub dry: bool,
    pub company: bool,
    pub again: bool,
}

/// `liked` 1 eher nicht, 2 ging so, 3 gern.
pub struct IdeaPast {
    pub idea_id: String,
    pub day: String,
    pub liked: Option<u8>,
}

/// `rain` fehlt ohne Wetter.
pub struct IdeaAsk {
    pub energy: u8,
    pub span: u8,
    pub cost: u8,
    pub company: Company,
    pub rain: Option<bool>,
}

/// Alle passenden Ideen, die beste zuerst.
#[flutter_rust_bridge::frb(sync)]
pub fn pick_ideas(
    ideas: Vec<IdeaFact>,
    log: Vec<IdeaPast>,
    ask: IdeaAsk,
    today: String,
) -> Result<Vec<String>, String> {
    let ideas: Vec<_> = ideas
        .into_iter()
        .map(|i| ideas::Idea {
            id: i.id,
            kind: match i.kind {
                IdeaKind::Watch => ideas::IdeaKind::Watch,
                IdeaKind::Play => ideas::IdeaKind::Play,
                IdeaKind::Place => ideas::IdeaKind::Place,
                IdeaKind::People => ideas::IdeaKind::People,
                IdeaKind::Hobby => ideas::IdeaKind::Hobby,
            },
            energy: i.energy,
            span: i.span,
            cost: i.cost,
            dry: i.dry,
            company: i.company,
            again: i.again,
        })
        .collect();
    let log = log
        .into_iter()
        .map(|d| Ok(ideas::IdeaDone { idea_id: d.idea_id, day: parse_day(&d.day)?, liked: d.liked }))
        .collect::<Result<Vec<_>, String>>()?;
    let ask = ideas::Ask {
        energy: ask.energy,
        span: ask.span,
        cost: ask.cost,
        with: match ask.company {
            Company::Alone => ideas::With::Alone,
            Company::Together => ideas::With::Company,
            Company::Any => ideas::With::Any,
        },
        rain: ask.rain,
    };
    Ok(ideas::pick(&ideas, &log, &ask, parse_day(&today)?))
}

/// Vorbelegung für „Kraft“ aus dem Antrieb von heute, sonst von gestern.
#[flutter_rust_bridge::frb(sync)]
pub fn idea_energy(today: Option<u8>, yesterday: Option<u8>) -> u8 {
    ideas::energy(today, yesterday)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn idea(id: &str, dry: bool, company: bool) -> IdeaFact {
        IdeaFact { id: id.into(), kind: IdeaKind::Place, energy: 1, span: 0, cost: 0, dry, company, again: true }
    }

    fn ask(company: Company, rain: Option<bool>) -> IdeaAsk {
        IdeaAsk { energy: 1, span: 0, cost: 0, company, rain }
    }

    #[test]
    fn regen_und_mit_wem_kommen_an() {
        let picked = |company, rain, log| {
            let ideas = vec![idea("a", true, false), idea("b", false, false), idea("c", false, true)];
            pick_ideas(ideas, log, ask(company, rain), "2026-12-22".into())
        };
        assert_eq!(picked(Company::Any, None, vec![]).unwrap(), ["a", "b", "c"]);
        assert_eq!(picked(Company::Any, Some(true), vec![]).unwrap(), ["b", "c"]);
        assert_eq!(picked(Company::Alone, Some(false), vec![]).unwrap(), ["a", "b"]);
        assert_eq!(picked(Company::Together, None, vec![]).unwrap(), ["c"]);
        let past = |day: &str| vec![IdeaPast { idea_id: "a".into(), day: day.into(), liked: None }];
        assert_eq!(picked(Company::Alone, None, past("2026-12-21")).unwrap(), ["b"]);
        assert_eq!(picked(Company::Alone, None, past("neulich")).err().unwrap(), "kein Datum: neulich");
    }
}
