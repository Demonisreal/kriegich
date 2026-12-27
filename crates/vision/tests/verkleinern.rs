use image::codecs::jpeg::JpegEncoder;
use image::{DynamicImage, Rgb, RgbImage};
use vision::{PHOTO_MAX_SIDE, shrink};

const PLACE: &[u8] = b"N 48 30 E 9 10";
const TIME: &[u8] = b"2026:12:22 08:15:00";
const NOTE: &[u8] = b"Kommentar aus der Kamera";
const PREVIEW: &[u8] = b"\xFF\xD8\xFF\xDBVorschaubild\xFF\xD9";

const RED: Rgb<u8> = Rgb([220, 30, 30]);
const GREEN: Rgb<u8> = Rgb([30, 200, 30]);
const BLUE: Rgb<u8> = Rgb([30, 30, 220]);
const WHITE: Rgb<u8> = Rgb([240, 240, 240]);

fn jpeg(pic: &RgbImage) -> Vec<u8> {
    let mut out = Vec::new();
    pic.write_with_encoder(JpegEncoder::new_with_quality(&mut out, 92)).unwrap();
    out
}

fn open(jpeg: &[u8]) -> DynamicImage {
    image::load_from_memory(jpeg).unwrap()
}

fn size(jpeg: &[u8]) -> (u32, u32) {
    let pic = open(jpeg);
    (pic.width(), pic.height())
}

/// links oben rot, rechts oben grün, links unten blau, rechts unten weiß
fn corners(w: u32, h: u32) -> RgbImage {
    RgbImage::from_fn(w, h, |x, y| match (x < w / 2, y < h / 2) {
        (true, true) => RED,
        (false, true) => GREEN,
        (true, false) => BLUE,
        (false, false) => WHITE,
    })
}

fn segment(marker: u8, body: &[u8]) -> Vec<u8> {
    let mut seg = vec![0xFF, marker];
    seg.extend(((body.len() + 2) as u16).to_be_bytes());
    seg.extend(body);
    seg
}

fn exif(turn: u8) -> Vec<u8> {
    let mut body = b"Exif\0\0MM\0\x2A\0\0\0\x08\0\x01\x01\x12\0\x03\0\0\0\x01\0".to_vec();
    body.extend([turn, 0, 0, 0, 0, 0, 0]);
    body.extend([PLACE, TIME, PREVIEW].concat());
    segment(0xE1, &body)
}

fn with_segments(jpeg: &[u8], segments: &[Vec<u8>]) -> Vec<u8> {
    [&jpeg[..2], &segments.concat(), &jpeg[2..]].concat()
}

fn contains(jpeg: &[u8], needle: &[u8]) -> bool {
    jpeg.windows(needle.len()).any(|w| w == needle)
}

fn with_size(mut jpeg: Vec<u8>, w: u16, h: u16) -> Vec<u8> {
    let sof = jpeg.windows(2).position(|b| b == [0xFF, 0xC0]).unwrap();
    jpeg[sof + 5..sof + 7].copy_from_slice(&h.to_be_bytes());
    jpeg[sof + 7..sof + 9].copy_from_slice(&w.to_be_bytes());
    jpeg
}

#[test]
fn lange_kante_wird_begrenzt() {
    let small = shrink(&jpeg(&corners(4000, 3000)), PHOTO_MAX_SIDE).unwrap();
    assert_eq!(size(&small), (1600, 1200));
    assert_eq!(size(&shrink(&jpeg(&corners(300, 400)), 100).unwrap()), (75, 100));
}

#[test]
fn kleinere_bilder_wachsen_nicht() {
    for (w, h) in [(1280, 720), (1600, 1200), (1, 1)] {
        assert_eq!(size(&shrink(&with_segments(&jpeg(&corners(w, h)), &[exif(1)]), 1600).unwrap()), (w, h));
    }
    assert_eq!(size(&shrink(&jpeg(&corners(1601, 1200)), 1600).unwrap()), (1600, 1199));
}

#[test]
fn alle_acht_drehungen() {
    let stored = jpeg(&corners(160, 96));
    for (turn, want) in [
        (1, [RED, GREEN, BLUE, WHITE]),
        (2, [GREEN, RED, WHITE, BLUE]),
        (3, [WHITE, BLUE, GREEN, RED]),
        (4, [BLUE, WHITE, RED, GREEN]),
        (5, [RED, BLUE, GREEN, WHITE]),
        (6, [BLUE, RED, WHITE, GREEN]),
        (7, [WHITE, GREEN, BLUE, RED]),
        (8, [GREEN, WHITE, RED, BLUE]),
    ] {
        for max_side in [80, 160] {
            let pic = open(&shrink(&with_segments(&stored, &[exif(turn)]), max_side).unwrap()).to_rgb8();
            let (w, h) = pic.dimensions();
            let short = max_side * 96 / 160;
            assert_eq!((w, h), if turn < 5 { (max_side, short) } else { (short, max_side) }, "Drehung {turn}");
            for ((x, y), want) in [(w / 4, h / 4), (w * 3 / 4, h / 4), (w / 4, h * 3 / 4), (w * 3 / 4, h * 3 / 4)]
                .into_iter()
                .zip(want)
            {
                let got = pic.get_pixel(x, y);
                let near = got.0.iter().zip(want.0).all(|(a, b)| a.abs_diff(b) < 25);
                assert!(near, "Drehung {turn} bei {x},{y}: {got:?}, erwartet {want:?}");
            }
        }
    }
}

