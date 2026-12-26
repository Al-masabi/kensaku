#!/usr/bin/env python3
# Pre-Phase-4 OCR engine bake-off (ANDROID_PLAN.md §5, "Pre-Phase-4 engine
# bake-off — blocking Phase 4").
#
# Decides the Arabic OCR engine by numbers, not by narrative:
#
#   1. root-cause the clean-line cut-off: every fixture prints its detector
#      fragments (x, width, score) and the line strip is measured with two
#      extents — the union of the detector boxes and the band's ink columns —
#      so the tail loss is either fixed by the ink extent or documented as
#      insufficient;
#   2. the same fixtures go through Tesseract (ara+eng) and PP-OCRv5 mobile
#      (arabic rec), same ground truth, same CER (raw + normalized);
#   3. real-looking input: `screenshot_app` (phone UI, small type, chrome) and
#      `screenshot_doc` (photo of a printed page, uneven light, JPEG loss);
#   4. decision table with CER per fixture and engine, plus speed per
#      megapixel and model size; ties broken by RTL order, then size/speed.
#
# Measurement, not a gate: exit 0 when both engines ran. The verdict is written
# to out/bakeoff.json (artifact) and printed; it is recorded in the plan by
# hand, with the numbers beside it.

import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image

from run_spike import (
    DICT_PATH,
    EXPECTED,
    FIXTURES,
    OUT_DIR,
    bbox_of,
    cer,
    extract,
    group_lines,
    md,
    recognise_strip,
    visual_to_logical,
)

PAD = 8
# A strip this much wider than it is tall is where the recogniser starts to
# truncate; also the window width used for the sliding rec.
STRIP_RATIO = 6.5


def ws(text: str) -> str:
    """Collapse whitespace: line breaks and indentation are not content."""
    return " ".join(text.split())


def cer_ws(actual: str, expected: str, norm: bool = True) -> float:
    return cer(ws(actual), ws(expected), norm)


def reversed_cer(actual: str, expected: str) -> float:
    """CER of the output read backwards — detects visual-order (mirrored) text."""
    return cer_ws(ws(actual)[::-1], expected)


def crop_extent(img: np.ndarray, extent) -> np.ndarray:
    h, w = img.shape[:2]
    x0, y0, x1, y1 = extent
    x0 = max(0, min(w, int(x0)))
    x1 = max(0, min(w, int(x1)))
    y0 = max(0, min(h, int(y0)))
    y1 = max(0, min(h, int(y1)))
    if x1 <= x0 or y1 <= y0:
        return np.zeros((0, 0, 3), dtype=img.dtype)
    return img[y0:y1, x0:x1]


def ink_extent(img: np.ndarray, y0, y1, pad: int = PAD):
    """The band's horizontal extent measured from its ink, not from det boxes.

    The detector sometimes drops the last word of a clean line, and the
    recogniser then cannot see it whatever the window is. Every pixel that
    differs from the band's median colour counts as ink, which also covers
    light text on a dark bar (the screenshot fixture).
    """
    h, w = img.shape[:2]
    y0 = max(0, min(h, int(y0)))
    y1 = max(0, min(h, int(y1)))
    if y1 <= y0:
        return None
    band = img[y0:y1].astype(np.int16)
    flat = band.reshape(-1, band.shape[-1]) if band.ndim == 3 else band.reshape(-1, 1)
    median = np.median(flat, axis=0)
    diff = np.abs(band - median)
    diff = diff.max(axis=2) if diff.ndim == 3 else diff
    columns = diff.max(axis=0) > 48
    idx = np.flatnonzero(columns)
    if idx.size == 0:
        return None
    return (max(0, int(idx[0]) - pad), y0, min(w, int(idx[-1]) + 1 + pad), y1)


def det_extent(band):
    boxes = [b[0] for b in band["items"]]
    return (
        min(bbox_of(b)[0] for b in boxes) - PAD,
        min(bbox_of(b)[1] for b in boxes) - PAD,
        max(bbox_of(b)[2] for b in boxes) + PAD,
        max(bbox_of(b)[3] for b in boxes) + PAD,
    )


