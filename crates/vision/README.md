# vision

Embedding aus einem Foto, Schwelle je Gegenstand, Vergleich. Läuft mit `tract-onnx`, ohne native Bibliothek.

## Modell `mnv2-1`

- Datei: `app/assets/models/mnv2-1.onnx`, Lizenz daneben in `mnv2-1.LICENSE`
- Quelle: `mobilenetv2-12.onnx` aus https://github.com/onnx/models, Pfad `validated/vision/classification/mobilenet/model/mobilenetv2-12.onnx`
  (geladen 2026-12-09 über `https://github.com/onnx/models/raw/main/validated/vision/classification/mobilenet/model/mobilenetv2-12.onnx`)
- Lizenz: Apache-2.0 (`LICENSE` im Repo, Abschnitt „License“ im README des Modells). Trainiert mit MXNet/Gluon auf ImageNet.
- sha256: `c0c3f76d93fa3fd6580652a45618618a220fced18babf65774ed169de0432ad5`
- Größe: 13 964 571 Byte, mit gzip -9 12 937 121 Byte
- Eingang `input`, `[1, 3, 224, 224]` f32, ImageNet-Normalisierung
- Schnitt: Ausgang von `GlobalAveragePool_97`, Form `[1, 1280, 1, 1]`, Embedding mit 1280 Werten.
  Danach folgen im Modell nur noch `Reshape_103` (samt Form-Berechnung) und `Gemm_104` (1000 Logits); die Datei ist unverändert, `load` setzt den Ausgang.

## Laufzeit Desktop

Notebook, Release, Median aus 10 Läufen:

| Schritt | Zeit |
|---|---|
| Modell-Lauf allein (3 Läufe) | 18 ms |
| `load` (aus Bytes, inkl. Optimieren, ein Lauf) | 56 ms |
| `check` mit 640×480-JPEG und 4 Referenzen | 28 ms |
| `check` mit 4000×3000-JPEG | 113 ms |

Im Debug-Profil laufen tract und image dank `[profile.dev.package."*"] opt-level = 3` optimiert (`check` 640×480: 45 ms, 4000×3000: 322 ms).

## Tests

`cargo test -p vision`. Die Tests laden das Modell aus `app/assets/models/`, die Bilder liegen in `tests/img/`.