#[test]
fn unbekannte_drehung_bleibt_liegen() {
    for turn in [0, 9, 255] {
        assert_eq!(size(&shrink(&with_segments(&jpeg(&corners(160, 96)), &[exif(turn)]), 160).unwrap()), (160, 96));
    }
}

#[test]
fn nichts_aus_der_kamera_bleibt_drin() {
    let extras = [
        exif(6),
        segment(0xE1, &[b"http://ns.adobe.com/xap/1.0/\0".as_slice(), PLACE].concat()),
        segment(0xE2, &[b"MPF\0".as_slice(), PREVIEW].concat()),
        segment(0xED, &[b"Photoshop 3.0\0".as_slice(), TIME].concat()),
        segment(0xFE, NOTE),
    ];
    let mut shot = with_segments(&jpeg(&corners(400, 300)), &extras);
    shot.extend([PREVIEW, PLACE].concat());
    for needle in [PLACE, TIME, NOTE, PREVIEW] {
        assert!(contains(&shot, needle));
    }
    for max_side in [100, 400] {
        let small = shrink(&shot, max_side).unwrap();
        for needle in [PLACE, TIME, NOTE, b"Exif", b"http", b"MPF", b"Photoshop", b"Vorschaubild"] {
            assert!(!contains(&small, needle), "{} bei {max_side}", String::from_utf8_lossy(needle));
        }
        for marker in (0xE1..=0xEF).chain([0xFE]) {
            assert!(!contains(&small, &[0xFF, marker]), "Segment {marker:X} bei {max_side}");
        }
        assert_eq!(small.windows(3).filter(|w| w == b"\xFF\xD8\xFF").count(), 1);
        assert!(small.ends_with(&[0xFF, 0xD9]));
    }
}

#[test]
fn schmale_bilder_behalten_beide_seiten() {
    for (w, h, want) in [(3000, 1, (100, 1)), (1, 3000, (1, 100)), (2000, 7, (100, 1)), (3000, 40, (100, 1))] {
        assert_eq!(size(&shrink(&jpeg(&corners(w, h)), 100).unwrap()), want, "{w}×{h}");
    }
    assert_eq!(size(&shrink(&jpeg(&corners(40, 30)), 1).unwrap()), (1, 1));
}

#[test]
fn graues_bild() {
    let mut grey = Vec::new();
    let pic = DynamicImage::ImageRgb8(corners(200, 100)).to_luma8();
    pic.write_with_encoder(JpegEncoder::new_with_quality(&mut grey, 90)).unwrap();
    assert_eq!(size(&shrink(&grey, 50).unwrap()), (50, 25));
}

#[test]
fn seite_null_ist_ein_fehler() {
    assert!(shrink(&jpeg(&corners(40, 30)), 0).is_err());
}

#[test]
fn falsche_dateien_sind_fehler() {
    let png = b"\x89PNG\r\n\x1A\n\0\0\0\rIHDR\0\0\0\x01\0\0\0\x01\x08\x02\0\0\0";
    for wrong in [&b""[..], b"\xFF", b"\xFF\xD8", b"\xFF\xD8\xFF\xD9", b"kein Bild", png, &[0xFF; 64], &[0; 64]] {
        assert!(shrink(wrong, 100).is_err(), "{wrong:?}");
    }
}

#[test]
fn abgeschnittene_dateien_sind_fehler() {
    let whole = with_segments(&jpeg(&corners(64, 48)), &[exif(6)]);
    assert!(shrink(&whole, 32).is_ok());
    for end in 0..whole.len() {
        assert!(shrink(&whole[..end], 32).is_err(), "nach {end} von {} Bytes", whole.len());
    }
}

#[test]
fn kaputte_bytes_ohne_absturz() {
    let whole = with_segments(&jpeg(&corners(64, 48)), &[exif(6)]);
    for at in 0..whole.len() {
        for wrong in [0x00, 0xFF, whole[at] ^ 0x10] {
            let mut bent = whole.clone();
            bent[at] = wrong;
            let _ = shrink(&bent, 32);
        }
    }
}

#[test]
fn riesige_masse_im_kopf_sind_fehler() {
    let small = jpeg(&corners(64, 48));
    for (w, h) in [(65535, 65535), (65535, 8000), (8000, 65535), (8200, 8200)] {
        assert!(shrink(&with_size(small.clone(), w, h), 1600).is_err(), "{w}×{h}");
    }
}
