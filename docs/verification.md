# 验证记录

所有验证均在本机实际执行，工具版本与命令如下。仓库不依赖云 CI；你可以按同样命令复现。

## 1. 环境

| 项目 | 实际使用 |
|---|---|
| 操作系统 | Windows |
| Python | 3.12.16（脚本另在项目外使用 Pillow 13.0.0） |
| Icarus Verilog / vvp | 12.0 (devel) s20150603-1539-g2693dd32b |
| Vivado | v2019.1 (64-bit), SW Build 2552052 |
| FPGA part | `xc7a100tcsg324-1` |

## 2. Python 素材工具链测试

```powershell
python -m unittest discover -s tools -p "test_*.py" -v
```

结果：**Ran 8 tests ... OK**。覆盖：

- RGBA4440 位域 `A[15],R[14:11],G[10:7],B[6:3],000`、alpha 阈值、低位恒 0；
- 单个纵向/横向 sprite sheet 与“每帧一个 PNG”的 `{sign,y,x}` 顺序；
- 尺寸不匹配报错；
- 仓库中 4 个 PNG sheet 与 4 个 COE 逐字一致；
- 4 个生成 ROM 模块与用 COE 重新生成的结果逐字节一致；
- 背景 8192 个像素全部 alpha=1，三类精灵都同时含透明/不透明像素，绝不出现“精灵其实完全不透明”的假碰撞测试。

## 3. Icarus Verilog RTL 回归

```powershell
python tools/run_sim.py
```

若 Icarus 不在 PATH：加 `--iverilog-dir C:\path\to\iverilog\bin`。Windows 上若报临时文件无权限，先把 `TMP`/`TEMP` 指到可写目录。完整日志位于 `build/sim/*.log`，摘要 JSON 位于 `build/sim/regression_summary.json`（本次结果也复制到 [`reports/sim/`](../reports/sim/)）。

实际结果：**5/5 PASS**。

| 测试平台 | 耗时（本机） | 检查内容与实测输出 |
|---|---:|---|
| `tb_key_debounce` | 0.08 s | 两级同步；小于 4 个采样的抖动不产生 press；一次干净按下恰好 1 个单拍 press、1 个单拍 release；复位/重复按下正常。`press pulses=3, release pulses=2` |
| `tb_vga_driver` | 4.34 s | 完整 **692,640** 像素时隙逐拍对照参考坐标：`ticks=692640 active=480000 hsync_high=79920 vsync_high=6240`；`field_falls=1`；行=2080 个 clk100、帧=1,385,280 个 clk100；每像素 RGB 与 2 倍放大后的画布数据一致；消隐期为 0；正极性同步；新增 `screen_x/screen_y` 与 active_video 同拍对齐检查通过。 |
| `tb_canvas_writer` | 10.19 s | 独立黄金模型逐像素检查全部 120,000 个 RGB + mask（不是抽样）：背景覆盖/清零；8 敌人+玩家+4 子弹+3 子弹碰撞场景的 alpha/优先级/sign；重复 owner 两次命中；包围盒重叠 160 像素但 0 个不透明重合的负例不误报。**最坏密集场景 130,248 周期 < 空白预算 137,760，余量 7,512 周期（75.12 µs）**。 |
| `tb_space_shooter_fsm` | 0.11 s | 复位/START、KEY3 开始；左右移动与 0..368 限位、双键抵消；动画面 `sign` 位；连续开火冷却（第 1 发后第 9 个逻辑拍才可发第 2 发）；4 发池满后不再新增；子弹上移/失效；敌人第 21 tick 首生、第 76 tick 第二只、逐 tick 下移、到 `top=268` 后下一 tick 离场；单杀 +1；重复 owner 两颗子弹只加 1；两个敌人 +2；玩家命中进 GAME_OVER、同时命中计分仍生效、GAME_OVER 忽略操作、START 重开清零。 |
| `tb_game_top` | 85.58 s | 使用**真实** VGA 时序、**真实** 400×300 画布、**真实** canonical COE ROM 和真实 writer/FSM；只把测试实例的消抖改成 8 拍、`FRAME_TICK_CYCLES` 改为 500,000（加速并故意让 `pending_ticks` 饱和）。按 Nexys A7 实际极性建模：BTN* 释放为 0、按下为 1。验证：首帧未完成前 VGA 黑屏；释放的 BTNL/BTNR 解码为 level 0、不会出现双方向同时为高；BTNU 开始；BTND 发射；注入对象后由真实像素管线检测子弹—敌人碰撞，分数变 1、LED 更新、两者移除、画布核心像素=0xBFF；BTNC 暂停后等待超过一个 tick 周期，确认 `paused` 期间 writer 保持 idle、`pending_ticks=0`、玩家位置/动画计数不变，LED11 与 HUD 暂停提示有效；键盘 P make/break 恢复；再用真实渲染检测玩家—敌人碰撞 → GAME_OVER/LED15；键盘 Enter 重开清空全部对象和分数；最后以 PS/2 帧注入 E0 74、A、Space 验证扩展右方向键电平、A 连续左移、开火，以及 LED8/9 方向镜像和 LED10 活动指示。全程 `render_overrun=0`。 |

