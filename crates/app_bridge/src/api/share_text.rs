use domain::{food, share_text};

use super::food::{IngredientLine, unit_in, unit_out};

/// `more`: danach käme noch etwas, gelesen sind nur die ersten 40.
pub struct Pasted {
    pub lines: Vec<IngredientLine>,
    pub more: bool,
}

#[flutter_rust_bridge::frb(sync)]
pub fn list_text(rows: Vec<IngredientLine>) -> String {
    let rows: Vec<_> = rows
        .into_iter()
        .map(|r| food::IngredientLine { amount: r.amount, unit: r.unit.map(unit_in), name: r.name })
        .collect();
    share_text::list_text(&rows)
}

/// Mit einem Link darin bleibt es leer, dann geht es um ein Rezept.
#[flutter_rust_bridge::frb(sync)]
pub fn read_list(text: String) -> Pasted {
    let share_text::Pasted { lines, more } = share_text::read_list(&text);
    let lines = lines
        .into_iter()
        .map(|r| IngredientLine { amount: r.amount, unit: r.unit.map(unit_out), name: r.name })
        .collect();
    Pasted { lines, more }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hin_und_zurueck() {
        let text = "Einkaufsliste:\n- 2 l Milch\n- Brot";
        let pasted = read_list(text.into());
        assert!(!pasted.more);
        assert_eq!(list_text(pasted.lines), text);
    }
}
