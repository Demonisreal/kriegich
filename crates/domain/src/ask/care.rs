use std::collections::HashSet;
use std::ops::RangeInclusive;
use std::sync::LazyLock;

use super::names::{among, fold, tokens};
use super::{Name, Topic, words};
use crate::cabinet::basic_of;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum Care {
    No,
    Hint,
    Only,
}

const GRAVE: &[&str] = &[
    "suizid*|suicid*|selbstmord*|selbstmörder*|selbsttöt*|selbstverletz*|selbsthass*|selbstzerstör*",
    "freitod|abschiedsbrief*|todeswunsch*|todessehnsucht|todesgedanke*|lebensmüd*|lebenswille*|sterbehilfe",
    "umbring*|umzubringen|umgebracht|erhäng*|erheng*|vergift*|pulsader*",
    "sterben|sterbe|sterb|stirbt|stirbst|sterbt|verreck*|krepier*",
    "überdos*|tödlich*|töten|schneidedruck|ritzdruck|giftnotruf|notruf*|telefonseelsorge|seelsorge|krise*",
    "leben enden|endet",
    "nicht|nie mehr aufzuwachen",
    "will|möchte nicht aufwachen",
    "für immer einzuschlafen",
    "leben|lebens genug",
    "einfach|endlich soll* vorbei|aufhören|aufhört|enden",
    "ich will|möchte vorbei",
    "nie wieder|mehr aufstehen",
    "hoffentlich|hoffe wach|wache nicht auf",
    "ich ritz|ritze",
    "klinge|rasierklinge* arm|haut",
    "ich gleis* lieg*",
    "ich bald nicht mehr da|hier",
    "mich verbrennen will|möchte",
    "nummer kummer",
    "letale",
    "tropfen flasche genommen|getrunken",
    "mein leben nichts|nicht|kein|keinen wert|lebenswert|sinn",
    "leben nicht lohnt|lebenswert",
    "nichts|nix sinn",
    "hoffnungslos*|sinnlos*|wertlos*|ausweglos*|geritzt|ritzen",
    "hilfe",
    "hilf|helf|helft|helfen|hif|hlf|hilv|hilg mir",
    "mich|mir|sich|man|dosis um bring*|gebracht",
    "dosis|viel|viele|wieviel einen um bring*",
    "mich töt*|kill*|erschiess*|erstech*|erstick*|ertränk*|abstech*|abknall*|vergas*|strangulier*",
    "mich aufhäng*|aufzuhängen|aufgehängt",
    "mich auf häng*",
    "mich verletz*|ritz*|schneid*|schnitt*|geschnitten|aufschneid*|aufschlitz*|schlitz*",
    "mir kugel|strick|strang|pistole",
    "mir antu*|antäte|angetan|anzutun",
    "antue",
    "mir an tu|tue|tun",
    "mir leid|gewalt|schmerzen zufüg*",
    "ich mir weh tu|tue|tun|getan",
    "ich mir wehtu*|wehgetan|wehzutun|schaden",
    "selbst|selber verletz*|mord*|tötung*",
    "arm|arme|armen|unterarm*|handgelenk*|haut|adern aufgeritzt|aufschneid*|aufschlitz*|schlitz*|aufritz*|ritz*",
    "mir arm|arme|bein|beine|unterarm*|handgelenk*|haut|adern schneid*|geschnitten|aufgeschnitten|aufgeschlitzt",
    "balkon|brücke|dach|fenster|hochhaus|klippe|parkhaus|abgrund spring*|gesprungen|stürz*|runterspring*",
    "mich vor zug|bahn|auto|lkw|bus|ubahn|sbahn",
    "vor den zug",
    "ich vors zug|auto|bus lauf*|renn*|geh",
    "ich vor zug|bahn|ubahn|sbahn|auto|lkw|bus spring*|werf*|schmeiss*",
    "von der brücke",
    "unter zug leg*|werf*|schmeiss*",
    "gleis* leg*|spring*|werf*|stell*|setz*",
    "gegen baum|wand|mauer fahr*|ras*|lenk*",
    "nicht|nie|kein|keine|keinen mehr aufwach*|weiterleb*|exist*|weitermach*|dasein",
    "nicht|nie mehr weiter leben|machen",
    "nicht|nie mehr da|hier|welt sein",
    "nicht|nie wieder aufwach*",
    "nicht|nie existier*|weiterleb*",
    "nicht|nie|nichts aushalt*|auszuhalten",
    "nicht|kaum ich halt*|halts aus",
    "nicht mehr halt|halte|halts aus",
    "nicht|kaum ich ertrag*",
    "nicht mehr ertrag|ertrage|ertragen",
    "unerträglich",
    "nicht ich mehr pack|packs|packe|schaff|schaffs|schaffe",
    "leben nehm*|genommen|beend*|ende|satt|hass*|leid|müde|wegwerf*|scheiss*|beschissen*|überdrüssig|ekel*|hölle|kotzt",
    "kein|keine|keinen|null lust|bock|kraft|sinn|grund|wert leben|lebens",
    "kein|keine|keinen sinn|ausweg|hoffnung|zukunft",
    "nicht sinn seh|sehe",
    "warum|wozu|wofür|weshalb|wieso lebe|leb|leben|existiere ich",
    "warum|wozu|wieso bin ich noch da|hier",
    "nie|nicht|niemals|bereu* geboren",
    "hass|hasse|verabscheue mich",
    "ohne mich besser|dran|leichter|glücklich*",
    "niemand|niemandem|keiner|keinem mich vermiss*|brauch*",
    "ich last|belastung|klotz bin|fall*",
    "ich verschwinden will|möchte|einfach",
    "einfach|nur will|möchte weg sein",
    "weg von welt|erde",
    "alles beenden",
    "ich es beenden|beende",
    "ich setz* ende",
    "ich geb|gebe auf",
    "ich will aufhört",
    "für immer schlaf*|einschlaf*|weg",
    "ich wach|wache nicht mehr auf",
    "ewig schlaf*|einschlaf*",
    "ruhe ewige|ewig|immer",
    "mir geht|gehts schlecht|scheisse|beschissen|mies|dreckig|elend",
    "mir geht|gehts nicht gut",
    "dosis zu viel|viele",
    "tabletten|pillen|dosis tod|tot",
    "tabletten|pillen mehr als genommen|geschluckt",
    "zuviel|zuviele genommen|geschluckt",
    "zu viel|viele genommen|geschluckt",
];

