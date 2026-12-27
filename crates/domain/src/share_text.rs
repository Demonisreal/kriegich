use crate::food::{IngredientLine, Unit, ingredient_line, squeeze};

pub const MAX_LINES: usize = 40;
pub const MAX_NAME: usize = 80;

const HEAD: &str = "Einkaufsliste:";
const BULLETS: [char; 13] = ['-', '–', '—', '−', '•', '·', '*', '◦', '▪', '▫', '●', '○', '‣'];

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Pasted {
    pub lines: Vec<IngredientLine>,
    pub more: bool,
}

fn hidden(c: char) -> bool {
    matches!(
        c,
        '\u{ad}' | '\u{34f}' | '\u{61c}' | '\u{200b}' | '\u{200e}' | '\u{200f}' | '\u{feff}'
            | '\u{115f}' | '\u{1160}' | '\u{17b4}' | '\u{17b5}' | '\u{2800}' | '\u{3164}' | '\u{ffa0}'
            | '\u{202a}'..='\u{202e}'
            | '\u{2060}'..='\u{206f}'
            | '\u{fff0}'..='\u{fffb}'
            | '\u{1bca0}'..='\u{1bca3}'
            | '\u{1d173}'..='\u{1d17a}'
    )
}

fn joins(c: char) -> bool {
    matches!(
        c,
        ' ' | '\u{200c}' | '\u{200d}'
            | '\u{180b}'..='\u{180f}'
            | '\u{fe00}'..='\u{fe0f}'
            | '\u{e0000}'..='\u{e0fff}'
    )
}

pub(crate) fn is_blank(name: &str) -> bool {
    name.chars().all(joins)
}

pub(crate) fn plain(text: &str) -> String {
    squeeze(&text.replace(hidden, ""))
}

fn decimal(n: f32) -> String {
    let text = format!("{n:.2}");
    text.trim_end_matches('0').trim_end_matches('.').replace('.', ",")
}

fn amount_text(amount: f32, unit: Option<Unit>) -> String {
    let big = amount >= 1000.0 && amount % 10.0 == 0.0;
    let one = amount == 1.0;
    let (n, word) = match unit {
        Some(Unit::G) if big => (amount / 1000.0, "kg"),
        Some(Unit::G) => (amount, "g"),
        Some(Unit::Ml) if big => (amount / 1000.0, "l"),
        Some(Unit::Ml) => (amount, "ml"),
        Some(Unit::Piece) => (amount, "Stück"),
        Some(Unit::Tbsp) => (amount, "EL"),
        Some(Unit::Tsp) => (amount, "TL"),
        Some(Unit::Pinch) => (amount, if one { "Prise" } else { "Prisen" }),
        Some(Unit::Pack) => (amount, if one { "Packung" } else { "Packungen" }),
        None => return decimal(amount),
    };
    format!("{} {word}", decimal(n))
}

pub fn list_text(rows: &[IngredientLine]) -> String {
    let mut text = HEAD.to_owned();
    for row in rows {
        text += "\n- ";
        if let Some(amount) = row.amount {
            text += &amount_text(amount, row.unit);
            text.push(' ');
        }
        text += &plain(&row.name);
    }
    text
}

fn unnumbered(line: &str) -> &str {
    let rest = line.trim_start_matches(|c: char| c.is_ascii_digit());
    match rest.strip_prefix(['.', ')']) {
        Some(tail) if rest.len() < line.len() && !tail.starts_with(|c: char| c.is_ascii_digit()) => tail,
        _ => line,
    }
}

fn wanted(line: &str) -> Option<IngredientLine> {
    let line = plain(line);
    let bare = unnumbered(line.trim_start_matches(|c: char| BULLETS.contains(&c) || c == ' ')).trim_start();
    if bare.ends_with(':') {
        return None;
    }
    let row = ingredient_line(bare);
    (row.name.contains(char::is_alphabetic) && row.name.chars().count() <= MAX_NAME).then_some(row)
}

pub fn read_list(text: &str) -> Pasted {
    let lower = text.to_lowercase();
    if lower.contains("http://") || lower.contains("https://") {
        return Pasted::default();
    }
    let mut rows = text.lines().filter_map(wanted);
    let lines = rows.by_ref().take(MAX_LINES).collect();
    Pasted { lines, more: rows.next().is_some() }
}

#[cfg(test)]
mod tests {
    use super::*;

    const UNITS: [Unit; 7] =
        [Unit::G, Unit::Ml, Unit::Piece, Unit::Tbsp, Unit::Tsp, Unit::Pinch, Unit::Pack];

