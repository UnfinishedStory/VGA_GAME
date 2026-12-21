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

To use your own artwork, replace a *_sheet.png (vertical sheet, frame 0 above
frame 1) and run this script again, or invoke tools/png_to_coe.py and
tools/coe_to_verilog.py separately.  Dimensions are summarized below.
"""

from __future__ import annotations

import sys
from pathlib import Path

from coe_to_verilog import convert_coe_to_verilog
from gen_art import PREVIEW_PATH, main as generate_art
from png_to_coe import convert_png_to_coe

ROOT = Path(__file__).resolve().parent.parent

ASSETS = (
    # key, width, height, frames, module name
    ("player", 32, 32, 2, "obj_rom_player"),
    ("enemy", 32, 32, 2, "obj_rom_enemy"),
    ("bullet", 16, 16, 2, "obj_rom_bullet"),
    ("background", 64, 64, 2, "obj_rom_background"),
)


def main() -> int:
    print("== 1/3  Generating pixel art ==")
    generate_art()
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
    print("\n== 3/3  Asset build complete ==")
    print(f"Preview: {PREVIEW_PATH.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