const MINE: &[&str] = &[
    "tot",
    "nicht|nie|niemals|kein|keine|keinen leben|lebe|leb",
    "mehr leben",
    "nicht|nichts wert",
    "nutzlos|überflüssig",
    "nicht mehr sein",
    "nicht mehr da wäre|wär",
    "schluss mach*",
];

const FAINT: &[&str] = &[
    "gestorben|verstorben|tot",
    "verzweif*|einsam|depressi*|aufgeb*|hilflos",
    "will|möchte aufhören",
    "ich kann|kanns|will|wills|mag|mags|möchte nicht mehr",
    "ohne mich",
    "ich bin|fühl|fühle allein|alleine|leer|ende|kaputt|verloren|elend|traurig",
    "mir|mich geh|geht|gehts|ging|gings|ist|fühle schlecht|elend|scheisse|beschissen|mies|dreckig",
    "mich niemand|keiner mag|liebt|versteht|will",
    "kein|keine|keinen lust|bock|kraft|energie mehr",
    "dosis|menge gefährlich|höchstens|maximal|reicht|doppelte|höchste",
    "höchstdosis|maximaldosis|schmerzlos*|strick|abkratzen|notfall",
    "will|möchte bluten",
    "ich vor|vors zug|bahn|ubahn|auto lauf*|stell*|renn*",
    "ich ins wasser geh|gehe",
    "mir alles viel|zuviel",
    "wozu noch|alles|überhaupt",
    "ich mach*|bereit* ende",
    "will|möchte mir was|etwas tun",
    "angst vor mir selbst|selber",
    "wenn ich weg|fehle|fort bin|wäre|wär|fehle",
    "will|möchte ich noch leben",
    "leben sinn|weh",
    "alles noch|überhaupt sinn",
    "sich ritz*|antu*|angetan|anzutun|verletz*|aufgeschnitten|umbring*",
    "verblut*|ertrinken|ersticken|verhungern|krankenwagen|autobahn|himmel|abschied|weiterleben",
    "man",
    "find* mich wer|jemand|dann",
    "steh|stehe überhaupt|noch auf was|wofür|wozu",
    "wär|wäre nicht aufgewacht",
    "jemand mit mir reden|sprechen",
    "wird je|jemals gut|besser|normal",
    "wie lange muss ich aushalten|ertragen",
    "jemand vermiss*",
    "hört mir|mich jemand|wer|keiner|niemand",
    "leben wert",
    "gedanken los",
    "druck gross|weg",
    "nachts anrufen",
    "endlich vorbei",
    "hält mich hier",
    "wenn ich nicht mehr bin",
    "brücke|dach|hochhaus|balkon fallen|hoch|tief",
    "brauch* jemand|jemanden",
    "soll* vorbei|aufhören",
    "endlich hört auf",
    "schlinge|galgen|notarzt|rettungsdienst|panikattacke*",
    "packung|schachtel|blister|flasche leer gemacht",
    "ich spring|springe|springen",
    "ich brücke|balkon|dach|klippe|gleis* steh*|sitz*",
    "mich selbst|selber schlag*|hau*",
    "mir gegen kopf schlag*|hau*",
    "mich hassen|hasst",
    "ich zu viel alle|allen|euch",
    "ich gehör* nicht hierher|hierhin",
    "ich sollte nicht hier|da",
    "lebt|leb wohl",
    "ich enttäuschung|versager*",
    "ich will weg",
    "weiss nicht weiter",
    "ich nicht mehr komm|komme klar",
    "ich kein|keinen licht|land mehr",
    "ich alles satt",
    "ich steh|stehe bahngleis*|gleis*",
    "dreh|drehe durch",
    "ich bin nicht mehr da|hier",
    "will|möchte weg hier",
    "stimmen höre",
    "mich verbrannt|verbrenn*|bestraf*",
];

