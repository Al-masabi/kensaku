#!/usr/bin/env python3
# Renders the Arabic OCR spike fixtures from expected.json (ANDROID_PLAN.md
# Phase 1b). Arabic text is shaped with arabic-reshaper + python-bidi (visual
# order) and drawn with the Amiri Naskh font (SIL OFL 1.1, see OFL.txt).
#
# The rendered PNGs are committed, so the CI spike needs no font or renderer.
#
# Usage: python3 tools/arabic-ocr-spike/render_fixtures.py

import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont
from arabic_reshaper import reshape
from bidi.algorithm import get_display

ROOT = Path(__file__).resolve().parent
FONT_PATH = ROOT / "fonts" / "Amiri-Regular.ttf"
FIXTURES = ROOT / "fixtures"
EXPECTED = ROOT / "expected.json"

CANVAS_W = 1500
LINE_H = 110
MARGIN = 60
FONT_SIZE = 64


def visual(text: str) -> str:
    """Logical Arabic -> visual order + presentation forms for simple drawing."""
    return get_display(reshape(text))


def render_lines(lines: list[str]) -> Image.Image:
    height = MARGIN * 2 + LINE_H * len(lines)
    img = Image.new("RGB", (CANVAS_W, height), "white")
    draw = ImageDraw.Draw(img)
    font = ImageFont.truetype(str(FONT_PATH), FONT_SIZE)
    for i, line in enumerate(lines):
        # Draw right-aligned: visual-order string is rendered left-to-right,
        # anchored at the right edge so the line starts at the right margin.
        vis = visual(line)
        bbox = draw.textbbox((0, 0), vis, font=font)
        w = bbox[2] - bbox[0]
        x = CANVAS_W - MARGIN - w
        y = MARGIN + i * LINE_H - bbox[1]
        draw.text((x, y), vis, fill="black", font=font)
    return img


def degrade(img: Image.Image) -> Image.Image:
    """Simulate a phone scan of a printed page: blur, noise, skew, JPEG loss."""
    img = img.filter(ImageFilter.GaussianBlur(1.1))
    arr = np.asarray(img).astype(np.int16)
    noise = np.random.default_rng(7).normal(0, 14, arr.shape)
    arr = np.clip(arr + noise, 0, 255).astype(np.uint8)
    img = Image.fromarray(arr)
    img = img.rotate(1.6, expand=True, fillcolor="white", resample=Image.BILINEAR)
    import io

    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=38)
    buf.seek(0)
    return Image.open(buf).convert("RGB")


def main() -> None:
    spec = json.loads(EXPECTED.read_text(encoding="utf-8"))
    FIXTURES.mkdir(exist_ok=True)
    for name, item in spec.items():
        lines = item.get("lines") or [item["text"]]
        img = render_lines(lines)
        if item.get("kind") == "degraded":
            img = degrade(img)
        out = FIXTURES / f"{name}.png"
        img.save(out)
        print(f"wrote {out} ({img.width}x{img.height})")


if __name__ == "__main__":
    main()
