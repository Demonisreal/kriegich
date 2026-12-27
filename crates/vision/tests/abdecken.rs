use image::codecs::jpeg::JpegEncoder;
use image::{Rgb, RgbImage};
use vision::{boxes, cover};

fn jpeg(pic: &RgbImage) -> Vec<u8> {
    let mut out = Vec::new();
    pic.write_with_encoder(JpegEncoder::new_with_quality(&mut out, 92)).unwrap();
    out
}

fn open(jpeg: &[u8]) -> RgbImage {
    image::load_from_memory(jpeg).unwrap().to_rgb8()
}

fn turned(jpeg: &[u8]) -> Vec<u8> {
    let mut body = b"Exif\0\0MM\0\x2A\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01\0\x06\0\0\0\0\0\0".to_vec();
    body.extend(b"N 48 30 E 9 10");
    let mut seg = vec![0xFF, 0xE1];
    seg.extend(((body.len() + 2) as u16).to_be_bytes());
    seg.extend(body);
    [&jpeg[..2], &seg, &jpeg[2..]].concat()
}

/// Bereich, in dem alles dunkel ist, ohne den Rand, den JPEG verwischt
fn black(pic: &RgbImage, xs: (u32, u32), ys: (u32, u32)) -> bool {
    (xs.0 + 4..xs.1 - 4).all(|x| (ys.0 + 4..ys.1 - 4).all(|y| pic.get_pixel(x, y).0.iter().all(|c| *c < 30)))
}

#[test]
fn die_kurze_seite_hat_zwoelf() {
    assert_eq!(boxes(1200, 1600), (12, 16));
    assert_eq!(boxes(1600, 1200), (16, 12));
    assert_eq!(boxes(1080, 1920), (12, 21));
    assert_eq!(boxes(500, 500), (12, 12));
    assert_eq!(boxes(100, 1000), (12, 27));
}

#[test]
fn genau_das_kaestchen_wird_schwarz() {
    let light = jpeg(&RgbImage::from_pixel(1200, 1600, Rgb([220, 200, 180])));
    let pic = open(&cover(&light, &[(5, 7)], 1600).unwrap());
    assert!(black(&pic, (500, 600), (700, 800)));
    for (x, y) in [(490, 750), (610, 750), (550, 690), (550, 810)] {
        assert!(pic.get_pixel(x, y)[0] > 180, "{x}, {y}");
    }
}

#[test]
fn krumme_teilung_rundet_nach_aussen() {
    let light = jpeg(&RgbImage::from_pixel(1080, 1920, Rgb([220, 200, 180])));
    let pic = open(&cover(&light, &[(0, 3)], 1920).unwrap());
    let rows: Vec<u32> = (0..1920).filter(|y| pic.get_pixel(40, *y)[0] < 110).collect();
    assert!(rows[0] <= 275 && *rows.last().unwrap() >= 364, "{} bis {}", rows[0], rows.last().unwrap());
}

#[test]
fn erst_drehen_dann_abdecken_und_kein_ort() {
    let lying = turned(&jpeg(&RgbImage::from_pixel(1600, 1200, Rgb([220, 200, 180]))));
    let sent = cover(&lying, &[(5, 7)], 1600).unwrap();
    let pic = open(&sent);
    assert_eq!(pic.dimensions(), (1200, 1600));
    assert!(black(&pic, (500, 600), (700, 800)));
    assert!(!sent.windows(4).any(|w| w == b"Exif" || w == b"N 48"));
}

#[test]
fn verkleinert_und_lehnt_fremde_kaestchen_ab() {
    let light = jpeg(&RgbImage::from_pixel(1200, 1600, Rgb([220, 200, 180])));
    assert_eq!(open(&cover(&light, &[], 1568).unwrap()).dimensions(), (1176, 1568));
    assert!(cover(&light, &[(12, 0)], 1568).is_err());
    assert!(cover(b"kein Bild", &[], 1568).is_err());
}
