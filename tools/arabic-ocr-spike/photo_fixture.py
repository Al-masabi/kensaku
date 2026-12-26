#!/usr/bin/env python3
"""Builds the "taken with a phone" Arabic fixture used by the Android tests.

A phone camera usually writes the pixels the way the sensor saw them and puts
the rotation in EXIF `Orientation`, so a page photographed upright can be
stored sideways. This script turns one of the spike fixtures into exactly that
shape:

  * the pixels are rotated 90° counter-clockwise, and
  * EXIF `Orientation = 6` says "rotate 90° clockwise to display".

Any viewer with EXIF support shows the page upright; a reader that ignores the
tag sees sideways Arabic. The emulator test pushes the result, so a regression
in orientation handling shows up as "the photo is not searchable" rather than
as a subtle quality drop.

Usage:
    python3 tools/arabic-ocr-spike/photo_fixture.py \
        tools/arabic-ocr-spike/fixtures/multiline_rtl.png \
        ci/android/fixtures/arabic-rotated-photo.jpg

Requires Pillow (`pip install pillow`).
"""

from __future__ import annotations

import sys
from pathlib import Path

from PIL import Image

# EXIF tag 274 = Orientation; 6 = "rotate 90° clockwise to display".
EXIF_ORIENTATION_TAG = 274
ORIENTATION_ROTATE_90_CW = 6


def build(source: Path, target: Path, quality: int = 90) -> None:
    with Image.open(source) as original:
        upright = original.convert("RGB")
        # Stored pixels: what the sensor wrote, i.e. the upright page turned a
        # quarter turn counter-clockwise.
        stored = upright.transpose(Image.Transpose.ROTATE_90)

        exif = Image.Exif()
        exif[EXIF_ORIENTATION_TAG] = ORIENTATION_ROTATE_90_CW

        target.parent.mkdir(parents=True, exist_ok=True)
        stored.save(target, format="JPEG", quality=quality, exif=exif)
    print(f"{target} ({target.stat().st_size} bytes) from {source}")


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__.strip().splitlines()[0])
        print("usage: photo_fixture.py <source image> <output jpg>")
        return 2
    build(Path(argv[1]), Path(argv[2]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
