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
- 仓库中 8 个 PNG sheet 与 8 个 COE 逐字一致；
- 8 个生成同步 ROM 模块 + 1 个 HUD 组合 Boss ROM 与用 COE 重新生成的结果逐字节一致；
- 背景 8192 个像素全部 alpha=1，各类精灵都同时含透明/不透明像素，绝不出现“精灵其实完全不透明”的假碰撞测试。

## 3. Icarus Verilog RTL 回归

```powershell
python tools/run_sim.py
```

若 Icarus 不在 PATH：加 `--iverilog-dir C:\path\to\iverilog\bin`。Windows 上若报临时文件无权限，先把 `TMP`/`TEMP` 指到可写目录。完整日志位于 `build/sim/*.log`，摘要 JSON 位于 `build/sim/regression_summary.json`（本次结果也复制到 [`reports/sim/`](../reports/sim/)）。

实际结果：**6/6 PASS**。

| 测试平台 | 耗时（本机） | 检查内容与实测输出 |
|---|---:|---|
| `tb_key_debounce` | 0.71 s | 两级同步；小于 4 个采样的抖动不产生 press；一次干净按下恰好 1 个单拍 press、1 个单拍 release；复位/重复按下正常。`press pulses=3, release pulses=2` |
| `tb_vga_driver` | 6.30 s | 完整 **692,640** 像素时隙逐拍对照参考坐标：`ticks=692640 active=480000 hsync_high=79920 vsync_high=6240`；`field_falls=1`；行=2080 个 clk100、帧=1,385,280 个 clk100；每像素 RGB 与 2 倍放大后的画布数据一致；消隐期为 0；正极性同步；`screen_x/screen_y` 与 active_video 同拍对齐检查通过。 |
| `tb_canvas_writer` | 35.55 s | 独立黄金模型逐像素检查全部 120,000 个 RGB + mask（不是抽样）：背景覆盖/清零；8 敌人 + Boss + 2 道具 + 玩家 + 2 帮手 + 4 飞镖 + 8 子弹 + 6 敌弹场景的 alpha/优先级/sign；重复 owner 两次命中；包围盒重叠 160 像素但 0 个不透明重合的负例不误报。**最坏密集场景（Boss 由 HUD 绘制、2 个帮手全部显示）136,402 周期 < 空白预算 137,760，余量 1,358 周期（13.58 µs）**。 |
| `tb_hud_overlay` | 0.21 s | 组合 HUD：8 HP 数字、护盾 `SH n`、Boss 血条随 200 HP 收缩、4 倍 Boss 精灵取样、3 条 Boss 激光通道；玩家激光为 5 px 宽、1 px 亮芯、3 行亮/5 行暗的青色虚线；`INV 5→4→1→隐藏` 顶部倒计时；`VICTORY!` 与 `ENTER TO MENU` 全部字符；暂停两行 `PAUSED  BTNC RESUME`、`ENTER TO MENU`；补齐 `I` 和 `!` 字形。 |
| `tb_space_shooter_fsm` | 0.47 s | 复位/START、KEY3 开始；移动与限位；开火/冷却/8 发弹池；生成、计分、玩家命中、GAME_OVER 与重开；困难模式 8 HP、敌机开火、越线扣血；永久叠加增益道具（多弹道/高攻速/回血/最多 2 个可见帮手/护盾/激光/飞镖/新 type 7 无敌护盾）；type 7 拾取后 `invincible_timer=300`（5 s@60Hz），期间敌机+敌弹和 Boss 3-HP 激光均不扣 HP、不消耗普通护盾，接触的敌机/敌弹仍清除；计时到 199→0 后，原有 2 层普通护盾继续吸收两次，第三次命中才从 HP 5→4；`drop_type_fn(7)=7`；Boss 被击杀时 HP 从 4 恢复满 8（即使同 tick 有 Boss 激光也由回满优先）；Boss 死亡仍掉落道具；499+1 分进入 VICTORY 并锁在 500 分，等待 130 tick 不自动退出；Enter/start 回到干净 START；暂停退出清空。 |
| `tb_game_top` | 276.54 s | 使用**真实** VGA 时序、**真实** 400×300 画布、**真实** canonical COE ROM、真实 writer/FSM；只把测试实例的消抖改成 8 拍、`FRAME_TICK_CYCLES` 改为 500,000（加速并故意让 `pending_ticks` 饱和）。按 Nexys A7 实际极性建模：BTN* 释放为 0、按下为 1。验证：首帧未完成前 VGA 黑屏；释放的 BTNL/BTNR 解码为 level 0、不会出现双方向同时为高；BTNU 开始；BTND 发射；注入对象后由真实像素管线检测子弹—敌人碰撞，分数变 1、LED 更新、两者移除、画布核心像素=0xBFF；BTNC 暂停后等待超过一个 tick 周期，确认 `paused` 期间 writer 保持 idle、`pending_ticks=0`、玩家位置/动画计数不变，LED11 与 HUD 暂停提示有效；键盘 P make/break 恢复；再用真实渲染检测玩家—敌人碰撞 → GAME_OVER/LED15；键盘 Enter 重开清空全部对象和分数；暂停后按 BTNU 退出到主菜单并清零分数；最后以 PS/2 帧注入 E0 74、A、Space 验证扩展右方向键电平、A 连续左移、开火，以及 LED8/9 方向镜像和 LED10 活动指示；键盘 M 选择困难模式后验证真实敌机开火与敌弹像素命中扣血，8 HP 时 HP 归零才 GAME_OVER。全程 `render_overrun=0`。 |

