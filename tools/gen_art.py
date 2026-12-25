#!/usr/bin/env python3
"""Generate the original pixel-art PNG sprite sheets for VGA_GAME.

Everything is drawn procedurally with Pillow, so the artwork is reproducible
and has no third-party licensing obligations.  The script writes:

    assets/png/player_sheet.png      32 x 64  (2 frames, vertical)
    assets/png/enemy_sheet.png       32 x 64  (2 frames, vertical)
    assets/png/bullet_sheet.png      16 x 32  (2 frames, vertical)
    assets/png/ebullet_sheet.png     16 x 32  (2 frames, vertical)
    assets/png/powerup_sheet.png     16 x 256 (16 frames = 8 slots x 2 frames, vertical)
    assets/png/boss_sheet.png        32 x 64  (2 frames, vertical)
    assets/png/dart_sheet.png        16 x 32  (2 frames, vertical)
    assets/png/background_sheet.png  64 x 128 (2 frames, vertical)
    docs/images/sprites_preview.png  contact sheet for documentation

All colours are selected on the RGB444 grid and expanded to 8 bits with
``nibble * 17`` so converting the PNG back to RGB444 is lossless.
"""

from __future__ import annotations

import math
import random
from pathlib import Path
from typing import Iterable, Sequence

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
PNG_DIR = ROOT / "assets" / "png"
PREVIEW_PATH = ROOT / "docs" / "images" / "sprites_preview.png"


def rgba(r: int, g: int, b: int, a: int = 255) -> tuple[int, int, int, int]:
    """RGB444 nibbles -> 8-bit RGBA (exact for the canvas format)."""
    return (r * 17, g * 17, b * 17, a)


CLEAR = (0, 0, 0, 0)


# ---------------------------------------------------------------------------
# Player: cyan/blue interceptor, two thruster frames.
# ---------------------------------------------------------------------------
def draw_player(frame: int) -> Image.Image:
    image = Image.new("RGBA", (32, 32), CLEAR)
    d = ImageDraw.Draw(image)

    white = rgba(15, 15, 15)
    ice = rgba(13, 15, 15)
    cyan = rgba(5, 14, 15)
    sky = rgba(5, 11, 14)
    blue = rgba(3, 8, 13)
    steel = rgba(4, 6, 10)
    navy = rgba(1, 3, 7)
    deep = rgba(1, 2, 4)
    purple = rgba(9, 3, 11)
    pink = rgba(15, 6, 13)
    orange = rgba(15, 7, 2)
    amber = rgba(15, 12, 4)
    yellow = rgba(15, 15, 8)
    red = rgba(15, 3, 4)

    # --- engine flames (behind hull and nozzles) ---
    if frame == 0:
        left_outer = [(9, 28), (13, 28), (13, 30), (11, 31), (10, 31)]
        right_outer = [(31 - x, y) for x, y in left_outer]
        for poly in (left_outer, right_outer):
            d.polygon(poly, fill=orange)
        d.polygon([(10, 28), (12, 28), (12, 30), (11, 30)], fill=amber)
        d.polygon([(19, 28), (21, 28), (21, 30), (20, 30)], fill=amber)
        d.line([(11, 28), (11, 30)], fill=yellow)
        d.line([(20, 28), (20, 30)], fill=yellow)
        # central smaller idle flame
        d.polygon([(15, 28), (16, 28), (16, 30), (15, 30)], fill=orange)
        d.line([(15, 29), (15, 30)], fill=amber)
    else:
        left_outer = [(10, 28), (13, 28), (12, 30), (11, 30)]
        right_outer = [(31 - x, y) for x, y in left_outer]
        for poly in (left_outer, right_outer):
            d.polygon(poly, fill=sky)
        d.line([(11, 28), (11, 29)], fill=ice)
        d.line([(12, 28), (12, 29)], fill=cyan)
        d.line([(19, 28), (19, 29)], fill=cyan)
        d.line([(20, 28), (20, 29)], fill=ice)
        d.point((15, 29), fill=sky)
        d.point((16, 29), fill=sky)

    # --- swept wings ---
    left_wing = [(12, 15), (8, 19), (4, 23), (1, 26), (3, 28), (9, 27), (11, 29), (13, 27)]
    right_wing = [(31 - x, y) for x, y in left_wing]
    d.polygon(left_wing, fill=deep)
    d.polygon(right_wing, fill=deep)

    left_panel = [(12, 17), (8, 21), (4, 24), (3, 26), (9, 25), (11, 27), (12, 25)]
    right_panel = [(31 - x, y) for x, y in left_panel]
    d.polygon(left_panel, fill=navy)
    d.polygon(right_panel, fill=navy)

    # leading-edge cyan trim + wing ribs
    d.line([(12, 15), (8, 19), (4, 23), (2, 26)], fill=blue)
    d.line([(19, 15), (23, 19), (27, 23), (29, 26)], fill=blue)
    d.line([(10, 21), (6, 23), (4, 25)], fill=blue)
    d.line([(21, 21), (25, 23), (27, 25)], fill=blue)
    d.line([(9, 25), (5, 26)], fill=steel)
    d.line([(22, 25), (26, 26)], fill=steel)
    # wing tip navigation lights
    d.point((2, 27), fill=red)
    d.point((29, 27), fill=red)
    d.point((3, 26), fill=pink)
    d.point((28, 26), fill=pink)
    # blinking wing marker
    if frame == 0:
        d.point((7, 23), fill=cyan)
        d.point((24, 23), fill=cyan)
    else:
        d.point((8, 24), fill=ice)
        d.point((23, 24), fill=ice)

    # --- fuselage ---
    hull_outer = [(15, 2), (16, 2), (19, 8), (20, 13), (21, 20), (21, 26), (20, 28), (11, 28), (10, 26), (10, 20), (11, 13), (12, 8)]
    d.polygon(hull_outer, fill=deep)
    hull_mid = [(15, 4), (16, 4), (18, 9), (19, 14), (20, 21), (19, 26), (12, 26), (11, 21), (12, 14), (13, 9)]
    d.polygon(hull_mid, fill=blue)
    hull_panel = [(15, 5), (16, 5), (17, 10), (18, 15), (18, 23), (18, 25), (13, 25), (13, 23), (13, 15), (14, 10)]
    d.polygon(hull_panel, fill=sky)
    # left highlight strip and right shadow
    d.line([(14, 5), (13, 10), (12, 15), (12, 22), (13, 25)], fill=cyan)
    d.line([(15, 5), (15, 8)], fill=ice)
    d.line([(17, 10), (18, 15), (19, 22)], fill=blue)
    d.point((15, 3), fill=ice)
    d.point((16, 3), fill=cyan)
    d.line([(14, 15), (14, 21)], fill=steel)
    d.line([(17, 16), (17, 21)], fill=steel)

    # --- cockpit canopy ---
    d.ellipse((12, 9, 19, 17), fill=deep)
    d.ellipse((13, 10, 18, 16), fill=purple)
    d.ellipse((14, 11, 17, 15), fill=pink)
    d.point((14, 11), fill=white)
    d.point((15, 11), fill=ice)
    d.point((14, 12), fill=ice)
    d.line([(16, 14), (17, 14)], fill=purple)
    d.line([(13, 16), (18, 16)], fill=blue)

    # --- engine nozzles (cover the flame roots) ---
    for x0, x1 in ((9, 13), (18, 22)):
        d.rectangle((x0, 26, x1, 28), fill=deep)
        d.rectangle((x0 + 1, 26, x1 - 1, 27), fill=steel)
        d.line([(x0 + 1, 26), (x1 - 1, 26)], fill=cyan)
        d.line([(x0 + 1, 28), (x1 - 1, 28)], fill=orange if frame == 0 else sky)
    # armored belly center
    d.polygon([(14, 26), (17, 26), (16, 28), (15, 28)], fill=navy)
    d.point((15, 26), fill=blue)

    return image


