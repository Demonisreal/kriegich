use image::codecs::jpeg::JpegEncoder;
use image::imageops::{self, FilterType};
use image::{DynamicImage, RgbImage};
use vision::{SAME_MIN, load, look};

fn img(name: &str) -> RgbImage {
    let jpeg = std::fs::read(format!("{}/tests/img/{name}", env!("CARGO_MANIFEST_DIR"))).unwrap();
    image::load_from_memory(&jpeg).unwrap().to_rgb8()
}

fn setup() {
    let model = std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/../../app/assets/models/mnv2-1.onnx")).unwrap();
    load(&model).unwrap();
}

fn jpeg(pic: &RgbImage) -> Vec<u8> {
    let mut out = Vec::new();
    pic.write_with_encoder(JpegEncoder::new_with_quality(&mut out, 88)).unwrap();
    out
}

fn hoch(pic: &RgbImage) -> RgbImage {
    DynamicImage::from(pic.clone()).rotate90().to_rgb8()
}

// wie ein zweites Foto vom selben Fleck
fn verrauscht(pic: &RgbImage) -> RgbImage {
    let mut seed = 7u32;
    let mut noisy = pic.clone();
    for px in noisy.pixels_mut() {
        seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        let shift = (seed >> 24) as i16 % 7 - 3;
        px.0 = px.0.map(|c| (i16::from(c) + shift).clamp(0, 255) as u8);
    }
    noisy
}

// das Quadrat aus der Mitte sieht bei 4:3 weder links noch rechts das äußere Achtel
fn am_rand_geaendert(pic: &RgbImage, right: bool) -> RgbImage {
    let (w, h) = pic.dimensions();
    let (strip, tall) = (w / 8, h * 3 / 4);
    let patch = DynamicImage::from(img("regal.jpg")).resize_to_fill(strip, tall, FilterType::Triangle).to_rgb8();
    let mut changed = pic.clone();
    imageops::overlay(&mut changed, &patch, if right { i64::from(w - strip) } else { 0 }, i64::from(h / 8));
    changed
}

#[test]
fn fast_gleiches_foto_faellt_auf() {
    setup();
    let before = img("maschine_1.jpg");
    for (before, now) in [(before.clone(), verrauscht(&before)), (hoch(&before), hoch(&verrauscht(&before)))] {
        let last = look(&jpeg(&before), None).unwrap().emb;
        let shot = look(&jpeg(&now), Some(&last)).unwrap();
        assert!(shot.same, "{:?}", shot.score);
        assert!(!shot.dark);
    }
}

#[test]
fn anderes_foto_passt() {
    setup();
    let last = look(&jpeg(&img("maschine_1.jpg")), None).unwrap().emb;
    let shot = look(&jpeg(&img("pflanze.jpg")), Some(&last)).unwrap();
    assert!(!shot.same, "{:?}", shot.score);
}

#[test]
fn aenderung_am_rand_zaehlt() {
    setup();
    let before = img("maschine_1.jpg");
    for right in [false, true] {
        let now = am_rand_geaendert(&before, right);
        for (before, now) in [(before.clone(), now.clone()), (hoch(&before), hoch(&now))] {
            let last = look(&jpeg(&before), None).unwrap().emb;
            let shot = look(&jpeg(&now), Some(&last)).unwrap();
            assert!(!shot.same, "rechts: {right}, {}×{}: {:?}", now.width(), now.height(), shot.score);
        }
    }
}

#[test]
fn erstes_foto_passt_immer() {
    setup();
    let shot = look(&jpeg(&img("maschine_1.jpg")), None).unwrap();
    assert_eq!((shot.emb.len(), shot.same, shot.score), (2560, false, None));
}

#[test]
fn vergleichswert_eines_anderen_modells_lehnt_nichts_ab() {
    setup();
    let before = jpeg(&img("maschine_1.jpg"));
    let last = look(&before, None).unwrap().emb;
    for old in [&last[..1280], &[], &[last.clone(), vec![0.0]].concat()] {
        let shot = look(&before, Some(old)).unwrap();
        assert_eq!((shot.same, shot.score), (false, None), "{} Werte", old.len());
    }
}

#[test]
fn dunkel_und_trotzdem_verglichen() {
    setup();
    let night = jpeg(&img("dunkel.jpg"));
    let first = look(&night, None).unwrap();
    assert!(first.dark);
    let again = look(&night, Some(&first.emb)).unwrap();
    assert!(again.dark && again.same);
    assert!(again.score.unwrap() >= SAME_MIN);
}

#[test]
fn kaputtes_foto_gibt_fehler() {
    setup();
    assert!(look(b"kein Foto", None).is_err());
}