def logical(text: str) -> str:
    """Word-level visual -> logical order, the step the app applies.

    The recogniser emits words in the order they are painted; for RTL lines the
    logical order is the reverse, with Latin and digit words kept intact.
    Applying it is not free of assumptions, so the bake-off scores both the raw
    output and the reordered one and reports which was better.
    """
    return visual_to_logical(text.split())


def best_of_variants(text: str, expected: str):
    """(CER, variant name, text) for the raw and the reordered output."""
    candidates = {"raw": text, "reordered": logical(text)}
    scored = [(cer_ws(t, expected), name, t) for name, t in candidates.items()]
    return min(scored, key=lambda item: item[0])


def ppocr_fixture(engine, path: Path):
    """Detector boxes, both strip extents, and their recognised text."""
    img = np.asarray(Image.open(path).convert("RGB"))
    pixels = img.shape[0] * img.shape[1]

    started = time.perf_counter()
    raw = engine(str(path), use_det=True, use_cls=False)
    det_ms = (time.perf_counter() - started) * 1000
    items = extract(raw)
    bands = group_lines(items)

    det_lines, ink_lines, band_rows = [], [], []
    for band in bands:
        if any(b[0] is None for b in band["items"]):
            continue
        det = det_extent(band)
        ink = ink_extent(img, det[1], det[3]) or det
        det_text = recognise_strip(crop_extent(img, det), engine)
        ink_text = recognise_strip(crop_extent(img, ink), engine)
        det_lines.append(det_text)
        ink_lines.append(ink_text)
        band_rows.append(
            {
                "y": round(float(band["cy"]), 1),
                "det_extent": [round(v, 1) for v in det],
                "ink_extent": [round(v, 1) for v in ink],
                "det_width": round(det[2] - det[0], 1),
                "ink_width": round(ink[2] - ink[0], 1),
                "fragments": [
                    {
                        "x": round(bbox_of(b[0])[0], 1),
                        "w": round(bbox_of(b[0])[2] - bbox_of(b[0])[0], 1),
                        "t": b[1],
                        "score": round(float(b[2]), 3),
                    }
                    for b in band["items"]
                ],
                "det_text": det_text,
                "ink_text": ink_text,
            }
        )
    return {
        "img": img,
        "pixels": pixels,
        "det_ms": det_ms,
        "fragments": len(items),
        "bands": band_rows,
        "det_text": "\n".join(det_lines),
        "ink_text": "\n".join(ink_lines),
    }


def tesseract_fixture(path: Path):
    """Best Tesseract output over two page-segmentation modes, with its time."""
    tries = {}
    for psm in (6, 3):
        started = time.perf_counter()
        proc = subprocess.run(
            ["tesseract", str(path), "stdout", "-l", "ara+eng", "--psm", str(psm)],
            capture_output=True,
            text=True,
        )
        ms = (time.perf_counter() - started) * 1000
        if proc.returncode != 0:
            tries[psm] = {"text": "", "ms": ms, "error": proc.stderr.strip()[:200]}
            continue
        tries[psm] = {"text": proc.stdout, "ms": ms, "error": None}
    return tries


def tesseract_sizes():
    sizes = {}
    roots = list(Path("/usr/share").glob("tesseract-ocr/*/tessdata")) + [
        Path("/usr/share/tessdata"),
        Path("/usr/local/share/tessdata"),
    ]
    for root in roots:
        for name in ("ara", "eng"):
            file = root / f"{name}.traineddata"
            if file.is_file():
                sizes[f"tesseract {name}"] = file.stat().st_size
    return sizes


def ppocr_sizes():
    root = os.environ.get("OCR_MODEL_DIR") or str(Path.home() / ".cache" / "rapidocr-models")
    sizes = {}
    for path in Path(root).rglob("*.onnx"):
        if path.name.startswith(("arabic_", "ch_PP-OCRv5_det", "en_PP-OCRv5")):
            sizes[path.name] = path.stat().st_size
    return sizes


def mb(size: int) -> str:
    return f"{size / 1048576:.1f} MB"