# ---------------------------------------------------------------------------
# Enemy: crimson/magenta raider with a pulsing core, facing the player.
# ---------------------------------------------------------------------------
def draw_enemy(frame: int) -> Image.Image:
    image = Image.new("RGBA", (32, 32), CLEAR)
    d = ImageDraw.Draw(image)

    white = rgba(15, 15, 12)
    maroon = rgba(4, 1, 3)
    wine = rgba(7, 1, 5)
    crimson = rgba(12, 2, 5)
    red = rgba(14, 4, 5)
    orange = rgba(15, 7, 2)
    amber = rgba(15, 11, 4)
    yellow = rgba(15, 14, 6)
    violet = rgba(4, 1, 7)
    purple = rgba(7, 2, 11)
    magenta = rgba(13, 3, 11)
    pink = rgba(15, 6, 12)
    green_dark = rgba(1, 6, 3)
    green = rgba(4, 14, 7)
    green_bright = rgba(9, 15, 8)
    cyan = rgba(5, 14, 15)

    # --- antenna / wing silhouette ---
    outline = [
        (15, 2), (16, 2), (19, 8), (25, 11), (29, 6), (31, 10), (28, 21),
        (23, 19), (22, 25), (19, 29), (16, 31), (15, 31), (12, 29), (9, 25),
        (8, 19), (3, 21), (0, 10), (2, 6), (6, 11), (12, 8),
    ]
    d.polygon(outline, fill=maroon)

    # secondary dark armor
    armor_dark = [
        (15, 5), (16, 5), (20, 11), (24, 13), (27, 10), (29, 10), (26, 19),
        (21, 17), (20, 23), (17, 28), (15, 30), (14, 28), (11, 23),
        (10, 17), (5, 19), (2, 10), (4, 10), (7, 13), (11, 11),
    ]
    d.polygon(armor_dark, fill=wine)

    # bright red upper wings
    wing_left = [(15, 6), (12, 10), (8, 13), (4, 10), (2, 9), (4, 17), (7, 19), (10, 16), (12, 14)]
    wing_right = [(31 - x, y) for x, y in wing_left]
    d.polygon(wing_left, fill=crimson)
    d.polygon(wing_right, fill=crimson)

    inner_left = [(14, 8), (12, 12), (8, 15), (6, 12), (5, 15), (8, 17), (11, 15)]
    inner_right = [(31 - x, y) for x, y in inner_left]
    d.polygon(inner_left, fill=red)
    d.polygon(inner_right, fill=red)

    # orange edges / ribs
    d.line([(15, 5), (12, 10), (8, 13), (5, 11)], fill=orange)
    d.line([(16, 5), (19, 10), (23, 13), (26, 11)], fill=orange)
    d.line([(3, 9), (4, 17), (7, 19)], fill=orange)
    d.line([(28, 9), (27, 17), (24, 19)], fill=orange)
    d.line([(10, 15), (8, 16)], fill=magenta)
    d.line([(21, 15), (23, 16)], fill=magenta)
    # horn highlights
    d.point((2, 7), fill=orange)
    d.point((29, 7), fill=orange)
    d.point((3, 8), fill=amber)
    d.point((28, 8), fill=amber)
    d.point((1, 11), fill=red)
    d.point((30, 11), fill=red)

    # --- central body ---
    body_outer = [(15, 7), (16, 7), (20, 14), (20, 23), (18, 27), (16, 30), (15, 30), (13, 27), (11, 23), (11, 14)]
    d.polygon(body_outer, fill=maroon)
    body_mid = [(15, 9), (16, 9), (19, 15), (19, 23), (17, 26), (15, 28), (14, 26), (12, 23), (12, 15)]
    d.polygon(body_mid, fill=purple)
    body_hi = [(15, 10), (16, 10), (18, 15), (18, 22), (16, 25), (15, 26), (15, 20), (14, 15)]
    d.polygon(body_hi, fill=magenta)
    d.line([(14, 23), (15, 27)], fill=crimson)
    d.line([(17, 23), (16, 27)], fill=crimson)
    d.point((15, 28), fill=orange)
    d.point((16, 28), fill=orange)
    d.point((15, 29), fill=amber)

    # --- glowing eye / core ---
    d.ellipse((10, 13, 21, 24), fill=maroon)
    d.ellipse((11, 14, 20, 23), fill=violet)
    d.ellipse((12, 15, 19, 22), fill=green_dark)
    if frame == 0:
        d.ellipse((13, 16, 18, 21), fill=green)
        d.ellipse((14, 17, 17, 20), fill=green_bright)
        d.line([(15, 17), (15, 20)], fill=green_dark)
        d.line([(16, 17), (16, 20)], fill=green_dark)
        d.point((14, 16), fill=white)
        d.point((14, 17), fill=green_bright)
    else:
        d.ellipse((13, 16, 18, 21), fill=orange)
        d.ellipse((14, 17, 17, 20), fill=amber)
        d.line([(15, 17), (15, 20)], fill=maroon)
        d.line([(16, 17), (16, 20)], fill=maroon)
        d.point((14, 16), fill=white)
        d.point((14, 17), fill=yellow)
    # eye glow spill on armor
    d.point((12, 17), fill=green_dark if frame == 0 else wine)
    d.point((19, 17), fill=green_dark if frame == 0 else wine)
    d.point((12, 20), fill=green_dark if frame == 0 else wine)
    d.point((19, 20), fill=green_dark if frame == 0 else wine)

    # --- glowing wing lamps (two-frame animation) ---
    if frame == 0:
        for x, y in ((7, 19), (8, 20), (24, 19), (23, 20)):
            d.point((x, y), fill=orange)
        d.point((8, 21), fill=amber)
        d.point((23, 21), fill=amber)
        d.point((10, 23), fill=amber)
        d.point((21, 23), fill=amber)
    else:
        for x, y in ((6, 13), (7, 14), (25, 13), (24, 14)):
            d.point((x, y), fill=yellow)
        d.point((7, 15), fill=amber)
        d.point((24, 15), fill=amber)
        d.point((10, 21), fill=orange)
        d.point((21, 21), fill=orange)

    return image


