#!/usr/bin/env python3
# Renders the Arabic OCR spike fixtures from expected.json (ANDROID_PLAN.md
# Phase 1b). Arabic text is shaped with arabic-reshaper + python-bidi (visual
# order) and drawn with the Amiri Naskh font (SIL OFL 1.1, see OFL.txt).
#
# The rendered PNGs are committed, so the CI spike needs no font or renderer.
#
# Usage: python3 tools/arabic-ocr-spike/render_fixtures.py

import io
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


def right(draw, xy, text, font, fill):
    """Draw one logical-order Arabic line, right-aligned at `xy`."""
    draw.text(xy, visual(text), anchor="ra", font=font, fill=fill)


def render_screenshot(lines: list[str]) -> Image.Image:
    """A phone screenshot: status bar, dark app bar, search field, cards.

    Small type, anti-aliased, with UI chrome around the text — the shape real
    OCR input has on a phone (ANDROID_PLAN.md §5 "real-looking screenshots").
    The app-bar title is part of the ground truth; the light search placeholder
    is not text the user needs back.
    """
    w, h = 1080, 1500
    img = Image.new("RGB", (w, h), "#eef0f3")
    d = ImageDraw.Draw(img)
    title_font = ImageFont.truetype(str(FONT_PATH), 40)
    row_font = ImageFont.truetype(str(FONT_PATH), 32)
    small_font = ImageFont.truetype(str(FONT_PATH), 24)

    d.rectangle([0, 0, w, 64], fill="#0b5b52")  # status bar
    right(d, (w - 40, 18), "٩:٤١", small_font, "#ffffff")
    d.rectangle([0, 64, w, 214], fill="#12766a")  # app bar
    right(d, (w - 48, 100), lines[0], title_font, "#ffffff")
    d.rounded_rectangle([48, 250, w - 48, 346], radius=48, fill="#ffffff")
    right(d, (w - 90, 274), "ابحث في ملفاتك", small_font, "#9aa0a6")

    y = 392
    for line in lines[1:]:
        d.rounded_rectangle([40, y, w - 40, y + 168], radius=28, fill="#ffffff")
        right(d, (w - 80, y + 52), line, row_font, "#1b1b1b")
        y += 188
    return img


def render_doc_photo(lines: list[str]) -> Image.Image:
    """A phone photo of a printed page: small type, uneven light, JPEG loss."""
    w, h = 1200, 1600
    img = Image.new("RGB", (w, h), "#d9d6cf")
    d = ImageDraw.Draw(img)
    d.rectangle([70, 90, w - 70, h - 90], fill="#fbfaf6")  # the page
    font = ImageFont.truetype(str(FONT_PATH), 30)
    y = 260
    for line in lines:
        right(d, (w - 120, y), line, font, "#222222")
        y += 96
    # Uneven phone-camera lighting: a soft diagonal brightness ramp.
    ramp = np.linspace(0.82, 1.0, w)[None, :, None] * np.linspace(1.0, 0.9, h)[:, None, None]
    arr = np.clip(np.asarray(img).astype(np.float32) * ramp, 0, 255).astype(np.uint8)
    img = Image.fromarray(arr).filter(ImageFilter.GaussianBlur(0.7))
    img = img.rotate(0.8, expand=True, fillcolor="#d9d6cf", resample=Image.BILINEAR)
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=52)
    buf.seek(0)
    return Image.open(buf).convert("RGB")


def main() -> None:
    spec = json.loads(EXPECTED.read_text(encoding="utf-8"))
    FIXTURES.mkdir(exist_ok=True)
    for name, item in spec.items():
        lines = item.get("lines") or [item["text"]]
        kind = item.get("kind")
        if kind == "screenshot":
            img = render_screenshot(lines)
        elif kind == "screenshot_doc":
            img = render_doc_photo(lines)
        else:
            img = render_lines(lines)
        if kind == "degraded":
            img = degrade(img)
        out = FIXTURES / f"{name}.png"
        img.save(out)
        print(f"wrote {out} ({img.width}x{img.height})")


if __name__ == "__main__":
    main()
