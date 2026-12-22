#!/usr/bin/env python3
# Arabic OCR spike runner (ANDROID_PLAN.md Phase 1b).
#
# Feeds the committed fixture images to PP-OCRv5 mobile (det: ch_PP-OCRv5_det_mobile,
# rec: arabic_PP-OCRv5_rec_mobile) via RapidOCR, then compares against
# expected.json:
#   - per-fixture text accuracy (CER raw + normalized),
#   - RTL order: does the recogniser return logical order or reversed
#     (visual) order? Do multi-line results preserve top-to-bottom order?
#   - Arabic-Indic digit handling.
#
# Models are fetched by RapidOCR itself (modelscope mirror) on first run and
# cached under $OCR_MODEL_DIR (default: rapidocr's own models dir). The
# committed expected.json + fixtures pin what is being measured; SHA-256 of
# the downloaded ONNX files is printed for provenance.
#
# The spike is a measurement, not a gate: exit code is 0 when the pipeline
# ran (even with poor accuracy). A non-zero exit means the pipeline itself
# is broken.

import hashlib
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
FIXTURES = ROOT / "fixtures"
EXPECTED = ROOT / "expected.json"
DICT_PATH = ROOT / "arabic_dict.txt"
OUT_DIR = ROOT / "out"

# Known SHA-256 of the RapidOCR v3.10.0 mirror (alhusamia/nazra-models v1),
# for provenance of whatever RapidOCR downloads.
KNOWN_SHA256 = {
    "arabic_PP-OCRv5_rec_mobile.onnx": "c1192e632d0baa9146ae5b756a0e635e3dc63c1733737ebfd1629e87144e9295",
    "ch_PP-OCRv5_det_mobile.onnx": "4d97c44a20d30a81aad087d6a396b08f786c4635742afc391f6621f5c6ae78ae",
    "en_PP-OCRv5_rec_mobile.onnx": "c3461add59bb4323ecba96a492ab75e06dda42467c9e3d0c18db5d1d21924be8",
}


def normalize(s: str) -> str:
    """Search-style Arabic normalization (ANDROID_PLAN.md Phase 1b spec)."""
    out = []
    for ch in s:
        o = ord(ch)
        if 0x064B <= o <= 0x0652 or 0x0653 <= o <= 0x0655 or o == 0x0670:
            continue  # diacritics
        if o == 0x0640:
            continue  # tatweel
        if ch in "أإآٱ":
            ch = "ا"
        elif ch == "ة":
            ch = "ه"
        elif ch == "ى":
            ch = "ي"
        out.append(ch)
    return " ".join("".join(out).split())


def levenshtein(a: str, b: str) -> int:
    if len(a) < len(b):
        a, b = b, a
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]


def cer(actual: str, expected: str, norm: bool) -> float:
    if norm:
        actual, expected = normalize(actual), normalize(expected)
    if not expected:
        return 0.0 if not actual else 1.0
    return levenshtein(actual, expected) / len(expected)


def extract(res):
    """Return list of (box, text, score) from RapidOCR output, defensively."""
    txts = getattr(res, "txts", None)
    scores = getattr(res, "scores", None)
    boxes = getattr(res, "boxes", None)
    if txts is None and isinstance(res, (tuple, list)):
        for part in res:
            if isinstance(part, (list, tuple)) and part and isinstance(part[0], str):
                txts = part
                break
    if boxes is None and isinstance(res, (tuple, list)):
        for part in res:
            if hasattr(part, "shape") and len(part) >= 4:
                boxes = part
                break
    txts = list(txts or [])
    scores = list(scores or []) if scores is not None else [float("nan")] * len(txts)
    boxes = list(boxes) if boxes is not None else [None] * len(txts)
    return list(zip(boxes, txts, scores))


def sort_top_down(items):
    def top_y(item):
        box = item[0]
        if box is None:
            return 0.0
        pts = box if not hasattr(box, "tolist") else box.tolist()
        return min(p[1] for p in pts)

    return sorted(items, key=top_y)


def digits(s: str) -> str:
    return "".join(ch for ch in s if ch.isdigit())


def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def model_provenance() -> list[str]:
    lines = []
    roots = [os.environ.get("OCR_MODEL_DIR") or str(Path.home() / ".cache" / "rapidocr-models")]
    for root in roots:
        for p in sorted(Path(root).rglob("*.onnx")):
            digest = sha256_of(p)
            known = KNOWN_SHA256.get(p.name)
            verdict = "MATCHES nazra-mirror pin" if known == digest else (
                "DIFFERS from pin" if known else "not pinned")
            lines.append(f"model {p.name}: sha256={digest} ({verdict})")
    return lines


def md_escape(s: str) -> str:
    return s.replace("|", "\\|").replace("\n", " ⏎ ")


