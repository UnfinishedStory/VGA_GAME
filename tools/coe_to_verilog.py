#!/usr/bin/env python3
"""Turn a 16-bit COE ROM image into a synthesizable Verilog-2001 ROM module.

The generated module has a single synchronous read port with one-clock latency:

    always @(posedge clk) dout <= rom[addr];

The ROM array is initialized from constants extracted from the COE file.  Vivado
2019.1 synthesizes this template as a Block ROM (``rom_style = "block"``); no
``$readmemh`` or runtime file access is needed during synthesis or simulation.
The COE stays the canonical image source, and this script makes the RTL
self-contained so the project builds without generating any IP cores.

Example:
    python tools/coe_to_verilog.py \
        --input assets/coe/player.coe --module obj_rom_player \
        --output rtl/obj_rom_player.v
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path
from typing import Sequence


def read_coe(path: str | Path) -> list[int]:
    """Parse the simple hex COE dialect emitted by png_to_coe.py."""
    text = Path(path).read_text(encoding="ascii")
    radix_match = re.search(r"memory_initialization_radix\s*=\s*(\d+)\s*;", text, re.IGNORECASE)
    if not radix_match:
        raise ValueError(f"{path}: missing memory_initialization_radix")
    if int(radix_match.group(1)) != 16:
        raise ValueError(f"{path}: only radix 16 is supported")
    vector_match = re.search(
        r"memory_initialization_vector\s*=\s*(.*?);",
        text,
        re.IGNORECASE | re.DOTALL,
    )
    if not vector_match:
        raise ValueError(f"{path}: missing memory_initialization_vector")
    tokens = [token.strip() for token in vector_match.group(1).split(",")]
    words: list[int] = []
    for index, token in enumerate(tokens):
        if not re.fullmatch(r"[0-9a-fA-F]{1,4}", token):
            raise ValueError(f"{path}: invalid 16-bit hex word #{index}: {token!r}")
        words.append(int(token, 16))
    if not words:
        raise ValueError(f"{path}: empty memory image")
    if len(words) & (len(words) - 1):
        raise ValueError(f"{path}: word count {len(words)} is not a power of two")
    return words


def render_verilog(words: Sequence[int], module_name: str, coe_name: str) -> str:
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", module_name):
        raise ValueError(f"invalid Verilog module name: {module_name!r}")
    depth = len(words)
    address_width = (depth - 1).bit_length()
    lines = [
        "// -----------------------------------------------------------------------------",
        "// AUTO-GENERATED FILE - DO NOT EDIT MANUALLY.",
        f"// Source : assets/coe/{coe_name}",
        f"// Generate: python tools/coe_to_verilog.py --input assets/coe/{coe_name} \\",
        f"//              --module {module_name} --output rtl/{module_name}.v",
        "// Contents: 16-bit RGBA4440 words, address = {sign, y_offset, x_offset}.",
        "// Tool     : tools/coe_to_verilog.py (Vivado 2019.1 synthesizable ROM template).",
        "// -----------------------------------------------------------------------------",
        "`timescale 1ns / 1ps",
        "",
        f"module {module_name} (",
        "    input  wire         clk,",
        f"    input  wire [{address_width - 1}:0]  addr,",
        "    output reg  [15:0]  dout",
        ");",
        f"    localparam integer DEPTH = {depth};",
        "",
        "    // ROM contents originate from the COE file; all bits are fixed constants.",
        "    // This one-clock registered read is inferred as a Block ROM by Vivado.",
        '    (* rom_style = "block" *) reg [15:0] rom [0:DEPTH-1];',
        "",
        "    initial begin",
    ]
    for index, word in enumerate(words):
        lines.append(f"        rom[{index}] = 16'h{word:04X};")
    lines += [
        "    end",
        "",
        "    // Sequential logic: synchronous ROM read; data is valid one clock after addr.",
        "    always @(posedge clk) begin",
        "        dout <= rom[addr];",
        "    end",
        "endmodule",
        "",
    ]
    return "\n".join(lines)


def render_comb_verilog(words: Sequence[int], module_name: str, coe_name: str) -> str:
    """Render a transparent combinational LUT-ROM variant.

    The HUD needs a screen-space sprite lookup in the same pixel cycle.  A
    combinational read cannot use Block RAM, so Vivado maps this small image
    into distributed logic instead; it is only used for the boss overlay.
    """
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", module_name):
        raise ValueError(f"invalid Verilog module name: {module_name!r}")
    depth = len(words)
    address_width = (depth - 1).bit_length()
    lines = [
        "// -----------------------------------------------------------------------------",
        "// AUTO-GENERATED FILE - DO NOT EDIT MANUALLY.",
        f"// Source : assets/coe/{coe_name}",
        f"// Generate: python tools/coe_to_verilog.py --comb --input assets/coe/{coe_name} \\",
        f"//              --module {module_name} --output rtl/{module_name}.v",
        "// Contents: 16-bit RGBA4440 words, address = {sign, y_offset, x_offset}.",
        "// Tool     : tools/coe_to_verilog.py (combinational HUD LUT-ROM variant).",
        "// -----------------------------------------------------------------------------",
        "`timescale 1ns / 1ps",
        "",
        f"module {module_name} (",
        f"    input  wire [{address_width - 1}:0]  addr,",
        "    output reg  [15:0]  dout",
        ");",
        f"    localparam integer DEPTH = {depth};",
        "",
        "    // ROM contents originate from the COE file; all bits are fixed constants.",
        "    // The asynchronous read keeps the HUD pixel path aligned with screen_x/y.",
        "    reg [15:0] rom [0:DEPTH-1];",
        "",
        "    initial begin",
    ]
    for index, word in enumerate(words):
        lines.append(f"        rom[{index}] = 16'h{word:04X};")
    lines += [
        "    end",
        "",
        "    always @(*) begin",
        "        dout = rom[addr];",
        "    end",
        "endmodule",
        "",
    ]
    return "\n".join(lines)


def convert_coe_to_verilog(
    input_path: str | Path,
    output_path: str | Path,
    module_name: str,
) -> list[int]:
    words = read_coe(input_path)
    source = render_verilog(words, module_name, Path(input_path).name)
    output = Path(output_path)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(source, encoding="ascii", newline="\n")
    return words


def convert_coe_to_comb_verilog(
    input_path: str | Path,
    output_path: str | Path,
    module_name: str,
) -> list[int]:
    words = read_coe(input_path)
    source = render_comb_verilog(words, module_name, Path(input_path).name)
    output = Path(output_path)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(source, encoding="ascii", newline="\n")
    return words


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Generate a synthesizable Verilog ROM module from a 16-bit hex COE file."
    )
    parser.add_argument("-i", "--input", required=True, help="input COE path")
    parser.add_argument("-o", "--output", required=True, help="output Verilog .v path")
    parser.add_argument("-m", "--module", required=True, help="Verilog module name")
    parser.add_argument(
        "--comb",
        action="store_true",
        help="emit an asynchronous LUT-ROM module for HUD screen-space lookup",
    )
    args = parser.parse_args(argv)
    try:
        if args.comb:
            words = convert_coe_to_comb_verilog(args.input, args.output, args.module)
        else:
            words = convert_coe_to_verilog(args.input, args.output, args.module)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    print(
        f"Wrote {args.output}: module {args.module}, {len(words)} x 16-bit words, "
        f"address width {(len(words) - 1).bit_length()}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
