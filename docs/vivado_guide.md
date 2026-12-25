# Vivado 构建、IP 参数与上板指南

> **版本说明**：本指南保留早期 IP 参数基线（四块精灵 ROM、133,824 像素 issue 等）。当前版本有 8 块同步 ROM（含 Boss/飞镖，道具 ROM 为 16×4096/12 位地址）+ 1 块 HUD 组合 Boss ROM、16 个 RTL 文件和 9 遍画布 pass；最新文件清单、资源占用与构建结果以 [README](../README.md) 和 [验证记录](verification.md) 为准。

## 1. 已验证环境

| 工具 | 版本 |
|---|---|
| Vivado | v2019.1 (64-bit), SW Build 2552052 |
| 目标器件 | `xc7a100tcsg324-1`（Nexys A7-100T，XC7A100T-1CSG324C） |
| 仿真 | Icarus Verilog 12.0（开发快照 2021） |
| Python | 3.12；Pillow 13.0（仅生成素材和截图时需要） |

本工程只使用 Verilog-2001 可综合写法，Tcl 脚本只调用 2019.1/2020.2 均保留的工程命令；**本机实际验证版本为 2019.1**，2020.2 未在本机单独运行。

## 2. 一条命令完成综合、实现、生成比特流

在仓库根目录执行（若 `vivado` 不在 PATH，把命令开头换成完整路径，如 Windows 下的 `E:\vivado_com\Vivado\2019.1\bin\vivado.bat`）：

```powershell
vivado -mode batch -source vivado/build.tcl -nojournal -nolog
```

脚本依次执行：

1. 新建 `build/vivado_project/vga_game.xpr`，器件 `xc7a100tcsg324-1`。
2. 加入 `rtl/` 下 9 个源文件、`constraints/nexys_a7.xdc`，顶层 `game_top`。
3. 运行 `synth_1`，输出综合后的资源/时序报告。
4. 运行 `impl_1` 到 `write_bitstream`（布局用 `ExtraTimingOpt`，布线用 `Explore`）。
5. 报告写到 `build/reports/`，比特流复制到 **`artifacts/vga_game.bit`**，脚本打印 `==> BUILD COMPLETE` 并以 0 退出。

想用 GUI 查看：先运行上面的批处理，再在 Vivado 中打开 `build/vivado_project/vga_game.xpr`。`build.tcl` 用 `[info script]` 定位仓库根并包含批处理命令，设计为通过 `-source` 运行，不适合直接粘贴到 GUI 的 Tcl Console；如需在 GUI 里工作，请打开脚本生成的 `.xpr`。`build/` 已被 `.gitignore` 忽略，不会污染提交。

仓库已附带在本机 Vivado 2019.1 生成的比特流：[`artifacts/vga_game.bit`](../artifacts/vga_game.bit)（另有 `artifacts/SHA256SUMS.txt` 校验值）。若你修改了源码，请用脚本重新生成后再下载。

## 3. 默认需要的 IP 核数量：0 个

这是本工程的一个重要设计选择：

- `canvas_mem`、`enemy_mask_mem` 直接写成双 always 的同步双端口行为级数组，由 Vivado 自动推断为 Block RAM；
- 四个精灵 ROM 的 `.v` 文件由 COE 经脚本生成为带初值的同步 ROM 数组，显式标注 `(* rom_style = "block" *)`，Vivado 仍将它们映射到 Block RAM。

因此**不需要在 IP Catalog 中手工生成任何 IP**，打开工程即可综合。日志中 Vivado 报告了 `Detected attribute (* rom_style = "block" *)`、`Trying to map ROM ... into Block RAM`，并给出精确的 RAM 推断表（见下）。

COE 是图像的唯一权威来源：`tools/build_assets.py` 生成 COE，再由 `tools/coe_to_verilog.py` 把 COE 的每个字写成 ROM 模块的常值初始化。生成后的 `.v` 是完全自包含的，不依赖 `$readmemh` 或仿真工作目录。

### 3.1 若课程要求必须用 IP Catalog：参考配置

以下配置用于替换等价的推断块；默认工程不实例化它们。无论用哪种方式，都要保持 writer 的接口语义：**ROM 和 mask RAM 同步读延迟为 1 个时钟；画布为 1 个写端口 + 1 个读端口；所有端口使用同一个 100 MHz `clk`。**