def main() -> int:
    spec = json.loads(EXPECTED.read_text(encoding="utf-8"))

    try:
        from rapidocr import RapidOCR
        from rapidocr.utils.typings import ModelType, OCRVersion
    except Exception as e:  # pragma: no cover
        print(f"FATAL: rapidocr import failed: {e}")
        return 1

    params = {
        "Det.lang_type": "ch",
        "Det.ocr_version": OCRVersion.PPOCRV5,
        "Det.model_type": ModelType.MOBILE,
        "Rec.lang_type": "arabic",
        "Rec.ocr_version": OCRVersion.PPOCRV5,
        "Rec.model_type": ModelType.MOBILE,
        "Rec.rec_keys_path": str(DICT_PATH),
        "Global.use_cls": False,
        "Global.log_level": "warning",
    }
    model_dir = os.environ.get("OCR_MODEL_DIR")
    if model_dir:
        params["Global.model_root_dir"] = model_dir

    print("== Arabic OCR spike (Phase 1b) ==")
    print(f"engine: RapidOCR det=ch_PP-OCRv5_det_mobile rec=arabic_PP-OCRv5_rec_mobile")
    print(f"dict:   {DICT_PATH}")
    try:
        engine = RapidOCR(params=params)
    except Exception as e:
        print(f"FATAL: engine init failed (model download?): {e}")
        return 1

    for line in model_provenance():
        print(line)

    rows = []
    findings = []
    results = {}

    for name, item in spec.items():
        expected_lines = item.get("lines") or [item["text"]]
        expected_text = "\n".join(expected_lines)
        img = FIXTURES / f"{name}.png"
        try:
            raw = engine(str(img))
        except Exception as e:
            print(f"FATAL: inference failed on {name}: {e}")
            return 1
        items = sort_top_down(extract(raw))
        actual_lines = [t for _, t, _ in items]
        scores = [s for _, _, s in items]
        actual_text = "\n".join(actual_lines)

        cer_raw = cer(actual_text, expected_text, norm=False)
        cer_norm = cer(actual_text, expected_text, norm=True)

        # RTL order probes
        rev_cer = cer(actual_text[::-1], expected_text, norm=True)
        reversed_like = cer_norm > 0.25 and rev_cer < cer_norm * 0.5
        order_flag = []
        if reversed_like:
            order_flag.append("OUTPUT REVERSED (visual order)")
        if len(expected_lines) > 1 and len(actual_lines) == len(expected_lines):
            fwd = sum(cer(a, e, True) for a, e in zip(actual_lines, expected_lines)) / len(expected_lines)
            bwd = sum(cer(a, e, True) for a, e in zip(actual_lines, expected_lines[::-1])) / len(expected_lines)
            if bwd < fwd * 0.5:
                order_flag.append("LINES BOTTOM-UP")

        d_exp, d_act = digits(expected_text), digits(actual_text)
        if d_exp and d_exp != d_act:
            order_flag.append(f"DIGITS exp={d_exp} act={d_act}")
        elif d_exp:
            order_flag.append("digits OK")

        rows.append((name, expected_text, actual_text, cer_raw, cer_norm, "; ".join(order_flag) or "-"))
        results[name] = {
            "expected": expected_lines,
            "actual_lines": actual_lines,
            "scores": [float(s) for s in scores],
            "cer_raw": cer_raw,
            "cer_normalized": cer_norm,
            "reversed_like": reversed_like,
            "flags": order_flag,
        }
        if reversed_like and actual_lines:
            findings.append(
                f"{name}: recogniser output looks REVERSED — naive rev() fix gives "
                f"CER {rev_cer:.2f} vs raw {cer_norm:.2f} (mixed Latin/digits need real bidi)."
            )

    print()
    print("| fixture | expected | actual (raw) | CER raw | CER norm | flags |")
    print("|---|---|---|---|---|---|")
    for name, exp, act, cr, cn, fl in rows:
        print(f"| {name} | {md_escape(exp)} | {md_escape(act)} | {cr:.2f} | {cn:.2f} | {md_escape(fl)} |")

    if findings:
        print()
        print("== findings ==")
        for f in findings:
            print(f"- {f}")

    OUT_DIR.mkdir(exist_ok=True)
    (OUT_DIR / "results.json").write_text(
        json.dumps({"engine": params, "results": results}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    print(f"\nwrote {OUT_DIR / 'results.json'}")

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as fh:
            fh.write("## Arabic OCR spike results\n\n")
            fh.write("| fixture | expected | actual | CER norm | flags |\n|---|---|---|---|---|\n")
            for name, exp, act, cr, cn, fl in rows:
                fh.write(f"| {name} | {md_escape(exp)} | {md_escape(act)} | {cn:.2f} | {md_escape(fl)} |\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