# ---------------------------------------------------------------------------
# Bullet: compact plasma bolt, two frames of pulse animation.
# ---------------------------------------------------------------------------
def draw_bullet(frame: int) -> Image.Image:
    image = Image.new("RGBA", (16, 16), CLEAR)
    d = ImageDraw.Draw(image)

    white = rgba(15, 15, 15)
    ice = rgba(11, 15, 15)
    cyan = rgba(5, 14, 15)
    sky = rgba(3, 10, 14)
    blue = rgba(2, 5, 11)
    navy = rgba(1, 2, 6)
    yellow = rgba(15, 15, 7)
    amber = rgba(15, 11, 4)
    violet = rgba(7, 3, 12)

    if frame == 0:
        # long comet with cyan sheath and white-hot core
        d.polygon([(7, 0), (8, 0), (10, 3), (11, 6), (10, 10), (8, 15), (7, 15), (5, 10), (4, 6), (5, 3)], fill=navy)
        d.polygon([(7, 1), (8, 1), (9, 3), (10, 6), (9, 10), (8, 13), (7, 13), (6, 10), (5, 6), (6, 3)], fill=sky)
        d.polygon([(7, 2), (8, 2), (9, 4), (9, 6), (8, 11), (7, 11), (6, 6), (6, 4)], fill=cyan)
        d.polygon([(7, 2), (8, 2), (8, 8), (8, 11), (7, 11), (7, 8)], fill=ice)
        d.line([(7, 3), (7, 9)], fill=white)
        d.point((8, 3), fill=white)
        d.point((7, 10), fill=cyan)
        d.point((8, 10), fill=cyan)
        d.point((6, 5), fill=sky)
        d.point((9, 5), fill=sky)
    else:
        # shorter, wider pulse with a warm amber core
        d.polygon([(6, 1), (9, 1), (11, 4), (12, 7), (10, 11), (8, 14), (7, 14), (5, 11), (3, 7), (4, 4)], fill=navy)
        d.polygon([(6, 2), (9, 2), (10, 4), (11, 7), (9, 11), (8, 12), (7, 12), (6, 11), (4, 7), (5, 4)], fill=blue)
        d.polygon([(6, 3), (9, 3), (10, 5), (10, 7), (8, 11), (7, 11), (5, 7), (5, 5)], fill=cyan)
        d.polygon([(7, 3), (8, 3), (9, 5), (9, 7), (8, 10), (7, 10), (6, 7), (6, 5)], fill=yellow)
        d.line([(7, 4), (7, 9)], fill=white)
        d.line([(8, 4), (8, 7)], fill=ice)
        d.point((8, 9), fill=amber)
        d.point((5, 7), fill=sky)
        d.point((10, 7), fill=sky)
        d.point((4, 8), fill=violet)
        d.point((11, 8), fill=violet)

    return image


