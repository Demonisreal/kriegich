use chrono_tz::Tz;
use domain::therapy;
use flutter_rust_bridge::frb;

use crate::api::motivation::{at, minute, parse_day};
use crate::api::stats::{
    RatingFact, SleepWeek, StatsInput, Subject, sleep_week, subject, to_input, to_rating, to_subject,
};

/// `mood` und `sleep_min` erst ab vier Tagen mit Wert, `sleep_min` ist schon auf 10 Minuten gerundet.
pub struct Window {
    pub mood: Option<f32>,
    pub mood_days: u32,
    pub sleep_min: Option<u32>,
    pub sleep_days: u32,
    pub side_effects: u32,
}

/// 14 Tage vor und ab `day`. `overlaps` sind die IDs anderer Dosis-Änderungen in diesen Tagen.
pub struct DoseWindow {
    pub change_id: String,
    pub med_id: String,
    pub day: String,
    pub before: Window,
    pub after: Window,
    pub overlaps: Vec<String>,
}

/// Erster und letzter Tag ohne Einnahme, `root_id` wie `Adherence.med_id`.
pub struct MedPause {
    pub root_id: String,
    pub from: String,
    pub to: String,
}

/// `root_id` wie `Adherence.med_id`, `latest_id` das neueste Glied, das im Zeitraum schon begonnen hat.
pub struct PsychMed {
    pub root_id: String,
    pub latest_id: String,
}

/// `plan` wie in `ChainDose`.
#[frb]
pub struct OldDose {
    pub dose: String,
    pub pieces: f32,
    #[frb(default = "const []")]
    pub plan: Vec<(u16, f32)>,
    pub last_day: String,
}

/// Dosis zum Ende des Zeitraums und jede, die in ihm abgelöst wurde, älteste zuerst. IDs wie in `PsychMed`.
#[frb]
pub struct ChainDose {
    pub root_id: String,
    pub latest_id: String,
    pub dose: String,
    pub pieces: f32,
    /// Stück je Zeit, leer heißt überall `pieces`
    #[frb(default = "const []")]
    pub plan: Vec<(u16, f32)>,
    pub older: Vec<OldDose>,
}

/// Endet `to` gestern, zählt heute mit, nur bei `sleep_weeks` nicht. `…_more` steht als „und 3 weitere“ darunter.
pub struct PsychPage {
    /// laufende zuerst, dann die mit Einnahmen im Zeitraum
    pub meds: Vec<PsychMed>,
    pub meds_more: u32,
    /// IDs der neuesten Dosis-Änderungen, nach Tag aufsteigend
    pub dose: Vec<String>,
    pub dose_more: u32,
    pub sleep_weeks: Vec<SleepWeek>,
    /// IDs der neuesten Nebenwirkungen, nach Tag aufsteigend
    pub effects: Vec<String>,
    pub effects_more: u32,
}

pub enum Substance {
    Caffeine,
    Alcohol,
    Nicotine,
}

pub enum Complaint {
    Head,
    Stomach,
    Heart,
    Tremor,
}

/// Summen der Woche, `None` ohne Eintrag dieser Art. `days` zählt die Tage mit Eintrag, auch mit einer 0.
pub struct ConsumptionWeek {
    pub start: String,
    pub caffeine: Option<u32>,
    pub alcohol: Option<u32>,
    pub nicotine: Option<u32>,
    pub days: u32,
}

/// Tage je Stärke. Nur Beschwerden mit Eintrag in der Woche, auch wenn er „keine“ heißt.
pub struct SymptomWeek {
    pub start: String,
    pub kind: Complaint,
    pub none: u32,
    pub light: u32,
    pub middle: u32,
    pub strong: u32,
}

/// `appetite` im Mittel, `weight_g` der letzte Wert der Woche.
pub struct BodyWeek {
    pub start: String,
    pub appetite: Option<f32>,
    pub weight_g: Option<u32>,
}

/// Mittel der Nächte aus dem Schlaftagebuch, `latency_min` auf ganze Minuten.
pub struct DiaryWeek {
    pub start: String,
    pub latency_min: Option<u32>,
    pub rested: Option<f32>,
}

/// Höchster Wert und Zahl der Einträge, nur Tage mit Eintrag, nach Tag aufsteigend.
pub struct TensionDay {
    pub day: String,
    pub max: u8,
    pub count: u32,
}

