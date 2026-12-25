#!/usr/bin/env python3
"""Unit tests for the PNG -> COE -> Verilog asset toolchain.

Run with:
    python -m unittest discover -s tools -p "test_*.py" -v

The tests create temporary images/COE files only; they do not modify the repo.
"""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from PIL import Image

from coe_to_verilog import (
    convert_coe_to_comb_verilog,
    convert_coe_to_verilog,
    read_coe,
    render_comb_verilog,
    render_verilog,
)
from png_to_coe import (
    convert_png_to_coe,
    frames_to_words,
    load_frames,
    pixel_to_word,
)

ROOT = Path(__file__).resolve().parent.parent

SHIPPED = (
    ("player", 32, 32, 2, "obj_rom_player", 2048),
    ("enemy", 32, 32, 2, "obj_rom_enemy", 2048),
    ("bullet", 16, 16, 2, "obj_rom_bullet", 512),
    ("ebullet", 16, 16, 2, "obj_rom_ebullet", 512),
    ("powerup", 16, 16, 16, "obj_rom_powerup", 4096),
    ("boss", 32, 32, 2, "obj_rom_boss", 2048),
    ("dart", 16, 16, 2, "obj_rom_dart", 512),
    ("background", 64, 64, 2, "obj_rom_background", 8192),
)


class PixelPackingTests(unittest.TestCase):
    def test_rgba4440_bit_layout(self) -> None:
        # A=1, R=A, G=C, B=E, low bits 000.
        self.assertEqual(pixel_to_word(0xAB, 0xCD, 0xEF, 0xFF), 0xD670)
        self.assertEqual(pixel_to_word(0xFF, 0xFF, 0xFF, 0x80), 0xFFF8)
        self.assertEqual(pixel_to_word(0, 0, 0, 0x80), 0x8000)

    def test_alpha_threshold_and_low_bits(self) -> None:
        self.assertEqual(pixel_to_word(255, 255, 255, 127), 0x0000)
        self.assertEqual(pixel_to_word(255, 255, 255, 128), 0xFFF8)
        for r, g, b, a in ((0, 0, 0, 0), (1, 2, 3, 200), (255, 17, 128, 128), (33, 44, 55, 254)):
            word = pixel_to_word(r, g, b, a)
            self.assertEqual(word & 0x7, 0, "low three bits must always be zero")
            if a >= 128:
                self.assertEqual(word & 0x8000, 0x8000)
                self.assertEqual((word >> 11) & 0xF, r >> 4)
                self.assertEqual((word >> 7) & 0xF, g >> 4)
                self.assertEqual((word >> 3) & 0xF, b >> 4)

    def test_frame_order_vertical_sheet(self) -> None:
        # 2x4 vertical sheet = two 2x2 frames.  Frame 0 top, frame 1 bottom.
        image = Image.new("RGBA", (2, 4), (0, 0, 0, 0))
        pixels = image.load()
        pixels[0, 0] = (0xFF, 0, 0, 0xFF)       # frame0, y0,x0 -> sign0
        pixels[1, 1] = (0, 0xFF, 0, 0xFF)       # frame0, y1,x1
        pixels[0, 2] = (0, 0, 0xFF, 0xFF)       # frame1, y0,x0 -> sign1, address 4
        pixels[1, 3] = (0xFF, 0xFF, 0xFF, 0xFF) # frame1, y1,x1 -> address 7
        with tempfile.TemporaryDirectory() as tmp:
            sheet = Path(tmp) / "sheet.png"
            coe = Path(tmp) / "out.coe"
            image.save(sheet)
            words = convert_png_to_coe([str(sheet)], coe, 2, 2, frames=2, layout="vertical")
            self.assertEqual(len(words), 8)
            self.assertEqual(words[0], 0xF800)  # opaque red: A=1, R=F
            self.assertEqual(words[1], 0x0000)
            self.assertEqual(words[3], 0x8780)  # opaque green: G=F -> bits10:7 = 0x780
            self.assertEqual(words[4], 0x8078)  # opaque blue: A=1, B=F -> bits6:3
            self.assertEqual(read_coe(coe), words)

    def test_frame_order_horizontal_and_separate_inputs(self) -> None:
        image = Image.new("RGBA", (4, 2), (0, 0, 0, 0))
        pixels = image.load()
        pixels[0, 0] = (0xFF, 0, 0, 0xFF)
        pixels[2, 0] = (0, 0, 0xFF, 0xFF)
        with tempfile.TemporaryDirectory() as tmp:
            sheet = Path(tmp) / "sheet.png"
            coe = Path(tmp) / "out.coe"
            image.save(sheet)
            hor = convert_png_to_coe([str(sheet)], coe, 2, 2, frames=2, layout="horizontal")
            self.assertEqual(hor[0], 0xF800)
            self.assertEqual(hor[4], 0x8000 | (0xF << 3))
            # Same result from two separate per-frame PNGs.
            for index in range(2):
                crop = image.crop((index * 2, 0, index * 2 + 2, 2))
                crop.save(Path(tmp) / f"f{index}.png")
            sep = convert_png_to_coe(
                [str(Path(tmp) / "f0.png"), str(Path(tmp) / "f1.png")],
                coe, 2, 2, frames=2,
            )
            self.assertEqual(sep, hor)

    def test_bad_dimensions_raise(self) -> None:
        image = Image.new("RGBA", (10, 10), (0, 0, 0, 0))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "bad.png"
            image.save(path)
            with self.assertRaises(ValueError):
                load_frames([str(path)], 32, 32, 2, "vertical")
            with self.assertRaises(ValueError):
                load_frames([str(path)], 10, 10, 2, "sideways")