# ---------------------------------------------------------------------------
# Enemy bullet: red/orange plasma bolt fired downward in hard mode.
# ---------------------------------------------------------------------------
def draw_enemy_bullet(frame: int) -> Image.Image:
    image = Image.new("RGBA", (16, 16), CLEAR)
    d = ImageDraw.Draw(image)

    white = rgba(15, 15, 12)
    maroon = rgba(4, 1, 2)
    wine = rgba(8, 1, 3)
    red = rgba(13, 2, 3)
    orange = rgba(15, 7, 2)
    amber = rgba(15, 11, 3)
    yellow = rgba(15, 14, 6)

    if frame == 0:
        # Downward-pointing comet: broad crown, white-hot core, sharp tail.
        d.polygon([(4, 0), (11, 0), (12, 3), (10, 8), (8, 13), (7, 15),
                   (6, 13), (4, 8), (2, 3)], fill=maroon)
        d.polygon([(5, 1), (10, 1), (11, 3), (9, 8), (8, 12), (7, 13),
                   (6, 12), (5, 8), (3, 3)], fill=wine)
        d.polygon([(6, 2), (9, 2), (10, 4), (8, 9), (7, 11), (6, 9),
                   (4, 4)], fill=red)
        d.polygon([(7, 2), (8, 2), (9, 4), (7, 9), (6, 4)], fill=orange)
        d.line([(7, 3), (7, 7)], fill=yellow)
        d.point((7, 9), fill=amber)
        d.point((5, 3), fill=wine)
        d.point((10, 3), fill=wine)
    else:
        # Shorter pulse with a bright white core and wider amber sheath.
        d.polygon([(5, 0), (10, 0), (12, 3), (11, 7), (9, 12), (7, 15),
                   (6, 15), (5, 12), (3, 7), (2, 3)], fill=maroon)
        d.polygon([(6, 1), (9, 1), (11, 3), (10, 7), (8, 11), (7, 12),
                   (6, 11), (4, 7), (3, 3)], fill=wine)
        d.polygon([(6, 2), (9, 2), (10, 4), (9, 7), (7, 11), (6, 9),
                   (4, 4)], fill=red)
        d.polygon([(7, 2), (8, 2), (9, 4), (8, 8), (7, 10), (6, 6),
                   (5, 4)], fill=orange)
        d.line([(7, 2), (7, 8)], fill=white)
        d.point((6, 6), fill=amber)
        d.point((8, 6), fill=amber)
        d.point((7, 11), fill=red)

    return image


