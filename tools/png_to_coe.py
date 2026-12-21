#!/usr/bin/env python3
"""Convert RGBA PNG sprite sheets to Xilinx COE ROM images.

Pixel word layout (16 bits, RGBA4440):

    bit  15    14..11   10..7   6..3   2..0
         A      R[3:0]  G[3:0]  B[3:0]  000

The canvas only stores RGB444, so the alpha channel is reduced to one bit.
Pixels whose alpha is below ``--alpha-threshold`` become 0x0000 (transparent).

COE order / ROM address order is ``{sign, y_offset, x_offset}``:
frame 0 is written first, then frame 1; within one frame pixels are written
row by row.  A single input is a sprite sheet; with ``--layout vertical``
frame 0 is at the top, with ``--layout horizontal`` it is at the left.
Alternatively pass one PNG per frame (``--frames 2 img0.png img1.png``).

Examples:
    python tools/png_to_coe.py assets/png/player_sheet.png \
        --width 32 --height 32 --frames 2 --layout vertical \
        -o assets/coe/player.coe

    python tools/png_to_coe.py frame0.png frame1.png \
        --width 16 --height 16 --frames 2 -o assets/coe/bullet.coe

Requires: Pillow (``python -m pip install pillow``).
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Iterable, Sequence

from PIL import Image


def pixel_to_word(r: int, g: int, b: int, a: int, alpha_threshold: int = 128) -> int:
    """Pack one 8-bit RGBA pixel into the 16-bit RGBA4440 word."""
    if a < alpha_threshold:
        return 0x0000
    return (
        0x8000
        | ((r >> 4) & 0xF) << 11
        | ((g >> 4) & 0xF) << 7
        | ((b >> 4) & 0xF) << 3
    )


def _frame_from_image(image: Image.Image, box: tuple[int, int, int, int]) -> list[list[tuple[int, int, int, int]]]:
    rgba = image.convert("RGBA").crop(box)
    width, height = rgba.size
    pixels = rgba.load()
    return [[pixels[x, y] for x in range(width)] for y in range(height)]


def load_frames(
    paths: Sequence[str],
    width: int,
    height: int,
    frames: int,
    layout: str,
) -> list[list[list[tuple[int, int, int, int]]]]:
    """Return frames[y][x] = (r, g, b, a), validating every input size."""
    if frames < 1:
        raise ValueError("--frames must be >= 1")
    if width < 1 or height < 1:
        raise ValueError("--width and --height must be >= 1")
    if not paths:
        raise ValueError("at least one input PNG is required")

    if len(paths) == 1:
        with Image.open(paths[0]) as opened:
            image = opened.convert("RGBA")
            if frames == 1:
                expected = (width, height)
                if image.size != expected:
                    raise ValueError(
                        f"{paths[0]}: expected {expected[0]}x{expected[1]} for one frame, "
                        f"got {image.size[0]}x{image.size[1]}"
                    )
                return [_frame_from_image(image, (0, 0, width, height))]
            if layout == "vertical":
                expected = (width, height * frames)
                if image.size != expected:
                    raise ValueError(
                        f"{paths[0]}: expected a {expected[0]}x{expected[1]} vertical sheet "
                        f"({frames} frames of {width}x{height}), got {image.size[0]}x{image.size[1]}"
                    )
                return [
                    _frame_from_image(image, (0, i * height, width, (i + 1) * height))
                    for i in range(frames)
                ]
            if layout == "horizontal":
                expected = (width * frames, height)
                if image.size != expected:
                    raise ValueError(
                        f"{paths[0]}: expected a {expected[0]}x{expected[1]} horizontal sheet "
                        f"({frames} frames of {width}x{height}), got {image.size[0]}x{image.size[1]}"
                    )
                return [
                    _frame_from_image(image, (i * width, 0, (i + 1) * width, height))
                    for i in range(frames)
                ]
            raise ValueError(f"unsupported layout: {layout}")

    if len(paths) != frames:
        raise ValueError(
            f"got {len(paths)} input PNGs but --frames={frames}; pass one sheet or exactly one PNG per frame"
        )
    result: list[list[list[tuple[int, int, int, int]]]] = []
    for path in paths:
        with Image.open(path) as opened:
            image = opened.convert("RGBA")
            if image.size != (width, height):
                raise ValueError(
                    f"{path}: expected {width}x{height}, got {image.size[0]}x{image.size[1]}"
                )
            result.append(_frame_from_image(image, (0, 0, width, height)))
    return result


def frames_to_words(
    frames: Iterable[list[list[tuple[int, int, int, int]]]],
    alpha_threshold: int = 128,
) -> list[int]:
    """Flatten frames in {sign, y, x} address order."""
    words: list[int] = []
    for frame in frames:
        for row in frame:
            for r, g, b, a in row:
                words.append(pixel_to_word(r, g, b, a, alpha_threshold))
    return words


def write_coe(words: Sequence[int], output_path: str | Path) -> None:
    """Write a 16-bit hex COE readable by Vivado's COE parser / helper tools."""
    if not words:
        raise ValueError("cannot write an empty COE")
    for index, value in enumerate(words):
        if not 0 <= value <= 0xFFFF:
            raise ValueError(f"word {index} is outside 16 bits: {value:#x}")
    output = Path(output_path)
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("w", encoding="ascii", newline="\n") as handle:
        handle.write("memory_initialization_radix=16;\n")
        handle.write("memory_initialization_vector=\n")
        for index, value in enumerate(words):
            suffix = ";" if index == len(words) - 1 else ","
            handle.write(f"{value:04X}{suffix}\n")


def convert_png_to_coe(
    paths: Sequence[str],
    output_path: str | Path,
    width: int,
    height: int,
    frames: int = 2,
    layout: str = "vertical",
    alpha_threshold: int = 128,
) -> list[int]:
    """Convenience API used by build_assets.py and tests."""
    loaded = load_frames(paths, width, height, frames, layout)
    words = frames_to_words(loaded, alpha_threshold)
    write_coe(words, output_path)
    return words


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Convert RGBA PNG(s) to a 16-bit Xilinx COE ({alpha,r,g,b,000}).",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("inputs", nargs="+", help="one sprite sheet, or one PNG per frame")
    parser.add_argument("-o", "--output", required=True, help="output .coe path")
    parser.add_argument("--width", type=int, required=True, help="frame width in pixels")
    parser.add_argument("--height", type=int, required=True, help="frame height in pixels")
    parser.add_argument("--frames", type=int, default=2, help="number of animation frames")
    parser.add_argument("--layout", choices=("vertical", "horizontal"), default="vertical",
                        help="sheet layout when one PNG is supplied for multiple frames")
    parser.add_argument("--alpha-threshold", type=int, default=128,
                        help="alpha >= threshold is opaque (1-bit alpha)")
    return parser


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    try:
        words = convert_png_to_coe(
            args.inputs,
            args.output,
            args.width,
            args.height,
            args.frames,
            args.layout,
            args.alpha_threshold,
        )
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    opaque = sum(1 for word in words if word & 0x8000)
    print(
        f"Wrote {args.output}: {len(words)} words ({args.frames} frame(s), "
        f"{args.width}x{args.height}), {opaque} opaque / {len(words) - opaque} transparent"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