class ShippedAssetTests(unittest.TestCase):
    def test_png_and_coe_are_in_sync(self) -> None:
        for key, width, height, frames, _module, depth in SHIPPED:
            with self.subTest(asset=key):
                png = ROOT / "assets" / "png" / f"{key}_sheet.png"
                coe = ROOT / "assets" / "coe" / f"{key}.coe"
                words = read_coe(coe)
                expected = frames_to_words(load_frames([str(png)], width, height, frames, "vertical"))
                self.assertEqual(len(words), depth)
                self.assertEqual(words, expected)
                self.assertTrue(all((word & 0x7) == 0 for word in words))
                opaque = sum(1 for word in words if word & 0x8000)
                self.assertGreater(opaque, 0)
                if key == "background":
                    self.assertEqual(opaque, depth, "background tile must be fully opaque")
                else:
                    self.assertLess(opaque, depth, "sprites must contain transparent pixels")

    def test_generated_rom_modules_are_current(self) -> None:
        for key, _width, _height, _frames, module, depth in SHIPPED:
            with self.subTest(asset=key):
                coe = ROOT / "assets" / "coe" / f"{key}.coe"
                rtl = ROOT / "rtl" / f"{module}.v"
                expected = render_verilog(read_coe(coe), module, f"{key}.coe")
                self.assertEqual(rtl.read_text(encoding="ascii"), expected)
                with tempfile.TemporaryDirectory() as tmp:
                    out = Path(tmp) / f"{module}.v"
                    convert_coe_to_verilog(coe, out, module)
                    self.assertEqual(out.read_text(encoding="ascii"), expected)
                self.assertIn("rom_style = \"block\"", expected)
                self.assertIn("always @(posedge clk)", expected)
                # One initializer per word plus the synchronous read expression.
                self.assertEqual(expected.count("rom["), depth + 1)
        # The HUD boss sprite is generated from the same COE in asynchronous
        # form so it can be looked up in the current screen pixel cycle.
        coe = ROOT / "assets" / "coe" / "boss.coe"
        expected = render_comb_verilog(read_coe(coe), "boss_hud_rom", "boss.coe")
        rtl = ROOT / "rtl" / "boss_hud_rom.v"
        self.assertEqual(rtl.read_text(encoding="ascii"), expected)
        self.assertIn("always @(*)", expected)
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "boss_hud_rom.v"
            convert_coe_to_comb_verilog(coe, out, "boss_hud_rom")
            self.assertEqual(out.read_text(encoding="ascii"), expected)

    def test_rom_corner_words_and_address_width(self) -> None:
        words = read_coe(ROOT / "assets" / "coe" / "bullet.coe")
        source = render_verilog(words, "obj_rom_bullet", "bullet.coe")
        self.assertIn("input  wire [8:0]  addr", source)
        self.assertIn(f"rom[0] = 16'h{words[0]:04X};", source)
        self.assertIn(f"rom[{len(words) - 1}] = 16'h{words[-1]:04X};", source)


if __name__ == "__main__":
    unittest.main(verbosity=2)