/// Nur Felder mit Eintrag in der Woche, je Woche nach Feld-ID. `mean` ist `None`, wenn es nur „gehandelt“ gibt.
pub struct DiaryFieldWeek {
    pub start: String,
    pub field_id: String,
    pub mean: Option<f32>,
    pub acted_days: u32,
}

/// `count` zählt Bewertungen mit mindestens einem Wert, die Mittel gibt es erst ab drei Werten.
pub struct RatingSummary {
    pub subject: Subject,
    pub count: u32,
    pub mastery: Option<f32>,
    pub pleasure: Option<f32>,
}

/// Jede Hausaufgabe, auch mit `done` 0. `note_days` sind Tage mit Notiz und lebender Erledigung.
pub struct HomeworkCount {
    pub task_id: String,
    pub done: u32,
    pub last_day: Option<String>,
    pub note_days: Vec<String>,
}

/// Entweder `task_id` mit `day` oder `log_id`.
pub struct Rated {
    pub task_id: Option<String>,
    pub day: Option<String>,
    pub log_id: Option<String>,
}

pub struct RatingCandidate {
    pub subject: Subject,
    pub rated: Rated,
    pub at_ms: i64,
}

/// Wochenwerte und `elevated_days` bis einschließlich `to`; Wochen ohne Eintrag stehen leer dabei, außer in `symptoms` und `diary`.
pub struct Therapy {
    pub dose: Vec<DoseWindow>,
    pub pauses: Vec<MedPause>,
    pub chain_doses: Vec<ChainDose>,
    pub consumption: Vec<ConsumptionWeek>,
    pub symptoms: Vec<SymptomWeek>,
    pub body: Vec<BodyWeek>,
    pub sleep_diary: Vec<DiaryWeek>,
    pub tension: Vec<TensionDay>,
    pub ratings: Vec<RatingSummary>,
    pub homework: Vec<HomeworkCount>,
    pub diary: Vec<DiaryFieldWeek>,
    /// `None`, wenn im Zeitraum nie gefragt
    pub elevated_days: Option<u32>,
    pub psych: PsychPage,
}

pub struct SleepTimes {
    pub bed_at_ms: i64,
    pub up_at_ms: i64,
    pub minutes: u32,
}

pub enum ApptKind {
    Psychiatry,
    Therapy,
    Other,
}

pub(crate) fn to_substance(kind: &Substance) -> therapy::Substance {
    match kind {
        Substance::Caffeine => therapy::Substance::Caffeine,
        Substance::Alcohol => therapy::Substance::Alcohol,
        Substance::Nicotine => therapy::Substance::Nicotine,
    }
}

pub(crate) fn to_complaint(kind: &Complaint) -> therapy::Complaint {
    match kind {
        Complaint::Head => therapy::Complaint::Head,
        Complaint::Stomach => therapy::Complaint::Stomach,
        Complaint::Heart => therapy::Complaint::Heart,
        Complaint::Tremor => therapy::Complaint::Tremor,
    }
}

fn complaint(kind: therapy::Complaint) -> Complaint {
    match kind {
        therapy::Complaint::Head => Complaint::Head,
        therapy::Complaint::Stomach => Complaint::Stomach,
        therapy::Complaint::Heart => Complaint::Heart,
        therapy::Complaint::Tremor => Complaint::Tremor,
    }
}

fn window(w: therapy::Window) -> Window {
    Window {
        mood: w.mood,
        mood_days: w.mood_days,
        sleep_min: w.sleep_min,
        sleep_days: w.sleep_days,
        side_effects: w.side_effects,
    }
}