| IP | Block Memory Generator 配置 | 地址/数据 |
|---|---|---|
| 画布 BRAM | Memory Type: **Simple Dual Port RAM**；Port A: Write Width **12**, Write Depth **120000**；Port B: Read Width **12**, Read Depth **120000**；同一时钟；Enable A/B 由 `canvas_we` / `pix_ce` 控制；读输出寄存器关闭 | 写地址 `canvas_waddr[16:0]`，写数据 `canvas_wdata[11:0]`，读地址 `canvas_raddr[16:0]`，读数据 `canvas_rdata[11:0]` |
| 敌人 owner mask | Memory Type: **Simple Dual Port RAM**；写宽 **4**/深 **120000**，读宽 **4**/深 **120000**；同一时钟；单周期读 | 写 `mask_we/mask_waddr/mask_wdata`，读 `mask_re/mask_raddr/mask_rdata` |
| 背景 ROM | Memory Type: **Single Port ROM**；Port A Width **16**, Depth **8192**；Port A Clock Enable 可用/常开；**关闭输出寄存器（保留 1 拍读延迟）**；Load Init File 选择 COE | 地址13位 `{sign,y[5:0],x[5:0]}` |
| 敌人 ROM | Single Port ROM；Width **16**, Depth **2048**；其余同上 | 地址11位 `{sign,y[4:0],x[4:0]}` |
| 玩家 ROM | Single Port ROM；Width **16**, Depth **2048**；其余同上 | 地址11位 `{sign,y[4:0],x[4:0]}` |
| 子弹 ROM | Single Port ROM；Width **16**, Depth **512**；其余同上 | 地址9位 `{sign,y[3:0],x[3:0]}` |

操作提示（Vivado 2019.1 IP Catalog → Block Memory Generator，双击 IP 修改）：

1. Basic 页选 `Simple Dual Port RAM`（画布/掩码）或 `Single Port ROM`（精灵）。
2. Port A/B 页分别填上表 Width/Depth；四个存储都用 `clk` 100 MHz。画布的 Port A 是 writer 写口，Port B 是 VGA 读口（与 `canvas_mem` 行为级标签一致）。
3. Other Options 页取消 Output Registers / Primitive Output Register（ROM/mask 读路径必须保持 1 拍），Enable 类型选 Use ENA/ENB Pin（若使用 enable 端口）。
4. ROM 的 Memory Initialization 页勾选 Load Init File，Browse 选择 `assets/coe/<name>.coe`；Radix 选 16；Validate 后应无错误。
5. 生成 IP 后写一个同端口名的 wrapper 或在 `game_top.v` 中替换对应的读/写数组代码；用 `python tools/run_sim.py` 重新确认时序对齐（特别是 ROM 读延迟）。**如果 IP 的输出寄存器使读延迟变成 2 拍，必须相应调整 writer 流水线或关闭该寄存器，否则像素会错位。**

### 3.2 实际综合得到的存储映射

Vivado 在 `Block RAM: Preliminary Mapping Report` 中给出：

| 模块内对象 | Port A（报告原文） | Port B（报告原文） | 推断结果 |
|---|---|---|---:|
| `canvas_mem_reg` | 128 K × 12 (READ_FIRST), W | 128 K × 12 (WRITE_FIRST), R | 48 × RAMB36 |
| `enemy_mask_mem_reg` | 128 K × 4 (READ_FIRST), W | 128 K × 4 (WRITE_FIRST), R | 16 × RAMB36 |
| `obj_rom_background.rom` | Single Port ROM | — | 3 × RAMB36 + 1 × RAMB18 |
| `obj_rom_enemy.rom` | Single Port ROM | — | 1 × RAMB36 |
| `obj_rom_player.rom` | Single Port ROM | — | 1 × RAMB36 |
| `obj_rom_bullet.rom` | Single Port ROM | — | 1 × RAMB18 |

合计 69 个 RAMB36 + 2 个 RAMB18，占 **70/135 Block RAM Tile = 51.85%**。画布和掩码的 120000 深度向上取整到 BRAM 的 128K 物理深度；这就是为什么逻辑上的 1.44 Mb 画布实际用 48 个 36Kb 块。

## 4. 时序与资源结果

完整最终报告保存在 [`reports/`](../reports/)：

- [`post_impl_utilization.rpt`](../reports/post_impl_utilization.rpt)
- [`post_impl_timing.rpt`](../reports/post_impl_timing.rpt)（最大延迟/建立时间）
- [`post_impl_timing_min.rpt`](../reports/post_impl_timing_min.rpt)（保持时间）
- [`post_impl_drc.rpt`](../reports/post_impl_drc.rpt)
- [`post_impl_power.rpt`](../reports/post_impl_power.rpt)
- [`post_synth_utilization.rpt`](../reports/post_synth_utilization.rpt)
- [`build_summary.txt`](../reports/build_summary.txt)

