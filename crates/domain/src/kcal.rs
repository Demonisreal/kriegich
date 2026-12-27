use crate::food::{NeedInput, need};

/// Das selbst gewählte oder gespeicherte Ziel, als Zehner und nie unter der Untergrenze von heute.
pub fn own_goal(wanted: u32, body: &NeedInput) -> u32 {
    wanted.div_ceil(10).saturating_mul(10).max(need(body).floor)
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::path::Path;

    use serde::Deserialize;
    use serde::de::DeserializeOwned;
    use serde_json::{Value, json};

    use super::*;
    use crate::food::{
        Aim, Ean, FLOOR_KCAL, Formula, KcalRange, MealKcal, Pot, PotPart, ShareKind, Unit, aim_goal, day_sum, ean,
        grams, meal_kcal, pot_kcal,
    };
    use crate::stats::tests::close;

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Case {
        fall: String,
        call: String,
        args: Value,
        expect: Value,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Body {
        weight_kg: Option<f32>,
        height_cm: Option<u32>,
        age: Option<u32>,
        formula: Option<String>,
        activity: Option<f32>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct GoalArgs {
        wanted: u32,
        body: Body,
        /// min, max
        #[serde(default)]
        meals: Vec<(f32, f32)>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct MealArgs {
        parts: Vec<(Option<f32>, Option<f32>)>,
        servings: f32,
        weight_g: Option<u32>,
        share: f32,
        kind: String,
    }

    fn body(b: Body) -> NeedInput {
        let formula = b.formula.map(|f| match f.as_str() {
            "m" => Formula::M,
            "f" => Formula::F,
            other => panic!("keine Formel: {other}"),
        });
        NeedInput { weight_kg: b.weight_kg, height_cm: b.height_cm, age: b.age, formula, activity: b.activity }
    }

    fn take<T: DeserializeOwned>(args: Value) -> T {
        serde_json::from_value(args).unwrap()
    }

    fn run(call: &str, args: Value) -> Value {
        match call {
            "own_goal" => {
                let a: GoalArgs = take(args);
                json!(own_goal(a.wanted, &body(a.body)))
            }
            "day" => {
                let a: GoalArgs = take(args);
                let meals: Vec<_> =
                    a.meals.iter().map(|&(min, max)| Some(KcalRange { min, max, at_least: false })).collect();
                let sum = day_sum(&meals, Some(own_goal(a.wanted, &body(a.body))));
                json!({ "min": sum.min, "max": sum.max, "unknown": sum.unknown, "over": sum.over })
            }
            "meal_kcal" => {
                let a: MealArgs = take(args);
                let kind = match a.kind.as_str() {
                    "portion" => ShareKind::Portion,
                    "fraction" => ShareKind::Fraction,
                    "grams" => ShareKind::Grams,
                    other => panic!("kein Anteil: {other}"),
                };
                let parts = a.parts.into_iter().map(|(grams, kcal100)| PotPart { grams, kcal100 }).collect();
                match meal_kcal(&Pot { parts, servings: a.servings, weight_g: a.weight_g }, a.share, kind) {
                    MealKcal::Range(k) => json!([k.min, k.max, k.at_least]),
                    MealKcal::NeedsWeight => json!("needs_weight"),
                    MealKcal::Unknown => json!("unknown"),
                }
            }
            "need" => take::<Vec<Body>>(args["bodies"].clone())
                .into_iter()
                .map(|b| {
                    let n = need(&body(b));
                    json!([n.rest, n.daily, n.floor, n.goal])
                })
                .collect(),
            "ean" => take::<Vec<String>>(args["codes"].clone())
                .iter()
                .map(|code| match ean(code) {
                    Ean::Product(code) => json!(code),
                    Ean::Store => json!("store"),
                    Ean::Invalid => json!("invalid"),
                })
                .collect(),
            other => panic!("unbekannter Aufruf {other}"),
        }
    }

    #[test]
    fn alle_fixtures() {
        let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("fixtures/kcal");
        let mut paths: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().path()).collect();
        paths.sort();
        assert_eq!(paths.len(), 24);

        let mut fails = Vec::new();
        for path in &paths {
            let name = path.file_name().unwrap().to_string_lossy();
            let case: Case =
                serde_json::from_str(&fs::read_to_string(path).unwrap()).unwrap_or_else(|e| panic!("{name}: {e}"));
            let got = run(&case.call, case.args);
            if !close(&got, &case.expect) {
                fails.push(format!("{name} ({}): ist {got}, erwartet {}", case.fall, case.expect));
            }
        }
        assert!(fails.is_empty(), "\n{}", fails.join("\n"));
    }

    #[test]
    fn topf_wird_nie_unendlich() {
        let part = PotPart { grams: Some(1.0e20), kcal100: Some(3.0e20) };
        assert_eq!(pot_kcal(&[part, part]).kcal, None);
    }

    #[test]
    fn kein_ziel_unter_der_untergrenze() {
        let kilos = [None, Some(f32::NAN), Some(f32::INFINITY), Some(-70.0), Some(0.0), Some(f32::MAX)]
            .into_iter()
            .chain((30..200).map(|kg| Some(kg as f32)));
        for weight_kg in kilos {
            for height_cm in [None, Some(0), Some(150), Some(180), Some(200), Some(u32::MAX)] {
                for age in [None, Some(0), Some(30), Some(90), Some(u32::MAX)] {
                    for formula in [None, Some(Formula::M), Some(Formula::F)] {
                        for activity in [None, Some(f32::NAN), Some(-1.0), Some(1.0), Some(1.6), Some(f32::MAX)] {
                            let body = NeedInput { weight_kg, height_cm, age, formula, activity };
                            let n = need(&body);
                            assert!(n.floor >= FLOOR_KCAL.max(n.rest.unwrap_or(0)), "{body:?} {n:?}");
                            assert!(n.goal.is_none_or(|goal| goal >= n.floor), "{body:?} {n:?}");
                            for aim in [Aim::Keep, Aim::Lose, Aim::Gain] {
                                assert!(aim_goal(&body, aim).is_none_or(|g| g.kcal >= n.floor), "{aim:?} {body:?}");
                            }
                            for wanted in [0, 1, 1499, 1500, 1501, u32::MAX] {
                                assert!(own_goal(wanted, &body) >= n.floor, "{wanted} {body:?} {n:?}");
                            }
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn riesige_zahlen_brechen_nichts_ab() {
        assert_eq!(grams(Some(f32::MAX), Some(Unit::Tbsp), None), Some(f32::INFINITY));
        let endless = PotPart { grams: Some(f32::INFINITY), kcal100: Some(200.0) };
        assert_eq!(pot_kcal(&[endless]).missing, [0]);

        let huge = Some(KcalRange { min: f32::MAX, max: f32::MAX, at_least: false });
        let sum = day_sum(&[huge, huge, huge], Some(2200));
        assert_eq!((sum.min, sum.over), (u32::MAX, Some(u32::MAX - 2200)));
    }
}
