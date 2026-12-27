use domain::proof;

pub enum Verdict {
    Inside,
    Outside,
    Unsure,
}

/// `meters` nur bei `Outside`, sonst 0.
pub struct PlaceCheck {
    pub verdict: Verdict,
    pub meters: u32,
}

#[flutter_rust_bridge::frb(sync)]
pub fn proof_near(spot_lat: f64, spot_lon: f64, lat: f64, lon: f64, accuracy_m: f64) -> PlaceCheck {
    let (verdict, meters) = match proof::near((spot_lat, spot_lon), (lat, lon), accuracy_m) {
        proof::Near::Inside => (Verdict::Inside, 0),
        proof::Near::Outside { meters } => (Verdict::Outside, meters),
        proof::Near::Unsure => (Verdict::Unsure, 0),
    };
    PlaceCheck { verdict, meters }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn da_und_weg() {
        let here = proof_near(50.0, 8.0, 50.001, 8.0, 20.0);
        assert!(matches!(here.verdict, Verdict::Inside));
        assert_eq!(here.meters, 0);
        let away = proof_near(50.0, 8.0, 50.01, 8.0, 20.0);
        assert!(matches!(away.verdict, Verdict::Outside));
        assert_eq!(away.meters, 1112);
    }
}