Vivado 2019.1 在 speed grade -1、100 MHz 时钟下的最终结果为：

| 指标 | 结果 |
|---|---:|
| WNS（建立） | **+0.449 ns**（MET） |
| TNS | 0.000 ns，0 failing endpoints |
| WHS（保持） | **+0.109 ns**（MET） |
| THS | 0.000 ns |
| LUT | 1269（约 2.00%） |
| FF | 705（约 0.56%） |
| Block RAM Tile | 70 / 135（51.85%） |
| DSP | 0 |
| DRC violations | 0 |

以上数值来自加入暂停/HUD/外接键盘后的最新一轮构建；`docs/verification.md` 另存有复现记录。`report_methodology` 只余两类非阻塞提示：

- `SYNTH-6`：某些 BRAM 未合并可选输出寄存器，提示可通过额外寄存器改善 BRAM 时序，不是错误，也不影响功能。
- `TIMING-18`：VGA/LED 输出端口没有设置外部输出延迟。它们接的是电阻网络 VGA DAC/LED，不是同步接收器，故有意不设板外时序；复位、5 个异步按键以及 `PS2_CLK`/`PS2_DATA` 共 8 个异步输入端已加 `set_false_path`，在 RTL 内两级同步/消抖。

## 5. 资源余量与降配方案

默认配置没有超出 XC7A100T：Block RAM 只用了 51.85%，LUT/FF 均低于 2%。因此**默认不需要降分辨率或位宽**。如果课程平台换成更小器件，或你需要给其他模块留更多 BRAM，可按以下优先级调整：

| 方案 | 画布存储 | mask 存储 | 4 个 ROM | 预计 BRAM Tile | 代价 / 修改点 |
|---|---:|---:|---:|---:|---|
| 默认 400×300 RGB444 | 48 | 16 | 6 | **70/135** | 原设计 |
| 400×300 RGB332（8 bit） | 32（128K×8） | 16 | 6 | **54/135** | 颜色从 4096 色降到 256 色；`canvas_mem` 改 8 bit，写时 `{pixel[14:11],pixel[10:7]}` 再打包 R3/G3/B2，VGA 读回用高位补低位/零扩展到 RGB444 |
| 200×150 RGB444 + 4×放大 | 12（32K×12） | 4（32K×4） | 6 | **22/135** | 显存约降到 1/4；VGA 坐标右移 2 位；所有对象坐标/速度/尺寸改为半分辨率，或把 200×150 视为逻辑坐标再映射 |
| 只去掉动画帧（每 ROM 1 帧） | 48 | 16 | 约 3.5 | 约 68/135 | 节省很小，仍可保留双帧动画，不建议 |

说明：

- **不要简单在 400×300 处改成双缓冲**。再加一份 120000×12 画布要额外 48 个 RAMB36；若 mask 也复制则额外 16 个，总需求会接近甚至达到 134/135 Tile，几乎没有布线/工程余量。本设计的单缓冲 + 只在消隐期刷写已经满足无撕裂，且留出 48% BRAM。
- 降为 200×150 时，由于深度 30000 落在 32K 物理深度内，BRAM 数量不是线性减半而是降到 1/4；这是最有效的降配方式。若保留 400×300 只降色深到 RGB332，只省 16 个 Tile，图像仍保持高分辨率。
- 如果只换 FPGA 但保留 400×300 RGB444，需确认器件至少有 70 个以上 Block RAM Tile（每个 Tile 36Kb）。XC7A100T 有 135 个，余量充足。

## 6. 引脚与板上操作

约束文件为 [`constraints/nexys_a7.xdc`](../constraints/nexys_a7.xdc)，引脚来自 Digilent Nexys A7-100T Master XDC，已固定 I/O 标准 LVCMOS33，设置 `CFGBVS VCCO`、`CONFIG_VOLTAGE 3.3`，并对异步按键/复位设了 false path。

