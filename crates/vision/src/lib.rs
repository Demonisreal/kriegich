use std::io::Cursor;
use std::sync::{Arc, OnceLock};

use image::codecs::jpeg::{JpegDecoder, JpegEncoder};
use image::imageops::{self, FilterType};
use image::{DynamicImage, ImageDecoder, ImageFormat, Rgb, RgbImage};
use tract_onnx::prelude::*;

pub const MODEL: &str = "mnv2-1";

pub const MATCH_LOW: f32 = 0.6;
pub const MATCH_HIGH: f32 = 0.85;
pub const MATCH_MARGIN: f32 = 0.05;
/// Mittlere Luma 0–255
pub const DARK_MAX: u8 = 40;
pub const SAME_MIN: f32 = 0.97;
pub const PHOTO_MAX_SIDE: u32 = 1600;
/// Mehr lesen die Claude-Modelle nicht, ohne selbst zu verkleinern.
pub const RECEIPT_MAX_SIDE: u32 = 2576;
/// Mehr nimmt der Server je Bild nicht an.
pub const RECEIPT_MAX_BYTES: usize = 3 << 20;

const FLYER_OVERLAP: u32 = 400;
const FLYER_STEP: u32 = RECEIPT_MAX_SIDE - FLYER_OVERLAP;
const FLYER_MOST_PARTS: u32 = 3;
const FLYER_MAX_WIDTH: u32 = 1440;
const FLYER_MAX_RATIO: f64 = 6.4;
const SHORT_BOXES: u32 = 12;
const MOST_BOXES: u32 = 27;
const PHOTO_MAX_BYTES: u64 = 192 << 20;
const THUMB_MIN: u32 = 320;
const SIDE: u32 = 224;
/// Ältere Referenzfotos sind in 16:9 und zeigen nur drei Viertel der Breite.
const OLD_ZOOM: f32 = 0.75;
const MEAN: [f32; 3] = [0.485, 0.456, 0.406];
const STD: [f32; 3] = [0.229, 0.224, 0.225];

static PLAN: OnceLock<Arc<TypedRunnableModel>> = OnceLock::new();

