use vision::{MATCH_HIGH, MATCH_LOW, calibrate, check, embed, load, thumb};

fn img(name: &str) -> Vec<u8> {
    std::fs::read(format!("{}/tests/img/{name}", env!("CARGO_MANIFEST_DIR"))).unwrap()
}

fn setup() {
    let model = std::fs::read(concat!(env!("CARGO_MANIFEST_DIR"), "/../../app/assets/models/mnv2-1.onnx")).unwrap();
    load(&model).unwrap();
}

fn refs(names: &[&str]) -> Vec<Vec<f32>> {
    names.iter().map(|n| embed(&thumb(&img(n), None).unwrap()).unwrap()).collect()
}

fn maschine() -> Vec<Vec<f32>> {
    refs(&["maschine_1.jpg", "maschine_2.jpg", "maschine_3.jpg", "maschine_4.jpg"])
}

#[test]
fn gleicher_gegenstand_passt() {
    setup();
    let refs = maschine();
    let calib = calibrate(&refs);
    assert!(calib.outliers.is_empty());
    assert!((MATCH_LOW..=MATCH_HIGH).contains(&calib.threshold));
    let c = check(&img("maschine_test.jpg"), &refs, calib.threshold).unwrap();
    assert!(c.pass, "{c:?}");
    assert!(!c.dark);
}

// so eng wie ein Foto in 16:9 statt 4:3, hochkant drei Viertel der Breite
fn eng(name: &str) -> Vec<u8> {
    let pic = image::load_from_memory(&img(name)).unwrap();
    let side = pic.height() * 3 / 4;
    let mut out = std::io::Cursor::new(Vec::new());
    pic.crop_imm((pic.width() - side) / 2, (pic.height() - side) / 2, side, side)
        .write_to(&mut out, image::ImageFormat::Jpeg)
        .unwrap();
    out.into_inner()
}

#[test]
fn enge_alte_fotos_passen_zum_weiten_bild() {
    setup();
    let names = ["maschine_1.jpg", "maschine_2.jpg", "maschine_3.jpg", "maschine_4.jpg"];
    let refs: Vec<_> = names.iter().map(|n| embed(&thumb(&eng(n), None).unwrap()).unwrap()).collect();
    let threshold = calibrate(&refs).threshold;

    let c = check(&img("maschine_1.jpg"), &refs, threshold).unwrap();
    assert!(c.score > 0.97, "{c:?}");
    assert!(check(&img("maschine_test.jpg"), &refs, threshold).unwrap().pass);
    for other in ["pflanze.jpg", "regal.jpg", "fremd.jpg"] {
        let c = check(&img(other), &refs, threshold).unwrap();
        assert!(!c.pass, "{other}: {c:?}");
    }
}

#[test]
fn anderer_gegenstand_passt_nicht() {
    setup();
    let refs = maschine();
    let threshold = calibrate(&refs).threshold;
    for other in ["pflanze.jpg", "regal.jpg"] {
        let c = check(&img(other), &refs, threshold).unwrap();
        assert!(!c.pass, "{other}: {c:?}");
    }
}

#[test]
fn dunkles_bild() {
    setup();
    let c = check(&img("dunkel.jpg"), &maschine(), MATCH_HIGH).unwrap();
    assert!(c.dark);
}

#[test]
fn fremdes_foto_unter_den_referenzen_ist_ausreisser() {
    setup();
    let refs = refs(&["maschine_1.jpg", "fremd.jpg", "maschine_2.jpg", "maschine_3.jpg"]);
    let calib = calibrate(&refs);
    assert_eq!(calib.outliers, vec![1]);
    assert_eq!(calib.threshold, MATCH_LOW);
}

#[test]
fn referenz_mit_anderer_laenge() {
    setup();
    let refs = vec![maschine().remove(0), vec![0.0; 1000]];
    assert_eq!(check(&img("maschine_test.jpg"), &refs, MATCH_LOW), Err("Referenz passt nicht zum Modell".into()));
}

#[test]
fn zweites_laden_tut_nichts() {
    setup();
    assert_eq!(load(b"kein Modell"), Ok(()));
}

#[test]
fn vorschaubild_kurze_seite_320() {
    let small = image::load_from_memory(&thumb(&img("maschine_1.jpg"), None).unwrap()).unwrap();
    assert_eq!((small.width(), small.height()), (426, 320));
}

#[test]
fn vorschaubild_dreht_nach_exif() {
    let small = image::load_from_memory(&thumb(&img("exif_6.jpg"), None).unwrap()).unwrap().to_rgb8();
    assert_eq!(small.dimensions(), (320, 426));
    // roter Balken oben, nach der Drehung nicht mehr links
    let top = small.get_pixel(160, 10);
    let left = small.get_pixel(10, 213);
    assert!(top[0] > 180 && top[1] < 80, "{top:?}");
    assert!(left[1] > 180, "{left:?}");
}

#[test]
fn riesige_masse_im_header_geben_fehler() {
    let mut jpeg = img("exif_6.jpg");
    let sof = jpeg.windows(2).position(|w| w == [0xFF, 0xC0]).unwrap();
    jpeg[sof + 5..sof + 9].copy_from_slice(&[0xFF, 0xF0, 0xFF, 0xF0]);
    assert!(thumb(&jpeg, None).is_err());
}

// hochkant wie vom Handy
fn hoch(name: &str, w: u32, h: u32) -> Vec<u8> {
    let pic = image::load_from_memory(&img(name)).unwrap().rotate90();
    let mut out = std::io::Cursor::new(Vec::new());
    pic.resize_to_fill(w, h, image::imageops::FilterType::Triangle).write_to(&mut out, image::ImageFormat::Jpeg).unwrap();
    out.into_inner()
}

#[test]
fn neues_foto_zu_alten_bekommt_deren_ausschnitt() {
    let size = |jpeg: &[u8]| {
        let pic = image::load_from_memory(jpeg).unwrap();
        (pic.width(), pic.height())
    };
    let wide = hoch("maschine_1.jpg", 900, 1200);
    let old = thumb(&hoch("maschine_2.jpg", 720, 1280), None).unwrap();
    assert_eq!(size(&old), (320, 568));

    assert_eq!(size(&thumb(&wide, Some(&old)).unwrap()), (320, 568));
    assert_eq!(size(&thumb(&wide, Some(&thumb(&wide, None).unwrap())).unwrap()), (320, 426));
    assert_eq!(size(&thumb(&hoch("maschine_3.jpg", 720, 1280), Some(&old)).unwrap()), (320, 568));
    assert_eq!(size(&thumb(&wide, Some(b"kaputt")).unwrap()), (320, 426));
}
