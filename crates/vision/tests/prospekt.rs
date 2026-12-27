use image::codecs::jpeg::JpegEncoder;
use image::{Rgb, RgbImage};
use vision::{RECEIPT_MAX_BYTES, flyer};

const PAPER: Rgb<u8> = Rgb([240, 240, 240]);
const SECRET: Rgb<u8> = Rgb([200, 40, 40]);

fn jpeg(pic: &RgbImage) -> Vec<u8> {
    let mut out = Vec::new();
    pic.write_with_encoder(JpegEncoder::new_with_quality(&mut out, 92)).unwrap();
    out
}

fn plain(w: u32, h: u32) -> Vec<u8> {
    jpeg(&RgbImage::from_pixel(w, h, PAPER))
}

fn open(jpeg: &[u8]) -> RgbImage {
    image::load_from_memory(jpeg).unwrap().to_rgb8()
}

fn parts(jpeg: &[u8], top: f32, bottom: f32, bars: &[(f32, f32)]) -> Vec<RgbImage> {
    flyer(jpeg, top, bottom, bars).unwrap().unwrap().iter().map(|part| open(part)).collect()
}

fn sizes(w: u32, h: u32) -> Vec<(u32, u32)> {
    parts(&plain(w, h), 0.0, 0.0, &[]).iter().map(RgbImage::dimensions).collect()
}

// alle 16 px ein Streifen, dessen Helligkeit seine Nummer mod 7 ist; je drei Streifen verraten die Stelle
fn ladder(w: u32, h: u32) -> RgbImage {
    RgbImage::from_fn(w, h, |_, y| Rgb([rung(y); 3]))
}

fn rung(y: u32) -> u8 {
    let n = y / 16;
    40 + 30 * ((n * n + n / 7) % 7) as u8
}

fn starts_at(part: &RgbImage, y: u32) -> bool {
    (0..part.height()).step_by(5).all(|down| part.get_pixel(4, down)[0].abs_diff(rung(y + down)) < 12)
}

#[test]
fn hoehen_und_teile() {
    assert_eq!(sizes(1080, 2340), [(1080, 2340)]);
    assert_eq!(sizes(1080, 2576), [(1080, 2576)]);
    assert_eq!(sizes(1080, 2577), [(1080, 2576); 2]);
    assert_eq!(sizes(1080, 4752), [(1080, 2576); 2]);
    assert_eq!(sizes(1080, 4753), [(1080, 2576); 3]);
    assert_eq!(sizes(1080, 6480), [(1080, 2576); 3]);
    assert_eq!(sizes(1080, 300), [(1080, 300)]);
}

#[test]
fn breite_bilder_werden_schmaler_statt_unlesbar() {
    assert_eq!(sizes(2880, 4000), [(1440, 2000)]);
    assert_eq!(sizes(2340, 1080), [(2340, 1080)]);
    assert_eq!(sizes(5152, 2000), [(2576, 1000)]);
    // mehr als drei Teile nimmt der Server nicht
    let long = sizes(1440, 9200);
    assert_eq!(long.len(), 3);
    assert!(long.iter().all(|(w, h)| (1080..1440).contains(w) && *h == 2576), "{long:?}");
}

#[test]
fn zu_lang_ist_kein_fehler_sondern_nichts() {
    assert_eq!(sizes(500, 3200).len(), 2);
    assert_eq!(flyer(&plain(500, 3201), 0.0, 0.0, &[]), Ok(None));
    assert!(flyer(&plain(500, 3300), 0.02, 0.02, &[]).unwrap().is_some());
}

#[test]
fn kein_streifen_fehlt() {
    for (h, starts) in [(6480, vec![0, 1952, 3904]), (4000, vec![0, 1424]), (2000, vec![0])] {
        let cut = parts(&jpeg(&ladder(64 * h / 400, h)), 0.0, 0.0, &[]);
        assert_eq!(cut.len(), starts.len());
        for (part, start) in cut.iter().zip(&starts) {
            assert!(starts_at(part, *start), "{h}: {start}");
        }
        assert_eq!(starts.last().unwrap() + cut.last().unwrap().height(), h);
        assert!(starts.windows(2).all(|two| two[0] + 2576 - two[1] >= 400));
    }
}

#[test]
fn unter_dem_balken_bleibt_in_keinem_teil_etwas() {
    // der Balken liegt in der Überlappung, von 2000 bis 2500
    let pic = RgbImage::from_fn(1080, 6480, |x, y| if (2000..2500).contains(&y) && x % 8 < 4 { SECRET } else { PAPER });
    let bar = [(2000.0 / 6480.0, 2500.0 / 6480.0)];
    let covered = parts(&jpeg(&pic), 0.0, 0.0, &bar);
    for (part, start) in covered.iter().zip([0, 1952, 3904]) {
        for (x, y, p) in part.enumerate_pixels() {
            if (2000..2500).contains(&(start + y)) {
                assert!(p.0.iter().all(|c| *c < 30), "{x}, {}: {p:?}", start + y);
            }
            assert!(p[0] < 60 || p[1] > 180, "{x}, {}: {p:?} ist noch rot", start + y);
        }
    }
}

#[test]
fn statusleiste_faellt_vor_dem_teilen_weg() {
    let pic = RgbImage::from_fn(1080, 3000, |_, y| if (100..2900).contains(&y) { PAPER } else { SECRET });
    let cut = parts(&jpeg(&pic), 0.04, 0.04, &[]);
    assert_eq!(cut.iter().map(RgbImage::dimensions).collect::<Vec<_>>(), [(1080, 2576); 2]);
    assert!(cut.iter().flat_map(RgbImage::pixels).all(|p| p[1] > 180));
    assert_eq!(parts(&jpeg(&pic), 0.1, 0.1, &[]).len(), 1);
}

#[test]
fn ohne_metadaten_und_in_der_grenze_des_servers() {
    let mut body = b"Exif\0\0MM\0\x2A\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01\0\x01\0\0\0\0\0\0N 48 30 E 9 10".to_vec();
    let mut seg = vec![0xFF, 0xE1];
    seg.extend(((body.len() + 2) as u16).to_be_bytes());
    seg.append(&mut body);
    let mut dice = 7u32;
    let noise = jpeg(&RgbImage::from_fn(1080, 4000, |_, _| {
        dice = dice.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        Rgb([100 + (dice >> 25) as u8, (dice >> 17) as u8, (dice >> 9) as u8])
    }));
    let sent = flyer(&[&noise[..2], &seg, &noise[2..]].concat(), 0.0, 0.0, &[]).unwrap().unwrap();
    assert_eq!(sent.len(), 2);
    for part in &sent {
        assert!(part.len() <= RECEIPT_MAX_BYTES, "{}", part.len());
        assert!(!part.windows(4).any(|w| w == b"Exif" || w == b"N 48"));
    }
}

#[test]
fn unbrauchbares_geht_nicht_raus() {
    let pic = plain(40, 100);
    assert!(flyer(&pic, 0.6, 0.4, &[]).is_err());
    assert!(flyer(&pic, 0.0, 0.0, &[(f32::NAN, 0.5)]).is_err());
    assert!(flyer(b"kein Bild", 0.0, 0.0, &[]).is_err());
}