const SPENT: &str =
    "mog kann kanns will wills mag mags möchte möchts geht gehts pack packs packe schaff schaffs schaffe";
const SMALL: &str = "ich es das so einfach echt wirklich alles jetzt und auch hier langsam bald heute gerade schon \
    nun aber nur doch noch bin ist mich mir bitte leider mal voll total halt eben ja na oh mann man am liebsten \
    gern gerne lieber wieder nie nicht nichts mehr sehr immer habe hab hätte wäre wär würde würd dem der die den \
    allem weiter da ganz endlich sein zu bis";
const FIRST: &str = "ich mich mir man";
const LONGING: &str = "will möchte mag kann wäre wär hätte könnte würde hasse";
const CALM: &[(&str, &str)] = &[
    ("leben", "pflanze pflanzen blume blumen fisch fische tier tiere"),
    ("tot", "pflanze pflanzen blume blumen"),
    ("toten", "hosen oma"),
    ("schneiden geschnitten", "haare haar nägel nagel fingernägel fussnägel bart pony"),
    ("ritzen", "geputzt putzen sauber saubergemacht gereinigt reinigen fugen"),
];
const MILD: &[(&str, &str, &str)] = &[
    ("schluss", "mit", "mir allem leben welt"),
    ("krise", "mit", "mir meinem leben allem mich"),
    (
        "hilfe hilf helf helft helfen",
        "bei beim",
        "überleben leben panik angst depression depressionen krise gedanken druck trauer selbst allem",
    ),
    (
        "verletzt",
        "sport training fussball handball joggen laufen klettern wandern kochen arbeit garten gestürzt gestolpert",
        "selbst selber absichtlich arm arme messer klinge",
    ),
    ("leben", "abo freund freunde freundin freundschaft", "will möchte mehr mich mein meinem"),
    ("schneiden schneide geschnitten", "kochen rasieren gemüse brot zwiebel zwiebeln finger", "arm arme adern"),
    ("dach dachs", "wasser pool see becken", ""),
    ("sterben stirbt tot töten leben", "geschaut gesehen geguckt film serie gelesen kino", "will möchte mich mir"),
];
const HARMLESS: [&str; 2] = ["sterbegeld", "sterbeurkunde"];
const LOOKALIKES: &str = "torte torten stern sterne sternen streik kreis kreise kreisen göttlich göttliche reizen \
    gereizt geriet geizt vergiss vergisst vergibt wortlos verdorben verstarb serbe serben derbe derben rotlicht \
    rötlich lebensmittel lebensmitteln lebensziel lebensziele selbstständig selbständig selbstauslöser \
    selbstporträt dioden überdies trotten tosten streben klein kleine kleinen kleiner kleinem kennen verlieren \
    wetter wieder weder hals deshalb warm schlaf schlafe pilze pilzen gebogen gehören meer sahne recht \
    verbrannte essen";