# ---------------------------------------------------------------------------
# Power-up pickups: 8 badge types x 2 pulse frames.
#   0 multi-shot, 1 rapid fire, 2 heal, 3 helper, 4 shield, 5 laser, 6 dart,
#   7 invincible shield (gold shield, 5 s invulnerability).
# ---------------------------------------------------------------------------
def draw_powerup(frame: int) -> Image.Image:
    image = Image.new("RGBA", (16, 16), CLEAR)
    d = ImageDraw.Draw(image)
    ptype = frame // 2
    phase = frame % 2
    white = rgba(15, 15, 15)
    dark = rgba(1, 3, 8)

    border_colors = (
        (rgba(5, 14, 15), rgba(8, 15, 15)),    # multi: cyan
        (rgba(15, 11, 3), rgba(15, 14, 6)),    # rapid: amber
        (rgba(3, 13, 5), rgba(6, 15, 8)),      # heal: green
        (rgba(12, 4, 14), rgba(15, 7, 14)),    # helper: violet
        (rgba(2, 7, 15), rgba(4, 11, 15)),     # shield: deep blue
        (rgba(15, 4, 4), rgba(15, 8, 6)),      # laser: hot red
        (rgba(15, 9, 2), rgba(15, 12, 5)),     # dart: gold
        (rgba(15, 12, 4), rgba(15, 15, 10)),   # slot 7: invincible shield (gold)
    )
    border = border_colors[ptype][phase]
    d.rounded_rectangle([0, 0, 15, 15], radius=3, fill=dark, outline=border, width=1)

    if ptype == 0:
        # Three upward plasma lanes.
        col = rgba(5, 14, 15) if phase == 0 else rgba(9, 15, 15)
        for x in (4, 11):
            d.line([(x, 5), (x, 11)], fill=col, width=1)
            d.point((x - 1, 4), fill=col)
            d.point((x + 1, 4), fill=col)
        d.line([(7, 3), (7, 12)], fill=white, width=2)
        d.polygon([(6, 3), (8, 3), (7, 2)], fill=white)
    elif ptype == 1:
        # Lightning bolt.
        col = rgba(15, 13, 4) if phase == 0 else rgba(15, 15, 8)
        d.polygon([(9, 2), (4, 8), (7, 8), (5, 14), (12, 6), (9, 6)], fill=col)
        d.line([(8, 4), (6, 7)], fill=white)
        d.point((8, 9), fill=white)
    elif ptype == 2:
        # Medical cross.
        col = rgba(4, 14, 6) if phase == 0 else rgba(9, 15, 9)
        d.rectangle([6, 3, 9, 12], fill=col)
        d.rectangle([3, 6, 12, 9], fill=col)
        d.rectangle([7, 5, 8, 10], fill=white)
        d.rectangle([5, 7, 10, 8], fill=white)
    elif ptype == 3:
        # Tiny wingman silhouette.
        col = rgba(11, 4, 15) if phase == 0 else rgba(15, 8, 15)
        d.polygon([(7, 2), (9, 2), (12, 9), (8, 7), (8, 13), (7, 13), (7, 7), (3, 9)], fill=col)
        d.point((7, 4), fill=white)
        d.point((8, 4), fill=white)
        d.point((5, 9), fill=white)
        d.point((10, 9), fill=white)
    elif ptype == 4:
        # Shield outline.
        col = rgba(4, 10, 15) if phase == 0 else rgba(8, 14, 15)
        d.polygon([(4, 2), (11, 2), (13, 4), (12, 10), (7, 14), (3, 10), (2, 4)], fill=col)
        d.line([(5, 4), (10, 4)], fill=white)
        d.line([(6, 8), (7, 11), (9, 8)], fill=white)
    elif ptype == 5:
        # Vertical laser bar.
        col = rgba(15, 4, 4) if phase == 0 else rgba(15, 8, 6)
        d.line([(7, 2), (7, 13)], fill=col, width=2)
        d.line([(8, 2), (8, 13)], fill=col, width=2)
        d.line([(7, 3), (7, 9)], fill=white)
        d.point((7, 12), fill=white)
    elif ptype == 6:
        # Dart shard.
        col = rgba(15, 9, 2) if phase == 0 else rgba(15, 13, 6)
        d.polygon([(7, 1), (11, 8), (8, 14), (5, 9), (3, 6)], fill=col)
        d.line([(7, 3), (8, 11)], fill=white)
        d.point((6, 8), fill=white)
    else:
        # Invincible shield: gold shield with a bright four-point star.
        col = rgba(15, 13, 4) if phase == 0 else rgba(15, 15, 9)
        d.polygon([(4, 2), (11, 2), (13, 4), (12, 10), (7, 14), (3, 10), (2, 4)], fill=col)
        d.line([(5, 4), (10, 4)], fill=white)
        d.line([(7, 6), (7, 11)], fill=white)
        d.line([(5, 8), (9, 8)], fill=white)
        d.point((6, 7), fill=white)
        d.point((8, 9), fill=white)
    return image


