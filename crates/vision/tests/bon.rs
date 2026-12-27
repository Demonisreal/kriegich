use image::codecs::jpeg::JpegEncoder;
use image::{Rgb, RgbImage};
use vision::{RECEIPT_MAX_BYTES, RECEIPT_MAX_SIDE, receipt};

const PAPER: Rgb<u8> = Rgb([240, 240, 240]);
const SECRET: Rgb<u8> = Rgb([200, 40, 40]);

fn jpeg(pic: &RgbImage) -> Vec<u8> {
    let mut out = Vec::new();
    pic.write_with_encoder(JpegEncoder::new_with_quality(&mut out, 92)).unwrap();
    out
}

fn open(jpeg: &[u8]) -> RgbImage {
    image::load_from_memory(jpeg).unwrap().to_rgb8()
}

/// Streifen von `from` bis `to`, der nicht auf dem Handy bleiben darf, wenn er geschwärzt ist
fn striped(w: u32, h: u32, from: u32, to: u32) -> RgbImage {
    RgbImage::from_fn(w, h, |x, y| if (from..to).contains(&y) && x % 8 < 4 { SECRET } else { PAPER })
}

fn with_exif(jpeg: &[u8], turn: u8) -> Vec<u8> {
    let mut body = b"Exif\0\0MM\0\x2A\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01\0".to_vec();
    body.extend([turn, 0, 0, 0, 0, 0, 0]);
    body.extend(b"N 48 30 E 9 10");
    let mut seg = vec![0xFF, 0xE1];
    seg.extend(((body.len() + 2) as u16).to_be_bytes());
    seg.extend(body);
    [&jpeg[..2], &seg, &jpeg[2..]].concat()
}

#[test]
fn unter_dem_balken_bleibt_nichts() {
    let sent = open(&receipt(&jpeg(&striped(400, 1000, 500, 540)), 0.0, 0.0, &[(0.5, 0.54)]).unwrap());
    assert_eq!(sent.dimensions(), (400, 1000));
    for (x, y, p) in sent.enumerate_pixels() {
        if (500..540).contains(&y) {
            assert!(p.0.iter().all(|c| *c < 30), "{x}, {y}: {p:?}");
        }
        assert!(p[0] < 60 || p[1] > 180, "{x}, {y}: {p:?} ist noch rot");
    }
}

#[test]
fn abgeschnittenes_fehlt_in_der_hoehe() {
    let pic = striped(400, 1000, 0, 100);
    let sent = open(&receipt(&jpeg(&pic), 0.1, 0.25, &[]).unwrap());
    assert_eq!(sent.dimensions(), (400, 650));
    assert!(sent.pixels().all(|p| p[1] > 180));
}

#[test]
fn erst_drehen_dann_schneiden() {
    // liegt quer in der Datei, das Geheime steht links und nach dem Drehen oben
    let lying = RgbImage::from_fn(1000, 400, |x, _| if x < 100 { SECRET } else { PAPER });
    let turned = with_exif(&jpeg(&lying), 6);
    let whole = open(&receipt(&turned, 0.0, 0.0, &[]).unwrap());
    assert_eq!(whole.dimensions(), (400, 1000));
    assert!(whole.get_pixel(200, 50)[1] < 90);
    let sent = receipt(&turned, 0.11, 0.0, &[]).unwrap();
    assert!(open(&sent).pixels().all(|p| p[1] > 180));
    assert!(!sent.windows(4).any(|w| w == b"Exif" || w == b"N 48"));
}

#[test]
fn verkleinert_wird_erst_nach_dem_schneiden() {
    let long = jpeg(&RgbImage::from_pixel(1000, 4000, PAPER));
    assert_eq!(open(&receipt(&long, 0.0, 0.0, &[]).unwrap()).dimensions(), (644, RECEIPT_MAX_SIDE));
    assert_eq!(open(&receipt(&long, 0.25, 0.25, &[]).unwrap()).dimensions(), (1000, 2000));
}

#[test]
fn passt_immer_in_die_grenze_des_servers() {
    let mut seed = 7u32;
    let noise = RgbImage::from_fn(1900, 2500, |_, _| {
        seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        Rgb([100 + (seed >> 25) as u8; 3])
    });
    let shot = jpeg(&noise);
    assert!(shot.len() > RECEIPT_MAX_BYTES, "{}", shot.len());
    assert!(receipt(&shot, 0.0, 0.0, &[]).unwrap().len() <= RECEIPT_MAX_BYTES);
}

#[test]
fn unbrauchbares_geht_nicht_raus() {
    let pic = jpeg(&RgbImage::from_pixel(40, 100, PAPER));
    assert!(receipt(&pic, 0.6, 0.4, &[]).is_err());
    assert!(receipt(&pic, f32::NAN, 0.0, &[]).is_err());
    assert!(receipt(&pic, 0.0, 0.0, &[(f32::NAN, 0.5)]).is_err());
    assert!(receipt(&pic[..pic.len() - 2], 0.0, 0.0, &[]).is_err());
}