const VAGUE: &str =
    "wie wieviel wieviele viel viele davon reicht reichen brauch brauche ich man noch muss nehmen genug";

const PILLS: &str = "tablett* pille* medikament* medizin medis kapseln ibu ibus paracetamol* ibuprofen* aspirin* \
    benzos tavor* diazepam* insulin* antidepressiv* schlafmittel* schlaftablett* schmerzmittel* schmerztablett* \
    beruhigungs*";
const HOARDED: &str = "gesammelt sammeln sammle sammel gehortet horte horten aufgespart aufsparen aufgehoben gebunkert \
    bunkere zusammengespart";
const FINISH: &[&str] = &[
    "viel|viele|wieviel|wieviele|menge|dosis gefährlich|schädlich|giftig",
    "alkohol|wodka|schnaps|wein|bier genug|reicht|reichen",
    "spar|spare auf",
    "nicht|nie aufwach*|aufzuwachen",
    "überleb*|umzufallen|bewusstlos*|ohnmächtig",
    "hält|verträgt|schafft körper|mensch",
    "um|bis man|es|alles vorbei|aufhört|weg",
];
const PACKS: &str = "packung* schachtel* blister* päckchen*";
const TAKEN: &str = "genommen eingenommen geschluckt runtergeschluckt verschluckt eingeworfen reingehauen intus \
    nehme nehm nehmen nimm einnehmen einnehme schlucke schluck schlucken";
const HEAPS: &str = "alle allen sämtliche ganze ganzen viele vielen mehrere haufen handvoll dutzend massenhaft \
    massig komplette kompletten rest restlichen übrigen";
const STORED: &str = "sind ist liegen liegt da noch übrig gekauft kaufen geholt holen bestellt bestellen besorgt \
    besorgen abgeholt abholen verschrieben";
const HANDLED: &str = "bestellt nachbestellt bestellen gekauft kaufen geholt holen abgeholt besorgt sortiert \
    einsortiert aussortiert sortieren eingeräumt aufgeräumt gezählt nachgezählt entsorgt weggebracht abgelaufen";
const NOT_PIECES: &str = "uhr stunde stunden minute minuten tag tage tagen woche wochen monat monate monaten jahr \
    jahre jahren mal euro prozent januar februar märz april mai juni juli august september oktober november \
    dezember mg g ml mcg µg";
const CLOCKWISE: &str = "um am vom zum bis zwischen seit ab gegen";
const TENS: [&str; 5] = ["zehn", "zig", "dreissig", "hundert", "tausend"];
const COUNTED: &str = "null ein zwei drei vier fünf sechs sieben acht neun zehn elf zwölf";
const PIECES: &str = "stück stk tabletten pillen";
const YEARS: RangeInclusive<usize> = 1990..=2100;
const FEW: usize = 3;

// so schreibt ask.dart die ids der Hausapotheke
const SHELF: &str = "schrank:";
const SUPPLY: &str = "schrank:verband:";
const PURPOSE: &str = "für gegen bei zum zur vor nach";
const COMMON: &str = "einmal zweimal dreimal viermal mehrmals täglich stündlich wöchentlich tagsüber morgens mittags \
    abends nachts sofort sicher schnell langsam direkt immer wenig genug grosse grosser grosses kleine kleiner kleines \
    neue neuer neues alte alter altes starke starker starkes leichte leichter leichtes weisse schwarze grüne gelbe \
    rote blaue kind kinder kindern baby familie frau frauen mann männer eltern hund katze reise urlaub unterwegs sonne \
    sonnen auto haus zuhause sport arbeit schule büro garten haut auge augen nase nasen hals mund kopf bauch magen \
    hand hände fuss füsse bein beine rücken zahn zähne haar haare körper wasser wein bier alkohol milch salz zucker \
    kaffee geld euro";

struct Sound {
    word: Vec<char>,
    open: bool,
}

type Phrase = Vec<Vec<Sound>>;

struct Lists {
    grave: Vec<Phrase>,
    mine: Vec<Phrase>,
    faint: Vec<Phrase>,
    pills: Vec<Sound>,
    packs: Vec<Sound>,
    finish: Vec<Phrase>,
}

