#!/usr/bin/env python3
"""Builds the "photo of a page across the room" Arabic fixture the Android
tests use (ANDROID_PLAN.md §5, "Phase 4 progress").

The three synthetic fixtures are flat, page-filling images, which is not what a
phone camera produces in a shop: the paper covers part of the frame, the page
sits on a cluttered desk under uneven light, the JPEG is lossy, and the letters
end up a dozen pixels tall. On that shape the page-segmentation mode and the
input size decide whether anything is read at all, so the emulator test needs a
fixture of that shape rather than another clean page.

Fixed composition (no randomness that changes with the Pillow version):

  * 2400x3200 canvas, darker than the paper, with a soft light falloff so one
    side of the page is brighter than the other;
  * the printed page from `fixtures/screenshot_doc.png` pasted at 45% of the
    canvas width, slightly rotated, so its type is ~20 px at the 2000 px the
    app hands to Tesseract;
  * JPEG quality 85, i.e. a phone photo, not a scan.

Usage:
    python3 tools/arabic-ocr-spike/photo_of_page_fixture.py \\
        tools/arabic-ocr-spike/fixtures/screenshot_doc.png \\
        ci/android/fixtures/page-across-the-room.jpg

Requires Pillow (`pip install pillow`).
"""

from __future__ import annotations

import random
import sys
from pathlib import Path

from PIL import Image, ImageEnhance, ImageFilter

CANVAS = (2400, 3200)
PAGE_WIDTH = 1080  # 45% of the canvas width
TILT_DEGREES = -3.0


def desk(canvas: tuple[int, int], seed: int = 20261226) -> Image.Image:
    """A dark, grainy surface with a light source in the top-left corner."""
    rng = random.Random(seed)
    width, height = canvas
    img = Image.new("RGB", canvas, (54, 50, 47))
    pixels = img.load()
    for y in range(height):
        for x in range(width):
            # Distance from the light in the top-left, as a smooth falloff.
            d = ((x / width) ** 2 + (y / height) ** 2) ** 0.5
            light = 1.25 - 0.7 * d
            noise = rng.randint(-9, 9)
            pixels[x, y] = (
                max(0, min(255, int(54 * light) + noise)),
                max(0, min(255, int(50 * light) + noise)),
                max(0, min(255, int(47 * light) + noise)),
            )
    return img.filter(ImageFilter.GaussianBlur(1.2))


def build(source: Path, target: Path, quality: int = 85) -> None:
    with Image.open(source) as original:
        page = original.convert("RGB")
        scale = PAGE_WIDTH / page.width
        page = page.resize((PAGE_WIDTH, int(page.height * scale)), Image.LANCZOS)
        # Uneven light and a duller page: a sheet on a counter, not a scan.
        page = ImageEnhance.Brightness(page).enhance(0.92)
        page = page.rotate(TILT_DEGREES, expand=True, fillcolor=(70, 66, 62),
                           resample=Image.BICUBIC)

        canvas = desk(CANVAS)
        x = (canvas.width - page.width) // 2 + 60
        y = (canvas.height - page.height) // 2 - 120
        canvas.paste(page, (x, y))
        canvas = canvas.filter(ImageFilter.GaussianBlur(0.4))

        target.parent.mkdir(parents=True, exist_ok=True)
        canvas.save(target, format="JPEG", quality=quality)
    print(f"{target} ({target.stat().st_size} bytes) from {source}")


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__.strip().splitlines()[0])
        print("usage: photo_of_page_fixture.py <source page> <output jpg>")
        return 2
    build(Path(argv[1]), Path(argv[2]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