#[derive(Debug, Clone, PartialEq)]
pub struct Calib {
    pub threshold: f32,
    pub outliers: Vec<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Check {
    pub pass: bool,
    pub score: f32,
    pub dark: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Look {
    pub emb: Vec<f32>,
    pub dark: bool,
    pub same: bool,
    pub score: Option<f32>,
}

/// Der Graph endet hinter dem Global-Average-Pooling, das Embedding hat 1280 Werte.
pub fn load(model: &[u8]) -> Result<(), String> {
    if PLAN.get().is_some() {
        return Ok(());
    }
    let plan = tract_onnx::onnx()
        .model_for_read(&mut Cursor::new(model))
        .and_then(|m| m.with_input_fact(0, f32::fact([1, 3, SIDE as usize, SIDE as usize]).into()))
        .and_then(|m| m.with_outputs_by_name(["GlobalAveragePool_97"]))
        .and_then(|m| m.into_optimized())
        .and_then(|m| m.into_runnable())
        .map_err(|e| format!("Modell lädt nicht: {e}"))?;
    let _ = PLAN.set(plan);
    Ok(())
}

/// `like` ist das Vorschaubild einer anderen Referenz, alt und neu gemischt verdirbt die Schwelle.
pub fn thumb(jpeg: &[u8], like: Option<&[u8]>) -> Result<Vec<u8>, String> {
    let mut pic = decode_upright(jpeg, 512 << 20)?;
    let (w, h) = (pic.width(), pic.height());
    if w.max(h) > 4 * w.min(h) {
        return Err(format!("Bild zu schmal: {w}×{h}"));
    }
    if like.is_some_and(|old| decode(old).is_ok_and(|p| is_old(p.width(), p.height()))) && !is_old(w, h) {
        let side = (w.min(h) as f32 * OLD_ZOOM) as u32;
        pic = if w < h { pic.crop_imm((w - side) / 2, 0, side, h) } else { pic.crop_imm(0, (h - side) / 2, w, side) };
    }
    let (w, h) = (pic.width(), pic.height());
    let (w, h) = if w < h {
        (THUMB_MIN, (u64::from(h) * u64::from(THUMB_MIN) / u64::from(w)) as u32)
    } else {
        ((u64::from(w) * u64::from(THUMB_MIN) / u64::from(h)) as u32, THUMB_MIN)
    };
    let small = pic.resize_exact(w, h, FilterType::Triangle).to_rgb8();

    let mut out = Vec::new();
    small.write_with_encoder(JpegEncoder::new_with_quality(&mut out, 90)).map_err(|e| format!("Vorschaubild: {e}"))?;
    Ok(out)
}

pub fn shrink(jpeg: &[u8], max_side: u32) -> Result<Vec<u8>, String> {
    if max_side == 0 {
        return Err("Foto braucht mindestens 1 Pixel".into());
    }
    rewrite(&fitted(whole_photo(jpeg)?, max_side), 85)
}

/// `top` und `bottom` fallen weg, `bars` werden schwarz; alles in Anteilen der Höhe des aufrechten Bilds.
pub fn receipt(jpeg: &[u8], top: f32, bottom: f32, bars: &[(f32, f32)]) -> Result<Vec<u8>, String> {
    let cut = covered(jpeg, top, bottom, bars)?;
    small_enough(&fitted(cut.into(), RECEIPT_MAX_SIDE), [92, 80, 60])
}

fn covered(jpeg: &[u8], top: f32, bottom: f32, bars: &[(f32, f32)]) -> Result<RgbImage, String> {
    if ![top, bottom].iter().chain(bars.iter().flat_map(|(from, to)| [from, to])).all(|n| (0.0..=1.0).contains(n)) {
        return Err("Schnitt liegt außerhalb".into());
    }
    let mut pic = whole_photo(jpeg)?.into_rgb8();
    let (w, h) = pic.dimensions();
    let row = |part: f32| part * h as f32;
    for (from, to) in bars {
        for y in row(*from).floor() as u32..(row(*to).ceil() as u32).min(h) {
            (0..w).for_each(|x| pic.put_pixel(x, y, Rgb([0; 3])));
        }
    }
    let first = row(top).ceil() as u32;
    let last = row(1.0 - bottom).floor() as u32;
    if first >= last {
        return Err("vom Foto bleibt nichts übrig".into());
    }
    Ok(imageops::crop_imm(&pic, 0, first, w, last - first).to_image())
}

pub fn flyer(jpeg: &[u8], top: f32, bottom: f32, bars: &[(f32, f32)]) -> Result<Option<Vec<Vec<u8>>>, String> {
    let cut = covered(jpeg, top, bottom, bars)?;
    let (w, h) = cut.dimensions();
    if f64::from(h) > FLYER_MAX_RATIO * f64::from(w) {
        return Ok(None);
    }
    let (widest, highest) = if w > h {
        (RECEIPT_MAX_SIDE, RECEIPT_MAX_SIDE)
    } else {
        (FLYER_MAX_WIDTH, FLYER_OVERLAP + FLYER_MOST_PARTS * FLYER_STEP)
    };
    let cut = if w > widest || h > highest {
        DynamicImage::from(cut).resize(widest, highest, FilterType::Triangle).into_rgb8()
    } else {
        cut
    };
    let (w, h) = cut.dimensions();
    let many = h.saturating_sub(FLYER_OVERLAP).div_ceil(FLYER_STEP).max(1);
    let high = h.min(RECEIPT_MAX_SIDE);
    let part = |at: u32| {
        let from = at * (h - high) / (many - 1).max(1);
        small_enough(&imageops::crop_imm(&cut, 0, from, w, high).to_image(), [92, 80, 60])
    };
    (0..many).map(part).collect::<Result<_, _>>().map(Some)
}

/// Kästchen je Spalte und Zeile des aufrechten Bilds, die kurze Seite hat immer `SHORT_BOXES`.
pub fn boxes(w: u32, h: u32) -> (u32, u32) {
    let (short, long) = (w.min(h).max(1), w.max(h));
    let many = ((f64::from(SHORT_BOXES * long) / f64::from(short)).round() as u32).min(MOST_BOXES);
    if w < h { (SHORT_BOXES, many) } else { (many, SHORT_BOXES) }
}

/// Macht Kästchen (Spalte, Zeile) schwarz und schreibt das Bild ohne Metadaten neu.
pub fn cover(jpeg: &[u8], black: &[(u32, u32)], max_side: u32) -> Result<Vec<u8>, String> {
    let mut pic = fitted(whole_photo(jpeg)?, max_side.max(1));
    let (w, h) = pic.dimensions();
    let (cols, rows) = boxes(w, h);
    for &(col, row) in black {
        if col >= cols || row >= rows {
            return Err("Kästchen liegt außerhalb".into());
        }
        for y in row * h / rows..((row + 1) * h).div_ceil(rows) {
            (col * w / cols..((col + 1) * w).div_ceil(cols)).for_each(|x| pic.put_pixel(x, y, Rgb([0; 3])));
        }
    }
    small_enough(&pic, [85, 70, 55])
}

fn small_enough(pic: &RgbImage, qualities: [u8; 3]) -> Result<Vec<u8>, String> {
    for quality in qualities {
        let sent = rewrite(pic, quality)?;
        if sent.len() <= RECEIPT_MAX_BYTES {
            return Ok(sent);
        }
    }
    Err("Foto bleibt zu groß".into())
}

fn whole_photo(jpeg: &[u8]) -> Result<DynamicImage, String> {
    if !has_end(jpeg) {
        return Err("kein vollständiges JPEG".into());
    }
    decode_upright(jpeg, PHOTO_MAX_BYTES)
}

fn fitted(pic: DynamicImage, max_side: u32) -> RgbImage {
    let long = pic.width().max(pic.height()) > max_side;
    if long { pic.resize(max_side, max_side, FilterType::Triangle) } else { pic }.into_rgb8()
}

fn rewrite(pic: &RgbImage, quality: u8) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    pic.write_with_encoder(JpegEncoder::new_with_quality(&mut out, quality)).map_err(|e| format!("Foto: {e}"))?;
    Ok(out)
}

pub fn embed(thumb: &[u8]) -> Result<Vec<f32>, String> {
    let plan = PLAN.get().ok_or("Modell nicht geladen")?;
    embed_with(plan, &decode(thumb)?, 1.0)
}

pub fn calibrate(refs: &[Vec<f32>]) -> Calib {
    if refs.len() < 2 {
        return Calib { threshold: MATCH_HIGH, outliers: vec![] };
    }
    let best: Vec<f32> = (0..refs.len())
        .map(|i| {
            refs.iter().enumerate().filter(|(j, _)| *j != i).map(|(_, r)| cosine(&refs[i], r)).fold(-1.0, f32::max)
        })
        .collect();
    let low = best.iter().copied().fold(1.0, f32::min);
    Calib {
        threshold: (low - MATCH_MARGIN).clamp(MATCH_LOW, MATCH_HIGH),
        outliers: (0..best.len() as u32).filter(|&i| best[i as usize] < MATCH_LOW).collect(),
    }
}

pub fn check(jpeg: &[u8], refs: &[Vec<f32>], threshold: f32) -> Result<Check, String> {
    let plan = PLAN.get().ok_or("Modell nicht geladen")?;
    let pic = decode(&thumb(jpeg, None)?)?;
    let mut score = -1.0;
    for zoom in [1.0, OLD_ZOOM] {
        let emb = embed_with(plan, &pic, zoom)?;
        if refs.iter().any(|r| r.len() != emb.len()) {
            return Err("Referenz passt nicht zum Modell".into());
        }
        score = refs.iter().map(|r| cosine(r, &emb)).fold(score, f32::max);
    }
    Ok(Check { pass: score >= threshold, score, dark: luma(&pic) < f32::from(DARK_MAX) })
}

pub fn look(jpeg: &[u8], last: Option<&[f32]>) -> Result<Look, String> {
    let plan = PLAN.get().ok_or("Modell nicht geladen")?;
    let pic = decode(&thumb(jpeg, None)?)?;
    let [first, second] = ends(&pic);
    let emb = [embed_with(plan, &first, 1.0)?, embed_with(plan, &second, 1.0)?].concat();
    let half = emb.len() / 2;
    let score = last
        .filter(|l| l.len() == emb.len())
        .map(|l| cosine(&l[..half], &emb[..half]).min(cosine(&l[half..], &emb[half..])));
    let same = score.is_some_and(|s| s >= SAME_MIN);
    Ok(Look { emb, dark: luma(&pic) < f32::from(DARK_MAX), same, score })
}

fn ends(pic: &RgbImage) -> [RgbImage; 2] {
    let (w, h) = pic.dimensions();
    let side = w.min(h);
    [(0, 0), (w - side, h - side)].map(|(x, y)| imageops::crop_imm(pic, x, y, side, side).to_image())
}

// zwischen 4:3 und 16:9
fn is_old(w: u32, h: u32) -> bool {
    2 * w.max(h) > 3 * w.min(h)
}

fn has_end(jpeg: &[u8]) -> bool {
    let mut rest = jpeg;
    loop {
        rest = match rest {
            [0xFF, 0xD9, ..] => return true,
            [0xFF, 0xC0..=0xCF | 0xDA..=0xFE, hi, lo, ..] => {
                rest.get(2 + usize::from(u16::from_be_bytes([*hi, *lo]))..).unwrap_or_default()
            }
            [_, tail @ ..] => tail,
            [] => return false,
        }
    }
}

fn decode_upright(jpeg: &[u8], max_bytes: u64) -> Result<DynamicImage, String> {
    let mut dec = JpegDecoder::new(Cursor::new(jpeg)).map_err(|e| format!("kein JPEG: {e}"))?;
    // JpegDecoder::new setzt no_limits, ein falscher Header würde sonst Gigabytes anfordern
    if dec.total_bytes() > max_bytes {
        let (w, h) = dec.dimensions();
        return Err(format!("Bild zu groß: {w}×{h}"));
    }
    let turn = dec.orientation().map_err(|e| format!("kein JPEG: {e}"))?;
    let mut pic = DynamicImage::from_decoder(dec).map_err(|e| format!("kein JPEG: {e}"))?;
    pic.apply_orientation(turn);
    Ok(pic)
}

fn decode(jpeg: &[u8]) -> Result<RgbImage, String> {
    image::load_from_memory_with_format(jpeg, ImageFormat::Jpeg)
        .map(|p| p.to_rgb8())
        .map_err(|e| format!("kein JPEG: {e}"))
}

fn luma(pic: &RgbImage) -> f32 {
    let sum: f64 =
        pic.pixels().map(|p| 0.299 * f64::from(p[0]) + 0.587 * f64::from(p[1]) + 0.114 * f64::from(p[2])).sum();
    (sum / f64::from(pic.width() * pic.height())) as f32
}

fn embed_with(plan: &Arc<TypedRunnableModel>, pic: &RgbImage, zoom: f32) -> Result<Vec<f32>, String> {
    let (w, h) = pic.dimensions();
    let side = (w.min(h) as f32 * zoom) as u32;
    let square = imageops::crop_imm(pic, (w - side) / 2, (h - side) / 2, side, side).to_image();
    let crop = imageops::resize(&square, SIDE, SIDE, FilterType::Triangle);
    let gain = (128.0 / luma(&crop)).clamp(0.5, 4.0);
    let input: Tensor = tract_ndarray::Array4::from_shape_fn((1, 3, SIDE as usize, SIDE as usize), |(_, c, y, x)| {
        let px = (f32::from(crop.get_pixel(x as u32, y as u32)[c]) * gain).min(255.0) / 255.0;
        (px - MEAN[c]) / STD[c]
    })
    .into();
    let outs = plan.run(tvec!(input.into())).map_err(|e| format!("Modell-Lauf: {e}"))?;
    let mut emb: Vec<f32> = outs[0].to_plain_array_view::<f32>().map_err(|e| format!("Modell-Lauf: {e}"))?.iter().copied().collect();
    let norm = emb.iter().map(|v| v * v).sum::<f32>().sqrt();
    emb.iter_mut().for_each(|v| *v /= norm);
    Ok(emb)
}

/// Beide Seiten sind L2-normiert, das Skalarprodukt ist die Cosinus-Ähnlichkeit.
fn cosine(a: &[f32], b: &[f32]) -> f32 {
    a.iter().zip(b).map(|(x, y)| x * y).sum()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unit(angle: f32) -> Vec<f32> {
        vec![angle.cos(), angle.sin()]
    }

    #[test]
    fn embed_vor_load() {
        assert_eq!(embed(b"egal"), Err("Modell nicht geladen".into()));
    }

    #[test]
    fn weniger_als_zwei_referenzen() {
        assert_eq!(calibrate(&[]), Calib { threshold: MATCH_HIGH, outliers: vec![] });
        assert_eq!(calibrate(&[unit(0.0)]), Calib { threshold: MATCH_HIGH, outliers: vec![] });
    }

    #[test]
    fn schwelle_aus_dem_schwaechsten_nachbarn() {
        let calib = calibrate(&[unit(0.0), unit(0.5), unit(0.8)]);
        assert!((calib.threshold - (0.5f32.cos() - MATCH_MARGIN)).abs() < 1e-6);
        assert!(calib.outliers.is_empty());
    }

    #[test]
    fn schwelle_begrenzt() {
        assert_eq!(calibrate(&[unit(0.0), unit(0.0)]).threshold, MATCH_HIGH);
        let weit = calibrate(&[unit(0.0), unit(1.2), unit(0.0)]);
        assert_eq!(weit.threshold, MATCH_LOW);
        assert_eq!(weit.outliers, vec![1]);
    }
}