/// `input.from` bis einschließlich `to`: im Verlauf heute, im PDF dessen Ende.
pub fn therapy(input: StatsInput, to: String) -> Result<Therapy, String> {
    let to = parse_day(&to)?;
    let t = therapy::therapy(&to_input(input)?, to);
    Ok(Therapy {
        dose: t
            .dose
            .into_iter()
            .map(|c| DoseWindow {
                change_id: c.change_id,
                med_id: c.med_id,
                day: c.day.to_string(),
                before: window(c.before),
                after: window(c.after),
                overlaps: c.overlaps,
            })
            .collect(),
        pauses: t
            .pauses
            .into_iter()
            .map(|p| MedPause { root_id: p.root_id, from: p.from.to_string(), to: p.to.to_string() })
            .collect(),
        chain_doses: t
            .chain_doses
            .into_iter()
            .map(|c| ChainDose {
                root_id: c.root_id,
                latest_id: c.latest_id,
                dose: c.dose,
                pieces: c.pieces,
                plan: c.plan,
                older: c
                    .older
                    .into_iter()
                    .map(|o| OldDose { dose: o.dose, pieces: o.pieces, plan: o.plan, last_day: o.last_day.to_string() })
                    .collect(),
            })
            .collect(),
        consumption: t
            .consumption
            .iter()
            .map(|w| ConsumptionWeek {
                start: w.start.to_string(),
                caffeine: w.caffeine,
                alcohol: w.alcohol,
                nicotine: w.nicotine,
                days: w.days,
            })
            .collect(),
        symptoms: t
            .symptoms
            .iter()
            .map(|w| SymptomWeek {
                start: w.start.to_string(),
                kind: complaint(w.kind),
                none: w.none,
                light: w.light,
                middle: w.middle,
                strong: w.strong,
            })
            .collect(),
        body: t
            .body
            .iter()
            .map(|w| BodyWeek { start: w.start.to_string(), appetite: w.appetite, weight_g: w.weight_g })
            .collect(),
        sleep_diary: t
            .sleep_diary
            .iter()
            .map(|w| DiaryWeek { start: w.start.to_string(), latency_min: w.latency_min, rested: w.rested })
            .collect(),
        tension: t.tension.iter().map(|d| TensionDay { day: d.day.to_string(), max: d.max, count: d.count }).collect(),
        ratings: t
            .ratings
            .into_iter()
            .map(|r| RatingSummary {
                subject: subject(r.subject),
                count: r.count,
                mastery: r.mastery,
                pleasure: r.pleasure,
            })
            .collect(),
        homework: t
            .homework
            .into_iter()
            .map(|h| HomeworkCount {
                task_id: h.task_id,
                done: h.done,
                last_day: h.last_day.map(|d| d.to_string()),
                note_days: h.note_days.iter().map(|d| d.to_string()).collect(),
            })
            .collect(),
        diary: t
            .diary
            .into_iter()
            .map(|w| DiaryFieldWeek {
                start: w.start.to_string(),
                field_id: w.field_id,
                mean: w.mean,
                acted_days: w.acted_days,
            })
            .collect(),
        elevated_days: t.elevated_days,
        psych: PsychPage {
            meds: t
                .psych
                .meds
                .into_iter()
                .map(|m| PsychMed { root_id: m.root_id, latest_id: m.latest_id })
                .collect(),
            meds_more: t.psych.meds_more,
            dose: t.psych.dose,
            dose_more: t.psych.dose_more,
            sleep_weeks: t.psych.sleep_weeks.iter().map(sleep_week).collect(),
            effects: t.psych.effects,
            effects_more: t.psych.effects_more,
        },
    })
}

/// Aufgestanden an `day`, Uhrzeiten in Minuten ab 0:00. `None`, wenn die Zeiten nicht zusammenpassen.
#[flutter_rust_bridge::frb(sync)]
pub fn sleep_minutes(
    day: String,
    bed_min: u16,
    up_min: u16,
    time_zone: String,
    latency_min: u32,
    awake_min: u32,
) -> Result<Option<SleepTimes>, String> {
    let tz: Tz = time_zone.parse().map_err(|_| format!("unbekannte Zeitzone: {time_zone}"))?;
    let times =
        therapy::sleep_minutes(parse_day(&day)?, minute(bed_min)?, minute(up_min)?, tz, latency_min, awake_min);
    Ok(times.map(|t| SleepTimes {
        bed_at_ms: t.bed_at.timestamp_millis(),
        up_at_ms: t.up_at.timestamp_millis(),
        minutes: t.minutes,
    }))
}