| 功能 | Nexys A7 丝印/引脚 | 有效电平与说明 |
|---|---|---|
| 系统时钟 100 MHz | `CLK100MHZ` / E3 | `create_clock` 10 ns |
| 复位 | `CPU_RESETN` / C12 | 低有效；按一下重启到 START |
| KEY0 左移 | `BTNL` / P17 | **高有效**；按住连续左移 |
| KEY1 右移 | `BTNR` / M17 | **高有效**；按住连续右移 |
| KEY2 开火 | `BTND` / P18 | **高有效**；每次按下发一发（受冷却/池限制） |
| KEY3 开始/重开 | `BTNU` / M18 | **高有效**；START/GAME_OVER 时有效 |
| 暂停/继续 | `BTNC` / N17 | **高有效**；PLAYING 中按一次暂停，再按一次继续 |
| 外接键盘 PS/2 时钟 | `PS2_CLK` / F4 | 来自板载 USB HID Host（J5），异步输入、两级同步 |
| 外接键盘 PS/2 数据 | `PS2_DATA` / B2 | 同上 |
| VGA R[3:0] | A3, B4, C5, A4 | RGB444 高位到低位 |
| VGA G[3:0] | C6, A5, B6, A6 | RGB444 |
| VGA B[3:0] | B7, C7, D7, D8 | RGB444 |
| VGA HS / VS | B11 / B12 | 正极性，直接接 VGA 连接器 |
| LED[7:0] | H17, K15, J13, N14, R18, V17, U17, U16 | 二进制分数 |
| LED[8] / LED[9] | V16 / T15 | 键盘 A/←、D/→ 解码电平诊断 |
| LED[10] | U14 | 收到任意有效 PS/2 帧后亮约 150 ms |
| LED[11] | T16 | 暂停指示（PLAYING 且暂停时为 1） |
| LED[13:12] | V14 / V15 | START / `render_overrun` |
| LED[15:14] | V11 / V12 | GAME_OVER / PLAYING |

> 注意：外接键盘必须插在 `USB HOST`（J5），不是 PROG/UART 口。`LED[11]` 使用板载 LED11（T16），与原有状态 LED 不冲突。

模板未使用的 UART 引脚（C4=FPGA 输入 `UART_TXD_IN`，D4=FPGA 输出 `UART_RXD_OUT`）以注释形式留在 XDC 中，需要时可自行扩展。

### 上板步骤（尚未在实体板卡上执行的部分）

1. 用 USB 线连接 Nexys A7 的 PROG/UART 口到电脑并上电；VGA 显示器接到板上 VGA 口，支持 800×600@72 Hz。
2. Vivado → Flow Navigator → Open Hardware Manager → Open Target → Auto Connect；器件应识别为 `xc7a100t_0`。
3. Program Device，Bitstream 选 `artifacts/vga_game.bit`。也可用批处理：

```tcl
open_hw_manager
connect_hw_server
open_hw_target
set_property PROGRAM.FILE {artifacts/vga_game.bit} [get_hw_devices xc7a100t_0]
program_hw_devices [get_hw_devices xc7a100t_0]
```

4. 预期：显示黑屏极短时间后出现星空、底部玩家飞船与顶部 `SCORE 000`；LED13（START）亮、屏幕中央显示 `PRESS BTNU OR ENTER`。按 `BTNU` 或 `Enter` 开始，LED14 亮；`BTNL/BTNR` 左右移动，`BTND` 或 `Space/J` 发射，击中敌人后屏幕分数加 1（同时 LED[7:0] 保留二进制分数）。被敌人撞到后 LED15 亮、玩家消失、屏幕显示 `GAME OVER`；再按 `BTNU` 或 `Enter` 重开、分数清零。
5. 暂停：PLAYING 中按 `BTNC` 或键盘 `P/Esc`，屏幕中央显示 `PAUSED`、LED11 亮，场景冻结；再按同一键继续。若想读出二进制分数：LED[7:0] 中 LED0 是最低位。例如分数 5 → LED2 与 LED0 亮。
6. 外接键盘：把 USB 键盘插到板上 `USB HOST`（J5）接口；板上 USB HID host 会自动枚举并把扫描码经 F4/B2 送给 FPGA，无需另外的 USB IP 或仿真器。现场判断：按住 `A`/`D` 时 **LED8/LED9** 应分别亮；按任意键 **LED10** 应亮约 150 ms。LED8/9 亮但飞船不动时先确认游戏处于 PLAYING 且未暂停（LED11 应灭）；LED10 完全不闪时问题在 USB 键盘/接口或旧比特流。

本仓库的仿真和 Vivado 实现均已完成；实体板卡验证取决于你实际的显示器/下载线和按钮操作，交付时无法代替上板确认。若任何 VGA 同步/LED 现象与预期不同，把上板现象告诉我，我会按具体现象继续排查。