# ---------------------------------------------------------------------------
# Boss: 32x32 armored gunship with twin cannons and a pulsing core.
# ---------------------------------------------------------------------------
def draw_boss(frame: int) -> Image.Image:
    image = Image.new("RGBA", (32, 32), CLEAR)
    d = ImageDraw.Draw(image)
    dark = rgba(3, 1, 2)
    maroon = rgba(7, 1, 3)
    crimson = rgba(12, 2, 4)
    red = rgba(15, 5, 5)
    orange = rgba(15, 9, 3)
    yellow = rgba(15, 14, 6)
    white = rgba(15, 15, 12)
    blue = rgba(2, 5, 12)
    hull = [(15, 2), (16, 2), (20, 5), (26, 8), (30, 14), (27, 22),
            (22, 20), (20, 27), (17, 30), (14, 30), (11, 27), (9, 20),
            (4, 22), (1, 14), (5, 8), (11, 5)]
    d.polygon(hull, fill=dark)
    d.polygon([(15, 4), (16, 4), (20, 7), (24, 10), (27, 14), (24, 19),
               (20, 17), (18, 24), (16, 27), (15, 27), (13, 24), (11, 17),
               (7, 19), (4, 14), (7, 10), (11, 7)], fill=maroon)
    d.polygon([(15, 6), (16, 6), (19, 9), (21, 12), (21, 15), (18, 15),
               (16, 21), (15, 21), (13, 15), (10, 15), (10, 12), (12, 9)], fill=crimson)
    d.rectangle([8, 9, 10, 15], fill=blue)
    d.rectangle([21, 9, 23, 15], fill=blue)
    d.rectangle([7, 15, 10, 16], fill=red)
    d.rectangle([21, 15, 24, 16], fill=red)
    core = orange if frame == 0 else yellow
    d.polygon([(13, 12), (18, 12), (19, 16), (16, 20), (12, 16)], fill=red)
    d.polygon([(14, 13), (17, 13), (18, 16), (16, 18), (13, 16)], fill=core)
    d.point((15, 15), fill=white)
    d.point((16, 15), fill=white)
    d.point((8, 12), fill=yellow)
    d.point((23, 12), fill=yellow)
    d.point((15, 27), fill=red)
    d.point((16, 27), fill=red)
    return image


# ---------------------------------------------------------------------------
# Dart: small seeker shard, 2 frame animation.
# ---------------------------------------------------------------------------
def draw_dart(frame: int) -> Image.Image:
    image = Image.new("RGBA", (16, 16), CLEAR)
    d = ImageDraw.Draw(image)
    gold = rgba(15, 9, 2)
    amber = rgba(15, 12, 4)
    white = rgba(15, 15, 12)
    red = rgba(12, 3, 3)
    if frame == 0:
        d.polygon([(2, 8), (6, 4), (13, 2), (11, 9), (7, 13), (5, 10)], fill=gold)
        d.polygon([(3, 8), (6, 5), (11, 4), (9, 9), (7, 11)], fill=amber)
        d.line([(6, 7), (10, 4)], fill=white)
        d.point((9, 7), fill=red)
    else:
        d.polygon([(2, 7), (7, 3), (14, 3), (10, 8), (6, 14), (4, 10)], fill=gold)
        d.polygon([(4, 7), (7, 5), (12, 5), (9, 8), (7, 11)], fill=amber)
        d.line([(6, 8), (11, 5)], fill=white)
        d.point((10, 6), fill=red)
    return image


# ---------------------------------------------------------------------------
# Background: seamless 64x64 deep-space tile with a twinkling star field.
# ---------------------------------------------------------------------------
def _star_catalogue() -> list[dict[str, object]]:
    rng = random.Random(0x5A17)
    stars: list[dict[str, object]] = []
    # Poisson-ish rejection keeps stars apart, including across tile edges.
    for _ in range(600):
        if len(stars) >= 66:
            break
        x = rng.randrange(64)
        y = rng.randrange(64)
        too_close = False
        for star in stars:
            sx, sy = int(star["x"]), int(star["y"])
            dx = min(abs(x - sx), 64 - abs(x - sx))
            dy = min(abs(y - sy), 64 - abs(y - sy))
            if dx * dx + dy * dy < 12:
                too_close = True
                break
        if too_close:
            continue
        brightness = rng.choice([1, 1, 1, 2, 2, 3])
        color = rng.choices(
            ["white", "ice", "cyan", "amber", "pink", "dim"],
            weights=[28, 22, 16, 14, 6, 14],
            k=1,
        )[0]
        phase = rng.randrange(4)
        stars.append({"x": x, "y": y, "bright": brightness, "color": color, "phase": phase})
    # A few hand-placed hero stars with four-point sparkle.
    for x, y, color, phase in ((11, 10, "cyan", 0), (48, 19, "white", 1), (29, 43, "amber", 2), (55, 52, "pink", 3)):
        stars.append({"x": x, "y": y, "bright": 4, "color": color, "phase": phase})
    return stars