/// Welcher der noch unbewerteten Einträge im Abend-Check steht. `ratings` über alle Tage, bei Aufgaben nur mit lebender Erledigung.
#[flutter_rust_bridge::frb(sync)]
pub fn rating_pick(
    ratings: Vec<RatingFact>,
    candidates: Vec<RatingCandidate>,
) -> Result<Option<RatingCandidate>, String> {
    let ratings: Vec<_> = ratings.into_iter().map(to_rating).collect::<Result<_, _>>()?;
    let candidates: Vec<_> = candidates.into_iter().map(to_candidate).collect::<Result<_, _>>()?;
    Ok(therapy::rating_pick(&ratings, &candidates).map(|c| RatingCandidate {
        subject: subject(c.subject),
        rated: match c.rated {
            therapy::Rated::Task { id, day } => {
                Rated { task_id: Some(id), day: Some(day.to_string()), log_id: None }
            }
            therapy::Rated::Activity { log_id } => Rated { task_id: None, day: None, log_id: Some(log_id) },
        },
        at_ms: c.at.timestamp_millis(),
    }))
}

fn to_candidate(c: RatingCandidate) -> Result<therapy::RatingCandidate, String> {
    let rated = match (c.rated.task_id, c.rated.day, c.rated.log_id) {
        (Some(id), Some(day), None) => therapy::Rated::Task { id, day: parse_day(&day)? },
        (None, None, Some(log_id)) => therapy::Rated::Activity { log_id },
        _ => return Err("Eintrag braucht Aufgabe und Tag oder den Aktivitäts-Eintrag".into()),
    };
    Ok(therapy::RatingCandidate { subject: to_subject(c.subject)?, rated, at: at(c.at_ms)? })
}

/// Zeitraum für „Wie lief es?“, beide Tage einschließlich. `prev_session` ist der App-Tag der vorigen Stunde.
#[flutter_rust_bridge::frb(sync)]
pub fn homework_span(
    prev_session: Option<String>,
    session: String,
    today: String,
) -> Result<(String, String), String> {
    let prev = prev_session.as_deref().map(parse_day).transpose()?;
    let (first, last) = therapy::homework_span(prev, parse_day(&session)?, parse_day(&today)?);
    Ok((first.to_string(), last.to_string()))
}

/// Ab der Schwelle zeigt das Sheet die Skills „ab der Schwelle“ und den Link „Hilfe“, darunter die anderen.
#[flutter_rust_bridge::frb(sync)]
pub fn skill_band(value: u8, threshold: u8) -> bool {
    therapy::skill_band(value, threshold)
}

/// IDs aus `urges`, unter denen das Angebot mit „Skills“ und „Telefonseelsorge“ steht, in deren Reihenfolge.
#[flutter_rust_bridge::frb(sync)]
pub fn diary_offer(values: Vec<(String, u8)>, urges: Vec<String>, acted: Vec<String>) -> Vec<String> {
    therapy::diary_offer(&values, &urges, &acted)
}

/// Vorauswahl der Termin-Art nach dem Titel.
#[flutter_rust_bridge::frb(sync)]
pub fn appt_kind(title: String) -> ApptKind {
    match therapy::appt_kind(&title) {
        therapy::ApptKind::Psychiatry => ApptKind::Psychiatry,
        therapy::ApptKind::Therapy => ApptKind::Therapy,
        therapy::ApptKind::Other => ApptKind::Other,
    }
}