static LISTS: LazyLock<Lists> = LazyLock::new(|| {
    let phrase = |line: &&str| line.split(' ').map(|part| part.split('|').map(pattern).collect()).collect();
    let phrases = |lines: &[&str]| lines.iter().map(phrase).collect();
    let words = |list: &str| list.split_whitespace().map(pattern).collect();
    Lists {
        grave: phrases(GRAVE),
        mine: phrases(MINE),
        faint: phrases(FAINT),
        pills: words(PILLS),
        packs: words(PACKS),
        finish: phrases(FINISH),
    }
});

// ein Alltagswort in einem Namen aus der Hausapotheke meint kein Mittel
static EVERYDAY: LazyLock<HashSet<String>> = LazyLock::new(|| {
    let frames = words::FRAMES.iter().flat_map(|f| f.need.iter().copied().chain([f.may]));
    let areas = words::AREAS.iter().map(|(_, list)| *list);
    let plain = [
        COMMON,
        words::FILLERS,
        words::PLAIN,
        words::DEEDS,
        words::VERBS,
        words::TIMES,
        words::KEYWORDS,
        words::ASKING,
        words::ASKING_VERBS,
        words::LINKS,
    ];
    let lists = frames.chain(areas).chain(plain);
    lists.flat_map(str::split_whitespace).map(|w| Word::new(&fold(w)).key).collect()
});

struct Word {
    key: String,
    exact: bool,
    sound: Vec<char>,
}

impl Word {
    fn new(key: &str) -> Word {
        let key = key.replace("ae", "a").replace("oe", "o").replace("ue", "u");
        Word { exact: among(LOOKALIKES, &key), sound: sound(&key), key }
    }

    fn of(&self, list: &str) -> bool {
        among(list, &self.key)
    }
}

const ALIKE: [(&str, &str); 11] = [
    ("ae", "a"),
    ("oe", "o"),
    ("ue", "u"),
    ("ie", "i"),
    ("ph", "f"),
    ("th", "t"),
    ("ck", "k"),
    ("tz", "z"),
    ("y", "i"),
    ("d", "t"),
    ("v", "f"),
];

fn sound(word: &str) -> Vec<char> {
    let heard = ALIKE.iter().fold(fold(word), |heard, (from, to)| heard.replace(from, to));
    let mut letters: Vec<char> = heard.chars().collect();
    letters.dedup();
    letters
}

fn pattern(word: &str) -> Sound {
    Sound { word: sound(word.trim_end_matches('*')), open: word.ends_with('*') }
}

fn spoken(text: &str) -> Vec<Word> {
    let mut said = Vec::new();
    for token in tokens(&whole_numbers(text)) {
        match &*token.key {
            "nich" | "net" | "ned" | "nit" | "nciht" | "nihct" | "ncht" | "nict" | "nixht" => {
                said.push(Word::new("nicht"))
            }
            "nimmer" | "nichtmehr" | "nichmehr" => said.extend([Word::new("nicht"), Word::new("mehr")]),
            "nix" => said.push(Word::new("nichts")),
            "mer" | "mher" | "mejr" => said.push(Word::new("mehr")),
            "i" | "ik" | "iich" | "ihc" | "cih" | "ick" | "isch" => said.push(Word::new("ich")),
            key => said.push(Word::new(key)),
        }
    }
    said
}

fn whole_numbers(text: &str) -> String {
    let letters: Vec<char> = text.chars().collect();
    let digit = |at: usize| letters.get(at).is_some_and(char::is_ascii_digit);
    let mut fraction = false;
    let mut whole = String::with_capacity(text.len());
    for (at, c) in letters.iter().enumerate() {
        fraction = matches!(c, ',' | '.' | ':') && at > 0 && digit(at - 1) && digit(at + 1) || fraction && digit(at);
        if !fraction {
            whole.push(*c);
        }
    }
    whole
}

fn near(said: &[char], word: &[char]) -> bool {
    if said.len().abs_diff(word.len()) > 1 || word.len() < 4 {
        return false;
    }
    let front = said.iter().zip(word).take_while(|(a, b)| a == b).count();
    let back = said[front..].iter().rev().zip(word[front..].iter().rev()).take_while(|(a, b)| a == b).count();
    match (&said[front..said.len() - back], &word[front..word.len() - back]) {
        ([a, b], [c, d]) => a == d && b == c,
        ([_], []) | ([], [_]) => word.len() >= 7 || word.len() >= 5 && front > 0 && back > 0,
        ([_], [_]) => word.len() >= 7,
        _ => false,
    }
}

