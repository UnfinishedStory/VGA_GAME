#!/usr/bin/env python3
"""Convert a 400x300 RGB444 canvas dump to the 800x600 VGA screenshot PNG.

Input hex lines are the 3-hex-digit RGB444 words (R[11:8], G[7:4], B[3:0])
written by sim/tb_capture_scene.v from the real canvas BRAM after a real
canvas_writer + COE ROM render.  Each canvas pixel becomes a 2x2 block, exactly
like the VGA driver's coordinate-right-shift magnification.

Usage:
    python tools/canvas_to_png.py \
        build/sim/captured_canvas.hex docs/images/gameplay_screenshot.png
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Sequence

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent


def read_canvas(path: str | Path) -> list[str]:
    lines = [line.strip() for line in Path(path).read_text(encoding="ascii").splitlines() if line.strip()]
    if len(lines) != 120000:
        raise ValueError(f"{path}: expected 120000 RGB444 pixels, found {len(lines)}")
    for index, line in enumerate(lines):
        if len(line) != 3:
            raise ValueError(f"{path}: pixel {index} is not three hex digits: {line!r}")
        try:
            int(line, 16)
        except ValueError as exc:
            raise ValueError(f"{path}: invalid pixel {index}: {line!r}") from exc
    return lines


def canvas_to_image(words: Sequence[str], width: int = 400, height: int = 300, scale: int = 2) -> Image.Image:
    if len(words) != width * height:
        raise ValueError("canvas word count does not match dimensions")
    image = Image.new("RGB", (width, height))
    pixels = image.load()
    for y in range(height):
        for x in range(width):
            word = int(words[y * width + x], 16)
            r = ((word >> 8) & 0xF) * 17
            g = ((word >> 4) & 0xF) * 17
            b = (word & 0xF) * 17
            pixels[x, y] = (r, g, b)
    if scale != 1:
        image = image.resize((width * scale, height * scale), Image.Resampling.NEAREST)
    return image


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("input", nargs="?", default=str(ROOT / "build" / "sim" / "captured_canvas.hex"))
    parser.add_argument("output", nargs="?", default=str(ROOT / "docs" / "images" / "gameplay_screenshot.png"))
    parser.add_argument("--scale", type=int, default=2)
    args = parser.parse_args(argv)
    try:
        words = read_canvas(args.input)
        image = canvas_to_image(words, scale=args.scale)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    out = Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)
    image.save(out)
    print(f"Wrote {out}: {image.width}x{image.height} from {len(words)} RGB444 canvas pixels")
    return 0


if __name__ == "__main__":
    sys.exit(main())
