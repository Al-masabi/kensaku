# Arabic OCR spike (Phase 1b)

Measures whether PP-OCRv5 mobile Arabic OCR (the model family the Android app
will embed) is good enough for Kensaku's Arabic indexing, per `ANDROID_PLAN.md`
Phase 1b. Run early, before Phase 3's extractor work.

## What it measures

Fixtures in `fixtures/` (rendered from `expected.json` with Amiri, SIL OFL 1.1 —
see `fonts/OFL.txt`):

| fixture | content | probes |
|---|---|---|
| `clean_simple.png` | مرحبا بك في تطبيق كينساكو | plain Arabic accuracy |
| `mixed_latin.png` | التقرير النهائي نسخة v2 لعام 2026 | embedded Latin words + Western digits |
| `digits_arabic.png` | الرصيد هو ١٢٣٤٥٦٧٨٩٠ ريال | Arabic-Indic digits ٠–٩ |
| `multiline_rtl.png` | 3 Arabic lines | line order top→bottom + RTL logical order |
| `degraded_scan.png` | phone-scan simulation (blur, noise, skew, JPEG) | realistic quality floor |

`run_spike.py` reports per fixture:

- CER (raw and normalized: أإآ→ا, ة→ه, ى→ي, diacritics/tatweel stripped)
- **merged-line rec**: det fragments are merged into y-band line strips and
  re-recognised with a sliding window (chunks ≤ 6.5× the strip height, 25%
  overlap, boundaries snapped to whitespace) — the recipe the app can
  implement (plan row 39). Also measured: fragment joins and the forced-dict
  vs ONNX-embedded charset variants.
- whether recogniser output is **logical order** or **reversed (visual order)**
- multi-line ordering and digit-run handling

## Models

RapidOCR downloads (network required) `ch_PP-OCRv5_det_mobile.onnx` +
`arabic_PP-OCRv5_rec_mobile.onnx` (cls disabled). Expected SHA-256 (mirror
`alhusamia/nazra-models` v1, RapidOCR v3.10.0) are pinned inside
`run_spike.py` and verified after download. Set `OCR_MODEL_DIR` to cache.

## Run locally

```sh
python3 -m pip install "rapidocr[rtl]" onnxruntime numpy python-bidi
python3 tools/arabic-ocr-spike/run_spike.py   # writes out/results.json
```

CI: `.github/workflows/arabic-ocr.yml` (`Arabic OCR spike`) runs the same on
every push and uploads `arabic-ocr-spike-results` (results.json + step summary).

Regenerate fixtures (only needed if `expected.json` changes):

```sh
python3 -m pip install pillow arabic-reshaper python-bidi
python3 tools/arabic-ocr-spike/render_fixtures.py
```

Phone-shaped fixture for the Android tests (not part of the CER tables):

```sh
python3 -m pip install pillow
python3 tools/arabic-ocr-spike/photo_fixture.py \
  tools/arabic-ocr-spike/fixtures/multiline_rtl.png \
  ci/android/fixtures/arabic-rotated-photo.jpg
```

A camera writes the pixels the way the sensor saw them and keeps the rotation
in EXIF `Orientation`, so an upright page arrives sideways. The generated file
(the pixels rotated 90°, EXIF orientation 6) is committed, and
`ci/android/emulator-index.sh` fails unless its text is still searchable —
i.e. unless the Android bridge applies the tag before Tesseract.

Photo-shaped fixture for the same job — how much of the page the reader keeps
after it scales the image for Tesseract:

```sh
python3 tools/arabic-ocr-spike/photo_of_page_fixture.py \
  tools/arabic-ocr-spike/fixtures/screenshot_doc.png \
  ci/android/fixtures/page-across-the-room.jpg
```

The page covers 45% of a 2400 × 3200 frame on a cluttered desk under uneven
light, letters ~20 px once scaled to the 2000 px `TessOcr.kt` hands to
Tesseract. The committed file is required to keep «ديسمبر» searchable, so an
over-aggressive downscale fails in CI instead of on the user's photos. The same
page at 1400 px long side reads nothing.

The spike is a measurement, not a quality gate: the verdict (good enough /
needs Tesseract fallback / needs reordering post-process) is recorded in
`ANDROID_PLAN.md` Phase 1b.