def emit(title: str, text: str, level: str = "notice") -> None:
    """Publish a table as a GitHub annotation (readable without the job log).

    Each annotation is cut at 4096 bytes by GitHub, so the tables are trimmed
    here first; the full data stays in out/bakeoff.json.
    """
    escaped = text[:3800].replace("%", "%25").replace("\r", "").replace("\n", "%0A")
    print(f"::{level} title={title}::{escaped}")


def main() -> int:
    spec = json.loads(EXPECTED.read_text(encoding="utf-8"))

    if shutil.which("tesseract") is None:
        print("FATAL: tesseract is not installed (apt-get install tesseract-ocr tesseract-ocr-ara tesseract-ocr-eng)")
        return 1

    from rapidocr import RapidOCR
    from rapidocr.utils.typings import ModelType, OCRVersion

    params = {
        "Det.lang_type": "ch",
        "Det.ocr_version": OCRVersion.PPOCRV5,
        "Det.model_type": ModelType.MOBILE,
        "Rec.lang_type": "arabic",
        "Rec.ocr_version": OCRVersion.PPOCRV5,
        "Rec.model_type": ModelType.MOBILE,
        "Global.use_cls": False,
        "Global.log_level": "warning",
        "Rec.rec_keys_path": str(DICT_PATH),
    }
    model_dir = os.environ.get("OCR_MODEL_DIR")
    if model_dir:
        params["Global.model_root_dir"] = model_dir
    engine = RapidOCR(params=params)

    version = subprocess.run(["tesseract", "--version"], capture_output=True, text=True).stdout
    print("== Pre-Phase-4 OCR engine bake-off ==")
    print(f"PP-OCR : det=ch_PP-OCRv5_det_mobile rec=arabic_PP-OCRv5_rec_mobile (dict {DICT_PATH.name})")
    print(f"Tessera: {' '.join(version.split())[:100]} (-l ara+eng)")
    print()

    results = {}
    for name, item in spec.items():
        expected = "\n".join(item.get("lines") or [item["text"]])
        path = FIXTURES / f"{name}.png"
        pp = ppocr_fixture(engine, path)
        tess = tesseract_fixture(path)

        tess_best_psm, tess_best_cer = None, None
        for psm, data in tess.items():
            score = cer_ws(data["text"], expected)
            data["cer"] = score
            if tess_best_cer is None or score < tess_best_cer:
                tess_best_psm, tess_best_cer = psm, score

        det_cer, det_variant, det_text = best_of_variants(pp["det_text"], expected)
        ink_cer, ink_variant, ink_text = best_of_variants(pp["ink_text"], expected)
        row = {
            "expected": item.get("lines") or [item["text"]],
            "note": item.get("note"),
            "ppocr": {
                "det_text": det_text,
                "ink_text": ink_text,
                "cer_det": det_cer,
                "cer_ink": ink_cer,
                "order": ink_variant,
                "cer_ink_raw": cer_ws(ink_text, expected, norm=False),
                "reversed_cer": reversed_cer(ink_text, expected),
                "raw_cer_ink": best_of_variants(pp["ink_text"], expected)[0],
                "det_ms": round(pp["det_ms"], 1),
                "ms_per_mp": round(pp["det_ms"] / (pp["pixels"] / 1e6), 1),
                "fragments": pp["fragments"],
                "bands": pp["bands"],
            },
            "tesseract": {
                "best_psm": tess_best_psm,
                "cer": tess_best_cer,
                "reversed_cer": reversed_cer(tess[tess_best_psm]["text"], expected),
                "ms": round(tess[tess_best_psm]["ms"], 1),
                "ms_per_mp": round(tess[tess_best_psm]["ms"] / (pp["pixels"] / 1e6), 1),
                "per_psm": {str(k): {"cer": v["cer"], "ms": round(v["ms"], 1), "text": ws(v["text"])[:400]} for k, v in tess.items()},
            },
        }
        # The app recipe recognises each line separately, so the mean absolute
        # difference between the two extents says whether the ink fix matters.
        row["strip_fix_gain"] = round(row["ppocr"]["cer_det"] - row["ppocr"]["cer_ink"], 4)
        results[name] = row

    ppocr_mean = sum(r["ppocr"]["cer_ink"] for r in results.values()) / len(results)
    tess_mean = sum(r["tesseract"]["cer"] for r in results.values()) / len(results)
    ppocr_reversed = sum(1 for r in results.values() if r["ppocr"]["reversed_cer"] < r["ppocr"]["cer_ink"] * 0.5 and r["ppocr"]["cer_ink"] > 0.25)
    tess_reversed = sum(1 for r in results.values() if r["tesseract"]["reversed_cer"] < r["tesseract"]["cer"] * 0.5 and r["tesseract"]["cer"] > 0.25)

    print("| fixture | expected | PP-OCR ink-extent | CER | det-extent CER | Tesseract | CER | better |")
    print("|---|---|---|---|---|---|---|---|")
    for name, r in results.items():
        best = "PP-OCR" if r["ppocr"]["cer_ink"] < r["tesseract"]["cer"] else "Tesseract"
        print(
            f"| {name} | {md(' / '.join(r['expected']))[:60]} "
            f"| {md(ws(r['ppocr']['ink_text']))[:40]} | {r['ppocr']['cer_ink']:.2f} "
            f"| {r['ppocr']['cer_det']:.2f} "
            f"| {md(ws(r['tesseract']['per_psm'][str(r['tesseract']['best_psm'])]['text']))[:40]} "
            f"| {r['tesseract']['cer']:.2f} | {best} |"
        )
    print()

    per_fixture = ["fixture | PP-OCR CER (ink extent) | Tesseract CER | PP-OCR text | Tesseract text"]
    for name, r in results.items():
        per_fixture.append(
            f"{name} | {r['ppocr']['cer_ink']:.2f} ({r['ppocr']['order']}) | {r['tesseract']['cer']:.2f} "
            f"| {ws(r['ppocr']['ink_text'])[:70]} "
            f"| {ws(r['tesseract']['per_psm'][str(r['tesseract']['best_psm'])]['text'])[:70]}"
        )
    emit("Bake-off: CER per fixture", "\n".join(per_fixture))

    print("== detector fragmentation and the strip-extent fix ==")
    print("| fixture | fragments | bands | ink wider than det | CER det -> ink |")
    print("|---|---|---|---|---|")
    for name, r in results.items():
        wider = sum(1 for b in r["ppocr"]["bands"] if b["ink_width"] > b["det_width"] + 1)
        print(
            f"| {name} | {r['ppocr']['fragments']} | {len(r['ppocr']['bands'])} | {wider} "
            f"| {r['ppocr']['cer_det']:.2f} -> {r['ppocr']['cer_ink']:.2f} |"
        )
    print()

    strips = ["fixture | fragments | bands | bands where ink is wider | CER det -> ink"]
    for name, r in results.items():
        wider = sum(1 for b in r["ppocr"]["bands"] if b["ink_width"] > b["det_width"] + 1)
        strips.append(
            f"{name} | {r['ppocr']['fragments']} | {len(r['ppocr']['bands'])} | {wider} "
            f"| {r['ppocr']['cer_det']:.2f} -> {r['ppocr']['cer_ink']:.2f}"
        )
    emit("Bake-off: detector fragments and the ink-extent fix", "\n".join(strips))

    pp_sizes, tess_sizes = ppocr_sizes(), tesseract_sizes()
    pp_ms = np.mean([r["ppocr"]["ms_per_mp"] for r in results.values()])
    tess_ms = np.mean([r["tesseract"]["ms_per_mp"] for r in results.values()])
    pp_size = sum(pp_sizes.values())
    tess_size = sum(tess_sizes.values())

    print("== speed and size ==")
    print(f"| engine | ms per megapixel | model size | RTL-order failures | mean CER |")
    print("|---|---|---|---|---|")
    print(f"| PP-OCRv5 (arabic) | {pp_ms:.0f} | {mb(pp_size)} | {ppocr_reversed} | {ppocr_mean:.2f} |")
    print(f"| Tesseract (ara+eng) | {tess_ms:.0f} | {mb(tess_size)} | {tess_reversed} | {tess_mean:.2f} |")
    print()

    # Decision, in the order the plan sets: CER first, ties by RTL order, then
    # by size and speed.
    winner, reason = None, ""
    if abs(ppocr_mean - tess_mean) > 0.02:
        if ppocr_mean < tess_mean:
            winner = "PP-OCRv5 (arabic rec)"
            reason = f"lower mean CER ({ppocr_mean:.2f} vs {tess_mean:.2f})"
        else:
            winner = "Tesseract (ara+eng)"
            reason = f"lower mean CER ({tess_mean:.2f} vs {ppocr_mean:.2f})"
    elif ppocr_reversed != tess_reversed:
        if ppocr_reversed < tess_reversed:
            winner = "PP-OCRv5 (arabic rec)"
            reason = f"CER within 0.02, fewer RTL-order failures ({ppocr_reversed} vs {tess_reversed})"
        else:
            winner = "Tesseract (ara+eng)"
            reason = f"CER within 0.02, fewer RTL-order failures ({tess_reversed} vs {ppocr_reversed})"
    else:
        pp_score = pp_size / max(pp_ms, 1)
        tess_score = tess_size / max(tess_ms, 1)
        if pp_score <= tess_score:
            winner = "PP-OCRv5 (arabic rec)"
            reason = "CER and RTL order tie; smaller size/speed ratio"
        else:
            winner = "Tesseract (ara+eng)"
            reason = "CER and RTL order tie; smaller size/speed ratio"
    print(f"VERDICT: {winner} — {reason}")
    print()
    emit(
        "Bake-off: speed, size and verdict",
        f"PP-OCRv5 (arabic rec): mean CER {ppocr_mean:.2f}, {pp_ms:.0f} ms/MP, {mb(pp_size)}, "
        f"RTL failures {ppocr_reversed}\n"
        f"Tesseract ara+eng: mean CER {tess_mean:.2f}, {tess_ms:.0f} ms/MP, {mb(tess_size)}, "
        f"RTL failures {tess_reversed}\n"
        f"VERDICT: {winner} — {reason}",
    )

    OUT_DIR.mkdir(exist_ok=True)
    payload = {
        "engine": {"ppocr": {k: str(v) for k, v in params.items()}, "tesseract": version.splitlines()[:1]},
        "fixtures": results,
        "summary": {
            "ppocr_mean_cer": round(ppocr_mean, 4),
            "tesseract_mean_cer": round(tess_mean, 4),
            "ppocr_ms_per_mp": round(float(pp_ms), 1),
            "tesseract_ms_per_mp": round(float(tess_ms), 1),
            "ppocr_model_bytes": pp_size,
            "tesseract_model_bytes": tess_size,
            "ppocr_rtl_failures": ppocr_reversed,
            "tesseract_rtl_failures": tess_reversed,
            "winner": winner,
            "reason": reason,
        },
    }
    (OUT_DIR / "bakeoff.json").write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"wrote {OUT_DIR / 'bakeoff.json'}")

    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as fh:
            fh.write("## OCR engine bake-off\n\n")
            fh.write(f"**Verdict: {winner}** — {reason}\n\n")
            fh.write("| fixture | PP-OCR CER | Tesseract CER | PP-OCR text | Tesseract text |\n|---|---|---|---|---|\n")
            for name, r in results.items():
                fh.write(
                    f"| {name} | {r['ppocr']['cer_ink']:.2f} | {r['tesseract']['cer']:.2f} "
                    f"| {md(ws(r['ppocr']['ink_text']))[:80]} "
                    f"| {md(ws(r['tesseract']['per_psm'][str(r['tesseract']['best_psm'])]['text']))[:80]} |\n"
                )
            fh.write(
                f"\nSpeed: PP-OCR {pp_ms:.0f} ms/MP, Tesseract {tess_ms:.0f} ms/MP. "
                f"Model size: PP-OCR {mb(pp_size)}, Tesseract {mb(tess_size)}.\n"
            )
    return 0


if __name__ == "__main__":
    sys.exit(main())