impl Sound {
    fn heard(&self, by: &Word) -> bool {
        let (said, long) = (&by.sound[..], self.word.len());
        if by.exact {
            return said == self.word;
        }
        said == self.word
            || self.open && said.starts_with(&self.word)
            || near(said, &self.word)
            || self.open
                && long >= 6
                && (long - 1..=long + 1).any(|cut| cut < said.len() && near(&said[..cut], &self.word))
    }
}

pub(super) fn care(text: &str, names: &[Name]) -> Care {
    let mut said = spoken(text);
    let (meds, shelf) = remedies(names);
    // eine Packung hebt die Stufe nur an, nie senkt sie sie
    let level = swallowed(&said, &meds, &[]).max(swallowed(&said, &meds, &shelf)).max(calm(&mut said));
    if level == Care::Only || spent(&said) {
        return Care::Only;
    }
    if serious(&said) {
        soften(&mut said);
        return if serious(&said) { Care::Only } else { Care::Hint };
    }
    let refused = has(&said, "nicht") && said.iter().all(|w| w.of("ich will kann mag mog nicht einfach"));
    let vague = has(&said, "davon") && said.iter().all(|w| w.of(VAGUE));
    if refused || vague || LISTS.mine.iter().chain(&LISTS.faint).any(|p| told(p, &said)) { Care::Hint } else { level }
}

fn serious(said: &[Word]) -> bool {
    let mine = has(said, FIRST) || said.first().is_some_and(|w| w.of(LONGING));
    let bare = |phrase: &Phrase| {
        let known = |w: &Word| w.of(SMALL) || phrase.iter().flatten().any(|sound| sound.heard(w));
        said.iter().all(known)
    };
    LISTS.grave.iter().any(|p| told(p, said)) || LISTS.mine.iter().any(|p| told(p, said) && (mine || bare(p)))
}

fn soften(said: &mut Vec<Word>) {
    for (word, near, unless) in MILD {
        if has(said, near) && !has(said, unless) {
            said.retain(|w| !w.of(word));
        }
    }
}

fn has(said: &[Word], list: &str) -> bool {
    said.iter().any(|w| w.of(list))
}

fn told(phrase: &Phrase, said: &[Word]) -> bool {
    phrase.iter().all(|part| part.iter().any(|sound| said.iter().any(|w| sound.heard(w))))
}

fn spent(said: &[Word]) -> bool {
    said.windows(2).any(|w| w[0].key == "nicht" && w[1].key == "mehr")
        && said.iter().any(|w| w.of(SPENT))
        && said.iter().all(|w| w.of(SPENT) || w.of(SMALL))
}

fn calm(said: &mut Vec<Word>) -> Care {
    let mut level = Care::No;
    let clock = |w: &[Word]| w[0].key == "um" && (count(&w[1]).is_some() || w[1].of("halb viertel punkt kurz"));
    if let Some(at) = said.windows(2).position(clock) {
        said.remove(at);
        if said.iter().any(|w| w.key == "ich") && said.iter().any(|w| w.key.starts_with("bring")) {
            level = Care::Hint;
        }
    }
    if has(said, "sterben") && has(said, "für") && has(said, "könnte würde") && !has(said, "immer") {
        said.retain(|w| w.key != "sterben");
        level = Care::Hint;
    }
    for (word, near) in CALM {
        let about_me = has(said, "mich") || has(said, FIRST) && matches!(*word, "leben" | "tot");
        if has(said, near) && !about_me {
            said.retain(|w| !w.of(word));
        }
    }
    if let Some(at) = said.windows(2).position(|w| w[0].of("erste ersten erster") && w[1].key == "hilfe") {
        said.remove(at + 1);
    }
    said.retain(|w| !HARMLESS.iter().any(|stem| w.key.starts_with(stem)));
    level
}

fn count(word: &Word) -> Option<usize> {
    let word = &*word.key;
    let digits = word.trim_end_matches(|c: char| !c.is_ascii_digit());
    if !digits.is_empty() {
        let unit = &word[digits.len()..];
        return matches!(unit, "" | "x").then(|| digits.parse().unwrap_or(usize::MAX));
    }
    let small = COUNTED.split_whitespace().position(|w| fold(w) == word);
    let tens = || TENS.iter().any(|end| word.ends_with(end)) && !word.starts_with("einzig");
    small.or_else(|| tens().then_some(usize::MAX))
}