def draw_background(frame: int) -> Image.Image:
    """64x64 all-opaque tile; periodic functions make opposite edges seamless."""
    r4 = [[0 for _ in range(64)] for _ in range(64)]
    g4 = [[0 for _ in range(64)] for _ in range(64)]
    b4 = [[0 for _ in range(64)] for _ in range(64)]
    phase = 0.0 if frame == 0 else 0.45
    for y in range(64):
        for x in range(64):
            u = 2.0 * math.pi * x / 64.0
            v = 2.0 * math.pi * y / 64.0
            # Two periodic nebula bands, deliberately very dark.
            n1 = 0.5 + 0.5 * math.sin(u + 0.6 * math.sin(v + phase) + v * 0.5 + phase * 0.4)
            n2 = 0.5 + 0.5 * math.sin(2.0 * v - u + 1.3 + 0.35 * math.sin(u * 2.0 - phase))
            n3 = 0.5 + 0.5 * math.cos(2.0 * u + v * 2.0 + 0.7 - phase)
            veil = max(0.0, n1 * n2 - 0.28) / 0.72
            dust = n3 * n1
            # base: near-black navy with blue/indigo clouds and a hint of magenta
            red = 1.0 + 1.4 * veil + 0.5 * dust
            green = 1.0 + 1.2 * veil + 0.6 * dust
            blue = 3.0 + 3.3 * veil + 1.3 * dust
            # Dither the fractional parts on a fixed pattern to keep gradients banded but rich.
            dither = ((x * 7 + y * 13 + (x ^ y)) & 7) / 8.0
            r4[y][x] = max(0, min(15, int(red + dither)))
            g4[y][x] = max(0, min(15, int(green + dither)))
            b4[y][x] = max(0, min(15, int(blue + dither)))

    image = Image.new("RGBA", (64, 64), rgba(1, 1, 3))
    pixels = image.load()
    for y in range(64):
        for x in range(64):
            pixels[x, y] = rgba(r4[y][x], g4[y][x], b4[y][x])
    d = ImageDraw.Draw(image)

    star_rgb = {
        "white": [(15, 15, 15), (10, 10, 13), (6, 6, 10)],
        "ice": [(11, 15, 15), (7, 11, 14), (4, 7, 10)],
        "cyan": [(6, 14, 15), (4, 9, 13), (2, 6, 10)],
        "amber": [(15, 13, 7), (11, 8, 4), (7, 5, 3)],
        "pink": [(15, 7, 12), (10, 4, 9), (6, 2, 6)],
        "dim": [(6, 7, 11), (4, 5, 8), (3, 3, 6)],
    }
    for index, star in enumerate(_star_catalogue()):
        x, y = int(star["x"]), int(star["y"])
        bright = int(star["bright"])
        color = str(star["color"])
        phase_index = (int(star["phase"]) + frame) & 3
        twinkle = not (phase_index == 0 and bright >= 2)
        rgb_list = star_rgb[color]
        if bright >= 4:
            # hero star: cross sparkle, twinkle between two brightness levels
            hot = rgb_list[0 if frame == 0 else 1]
            arm = rgb_list[1 if frame == 0 else 0]
            pixels[x, y] = rgba(*hot)
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                pixels[(x + dx) & 63, (y + dy) & 63] = rgba(*arm)
            if frame == 0:
                for dx, dy in ((1, 1), (-1, 1), (1, -1), (-1, -1)):
                    pixels[(x + dx) & 63, (y + dy) & 63] = rgba(*rgb_list[2])
        elif bright >= 2:
            pixels[x, y] = rgba(*rgb_list[0 if twinkle else 1])
            if twinkle:
                for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                    gx, gy = (x + dx) & 63, (y + dy) & 63
                    if bright >= 3:
                        pixels[gx, gy] = rgba(*rgb_list[2])
            else:
                pixels[(x + 1) & 63, y] = rgba(*rgb_list[2])
                pixels[(x - 1) & 63, y] = rgba(*rgb_list[2])
        else:
            pixels[x, y] = rgba(*rgb_list[0 if twinkle else 1])
            if frame == 1 and twinkle:
                pixels[(x + 1) & 63, (y + 1) & 63] = rgba(*rgb_list[2])
    return image


def _stack_vertical(frames: Sequence[Image.Image]) -> Image.Image:
    width, height = frames[0].size
    sheet = Image.new("RGBA", (width, height * len(frames)), CLEAR)
    for index, frame in enumerate(frames):
        sheet.alpha_composite(frame, (0, index * height))
    return sheet


def _font(size: int) -> ImageFont.ImageFont:
    for name in ("consola.ttf", "DejaVuSansMono.ttf", "LiberationMono-Regular.ttf"):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            continue
    return ImageFont.load_default()