`tb_game_top` 的 500,000 周期 tick 只用于缩短仿真。**真实默认参数**是 `FRAME_TICK_CYCLES=1,666,667`（100 MHz/1,666,667=59.999988 Hz），与 VGA 的 72.1876 Hz 独立；调度器按 `pending_ticks` 每场消隐最多渲染一次并提交碰撞后消费一个 tick。Icarus 全默认 60 Hz 多秒仿真没有运行（需要上亿周期，耗时不成比例）；默认参数、计数器和 60 Hz 下 `pending_ticks` 的 0/1 变化由 RTL/代码审查与加速实例的饱和压力测试覆盖，真实上板行为需按上板清单确认。

### 附加的仿真产物：真实 RTL 渲染截图

`sim/tb_capture_scene.v` 用 `canvas_writer` + 四块生成 ROM 做一次完整渲染（背景帧1、玩家、7 个敌人、2 发子弹），把画布写到 `build/sim/captured_canvas.hex`；`tools/canvas_to_png.py` 做 2× 最近邻放大得到 [`docs/images/gameplay_screenshot.png`](images/gameplay_screenshot.png)。因此 README 中的截图不是手绘概念图，而是真实 RTL 组合结果。该截图脚本不计入 5 个 pass/fail 回归。

## 4. Vivado 2019.1 综合 / 实现

```powershell
vivado -mode batch -source vivado/build.tcl -nojournal -nolog -tclargs -jobs 6
```

最终一次运行退出码为 0，日志以 `==> BUILD COMPLETE` 结束；关键报告在 [`reports/`](../reports/)，生成 [`artifacts/vga_game.bit`](../artifacts/vga_game.bit)（3,825,893 bytes，SHA-256 见 [`artifacts/SHA256SUMS.txt`](../artifacts/SHA256SUMS.txt)）。

| 项目 | 最终结果 |
|---|---|
| 器件 | `xc7a100tcsg324-1` |
| Synthesis | `synth_design Complete!` |
| Implementation → write_bitstream | `write_bitstream Complete!`，`Bitgen Completed Successfully` |
| 建立时间 | **WNS = +0.449 ns**，TNS = 0.000 ns，0 failing endpoints（4188 个端点） |
| 保持时间 | **WHS = +0.109 ns**，THS = 0.000 ns，0 failing endpoints |
| 最差路径摘要 | 建立：`u_writer/b_slot_reg[1]/C` → `enemy_mask_mem_reg_0_2/ENBWREN`，0.449 ns slack；保持：`u_writer/hit_bullets_reg[1]/C` → `hit_bullets_q_reg[1]/D`，0.109 ns slack；所有用户时序约束满足 |
| Slice LUT | 1269 / 63,400（2.00%） |
| Slice FF | 705 / 126,800（0.56%） |
| Block RAM Tile | 70 / 135（51.85%）：69 RAMB36E1 + 2 RAMB18E1 |
| DSP | 0 / 240 |
| `report_drc` | **Violations found: 0** |
| `report_methodology` | 无 Error/Critical Warning；28 条 SYNTH-6（BRAM 可选输出寄存器提示）与 30 条 TIMING-18（VGA/LED 外部 I/O 无输出延迟） |

更早一轮把 `canvas_writer.mask_raddr` 在非玩家/非子弹读周期强制为 0，切断了 `e_slot`/`b_slot` 描述符多路器到 mask BRAM 读地址的长组合路径（当时 WNS 从 +0.104 ns 提高到 +0.334 ns）。加入暂停/HUD/外接键盘、加固 PS/2 输入滤波并修正 BTN* 高有效按键极性后重新布局布线，最新结果为 WNS **+0.449 ns**、WHS **+0.109 ns**，DRC 仍为 0。

Vivado 的 `report_clock_utilization`、功耗、最小延迟等完整报告也在 `reports/`。本环境没有连接/操作实体 Nexys A7 板卡，因此没有宣称板上已完成显示验证；比特流由官方 Vivado 对确切 part 生成，等待你上板测试。

## 5. 可复现的兜底备份

项目外的 `_backups/` 保存了每个重要里程碑的 zip 快照以及最终仓库的 git bundle；即使后续覆盖工作区，也可从这些副本恢复（备份不提交到 GitHub，不包含本机路径工具）。
