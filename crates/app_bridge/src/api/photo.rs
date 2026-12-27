/// Dreht nach EXIF und schreibt das Bild ohne Metadaten neu, die längere Seite hat höchstens `max_side` Pixel.
pub fn photo_shrink(jpeg: Vec<u8>, max_side: u32) -> Result<Vec<u8>, String> {
    vision::shrink(&jpeg, max_side)
}

/// Anteile der Bildhöhe, 0 ist oben.
pub struct Bar {
    pub from: f32,
    pub to: f32,
}

/// Dreht, schneidet oben und unten ab, schwärzt `bars` und schreibt das Bild ohne Metadaten neu.
pub fn receipt_photo(jpeg: Vec<u8>, top: f32, bottom: f32, bars: Vec<Bar>) -> Result<Vec<u8>, String> {
    let bars: Vec<_> = bars.into_iter().map(|b| (b.from, b.to)).collect();
    vision::receipt(&jpeg, top, bottom, &bars)
}

/// Kästchen zum Abdecken je Spalte und Zeile.
#[flutter_rust_bridge::frb(sync)]
pub fn photo_grid(width: u32, height: u32) -> (u32, u32) {
    vision::boxes(width, height)
}

/// Verkleinert, macht die Kästchen (Spalte, Zeile) schwarz und schreibt das Bild ohne Metadaten neu.
pub fn photo_cover(jpeg: Vec<u8>, black: Vec<(u32, u32)>, max_side: u32) -> Result<Vec<u8>, String> {
    vision::cover(&jpeg, &black, max_side)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kaputtes_foto_kommt_als_fehler_an() {
        assert_eq!(photo_shrink(vec![1, 2, 3], 1024).err().unwrap(), "kein vollständiges JPEG");
    }
}