`tb_game_top` 的 500,000 周期 tick 只用于缩短仿真。**真实默认参数**是 `FRAME_TICK_CYCLES=1,666,667`（100 MHz/1,666,667=59.999988 Hz），与 VGA 的 72.1876 Hz 独立；调度器按 `pending_ticks` 每场消隐最多渲染一次并提交碰撞后消费一个 tick。Icarus 全默认 60 Hz 多秒仿真没有运行（需要上亿周期，耗时不成比例）；默认参数、计数器和 60 Hz 下 `pending_ticks` 的 0/1 变化由 RTL/代码审查与加速实例的饱和压力测试覆盖，真实上板行为需按上板清单确认。

### 附加的仿真产物：真实 RTL 渲染截图

`sim/tb_capture_scene.v` 用 `canvas_writer` + 生成 ROM 做一次完整渲染，把画布写到 `build/sim/captured_canvas.hex`；`tools/canvas_to_png.py` 做 2× 最近邻放大得到 [`docs/images/gameplay_screenshot.png`](images/gameplay_screenshot.png)。因此 README 中的截图不是手绘概念图，而是真实 RTL 组合结果。该截图脚本不计入 6 个 pass/fail 回归。

## 4. Vivado 2019.1 综合 / 实现

```powershell
vivado -mode batch -source vivado/build.tcl -nojournal -nolog -tclargs -jobs 6
```

去掉音频链路后的最终版从干净工程完整跑完 synth → opt → place → route → write_bitstream。布线后首次检查为 **WNS +0.052 ns / WHS +0.104 ns**，无需 `phys_opt_design` 回退。`vivado/build.tcl` 仍保留“负余量自动做 post-route phys_opt”的保护，但本次没有触发。

关键报告在 [`reports/`](../reports/)，生成 [`artifacts/vga_game.bit`](../artifacts/vga_game.bit)（3,825,893 bytes，SHA-256 `b330e271c20a31629d8cf91d376e2202aad9b4ba551b593903efdd8b34d6116d`，见 [`artifacts/SHA256SUMS.txt`](../artifacts/SHA256SUMS.txt)）。

| 项目 | 最终结果 |
|---|---|
| 器件 | `xc7a100tcsg324-1` |
| Synthesis | `synth_design Complete!` |
| Implementation → write_bitstream | `write_bitstream Complete!`，`Bitgen Completed Successfully` |
| 建立时间 | **WNS = +0.052 ns**，TNS = 0.000 ns，0 failing endpoints（布线后首次检查） |
| 保持时间 | **WHS = +0.104 ns**，THS = 0.000 ns，0 failing endpoints |
| 最差路径摘要 | 所有用户时序约束满足，最差路径与端点见 `reports/post_impl_timing.rpt` 与 `reports/post_impl_timing_min.rpt` |
| Slice LUT | 5768 / 63,400（9.10%） |
| Slice FF | 1793 / 126,800（1.41%） |
| Block RAM Tile | 78 / 135（57.78%） |
| DSP | 0 / 240 |
| `report_drc` | **0 violations** |
| `report_methodology` | 无 Error / Critical Warning；45 条 SYNTH-6（BRAM 可选输出寄存器提示）与 31 条 TIMING-18（外部 I/O 无输出延迟提示） |
| 功耗 | Total On-Chip 0.243 W（Dynamic 0.142 W，Static 0.101 W） |

Vivado 的 `report_clock_utilization`、功耗、最小延迟等完整报告也在 `reports/`。本环境没有连接/操作实体 Nexys A7 板卡，因此没有宣称板上已完成显示/按键验证；比特流由官方 Vivado 对确切 part 生成，最终板级时序仍需上板确认。

## 5. 可复现的兜底备份

项目外的 `_backups/` 保存了每个重要里程碑的 zip 快照以及最终仓库的 git bundle；即使后续覆盖工作区，也可从这些副本恢复（备份不提交到 GitHub，不包含本机路径工具）。
