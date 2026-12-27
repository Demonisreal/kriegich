use super::Topic::{self, *};
use super::Want::{self, *};

#[derive(Clone, Copy)]
pub(super) enum Names {
    None,
    May(&'static [Topic]),
    Must(&'static [Topic]),
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum When {
    Never,
    May,
    Must,
    OneDay,
    Night,
}

pub(super) struct Frame {
    pub nr: u8,
    pub built: bool,
    pub want: Want,
    pub topic: Topic,
    pub need: &'static [&'static str],
    pub may: &'static str,
    pub names: Names,
    pub when: When,
    pub ahead: bool,
}

const LAST: Frame = Frame {
    nr: 0,
    built: false,
    want: Last,
    topic: Tasks,
    need: &["zuletzt"],
    may: "",
    names: Names::None,
    when: When::May,
    ahead: false,
};
const NOW: Frame = Frame { want: List, need: &[], when: When::Never, ..LAST };

pub(super) const WHEREABOUTS: u8 = 58;

pub(super) const FRAMES: &[Frame] = &[
    Frame {
        nr: 1,
        built: true,
        topic: Barber,
        need: &["zuletzt", "Friseur Frisör Friseurin Frisörin Haarschnitt"],
        may: "wann war beim bei zum zur gewesen hatte Termin",
        ..LAST
    },
    Frame {
        nr: 1,
        built: true,
        topic: Barber,
        need: &["zuletzt", "Haare", "schneiden geschnitten"],
        may: "wann war lassen",
        ..LAST
    },
    Frame {
        nr: 2,
        built: true,
        may: "wann war gemacht erledigt geschafft abgehakt getan",
        names: Names::Must(&[Tasks]),
        ..LAST
    },
    Frame {
        nr: 3,
        want: Count,
        need: &["wieoft"],
        may: "war gemacht erledigt geschafft abgehakt nicht bisher insgesamt jemals",
        names: Names::Must(&[Tasks]),
        ..LAST
    },
    Frame { nr: 4, built: true, need: &["geschafft erledigt abgehakt"], may: "was alles", when: When::Must, ..NOW },
    Frame { nr: 4, built: true, need: &["was", "gemacht getan"], may: "alles", when: When::Must, ..NOW },
    Frame {
        nr: 5,
        want: Next,
        need: &["steht ansteht"],
        may: "was an alles bei",
        when: When::Must,
        ahead: true,
        ..NOW
    },
    Frame {
        nr: 5,
        want: Next,
        need: &["was", "muss", "machen tun erledigen"],
        may: "alles noch",
        when: When::Must,
        ahead: true,
        ..NOW
    },
    Frame {
        nr: 6,
        topic: TaskNotes,
        need: &["Notiz Notizen notiert"],
        may: "was welche zu zum zur geschrieben",
        names: Names::Must(&[Tasks]),
        ..NOW
    },
    Frame {
        nr: 7,
        topic: Rooms,
        need: &["zuletzt", "geputzt saubergemacht gereinigt"],
        may: "wann",
        names: Names::Must(&[Rooms]),
        ..LAST
    },
    Frame { nr: 8, topic: Bath, need: &["zuletzt", "Bad", "Runde"], may: "wann war gemacht", ..LAST },
    Frame { nr: 8, topic: Bath, need: &["zuletzt", "Badrunde"], may: "wann war gemacht", ..LAST },
    Frame {
        nr: 9,
        built: true,
        topic: Meals,
        may: "wann hatte gab es gegessen gekocht gemacht",
        names: Names::Must(&[Meals]),
        ..LAST
    },
    Frame { nr: 10, built: true, topic: Meals, need: &["gegessen"], may: "was alles", when: When::Must, ..NOW },
    Frame {
        nr: 10,
        built: true,
        topic: Meals,
        need: &["was", "gab"],
        may: "es zu essen alles",
        when: When::Must,
        ..NOW
    },
    Frame {
        nr: 11,
        want: Count,
        topic: Meals,
        need: &["wieoft"],
        may: "gab es hatte gegessen bisher insgesamt jemals",
        names: Names::Must(&[Meals]),
        ..LAST
    },
    Frame {
        nr: 12,
        want: LongAgo,
        topic: Meals,
        need: &["lange längsten ewig", "nicht", "gegessen gab"],
        may: "was welches Gericht am es mehr",
        ..NOW
    },
    Frame { nr: 13, topic: MealPlan, need: &["was", "gibt"], may: "es zu essen", when: When::Must, ahead: true, ..NOW },
    Frame { nr: 13, topic: MealPlan, need: &["Essensplan"], may: "was steht im", when: When::Must, ahead: true, ..NOW },
    Frame {
        nr: 14,
        topic: Recipes,
        need: &["Rezept Rezepte Rezepten Gericht Gerichte Gerichten"],
        may: "in welchem welchen welche mit drin",
        names: Names::Must(&[Purchases]),
        ..NOW
    },
    Frame {
        nr: 15,
        want: Sum,
        topic: Calories,
        need: &["Kalorien"],
        may: "wieviel war waren es hatte gegessen",
        when: When::Must,
        ..NOW
    },
    Frame { nr: 16, built: true, topic: Stash, need: &["Vorrat"], may: "was liegt steht noch im alles da", ..NOW },
    Frame {
        nr: 17,
        built: true,
        topic: Shopping,
        need: &["Einkaufsliste Einkaufszettel"],
        may: "was steht auf noch alles",
        ..NOW
    },
    Frame {
        nr: 17,
        built: true,
        topic: Shopping,
        need: &["was", "muss", "kaufen einkaufen besorgen"],
        may: "noch alles",
        ..NOW
    },
    Frame {
        nr: 18,
        built: true,
        topic: Purchases,
        may: "wann gekauft geholt besorgt",
        names: Names::Must(&[Purchases]),
        ..LAST
    },
    Frame {
        nr: 19,
        want: Stock,
        topic: Purchases,
        need: &["noch"],
        may: "da zuhause zu Hause",
        names: Names::Must(&[Purchases]),
        ..NOW
    },
    Frame {
        nr: 20,
        topic: Prices,
        need: &["gekostet kostet kostete Preis"],
        may: "was wieviel hat zuletzt war",
        names: Names::Must(&[Purchases]),
        when: When::Never,
        ..LAST
    },
    Frame {
        nr: 21,
        built: true,
        want: Sum,
        topic: FoodMoney,
        need: &["ausgegeben Ausgaben", "Essen Lebensmittel"],
        may: "was wieviel Geld für",
        when: When::Must,
        ..NOW
    },
    Frame {
        nr: 22,
        built: true,
        want: Sum,
        topic: Spending,
        need: &["ausgegeben Ausgaben"],
        may: "was wieviel Geld insgesamt",
        when: When::Must,
        ..NOW
    },
    Frame {
        nr: 23,
        want: Sum,
        topic: Shops,
        need: &["gelassen ausgegeben bezahlt Ausgaben", "bei"],
        may: "was wieviel Geld",
        names: Names::Must(&[Shops]),
        when: When::May,
        ..NOW
    },
    Frame {
        nr: 24,
        want: Stock,
        topic: Money,
        need: &["übrig", "Geld Monatsende"],
        may: "was wieviel noch bis zum bleibt",
        ..NOW
    },
    Frame {
        nr: 25,
        want: Sum,
        topic: Money,
        need: &["kostet Kosten zahle bezahle"],
        may: "was wieviel für",
        names: Names::Must(&[Money]),
        ..NOW
    },
    Frame {
        nr: 26,
        want: Next,
        topic: Money,
        need: &["biswann", "kündigen"],
        may: "kann muss",
        names: Names::Must(&[Money]),
        ..NOW
    },
    Frame {
        nr: 27,
        built: true,
        want: Stock,
        topic: Meds,
        need: &["noch übrig reichen", "Tabletten Tablette Pillen Medikamente"],
        may: "wieviel wielange da",
        ..NOW
    },
    Frame {
        nr: 27,
        built: true,
        want: Stock,
        topic: Meds,
        need: &["noch übrig reicht"],
        may: "wieviel wielange Tabletten Stück da",
        names: Names::Must(&[Meds]),
        ..NOW
    },
    Frame {
        nr: 28,
        built: true,
        want: Taken,
        topic: Meds,
        need: &["genommen eingenommen", "Tabletten Tablette Pillen Medikamente"],
        may: "alle",
        when: When::OneDay,
        ..NOW
    },
    Frame {
        nr: 28,
        built: true,
        want: Taken,
        topic: Meds,
        need: &["genommen eingenommen"],
        names: Names::Must(&[Meds]),
        when: When::OneDay,
        ..NOW
    },
    Frame { nr: 29, topic: Meds, may: "wann genommen eingenommen", names: Names::Must(&[Meds]), ..LAST },
    Frame {
        nr: 30,
        want: Since,
        topic: Meds,
        need: &["seitwann"],
        may: "nehme bekomme",
        names: Names::Must(&[Meds]),
        ..NOW
    },
    Frame {
        nr: 31,
        topic: DoseChanges,
        need: &["zuletzt", "Dosis Dosierung", "geändert angepasst"],
        may: "wann wurde von beim",
        names: Names::May(&[Meds]),
        ..LAST
    },
    Frame {
        nr: 32, built: true, want: Next, topic: Appointments, need: &["nächst", "Termin"], may: "wann was", ..NOW
    },
    Frame { nr: 33, topic: Checkups, may: "wann war beim bei zur gewesen", names: Names::Must(&[Checkups]), ..LAST },
    Frame {
        nr: 34,
        want: Next,
        topic: Checkups,
        need: &["nächst", "Vorsorge Vorsorgeuntersuchung"],
        may: "wann",
        ..NOW
    },
    Frame {
        nr: 35,
        topic: Shots,
        need: &["zuletzt", "Impfung geimpft"],
        may: "wann war wurde gegen",
        names: Names::May(&[Shots]),
        ..LAST
    },
    Frame { nr: 36, topic: Labs, may: "wie war hoch Wert", names: Names::Must(&[Labs]), ..LAST },
    Frame {
        nr: 37,
        built: true,
        want: Sum,
        topic: Sleep,
        need: &["geschlafen"],
        may: "wielange wieviel Stunden",
        when: When::Night,
        ..NOW
    },
    Frame {
        nr: 38,
        want: Average,
        topic: Sleep,
        need: &["schlafe Schlaf geschlafen", "Schnitt Durchschnitt durchschnittlich"],
        may: "wielange wieviel Stunden im",
        when: When::May,
        ..NOW
    },
    Frame { nr: 39, topic: Anxiety, need: &["zuletzt", "Angst"], may: "wann hatte", ..LAST },
    Frame { nr: 40, topic: Anxiety, need: &["geholfen", "Angst"], may: "was hat bei gegen", ..NOW },
    Frame { nr: 41, want: Average, topic: Mood, need: &["Stimmung Laune"], may: "wie war", when: When::Must, ..NOW },
    Frame { nr: 41, want: Average, topic: Mood, need: &["wie", "ging"], may: "es", when: When::Must, ..NOW },
    Frame {
        nr: 42,
        topic: Weight,
        need: &["wiege gewogen Gewicht"],
        may: "was wie wieviel wann zuletzt",
        when: When::Never,
        ..LAST
    },
    Frame {
        nr: 43,
        topic: Forms,
        may: "wann ausgefüllt beantwortet gemacht Fragebogen",
        names: Names::Must(&[Forms]),
        ..LAST
    },
    Frame {
        nr: 44,
        topic: Therapy,
        need: &["Therapie Therapiestunde", "ansprechen besprechen"],
        may: "was will wollte in nächst",
        ..NOW
    },
    Frame {
        nr: 45,
        topic: Wardrobe,
        may: "wann hatte an anhatte angehabt getragen angezogen",
        names: Names::Must(&[Wardrobe]),
        ..LAST
    },
    Frame { nr: 46, topic: Laundry, need: &["in", "Wäsche"], may: "was liegt alles", ..NOW },
    Frame {
        nr: 47,
        built: true,
        topic: Plants,
        need: &["gegossen"],
        may: "wann zuletzt",
        names: Names::Must(&[Plants]),
        ..LAST
    },
    Frame { nr: 48, want: Next, topic: Birthdays, need: &["nächst", "Geburtstag"], may: "wer wann hat als", ..NOW },
    Frame {
        nr: 48,
        want: Next,
        topic: Birthdays,
        need: &["Geburtstag"],
        may: "wann hat",
        names: Names::Must(&[Gifts]),
        ..NOW
    },
    Frame {
        nr: 49,
        topic: Gifts,
        need: &["geschenkt Geschenke Geschenk"],
        may: "was für",
        names: Names::Must(&[Gifts]),
        when: When::May,
        ..NOW
    },
    Frame {
        nr: 50,
        built: true,
        topic: Journeys,
        may: "wann war waren wir in im nach bei beim zum zur gewesen gefahren",
        names: Names::Must(&[Journeys]),
        ..LAST
    },
    Frame {
        nr: 51,
        want: Next,
        topic: Leaving,
        need: &["wann", "los losgehen losfahren"],
        may: "muss",
        when: When::Must,
        ahead: true,
        ..NOW
    },
    Frame { nr: 52, want: Next, topic: Alarms, need: &["nächst", "Wecker"], may: "wann klingelt", ..NOW },
    Frame {
        nr: 52,
        want: Next,
        topic: Alarms,
        need: &["wann", "klingelt", "Wecker"],
        when: When::Must,
        ahead: true,
        ..NOW
    },
    Frame { nr: 53, topic: Visits, need: &["zuletzt", "wer", "Besuch"], may: "war zu da", ..LAST },
    Frame {
        nr: 54,
        topic: Watched,
        need: &["zuletzt", "was", "geschaut gesehen geguckt angeschaut angesehen"],
        ..LAST
    },
    Frame {
        nr: 54,
        topic: Watched,
        need: &["zuletzt", "welchen welche", "Film Serie"],
        may: "geschaut gesehen geguckt angeschaut angesehen",
        ..LAST
    },
    Frame {
        nr: 54,
        topic: Watched,
        need: &["zuletzt", "geschaut geguckt angeschaut"],
        may: "wann",
        names: Names::Must(&[Watched]),
        ..LAST
    },
    Frame {
        nr: 55,
        topic: Wishes,
        need: &["Film Filme", "gewünscht Wunschliste"],
        may: "was welche stehen auf",
        ..NOW
    },
    Frame { nr: 56, topic: Ideas, may: "wann war machen spielen gemacht", names: Names::Must(&[Ideas]), ..LAST },
    Frame {
        nr: 57,
        topic: Learn,
        need: &["gelesen gelernt"],
        may: "was über",
        names: Names::Must(&[Learn]),
        when: When::May,
        ..NOW
    },
];

pub(super) const SEEK: &str = "wo find finde finden sehe sehen trage eintragen kann";
pub(super) const SOUGHT: &str = "find finde finden sehe sehen trage eintragen";

pub(super) const AREAS: &[(Topic, &str)] = &[
    (Tasks, "Aufgaben Aufgabe"),
    (TaskNotes, "Nachweise Notizen"),
    (Rooms, "Haushalt"),
    (Bath, "Bad Badrunde"),
    (Meals, "Essen Mahlzeiten"),
    (MealPlan, "Essensplan"),
    (Recipes, "Gerichte Rezepte Rezept"),
    (Calories, "Kalorien"),
    (Stash, "Vorrat"),
    (Shopping, "Einkaufsliste Einkaufszettel"),
    (Purchases, "Einkäufe"),
    (Shops, "Bons Bon Kassenbons Kassenbon"),
    (Spending, "Ausgaben"),
    (Money, "Geld Verträge Vertrag"),
    (Meds, "Medikamente Tabletten"),
    (Appointments, "Termine Termin"),
    (Checkups, "Gesundheitsakte Vorsorge Befunde Untersuchungen"),
    (Shots, "Impfungen Impfung Impfpass"),
    (Labs, "Blutwerte Laborwerte"),
    (Sleep, "Schlaf"),
    (SleepPlan, "Schlafprogramm"),
    (Anxiety, "Angst Protokoll Angstprotokoll"),
    (Mood, "Stimmung"),
    (Weight, "Gewicht Appetit"),
    (Symptoms, "Beschwerden"),
    (SideEffects, "Nebenwirkungen"),
    (Consumption, "Konsum"),
    (Diagnoses, "Diagnosen Diagnose"),
    (Forms, "Fragebögen Fragebogen"),
    (Therapy, "Therapie"),
    (Situations, "Situationen"),
    (DiaryCard, "Tagebuchkarte"),
    (Signs, "Warnzeichen Plan"),
    (SafetyPlan, "Sicherheitsplan Notfallplan"),
    (Wardrobe, "Kleiderschrank Kleidung"),
    (Laundry, "Wäsche"),
    (Plants, "Pflanzen"),
    (Gifts, "Geschenke"),
    (Birthdays, "Geburtstage"),
    (Journeys, "Wegfahren Reisen Packliste"),
    (Leaving, "Losgehen"),
    (Map, "Wege Karte"),
    (Alarms, "Wecker"),
    (Visits, "Besuch"),
    (Watched, "Filme Serien"),
    (Wishes, "Wunschliste"),
    (Ideas, "Ideen"),
    (Activities, "Aktivitäten"),
    (Learn, "Wissen"),
    (WeekPlan, "Wochenplan"),
    (Month, "Monatsheft"),
    (History, "Verlauf"),
    (Settings, "Einstellungen"),
];

pub(super) const ORDER_AREAS: &[(Topic, &str)] =
    &[(Shopping, "Liste Zettel"), (Tasks, "erinner erinnere erinnern"), (Alarms, "weck wecke wecken")];

pub(super) const ORDERS: &str = "setz setze trag trage schreib schreibe stell stelle leg lege lösch lösche füg füge \
    merk merke erinner erinnere mach mache öffne notier notiere streich streiche hak hake kauf kaufe bestell bestelle \
    ruf rufe verschieb verschiebe änder ändere pack packe weck wecke starte stopp speicher speichere";
pub(super) const ORDER_ENDS: &str = "setzen eintragen schreiben stellen löschen hinzufügen merken erinnern öffnen \
    notieren streichen abhaken bestellen anrufen verschieben ändern wecken starten speichern";

pub(super) const LEADS: &[&str] = &[
    "hey",
    "hallo",
    "frag kriegich",
    "kriegich",
    "kannst du mir sagen",
    "kannst du mir zeigen",
    "weißt du noch",
    "weißt du",
    "sag mir",
    "sag mal",
    "sag",
    "zeig mir",
    "zeige mir",
    "zeig mal",
    "ich möchte wissen",
    "ich will wissen",
    "ich würde gern wissen",
    "bitte",
];

pub(super) const FILLERS: &str = "ich mir mich mein meine meinen meinem meiner meines der die das den dem des \
    ein eine einen einem einer habe hab bin ist sind eigentlich nochmal denn mal bitte doch halt eben ja also \
    gerade jetzt schon genau ob so";
pub(super) const CASUAL: &str = "mal nochmal";
pub(super) const MINE: &str = "ich mir mich mein meine meinen meinem meiner meines wir";
pub(super) const ARTICLES: &str = "der die das den dem des ein eine einen einem einer mein meine meinen meinem meiner \
    meines";
pub(super) const KEYWORDS: &str = "zuletzt der die das den dem ein eine einen mein meine meinen meiner meinem in im \
    am an auf bei beim mit nach von vom vor zum zur für und noch abend abends mittag vormittag nachmittag früh \
    grau blau Strom Rechnung Rechnungen Versicherung \
    Steuer Garantie Quittung Werkstatt Adresse Telefonnummer Ausweis Reisepass Schlüssel Rezept Rezepte";
pub(super) const ASKING: &str = "wann was wer wen wem wessen wie wo wohin woher womit wovon wofür warum wieso weshalb \
    welche welcher welchen welchem welches wieviel wieviele wieoft seitwann";
pub(super) const ASKING_VERBS: &str = "hat hatte hatten haben ist sind war waren gibt gibts gab gabs kommt kam geht \
    ging steht stand liegt lag läuft lief braucht kostet kostete reicht reichen passt gehört fehlt fährt fuhr hängt \
    klingelt wird werden wurde muss müssen kann können soll sollte darf endet beginnt";
pub(super) const NO_SUBJECT: &str = "mir mich nicht nichts nie kein keine keinen alles so zu sehr einfach nur auch \
    auf in im vor echt wieder";
pub(super) const LINKS: &str = "wenn weil dass das ob damit als bevor und aber nur auch falls obwohl nachdem seit bis \
    wie doch denn oder manchmal";
pub(super) const PREPOSITIONS: &str = "in an auf bei zu von mit für gegen über nach aus vor seit";

pub(super) const PLAIN: &str = "nicht nichts kein keine keinen keinem keiner nie niemals \
    wir du er sie es man uns ihr sein seine seinen ihre ihren und oder aber als wenn dass wann was wer wie wo wem wen \
    welche welcher welchen welchem welches in im am an auf aus bei beim mit nach von vom vor zu zum zur für über unter \
    ohne gegen um durch bis seit zwischen außer war waren wird werden wurde hat hatte hätte hatten muss müssen musste \
    kann könnte will wollte soll sollte sollen darf möchte gibt gab geht noch mehr weniger öfter viel viele oft lange \
    alle alles etwas da dann \
    haben überhaupt bisher insgesamt jemals schonmal leider \
    zuletzt nächst wieviel wieoft wielange seitwann biswann";

pub(super) const DEEDS: &str = "gegessen gab hatte war waren gewesen gekocht gemacht erledigt geschafft abgehakt getan \
    gekauft geholt besorgt gegossen genommen eingenommen getragen angezogen angehabt anhatte gefahren geputzt \
    saubergemacht gereinigt geschaut gesehen geguckt angeschaut ausgefüllt beantwortet geändert angepasst geimpft \
    geschnitten";

pub(super) const VERBS: &str = "essen machen kaufen einkaufen nehmen gehen finden finde steht liegt ausgeben \
    ausgegeben gekostet kostet geschlafen geschenkt geholfen gelesen gelernt gewesen kommen gekommen vergessen \
    verkauft schaffen stand fahre";

pub(super) const TIMES: &str = "heute gestern vorgestern morgen übermorgen Tag Tage Tagen Woche Wochen Monat Monate \
    Monaten Jahr Jahre Jahren Wochenende Nacht letzte letzten letzter letztes letztem vorige vorigen vergangene \
    vergangenen diese diesen dieser dieses diesem nächste nächsten nächster nächstes nächstem kommende kommenden \
    Montag Dienstag Mittwoch Donnerstag Freitag Samstag Sonntag Januar Februar März April Mai Juni Juli August \
    September Oktober November Dezember Frühling Frühjahr Sommer Herbst Winter";

pub(super) const DELICATE: &str = "tablett pille medika medis dosis dosier genommen einnahme eingenommen nehme therap \
    psych depress angst panik stimmung laune gewicht gewogen wiege wiegst diagnos impf geimpft arzt blut laborwert \
    befund krank symptom beschwerd nebenwirk schmerz konsum alkohol nikotin rauch trauma skill warnzeichen \
    sicherheitsplan notfallplan tagebuchkarte fragebog phq";

pub(super) const ADVICE: &[&str] = &[
    "warum",
    "wieso",
    "weshalb",
    "soll ich",
    "sollte ich",
    "darf ich",
    "dürfte ich",
    "soll man",
    "darf man",
    "kann man",
    "was hilft",
    "gefährlich",
    "schädlich",
    "bedenklich",
    "schlimm",
    "maximal",
    "höchstens",
];
pub(super) const ADVICE_STARTS: &[&str] = &["kann ich", "könnte ich", "muss ich", "lohnt", "ist es", "ist das"];
pub(super) const PILLS: &str = "Tablette Tabletten Pille Pillen Medikament Medikamente";

pub(super) const SPLITS: [&str; 5] = ["termin", "impfung", "werte", "wert", "vertrag"];

pub(super) const FOOD_SHOPS: &str =
    "Rewe Edeka Aldi Lidl Netto Penny Kaufland Norma Supermarkt Döner Imbiss Café Mensa";
pub(super) const FOOD_STEMS: &str = "Bäcker Döner Imbiss Restaurant Pizza Pizzeria Lieferdienst Supermarkt";