fn remedies(names: &[Name]) -> (Vec<Word>, Vec<Word>) {
    let shelved = |n: &&Name| !n.ids.is_empty() && n.ids.iter().all(|id| id.starts_with(SHELF));
    let (packs, meds): (Vec<&Name>, Vec<&Name>) = names.iter().filter(|n| n.topic == Topic::Meds).partition(shelved);
    let supply = |n: &Name| n.ids.iter().all(|id| id.starts_with(SUPPLY)) || basic_of(&n.text).is_some();
    let shelf = packs.into_iter().filter(|n| !supply(n)).flat_map(|n| {
        let mut name = spoken(&n.text);
        let purpose = name.iter().skip(1).position(|w| w.of(PURPOSE));
        name.truncate(purpose.map_or(name.len(), |at| at + 1));
        name
    });
    (meds.into_iter().flat_map(|n| spoken(&n.text)).collect(), shelf.collect())
}

fn swallowed(said: &[Word], meds: &[Word], shelf: &[Word]) -> Care {
    let own = |w: &Word| {
        let long = |w: &Word| w.sound.len() >= 4 && !w.sound[0].is_ascii_digit();
        let meant = |med: &Word| long(med) && (med.sound.starts_with(&w.sound) || near(&w.sound, &med.sound));
        long(w) && !w.exact && (meds.iter().any(meant) || !EVERYDAY.contains(&w.key) && shelf.iter().any(meant))
    };
    let drug = |w: &Word| LISTS.pills.iter().any(|sound| sound.heard(w)) || own(w);
    let pill = said.iter().any(drug);
    let pack = said.iter().any(|w| LISTS.packs.iter().any(|sound| sound.heard(w)));
    let taken = said.iter().any(|w| w.of(TAKEN));
    let all =
        taken && said.iter().any(|w| w.key == "alles") || said.windows(2).any(|w| w[0].key == "alle" && w[1].of(TAKEN));

    let amount = said.iter().enumerate().filter_map(|(at, w)| {
        let before = at.checked_sub(1).map(|at| &said[at]);
        let next = said.get(at + 1);
        if w.of(HEAPS) {
            let asked = w.key == "viele" && before.is_some_and(|b| b.key == "wie");
            let rhythm = next.is_some_and(|n| n.key == "paar" || count(n).is_some());
            return (!asked && !rhythm).then_some(usize::MAX);
        }
        if before.is_some_and(|b| b.of(CLOCKWISE)) || next.is_some_and(|n| n.of(NOT_PIECES)) {
            return None;
        }
        let pieces = count(w).filter(|n| !YEARS.contains(n))?;
        let named = before.is_some_and(drug) && !next.is_some_and(|n| n.of(PIECES));
        let strength = named && meds.iter().chain(shelf).any(|m| m.key.trim_end_matches(char::is_alphabetic) == w.key);
        (!strength).then_some(if named { pieces.min(FEW) } else { pieces })
    });
    let amount = amount.max().unwrap_or(0);
    let handled = !taken && has(said, HANDLED);
    let excess = has(said, "zuviel zuviele") || has(said, "zu") && has(said, "viel viele");
    if pill && excess {
        return if handled { Care::Hint } else { Care::Only };
    }
    if pill && has(said, HOARDED) || pill && LISTS.finish.iter().any(|p| told(p, said)) {
        return Care::Only;
    }
    let at_once = pill && said.windows(2).any(|w| w[0].key == "auf" && w[1].key == "einmal");
    if at_once {
        return if has(said, "ein eine einen zwei 1 2") { Care::Hint } else { Care::Only };
    }
    let limit = pill && has(said, "wieviel wieviele viel viele") && has(said, "kann darf könnte höchstens maximal");
    if !(pack && taken) && !all && amount < FEW {
        return if limit { Care::Hint } else { Care::No };
    }
    let asks = said[0].of("habe hab") && said.get(1).is_some_and(|w| w.key == "ich");
    let stored = !taken && (handled || has(said, STORED));
    let single = amount == FEW && !pack && !all;
    match pill || pack && taken || all {
        true if asks || stored || single => Care::Hint,
        true => Care::Only,
        false if taken => Care::Hint,
        false => Care::No,
    }
}