/// Erster und letzter wählbarer Tag. `prev` und `next` sind die Nachbarn der Dosis-Änderung, `moving` heißt „Tag ändern“.
#[flutter_rust_bridge::frb(sync)]
pub fn dose_day_bounds(
    start: String,
    today: String,
    prev: Option<String>,
    next: Option<String>,
    moving: bool,
) -> Result<(String, String), String> {
    let (first, last) = therapy::dose_day_bounds(
        parse_day(&start)?,
        parse_day(&today)?,
        prev.as_deref().map(parse_day).transpose()?,
        next.as_deref().map(parse_day).transpose()?,
        moving,
    );
    Ok((first.to_string(), last.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::motivation::MedFacts;
    use crate::api::stats::tests::input;
    use crate::api::stats::{
        BodyFact, ConsumptionFact, DiaryFact, DoseChangeFact, ElevatedFact, MedDose, SideEffectFact, SleepDay,
        SymptomFact, TaskNoteFact, TensionFact,
    };

    fn change(id: &str, med_id: &str, day: &str) -> DoseChangeFact {
        let (id, med_id, day) = (id.into(), med_id.into(), day.into());
        DoseChangeFact { id, med_id, day, from_dose: "50 mg".into(), from_pieces: 0.5, from_plan: vec![] }
    }

    #[test]
    fn dosis_fenster_mit_tagen_als_text() {
        let mut inp = input();
        inp.dose_changes = vec![change("c", "m", "2026-12-08")];
        inp.side_effects = vec![SideEffectFact { id: "e".into(), med_id: "m".into(), day: "2026-12-07".into() }];
        let t = therapy(inp, "2026-12-09".into()).unwrap();
        assert_eq!((t.dose[0].change_id.as_str(), t.dose[0].day.as_str()), ("c", "2026-12-08"));
        assert_eq!((t.dose[0].before.side_effects, t.dose[0].after.side_effects), (1, 0));
        assert!(t.pauses.is_empty());
        assert_eq!((t.psych.dose, t.psych.effects), (vec!["c".to_string()], vec!["e".to_string()]));
        assert_eq!(t.psych.sleep_weeks[0].start, "2026-12-07");
    }

    #[test]
    fn psychiater_seite_feld_fuer_feld() {
        let med = |id: &str, start: &str, deleted: Option<&str>, restart_of: Option<&str>| MedFacts {
            id: id.into(),
            start_day: start.into(),
            deleted_day: deleted.map(String::from),
            slots: vec![],
            intakes: vec![],
            counts: vec![],
            dose_changes: vec![],
            strength_since_ms: None,
            per_intake: 1.0,
            warn_days: 7,
            restart_of: restart_of.map(String::from),
            as_needed: false,
            max_in_24h: None,
        };
        let mut inp = input();
        inp.meds = (2..=7).map(|i| med(&format!("m{i}"), "2026-12-01", None, None)).collect();
        inp.meds.push(med("m1", "2026-12-01", Some("2026-12-03"), None));
        inp.meds.push(med("n1", "2026-12-09", None, Some("m1")));
        let day = "2026-12-08".to_string();
        inp.dose_changes = (1..=6).map(|i| change(&format!("c{i}"), "m2", &day)).collect();
        inp.med_doses = vec![MedDose { med_id: "m2".into(), dose: "75 mg".into() }];
        let effect = |i| SideEffectFact { id: format!("e{i:02}"), med_id: "m2".into(), day: day.clone() };
        inp.side_effects = (1..=11).map(effect).collect();

        let t = therapy(inp, day.clone()).unwrap();
        let m2 = t.chain_doses.iter().find(|c| c.root_id == "m2").unwrap();
        assert_eq!((m2.latest_id.as_str(), m2.dose.as_str(), m2.pieces), ("m2", "75 mg", 1.0));
        let old = &m2.older[0];
        assert_eq!((old.dose.as_str(), old.pieces, old.last_day.as_str()), ("50 mg", 0.5, "2026-12-07"));
        let psych = t.psych;
        assert_eq!((psych.meds[0].root_id.as_str(), psych.meds[0].latest_id.as_str()), ("m1", "n1"));
        assert_eq!((psych.meds.len(), psych.meds_more), (6, 1));
        assert_eq!((psych.dose, psych.dose_more), (["c3", "c4", "c5", "c6"].map(String::from).to_vec(), 2));
        assert_eq!((psych.effects[0].as_str(), psych.effects.len(), psych.effects_more), ("e04", 8, 3));
    }

    #[test]
    fn tagesfelder_je_woche() {
        let mut inp = input();
        let day = |d: u32| format!("2026-12-{d:02}");
        let drank = |d, kind, amount| ConsumptionFact { day: day(d), kind, amount };
        inp.consumption = vec![
            drank(7, Substance::Caffeine, 2),
            drank(8, Substance::Alcohol, 3),
            drank(8, Substance::Nicotine, 4),
        ];
        let felt = |kind: fn() -> Complaint, counts: [usize; 4]| {
            counts.into_iter().zip(0..).flat_map(move |(n, strength)| {
                (0..n).map(move |_| SymptomFact { day: "2026-12-08".into(), kind: kind(), strength })
            })
        };
        inp.symptoms = felt(|| Complaint::Tremor, [4, 3, 2, 1])
            .chain(felt(|| Complaint::Heart, [3, 0, 0, 0]))
            .chain(felt(|| Complaint::Stomach, [0, 2, 0, 0]))
            .chain(felt(|| Complaint::Head, [0, 0, 1, 0]))
            .collect();
        inp.body = vec![BodyFact { day: day(9), appetite: Some(4), weight_g: Some(80_500) }];
        inp.sleep = vec![SleepDay { day: day(9), minutes: 420, latency_min: Some(15), rested: Some(3) }];
        inp.elevated = [(7, true), (8, true), (9, false)].map(|(d, yes)| ElevatedFact { day: day(d), yes }).into();
        let t = therapy(inp, day(9)).unwrap();
        let c = &t.consumption[0];
        assert_eq!((c.start.as_str(), c.days), ("2026-12-07", 2));
        assert_eq!((c.caffeine, c.alcohol, c.nicotine), (Some(2), Some(3), Some(4)));
        let rows: Vec<_> = t.symptoms.iter().map(|w| [w.none, w.light, w.middle, w.strong]).collect();
        assert_eq!(rows, [[0, 0, 1, 0], [0, 2, 0, 0], [3, 0, 0, 0], [4, 3, 2, 1]]);
        let kinds: Vec<_> = t.symptoms.iter().map(|w| &w.kind).collect();
        assert!(matches!(kinds[..], [Complaint::Head, Complaint::Stomach, Complaint::Heart, Complaint::Tremor]));
        assert_eq!((t.body[0].appetite, t.body[0].weight_g), (Some(4.0), Some(80_500)));
        assert_eq!((t.sleep_diary[0].latency_min, t.sleep_diary[0].rested), (Some(15), Some(3.0)));
        assert_eq!(t.elevated_days, Some(2));

        let t = therapy(input(), day(9)).unwrap();
        assert_eq!((t.consumption[0].caffeine, t.elevated_days), (None, None));
    }

    #[test]
    fn spannung_und_tagebuchkarte() {
        let mut inp = input();
        inp.tension = [40, 80].map(|value| TensionFact { day: "2026-12-08".into(), value }).into();
        let card = |day: &str, harm, acted: &[&str]| DiaryFact {
            day: day.into(),
            values: vec![("harm".into(), harm)],
            acted: acted.iter().map(|id| id.to_string()).collect(),
        };
        inp.diary = vec![card("2026-12-07", 1, &[]), card("2026-12-08", 4, &["harm"])];
        let t = therapy(inp, "2026-12-09".into()).unwrap();
        assert_eq!((t.tension[0].day.as_str(), t.tension[0].max, t.tension[0].count), ("2026-12-08", 80, 2));
        let w = &t.diary[0];
        assert_eq!((w.start.as_str(), w.field_id.as_str(), w.mean, w.acted_days), ("2026-12-07", "harm", Some(2.5), 1));

        assert!(skill_band(70, 70) && !skill_band(60, 70));
        let offer = |harm| diary_offer(vec![("harm".into(), harm), ("joy".into(), 5)], vec!["harm".into()], vec![]);
        assert_eq!((offer(4), offer(3)), (vec!["harm".to_string()], vec![]));
    }

    fn task(id: &str) -> Subject {
        Subject { task_id: Some(id.into()), activity_id: None }
    }

    fn activity(id: &str) -> Subject {
        Subject { task_id: None, activity_id: Some(id.into()) }
    }

    fn rating(subject: Subject, mastery: u8, pleasure: u8) -> RatingFact {
        RatingFact { day: "2026-12-07".into(), subject, mastery: Some(mastery), pleasure: Some(pleasure) }
    }

    #[test]
    fn bewertungen_und_hausaufgaben() {
        let mut inp = input();
        inp.tasks[0].homework = true;
        inp.ratings = (0..3).map(|_| rating(task("a"), 7, 2)).chain([rating(activity("s"), 1, 1)]).collect();
        inp.task_notes = vec![TaskNoteFact { task_id: "a".into(), day: "2026-12-07".into() }];
        let t = therapy(inp, "2026-12-09".into()).unwrap();
        let (a, s) = (&t.ratings[0], &t.ratings[1]);
        assert_eq!((a.subject.task_id.as_deref(), a.subject.activity_id.as_deref()), (Some("a"), None));
        assert_eq!((a.count, a.mastery, a.pleasure), (3, Some(7.0), Some(2.0)));
        assert_eq!((s.subject.task_id.as_deref(), s.subject.activity_id.as_deref()), (None, Some("s")));
        assert_eq!((s.count, s.mastery), (1, None));
        let h = &t.homework[0];
        assert_eq!((h.task_id.as_str(), h.done, h.last_day.as_deref()), ("a", 1, Some("2026-12-07")));
        assert_eq!(h.note_days, ["2026-12-07"]);

        let mut inp = input();
        inp.ratings = vec![rating(Subject { task_id: Some("a".into()), activity_id: Some("s".into()) }, 1, 1)];
        let err = therapy(inp, "2026-12-09".into()).err().unwrap();
        assert_eq!(err, "Bewertung braucht genau eine Aufgabe oder Aktivität");
    }

    #[test]
    fn bewertung_im_abend_check() {
        let walk = || RatingCandidate {
            subject: activity("s"),
            rated: Rated { task_id: None, day: None, log_id: Some("log".into()) },
            at_ms: 2_000,
        };
        let shop = || RatingCandidate {
            subject: task("a"),
            rated: Rated { task_id: Some("a".into()), day: Some("2026-12-09".into()), log_id: None },
            at_ms: 1_000,
        };
        let c = rating_pick(vec![], vec![shop(), walk()]).unwrap().unwrap();
        assert_eq!((c.subject.activity_id.as_deref(), c.rated.log_id.as_deref()), (Some("s"), Some("log")));
        assert_eq!((c.rated.task_id, c.rated.day, c.at_ms), (None, None, 2_000));
        let c = rating_pick(vec![rating(activity("s"), 5, 5)], vec![shop(), walk()]).unwrap().unwrap();
        assert_eq!((c.subject.task_id.as_deref(), c.rated.log_id), (Some("a"), None));
        assert_eq!((c.rated.task_id.as_deref(), c.rated.day.as_deref()), (Some("a"), Some("2026-12-09")));
        assert!(rating_pick(vec![], vec![]).unwrap().is_none());

        let mut torn = shop();
        torn.rated.day = None;
        let err = rating_pick(vec![], vec![torn]).err().unwrap();
        assert_eq!(err, "Eintrag braucht Aufgabe und Tag oder den Aktivitäts-Eintrag");
    }

    #[test]
    fn hausaufgaben_zeitraum_als_text() {
        let span = |prev: Option<&str>| {
            homework_span(prev.map(String::from), "2026-12-16".into(), "2026-12-09".into())
        };
        assert_eq!(span(Some("2026-12-02")).unwrap(), ("2026-12-03".into(), "2026-12-09".into()));
        assert_eq!(span(None).unwrap(), ("2026-11-26".into(), "2026-12-09".into()));
        assert_eq!(span(Some("2.12.")).unwrap_err(), "ungültiger Tag: 2.12.");
    }

    #[test]
    fn schlafdauer_mit_zeitpunkten() {
        let night = |bed, up, zone: &str| sleep_minutes("2026-12-09".into(), bed, up, zone.into(), 30, 20);
        let t = night(23 * 60 + 15, 7 * 60, "Europe/Berlin").unwrap().unwrap();
        // 22:15 und 06:00 UTC
        assert_eq!((t.bed_at_ms, t.up_at_ms, t.minutes), (1_796_768_100_000, 1_796_796_000_000, 415));
        assert!(night(12 * 60, 8 * 60, "Europe/Berlin").unwrap().is_none());
        assert_eq!(night(24 * 60, 0, "Europe/Berlin").err().unwrap(), "Minute außerhalb 0–1439: 1440");
        assert_eq!(night(0, 60, "Mond").err().unwrap(), "unbekannte Zeitzone: Mond");
    }

    #[test]
    fn termin_art() {
        assert!(matches!(appt_kind("Psychiater Dr. Meier".into()), ApptKind::Psychiatry));
        assert!(matches!(appt_kind("Therapie".into()), ApptKind::Therapy));
        assert!(matches!(appt_kind("Friseur".into()), ApptKind::Other));
    }

    #[test]
    fn grenzen_als_text() {
        let bounds = |prev: &str| {
            dose_day_bounds("2026-12-01".into(), "2026-12-21".into(), Some(prev.into()), None, true)
        };
        assert_eq!(bounds("2026-12-10").unwrap(), ("2026-12-11".into(), "2026-12-21".into()));
        assert_eq!(bounds("10.12.").unwrap_err(), "ungültiger Tag: 10.12.");
    }
}
