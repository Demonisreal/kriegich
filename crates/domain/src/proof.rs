use crate::walks::{flat, length};

pub const PLACE_RADIUS_M: f64 = 150.0;
/// So viel Ungenauigkeit zählt höchstens zugunsten von „da“.
pub const ACCURACY_CAP_M: f64 = 100.0;
pub const UNSURE_ACCURACY_M: f64 = 500.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Near {
    Inside,
    Outside { meters: u32 },
    Unsure,
}

/// Orte als (Breite, Länge).
pub fn near(spot: (f64, f64), here: (f64, f64), accuracy_m: f64) -> Near {
    let away = length(&flat(&[spot, here], (spot.0 + here.0) / 2.0));
    if !away.is_finite() {
        return Near::Unsure;
    }
    // macht auch aus NaN eine 0
    let blur = accuracy_m.max(0.0);
    if away <= PLACE_RADIUS_M + blur.min(ACCURACY_CAP_M) {
        Near::Inside
    } else if blur > UNSURE_ACCURACY_M {
        Near::Unsure
    } else {
        Near::Outside { meters: away.round() as u32 }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SPOT: (f64, f64) = (50.0, 8.0);

    fn north(meters: f64) -> (f64, f64) {
        (SPOT.0 + meters / 111_195.0, SPOT.1)
    }

    fn east(meters: f64) -> (f64, f64) {
        (SPOT.0, SPOT.1 + meters / (111_195.0 * SPOT.0.to_radians().cos()))
    }

    #[test]
    fn am_gemerkten_ort() {
        assert_eq!(near(SPOT, SPOT, 0.0), Near::Inside);
        for at in [north, east] {
            assert_eq!(near(SPOT, at(149.0), 0.0), Near::Inside);
            assert_eq!(near(SPOT, at(151.0), 0.0), Near::Outside { meters: 151 });
        }
    }

    #[test]
    fn ungenauigkeit_hilft_bis_hundert_meter() {
        assert_eq!(near(SPOT, north(240.0), 100.0), Near::Inside);
        assert_eq!(near(SPOT, north(240.0), 300.0), Near::Inside);
        assert_eq!(near(SPOT, north(260.0), 300.0), Near::Outside { meters: 260 });
    }

    #[test]
    fn weit_weg_oder_zu_ungenau() {
        assert_eq!(near(SPOT, north(3000.0), 2000.0), Near::Unsure);
        assert_eq!(near(SPOT, north(3000.0), 500.0), Near::Outside { meters: 3000 });
        assert_eq!(near(SPOT, east(3000.0), 20.0), Near::Outside { meters: 3000 });
        // Hamburg bis Berlin, auf der Kugel 255 km
        let Near::Outside { meters } = near((53.5511, 9.9937), (52.5200, 13.4050), 20.0) else { panic!() };
        assert!((250_000..260_000).contains(&meters), "{meters}");
    }

    #[test]
    fn ohne_brauchbaren_standort_kein_urteil() {
        for bad in [f64::NAN, f64::INFINITY] {
            for at in [(bad, SPOT.1), (SPOT.0, bad)] {
                assert_eq!(near(SPOT, at, 20.0), Near::Unsure);
                assert_eq!(near(at, SPOT, 20.0), Near::Unsure);
            }
        }
    }

    #[test]
    fn ohne_brauchbare_genauigkeit_zaehlt_nur_der_abstand() {
        for accuracy in [f64::NAN, -1.0] {
            assert_eq!(near(SPOT, north(149.0), accuracy), Near::Inside);
            assert_eq!(near(SPOT, north(200.0), accuracy), Near::Outside { meters: 200 });
        }
    }
}
