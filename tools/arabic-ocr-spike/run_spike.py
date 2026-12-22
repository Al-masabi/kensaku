#!/usr/bin/env python3
# Arabic OCR spike runner (ANDROID_PLAN.md Phase 1b).
#
# Measures PP-OCRv5 mobile (det: ch_PP-OCRv5_det_mobile, rec:
# arabic_PP-OCRv5_rec_mobile) on the committed fixtures:
#
#   1. default RapidOCR pipeline output (fragments, coords, scores) — evidence,
#   2. "merged-line rec": same-y fragments are merged into line strips and each
#      strip is re-recognised as one line (use_det=False) — this is the trivial
#      post-processing the app can implement (plan row 39), so it is the fair
#      quality measure of the rec model,
#   3. dict variant: rec with the committed arabic_dict.txt forced
#      (rec_keys_path) vs the ONNX-embedded charset,
#   4. RTL order: fragments -> visual order (x sort) -> logical order via
#      word-level bidi (Arabic runs reversed, Latin/digit runs kept LTR),
#      Arabic-Indic digit-run fidelity,
#   5. CER raw + normalized (أإآ→ا, ة→ه, ى→ي, strip diacritics/tatweel).
#
# Models are downloaded by RapidOCR (modelscope) on first run and cached under
# $OCR_MODEL_DIR. SHA-256 is printed and checked against the pinned mirror
# (alhusamia/nazra-models v1 = RapidOCR v3.10.0 copies).
#
# Measurement, not a gate: exit 0 when the pipeline ran; non-zero only when
# the pipeline itself is broken.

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

KNOWN_SHA256 = {
    "arabic_PP-OCRv5_rec_mobile.onnx": "c1192e632d0baa9146ae5b756a0e635e3dc63c1733737ebfd1629e87144e9295",
    "ch_PP-OCRv5_det_mobile.onnx": "4d97c44a20d30a81aad087d6a396b08f786c4635742afc391f6621f5c6ae78ae",
    "en_PP-OCRv5_rec_mobile.onnx": "c3461add59bb4323ecba96a492ab75e06dda42467c9e3d0c18db5d1d21924be8",
}


def normalize(s: str) -> str:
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


def is_arabic_word(w: str) -> bool:
    return any("\u0600" <= ch <= "\u06ff" or "\ufb50" <= ch <= "\ufdff" for ch in w)


def visual_to_logical(words: list[str]) -> str:
    """Word-level visual->logical reordering for an RTL line (plan row 39).

    The det/rec fragments arrive in visual order (left-to-right as laid out in
    the image). For RTL text the logical order is the reverse of the visual
    word sequence; Latin/digit words stay intact as atoms (word granularity).
    Character-fragment boxes that split one word are joined without space.
    """
    out = []
    for w in reversed(words):
        if out and not is_arabic_word(out[-1]) and not is_arabic_word(w):
            out[-1] = out[-1] + w  # two fragments of one Latin/number word
        elif out and is_arabic_word(out[-1]) and is_arabic_word(w) and len(w) <= 2 and len(out[-1]) <= 2:
            out[-1] = out[-1] + w  # short Arabic fragments of one word
        else:
            out.append(w)
    return " ".join(out)


def box_pts(box):
    if box is None:
        return None
    return box.tolist() if hasattr(box, "tolist") else [list(p) for p in box]


def bbox_of(box):
    pts = box_pts(box)
    if not pts:
        return (0, 0, 0, 0)
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    return (min(xs), min(ys), max(xs), max(ys))


def extract(res):
    """(box, text, score) triples from RapidOCR output, defensively."""
    txts = getattr(res, "txts", None)
    scores = getattr(res, "scores", None)
    boxes = getattr(res, "boxes", None)
    if txts is None and isinstance(res, (tuple, list)):
        for part in res:
            if isinstance(part, (tuple, list)) and part and isinstance(part[0], str):
                txts = part
                break
    txts = list(txts or [])
    scores = [float(s) for s in scores] if scores is not None else [float("nan")] * len(txts)
    boxes = list(boxes) if boxes is not None else [None] * len(txts)
    return list(zip(boxes, txts, scores))


