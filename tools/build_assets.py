#!/usr/bin/env python3
"""Regenerate the complete asset chain: PNG art -> COE -> Verilog ROM modules.

Run from anywhere:
    python tools/build_assets.py

Inputs:
    tools/gen_art.py             draws assets/png/*_sheet.png
    assets/png/*_sheet.png       editable RGBA source artwork
Outputs:
    assets/coe/*.coe             canonical 16-bit RGBA4440 ROM images
    rtl/obj_rom_*.v              self-contained synthesizable ROM modules
    docs/images/sprites_preview.png

By default this script first regenerates the built-in artwork (gen_art.py),
which would overwrite hand-edited PNGs.  To use YOUR OWN artwork, replace a
*_sheet.png (vertical sheet, frame 0 above frame 1) and run with ``--skip-art``
so the existing PNGs are kept and only COE/ROM/preview outputs are rebuilt:

    python tools/build_assets.py --skip-art

You can also invoke tools/png_to_coe.py and tools/coe_to_verilog.py separately.
Dimensions are summarized below.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from PIL import Image

from coe_to_verilog import convert_coe_to_comb_verilog, convert_coe_to_verilog
from gen_art import PREVIEW_PATH, build_preview, main as generate_art
from png_to_coe import convert_png_to_coe

ROOT = Path(__file__).resolve().parent.parent

ASSETS = (
    # key, width, height, frames, module name
    ("player", 32, 32, 2, "obj_rom_player"),
    ("enemy", 32, 32, 2, "obj_rom_enemy"),
    ("bullet", 16, 16, 2, "obj_rom_bullet"),
    ("ebullet", 16, 16, 2, "obj_rom_ebullet"),
    ("powerup", 16, 16, 16, "obj_rom_powerup"),
    ("boss", 32, 32, 2, "obj_rom_boss"),
    ("dart", 16, 16, 2, "obj_rom_dart"),
    ("background", 64, 64, 2, "obj_rom_background"),
)

# HUD-only sprites need an asynchronous read in the same screen pixel cycle.
# They are generated from the same canonical COE as the synchronous canvas ROM.
COMB_ASSETS = (
    ("boss", "boss_hud_rom"),
)


def _preview_from_existing_pngs() -> None:
    """Refresh docs/images/sprites_preview.png from the current PNG sheets."""
    artwork = {}
    for key, width, height, frames, _module in ASSETS:
        with Image.open(ROOT / "assets" / "png" / f"{key}_sheet.png") as opened:
            sheet = opened.convert("RGBA")
        if sheet.size != (width, height * frames):
            raise ValueError(
                f"{key}_sheet.png must be {width}x{height * frames}, got {sheet.size[0]}x{sheet.size[1]}"
            )
        artwork[key] = [
            sheet.crop((0, index * height, width, (index + 1) * height))
            for index in range(frames)
        ]
    build_preview(artwork)
    print(f"  preview refreshed from existing PNGs -> {PREVIEW_PATH.name}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--skip-art",
        action="store_true",
        help="keep your existing assets/png/*_sheet.png and rebuild only COE/ROM/preview",
    )
    args = parser.parse_args(argv)

    if not args.skip_art:
        print("== 1/3  Generating built-in pixel art ==")
        generate_art()
    else:
        print("== 1/3  Keeping hand-edited PNGs (--skip-art); refreshing preview ==")
        _preview_from_existing_pngs()
    print("\n== 2/3  Converting PNG sheets to COE and Verilog ROMs ==")
    for key, width, height, frames, module in ASSETS:
        png = ROOT / "assets" / "png" / f"{key}_sheet.png"
        coe = ROOT / "assets" / "coe" / f"{key}.coe"
        rtl = ROOT / "rtl" / f"{module}.v"
        words = convert_png_to_coe([str(png)], coe, width, height, frames, "vertical", 128)
        convert_coe_to_verilog(coe, rtl, module)
        opaque = sum(1 for word in words if word & 0x8000)
        address_width = (len(words) - 1).bit_length()
        print(
            f"  {key:10s} {width:2d}x{height:2d} x {frames} = {len(words):5d} words "
            f"({address_width:2d}-bit address), opaque={opaque:5d} -> {coe.name}, {rtl.name}"
        )
    for key, module in COMB_ASSETS:
        coe = ROOT / "assets" / "coe" / f"{key}.coe"
        rtl = ROOT / "rtl" / f"{module}.v"
        words = convert_coe_to_comb_verilog(coe, rtl, module)
        print(f"  {key:10s} combinational HUD ROM, {len(words):5d} words -> {rtl.name}")
    print("\n== 3/3  Asset build complete ==")
    print(f"Preview: {PREVIEW_PATH.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
