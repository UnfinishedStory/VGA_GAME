#!/usr/bin/env python3
"""Compile and run all Icarus Verilog regression benches for VGA_GAME.

Usage:
    python tools/run_sim.py
    python tools/run_sim.py --test fsm
    python tools/run_sim.py --iverilog-dir C:/iverilog/bin

Requirements:
    Icarus Verilog 12 (``iverilog`` and ``vvp`` on PATH, or IVERILOG_DIR set).
    On Windows, install the official bleyer.org build. If TMP/TEMP point to a
    directory Icarus cannot write, set them to a writable folder first.

Outputs:
    build/sim/<test>.log     complete compiler/runtime output
    build/sim/regression_summary.json
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SIM_DIR = ROOT / "build" / "sim"

ROM_COMMON = [
    "rtl/obj_rom_background.v",
    "rtl/obj_rom_enemy.v",
    "rtl/obj_rom_player.v",
    "rtl/obj_rom_bullet.v",
    "rtl/obj_rom_ebullet.v",
    "rtl/obj_rom_powerup.v",
    "rtl/obj_rom_boss.v",
    "rtl/obj_rom_dart.v",
]

TESTS = [
    {
        "name": "key_debounce",
        "top": "tb_key_debounce",
        "files": ["rtl/key_debounce.v", "sim/tb_key_debounce.v"],
        "description": "synchronizer / 4-sample debounce / one-clock press and release pulses",
    },
    {
        "name": "vga_driver",
        "top": "tb_vga_driver",
        "files": ["rtl/vga_driver.v", "sim/tb_vga_driver.v"],
        "description": "one complete 692,640-pixel frame: sync, blanking, field marker, 2x zoom, RGB alignment",
    },
    {
        "name": "canvas_writer",
        "top": "tb_canvas_writer",
        "files": ROM_COMMON + ["rtl/canvas_writer.v", "sim/tb_canvas_writer.v"],
        "description": "golden 120k-pixel composite, alpha, priority, pixel-exact collisions, worst-case timing",
    },
    {
        "name": "hud_overlay",
        "top": "tb_hud_overlay",
        "files": ["rtl/boss_hud_rom.v", "rtl/hud_overlay.v", "sim/tb_hud_overlay.v"],
        "description": "HUD: 8 HP, boss bar, 3 boss lasers, 5-px dashed player laser, INV countdown, VICTORY!, complete pause ENTER prompt",
    },
    {
        "name": "space_shooter_fsm",
        "top": "tb_space_shooter_fsm",
        "files": ["rtl/space_shooter_fsm.v", "sim/tb_space_shooter_fsm.v"],
        "description": "movement, 8 HP, stackable power-ups, 5 s invincible type 7, 200-HP boss + heal-to-8, 500-point VICTORY hold, pause exit",
    },
    {
        "name": "bgm_audio",
        "top": "tb_bgm_audio",
        "files": ["rtl/bgm_audio.v", "sim/tb_bgm_audio.v"],
        "description": "microSD SPI init, CMD17 reads, ping-pong PCM, sigma-delta PWM, 90 s sector wrap",
    },
    {
        "name": "game_top",
        "top": "tb_game_top",
        "files": ROM_COMMON
        + [
            "rtl/key_debounce.v",
            "rtl/vga_driver.v",
            "rtl/space_shooter_fsm.v",
            "rtl/canvas_writer.v",
            "rtl/ps2_keyboard.v",
            "rtl/boss_hud_rom.v",
            "rtl/bgm_audio.v",
            "rtl/hud_overlay.v",
            "rtl/game_top.v",
            "sim/tb_game_top.v",
        ],
        "description": "end-to-end: black start, buttons + PS/2 keyboard, pause, HUD/score, real renderer collision, LEDs, game over, restart",
    },
]


def find_tool(name: str, explicit_dir: str | None) -> str:
    candidates: list[str] = []
    if explicit_dir:
        candidates.append(str(Path(explicit_dir) / (name + (".exe" if os.name == "nt" else ""))))
    env_dir = os.environ.get("IVERILOG_DIR")
    if env_dir:
        candidates.append(str(Path(env_dir) / (name + (".exe" if os.name == "nt" else ""))))
    found = shutil.which(name)
    if found:
        candidates.append(found)
    for candidate in candidates:
        if Path(candidate).is_file():
            return candidate
    raise FileNotFoundError(
        f"Cannot find {name}. Install Icarus Verilog and put its bin directory on PATH, "
        "or pass --iverilog-dir <dir>."
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--test", action="append", default=[], help="run only tests whose name contains this text")
    parser.add_argument("--iverilog-dir", help="directory containing iverilog and vvp")
    parser.add_argument("--timeout", type=int, default=300, help="per-test runtime timeout in seconds")
    args = parser.parse_args(argv)

    try:
        iverilog = find_tool("iverilog", args.iverilog_dir)
        vvp = find_tool("vvp", args.iverilog_dir)
    except FileNotFoundError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    selected = [t for t in TESTS if not args.test or any(frag in t["name"] for frag in args.test)]
    if not selected:
        print("ERROR: no tests matched --test", file=sys.stderr)
        return 2

    SIM_DIR.mkdir(parents=True, exist_ok=True)
    results: list[dict[str, object]] = []
    any_failed = False
    print(f"Icarus: {iverilog}")
    print(f"vvp   : {vvp}")
    print(f"Logs  : {SIM_DIR}\n")

    for test in selected:
        name = str(test["name"])
        top = str(test["top"])
        out_vvp = SIM_DIR / f"{name}.vvp"
        log_path = SIM_DIR / f"{name}.log"
        compile_cmd = [
            iverilog, "-g2001", "-Wall", "-s", top, "-o", str(out_vvp),
            *[str(ROOT / rel) for rel in test["files"]],
        ]
        start = time.perf_counter()
        log_text = ""
        status = "PASS"
        detail = ""
        try:
            comp = subprocess.run(
                compile_cmd, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, errors="replace", timeout=60,
            )
            log_text += "$ iverilog ...\n" + comp.stdout
            if comp.returncode != 0:
                status, detail = "COMPILE_FAIL", f"iverilog exit {comp.returncode}"
            else:
                sim = subprocess.run(
                    [vvp, str(out_vvp)], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                    text=True, errors="replace", timeout=args.timeout,
                )
                log_text += "\n$ vvp ...\n" + sim.stdout
                if sim.returncode != 0:
                    status, detail = "RUN_FAIL", f"vvp exit {sim.returncode}"
                elif "PASS:" not in sim.stdout or "FAIL:" in sim.stdout or "FAIL @" in sim.stdout:
                    status, detail = "FAIL", "missing PASS marker or FAIL found in simulation output"
                elif sim.stdout.count("PASS:") < 1:
                    status, detail = "FAIL", "no PASS summary"
        except subprocess.TimeoutExpired:
            status, detail = "TIMEOUT", f"exceeded {args.timeout}s"
        elapsed = time.perf_counter() - start
        # Keep archived logs portable and free of machine-specific paths.
        log_text = log_text.replace(str(ROOT), "<repo>")
        log_text = log_text.replace(str(ROOT).replace("\\", "/"), "<repo>")
        log_path.write_text(log_text, encoding="utf-8")
        passed = status == "PASS"
        if not passed:
            any_failed = True
        results.append(
            {
                "name": name,
                "top": top,
                "status": status,
                "seconds": round(elapsed, 3),
                "detail": detail,
                "description": test["description"],
                "log": str(log_path.relative_to(ROOT)).replace("\\", "/"),
            }
        )
        marker = "PASS" if passed else status
        print(f"[{marker:12s}] {name:20s} {elapsed:7.2f}s  {detail}")
        for line in log_text.splitlines():
            if line.startswith("PASS:") or line.startswith("FAIL"):
                print(f"               {line}")

    summary = {
        "tool": "Icarus Verilog",
        "iverilog_binary": Path(iverilog).name,
        "overall": "FAIL" if any_failed else "PASS",
        "tests": results,
    }
    (SIM_DIR / "regression_summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(f"\nOverall: {summary['overall']} ({sum(r['status'] == 'PASS' for r in results)}/{len(results)} tests)")
    print(f"Summary: {(SIM_DIR / 'regression_summary.json').relative_to(ROOT)}")
    return 1 if any_failed else 0


if __name__ == "__main__":
    sys.exit(main())