    fn row(amount: f32, unit: Unit, name: &str) -> IngredientLine {
        IngredientLine { amount: Some(amount), unit: Some(unit), name: name.into() }
    }

    fn just(name: &str) -> IngredientLine {
        IngredientLine { amount: None, unit: None, name: name.into() }
    }

    #[test]
    fn so_geht_die_liste_hinaus() {
        let rows = [
            row(2000.0, Unit::Ml, "Milch"),
            row(1255.0, Unit::G, "Mehl"),
            row(1.0, Unit::Pack, "Reis"),
            row(2.0, Unit::Pack, "Tomaten aus der Dose"),
            row(1.5, Unit::Piece, "Gurke"),
            just("Brot"),
        ];
        let text = "Einkaufsliste:\n- 2 l Milch\n- 1255 g Mehl\n- 1 Packung Reis\n\
                    - 2 Packungen Tomaten aus der Dose\n- 1,5 Stück Gurke\n- Brot";
        assert_eq!(list_text(&rows), text);
        assert_eq!(read_list(text).lines, rows);
        assert_eq!(list_text(&[]), "Einkaufsliste:");
    }

    #[test]
    fn aufzaehlung_und_nummer() {
        let pasted = read_list("Einkaufsliste:\n- 2 l Milch\n3. Brot");
        assert_eq!(pasted, Pasted { lines: vec![row(2000.0, Unit::Ml, "Milch"), just("Brot")], more: false });
    }

    #[test]
    fn jede_uebliche_sache_kommt_mit_jeder_menge_wieder_an() {
        let names = include_str!("../data/alltag.tsv").lines().filter_map(|line| Some(line.split_once('\t')?.0));
        let mut seen = 0;
        for name in names {
            for unit in UNITS {
                for amount in [0.25, 0.5, 1.0, 2.0, 12.0, 250.0, 999.0, 1000.0, 1001.0, 1250.0, 12_340.0] {
                    let rows = [row(amount, unit, name)];
                    assert_eq!(read_list(&list_text(&rows)).lines, rows);
                }
            }
            seen += 1;
        }
        assert!(seen > 50, "{seen}");
    }

    #[test]
    fn striche_punkte_und_nummern_fallen_weg() {
        for line in [
            "Milch", "- Milch", "-Milch", "– Milch", "• Milch", "* Milch", "  ·  Milch ", "3. Milch", "3.Milch",
            "12) Milch", "- 3. Milch", "•\u{2060} Milch", "\u{202e}Milch", "Milch\r",
        ] {
            assert_eq!(read_list(line).lines, [just("Milch")], "{line:?}");
        }
        for (line, amount) in [("1.5 l Milch", 1500.0), ("- 1,5 l Milch", 1500.0), ("2. 1 l Milch", 1000.0)] {
            assert_eq!(read_list(line).lines, [row(amount, Unit::Ml, "Milch")], "{line}");
        }
        assert_eq!(read_list("3 Brötchen").lines, [row(3.0, Unit::Piece, "Brötchen")]);
    }

    #[test]
    fn ohne_sache_bleibt_nichts() {
        for text in ["", "\n\n", "Einkaufsliste:", "Einkaufsliste:\nFür Samstag:\n", "---\n5.\n12:30\n👍"] {
            assert_eq!(read_list(text), Pasted::default(), "{text:?}");
        }
        assert_eq!(read_list("- \u{3164}\n- \u{2800}\n\u{200d}\n\u{115f}\u{ffa0}").lines, []);
        assert_eq!(read_list("- 2 l \u{2800}"), read_list("- 2 l"));
        assert_eq!(read_list("- Mil\u{3164}ch").lines, [just("Milch")]);
        assert_eq!(read_list(&"a".repeat(MAX_NAME + 1)).lines, []);
        assert_eq!(read_list(&"ä".repeat(MAX_NAME)).lines.len(), 1);
    }

    #[test]
    fn mit_link_geht_es_um_ein_rezept() {
        for link in ["https://example.org/suppe", "HTTP://example.org"] {
            assert_eq!(read_list(&format!("- Milch\n{link}\n- Brot")), Pasted::default());
        }
    }

    #[test]
    fn die_ersten_vierzig() {
        let list = |n: usize| (1..=n).fold(HEAD.to_owned(), |text, i| format!("{text}\n{i}. Sache {i}\n"));
        let full = read_list(&list(40));
        assert_eq!((full.lines.len(), full.more), (40, false));
        let long = read_list(&list(41));
        assert_eq!((long.lines.len(), long.more), (40, true));
        assert_eq!(long.lines[39].name, "Sache 40");
    }
}