def group_lines(items, y_tol_ratio=0.6):
    """Group fragments into lines by y-band; return bands sorted top->bottom."""
    if not items:
        return []
    heights = [bbox_of(b)[3] - bbox_of(b)[1] for b, _, _ in items if b is not None]
    y_tol = max(12.0, (sorted(heights)[len(heights) // 2] if heights else 20) * y_tol_ratio)
    bands = []
    for it in items:
        x0, y0, x1, y1 = bbox_of(it[0])
        cy = (y0 + y1) / 2
        for band in bands:
            if abs(band["cy"] - cy) <= y_tol:
                band["items"].append(it)
                band["cy"] = sum((bbox_of(b[0])[1] + bbox_of(b[0])[3]) / 2 for b in band["items"]) / len(band["items"])
                break
        else:
            bands.append({"cy": cy, "items": [it]})
    bands.sort(key=lambda b: b["cy"])
    return bands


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
    root = os.environ.get("OCR_MODEL_DIR") or str(Path.home() / ".cache" / "rapidocr-models")
    for p in sorted(Path(root).rglob("*.onnx")):
        digest = sha256_of(p)
        known = KNOWN_SHA256.get(p.name)
        verdict = "MATCHES pin" if known == digest else ("DIFFERS from pin" if known else "unpinned")
        lines.append(f"model {p.name}: sha256={digest} ({verdict})")
    return lines


def md(s: str) -> str:
    return s.replace("|", "\\|").replace("\n", " ⏎ ")


def main() -> int:
    import numpy as np
    from PIL import Image

    spec = json.loads(EXPECTED.read_text(encoding="utf-8"))

    try:
        from rapidocr import RapidOCR
        from rapidocr.utils.typings import ModelType, OCRVersion
    except Exception as e:  # pragma: no cover
        print(f"FATAL: rapidocr import failed: {e}")
        return 1

    base_params = {
        "Det.lang_type": "ch",
        "Det.ocr_version": OCRVersion.PPOCRV5,
        "Det.model_type": ModelType.MOBILE,
        "Rec.lang_type": "arabic",
        "Rec.ocr_version": OCRVersion.PPOCRV5,
        "Rec.model_type": ModelType.MOBILE,
        "Global.use_cls": False,
        "Global.log_level": "warning",
    }
    model_dir = os.environ.get("OCR_MODEL_DIR")
    if model_dir:
        base_params["Global.model_root_dir"] = model_dir

    params_with_dict = dict(base_params, **{"Rec.rec_keys_path": str(DICT_PATH)})
    json_params = {k: str(v) for k, v in params_with_dict.items()}

    print("== Arabic OCR spike (Phase 1b) ==")
    print("engine: RapidOCR det=ch_PP-OCRv5_det_mobile rec=arabic_PP-OCRv5_rec_mobile")
    print(f"dict:   {DICT_PATH}")
    try:
        engine_dict = RapidOCR(params=params_with_dict)
        engine_plain = RapidOCR(params=base_params)
    except Exception as e:
        print(f"FATAL: engine init failed: {e}")
        return 1

    results = {}
    rows = []
    findings = []

    for name, item in spec.items():
        expected_lines = item.get("lines") or [item["text"]]
        expected_text = "\n".join(expected_lines)
        img_path = FIXTURES / f"{name}.png"
        img = np.asarray(Image.open(img_path).convert("RGB"))

        try:
            # use_det/use_cls flags persist on the engine (RapidOCR update_params
            # writes self.use_det) — always set them explicitly.
            raw = engine_dict(str(img_path), use_det=True, use_cls=False)
        except Exception as e:
            print(f"FATAL: inference failed on {name}: {e}")
            return 1

        items = extract(raw)
        bands = group_lines(items)

        # --- merged-line rec (the app-side recipe, plan row 39): y-band strips
        # are recognised as single lines. Long strips exceed the rec model's
        # training width, so use a sliding window (chunk width <= 6.5x height,
        # 25% overlap, boundaries snapped to whitespace columns) and join.
        # NOTE: RapidOCR's use_det/use_cls flags persist on the engine, so
        # full-pipeline calls always pass use_det=True explicitly and rec-only
        # calls use_det=False.
        merged_dict_lines, merged_plain_lines, band_info = [], [], []
        pad = 8
        for band in bands:
            if any(b[0] is None for b in band["items"]):
                continue  # rec-only residue without boxes; skip
            xs0 = min(bbox_of(b[0])[0] for b in band["items"]) - pad
            ys0 = min(bbox_of(b[0])[1] for b in band["items"]) - pad
            xs1 = max(bbox_of(b[0])[2] for b in band["items"]) + pad
            ys1 = max(bbox_of(b[0])[3] for b in band["items"]) + pad
            h, w = img.shape[:2]
            crop = img[max(0, int(ys0)): min(h, int(ys1)), max(0, int(xs0)): min(w, int(xs1))]
            if crop.size == 0:
                continue

            def rec_strip(strip, engine):
                ch = strip.shape[0]
                max_w = max(1, int(6.5 * ch))
                if strip.shape[1] <= max_w:
                    out = extract(engine(strip, use_det=False, use_cls=False) or [])
                    return out[0][1] if out else ""
                overlap = max_w // 4
                step = max_w - overlap
                starts = list(range(0, strip.shape[1] - overlap, step))
                if starts[-1] + max_w < strip.shape[1]:
                    starts.append(strip.shape[1] - max_w)
                gray = strip.min(axis=2)
                empty_cols = {c for c in range(strip.shape[1]) if (gray[:, c] > 200).all()}
                parts = []  # (text, space_before)
                for i, x0 in enumerate(starts):
                    if i > 0:
                        pref = x0 + overlap // 2
                        cand = [c for c in empty_cols if x0 <= c <= x0 + overlap]
                        bx = min(cand, key=lambda c: abs(c - pref)) if cand else x0
                        if bx <= starts[i - 1]:
                            continue
                        x0 = bx
                    x1 = min(strip.shape[1], x0 + max_w)
                    out = extract(engine(strip[:, x0:x1], use_det=False, use_cls=False) or [])
                    txt = out[0][1] if out else ""
                    if txt:
                        parts.append((txt, i > 0 and (not cand or bx in empty_cols)))
                text = ""
                for txt, sp in parts:
                    if text and sp and not text.endswith(" "):
                        text += " "
                    text += txt
                return text.strip()

            t_dict = rec_strip(crop, engine_dict)
            t_plain = rec_strip(crop, engine_plain)
            vis_words = [b[1] for b in sorted(band["items"], key=lambda b: bbox_of(b[0])[0])]
            merged_dict_lines.append(t_dict)
            merged_plain_lines.append(t_plain)
            band_info.append({
                "y": round(band["cy"], 1),
                "fragments": [{"x": round(bbox_of(b[0])[0], 1), "t": b[1],
                               "score": round(float(b[2]), 3)} for b in band["items"]],
                "visual_fragments_join": " ".join(vis_words),
                "logical_fragments_join": visual_to_logical(vis_words),
                "merged_rec_with_dict": t_dict,
                "merged_rec_embedded": t_plain,
            })

        merged_dict_text = "\n".join(merged_dict_lines)
        merged_plain_text = "\n".join(merged_plain_lines)

        # fragment-level reconstruction (what zero-rec-cost post-processing gives)
        frag_lines = [visual_to_logical([b[1] for b in sorted(band["items"], key=lambda b: bbox_of(b[0])[0])]) for band in bands]
        frag_text = "\n".join(frag_lines)

        c = {
            "fragments_cer_norm": cer(frag_text, expected_text, True),
            "merged_dict_cer_norm": cer(merged_dict_text, expected_text, True),
            "merged_embedded_cer_norm": cer(merged_plain_text, expected_text, True),
            "merged_dict_cer_raw": cer(merged_dict_text, expected_text, False),
        }

        flags = []
        d_exp, d_act = digits(expected_text), digits(merged_dict_text)
        if d_exp and d_exp != d_act:
            flags.append(f"DIGITS exp={d_exp} act={d_act}")
        elif d_exp:
            flags.append("digits OK")
        rev = cer(merged_dict_text[::-1], expected_text, True)
        if c["merged_dict_cer_norm"] > 0.25 and rev < c["merged_dict_cer_norm"] * 0.5:
            flags.append("MERGED OUTPUT REVERSED")
        if len(expected_lines) > 1 and len(merged_dict_lines) == len(expected_lines):
            bwd = sum(cer(a, e, True) for a, e in zip(merged_dict_lines, expected_lines[::-1])) / len(expected_lines)
            fwd = sum(cer(a, e, True) for a, e in zip(merged_dict_lines, expected_lines)) / len(expected_lines)
            if bwd < fwd * 0.5:
                flags.append("LINES BOTTOM-UP")

        rows.append((name, expected_text, merged_dict_text,
                     c["merged_dict_cer_norm"], c["fragments_cer_norm"],
                     c["merged_embedded_cer_norm"], "; ".join(flags) or "-"))
        results[name] = {
            "expected": expected_lines,
            "metrics": c,
            "flags": flags,
            "merged_rec_with_dict": merged_dict_lines,
            "merged_rec_embedded": merged_plain_lines,
            "bands": band_info,
        }

        if c["merged_dict_cer_norm"] <= 0.15 and c["fragments_cer_norm"] > 0.3:
            findings.append(f"{name}: line-merge post-processing fixes it "
                            f"(CER {c['fragments_cer_norm']:.2f} -> {c['merged_dict_cer_norm']:.2f})")
        if abs(c["merged_dict_cer_norm"] - c["merged_embedded_cer_norm"]) > 0.1:
            findings.append(f"{name}: forced dict vs embedded charset differs "
                            f"({c['merged_dict_cer_norm']:.2f} vs {c['merged_embedded_cer_norm']:.2f})")

    print()
    print("| fixture | expected | merged-rec actual | CER norm (merged) | CER norm (fragments) | CER norm (embedded dict) | flags |")
    print("|---|---|---|---|---|---|---|")
    for name, exp, act, cn, cf, ce, fl in rows:
        print(f"| {name} | {md(exp)} | {md(act)} | {cn:.2f} | {cf:.2f} | {ce:.2f} | {md(fl)} |")

    if findings:
        print()
        print("== findings ==")
        for f in findings:
            print(f"- {f}")

    for line in model_provenance():
        print(line)

    OUT_DIR.mkdir(exist_ok=True)
    (OUT_DIR / "results.json").write_text(
        json.dumps({"engine": json_params, "results": results}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    print(f"\nwrote {OUT_DIR / 'results.json'}")

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as fh:
            fh.write("## Arabic OCR spike results\n\n")
            fh.write("| fixture | expected | merged-rec actual | CER norm | flags |\n|---|---|---|---|---|\n")
            for name, exp, act, cn, cf, ce, fl in rows:
                fh.write(f"| {name} | {md(exp)} | {md(act)} | {cn:.2f} | {md(fl)} |\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