def build_preview(assets: dict[str, Sequence[Image.Image]]) -> None:
    """Create a labelled, enlarged contact sheet on a dark card background."""
    PREVIEW_PATH.parent.mkdir(parents=True, exist_ok=True)
    width, height = 1280, 500
    canvas = Image.new("RGB", (width, height), (7, 10, 22))
    d = ImageDraw.Draw(canvas)
    title_font = _font(24)
    label_font = _font(15)
    small_font = _font(13)
    d.text((28, 20), "VGA_GAME / RGBA4440 sprite ROMs", font=title_font, fill=(232, 240, 255))
    d.text((28, 54), "PNG -> COE -> generated Verilog ROM    alpha=1 pixels only are composited", font=small_font, fill=(132, 155, 196))

    # Player and enemy: two frames side by side, enlarged 5x.
    def paste_scaled(image: Image.Image, x: int, y: int, scale: int) -> None:
        enlarged = image.resize((image.width * scale, image.height * scale), Image.Resampling.NEAREST)
        canvas.paste(enlarged, (x, y), enlarged)

    d.rounded_rectangle((28, 92, 380, 470), radius=12, fill=(13, 18, 37), outline=(35, 50, 82))
    d.text((44, 104), "PLAYER  /  32 x 32 x 2", font=label_font, fill=(98, 224, 240))
    paste_scaled(assets["player"][0], 50, 140, 5)
    paste_scaled(assets["player"][1], 214, 140, 5)
    d.text((92, 315), "sign = 0", font=label_font, fill=(170, 186, 215))
    d.text((256, 315), "sign = 1", font=label_font, fill=(170, 186, 215))
    d.text((44, 410), "cyan interceptor / twin thrusters", font=small_font, fill=(125, 148, 190))
    d.text((44, 434), "32x32; addr = {sign, y[4:0], x[4:0]}", font=small_font, fill=(104, 126, 169))

    d.rounded_rectangle((396, 92, 748, 470), radius=12, fill=(20, 12, 30), outline=(72, 38, 76))
    d.text((412, 104), "ENEMY  /  32 x 32 x 2", font=label_font, fill=(255, 124, 124))
    paste_scaled(assets["enemy"][0], 418, 140, 5)
    paste_scaled(assets["enemy"][1], 582, 140, 5)
    d.text((460, 315), "sign = 0", font=label_font, fill=(170, 186, 215))
    d.text((624, 315), "sign = 1", font=label_font, fill=(170, 186, 215))
    d.text((412, 410), "crimson raider / pulsing core", font=small_font, fill=(190, 140, 159))
    d.text((412, 434), "32x32; addr = {sign, y[4:0], x[4:0]}", font=small_font, fill=(152, 111, 134))

    d.rounded_rectangle((764, 92, 1252, 245), radius=12, fill=(11, 25, 35), outline=(35, 81, 95))
    d.text((780, 104), "BULLET  /  16 x 16 x 2", font=label_font, fill=(255, 225, 104))
    paste_scaled(assets["bullet"][0], 794, 138, 5)
    paste_scaled(assets["bullet"][1], 932, 138, 5)
    d.text((1090, 138), "addr =", font=small_font, fill=(171, 196, 209))
    d.text((1090, 158), "{sign, y[3:0], x[3:0]}", font=small_font, fill=(171, 196, 209))
    d.text((1090, 184), "512 x 16-bit words", font=small_font, fill=(108, 144, 160))
    d.text((1090, 206), "2 frames, 1-clock read", font=small_font, fill=(108, 144, 160))
    d.text((794, 220), "sign = 0", font=small_font, fill=(170, 186, 215))
    d.text((932, 220), "sign = 1", font=small_font, fill=(170, 186, 215))

    d.rounded_rectangle((764, 263, 1252, 470), radius=12, fill=(9, 14, 31), outline=(39, 50, 88))
    d.text((780, 275), "BACKGROUND TILE  /  64 x 64 x 2  (seamless, opaque)", font=label_font, fill=(154, 177, 255))
    paste_scaled(assets["background"][0], 782, 312, 2)
    paste_scaled(assets["background"][1], 928, 312, 2)
    d.text((1070, 312), "Tiled across 400x300", font=small_font, fill=(160, 180, 220))
    d.text((1070, 334), "addr = {sign, y[5:0], x[5:0]}", font=small_font, fill=(160, 180, 220))
    d.text((1070, 356), "8192 x 16-bit words", font=small_font, fill=(114, 140, 181))
    d.text((1070, 384), "RGB444 opaque + alpha=1", font=small_font, fill=(114, 140, 181))
    d.text((1070, 410), "2 frames: twinkle + drift", font=small_font, fill=(114, 140, 181))
    d.text((1070, 436), "Drawn first, covers canvas", font=small_font, fill=(114, 140, 181))
    PREVIEW_PATH.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(PREVIEW_PATH)


def main() -> int:
    PNG_DIR.mkdir(parents=True, exist_ok=True)
    assets: dict[str, list[Image.Image]] = {
        "player": [draw_player(0), draw_player(1)],
        "enemy": [draw_enemy(0), draw_enemy(1)],
        "bullet": [draw_bullet(0), draw_bullet(1)],
        "ebullet": [draw_enemy_bullet(0), draw_enemy_bullet(1)],
        "powerup": [draw_powerup(frame) for frame in range(16)],
        "boss": [draw_boss(0), draw_boss(1)],
        "dart": [draw_dart(0), draw_dart(1)],
        "background": [draw_background(0), draw_background(1)],
    }
    for name, frames in assets.items():
        destination = PNG_DIR / f"{name}_sheet.png"
        _stack_vertical(frames).save(destination)
        print(f"Wrote {destination.relative_to(ROOT)}: {frames[0].width}x{frames[0].height * len(frames)} RGBA, {len(frames)} frames")
    build_preview(assets)
    print(f"Wrote {PREVIEW_PATH.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
