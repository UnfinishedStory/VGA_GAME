# 架构设计说明

本文说明 `VGA_GAME` 的三层结构、画布刷新时序、像素级碰撞和状态机细节。源码中的块注释给出一致的接口与时序约定。

> **版本说明**：本文件保留早期架构基线（四遍合成、4 发子弹池等）。最终版已扩展到 10-bit 分数（500 分进入 VICTORY!，再按一次 Enter 回 START）、8 发玩家子弹、6 发敌机子弹、最多 2 个可见帮手、4 枚飞镖、永久叠加增益道具（新增 type 7 无敌护盾：5 秒/300 tick 免伤）、最多 7 条 5-px 青色虚线激光（在 Boss 攻击之下）、200 HP 可左右移动且击败后回满 HP 的 Boss（由 HUD 绘制）、9 遍画布 pass、主菜单中文标题、完整 Enter 暂停提示，以及独立循环 90 秒的 microSD 背景音乐输出 `bgm_audio.v`；对象字段、ROM 位宽、时序与资源的最新数据以 [README](../README.md)、[音频接口](audio.md) 和 [验证记录](verification.md) 为准。本文中描述的三层结构、像素级碰撞、帧调度与无撕裂机制仍然适用。

## 1. 三层分离

```text
 ┌────────────────────── 对象层 (space_shooter_fsm) ──────────────────────┐
 │ 玩家 / 8 个敌人 / 4 发子弹 / 背景；left,top,right,bottom,valid,sign,prio │
 │ 60 Hz 节拍：移动、发射冷却、敌人随机生成、计分、游戏结束、重开           │
 └───────────────┬───────────────────────────────▲─────────────────────────┘
                 │ 40-bit live descriptors       │ apply_hit + 碰撞结果
                 ▼                               │
 ┌────────────────────── 画布层 (canvas_writer) ──────────────────────────┐
 │ 背景 → 敌人 → 玩家 → 子弹，依次用 alpha=1 的像素覆盖写入                 │
 │ 同时写 enemy owner mask，在玩家/子弹遍历时完成像素级碰撞检测            │
 └───────────────┬───────────────────────────────▲─────────────────────────┘
                 │ 写端口 (RGB444 + mask)         │ 一行像素流水：ROM/mask 读
                 ▼                               │ 1 拍后写回 BRAM
 ┌────────────────────── 画布存储 (game_top) ─────────────────────────────┐
 │ canvas_mem 120000×12：VGA 读，writer 写                                  │
 │ enemy_mask_mem 120000×4：writer 写/读                                     │
 └───────────────┬─────────────────────────────────────────────────────────┘
                 │ 读端口 (每 2 个 100MHz 周期读一次)
                 ▼
 ┌────────────────────── 显示层 (vga_driver) ─────────────────────────────┐
 │ 1040×666@50MHz，800×600@72.19Hz；canvas 坐标 = (screen_x>>1, screen_y>>1)│
 └──────────────────────────────────────────────────────────────────────────┘
```

`game_top` 不包含游戏规则逻辑，只负责集成：时钟使能、60 Hz `frame_tick`、消抖、BRAM、ROM、VGA、调度器和 LED。`space_shooter_fsm` 是可独立测试的“对象 + 游戏 FSM”；`canvas_writer` 是可独立测试的“刷写 FSM + 像素流水线”。这比把所有逻辑堆在顶层更容易验证，也避免了多驱动和跨模块隐式状态。

## 2. 像素与对象格式

### 2.1 像素格式

精灵 ROM 的每个字为 16 bit：

| 位 | 含义 |
|---|---|
| 15 | alpha，1=不透明，0=透明 |
| 14:11 | R[3:0] |
| 10:7 | G[3:0] |
| 6:3 | B[3:0] |
| 2:0 | 固定为 000（保留） |

COE 使用十六进制数。PNG 的 alpha 按阈值（默认 128）二值化；透明像素写成 `0x0000`。画布只保存 RGB444，即 `word[14:3]`。

### 2.2 对象描述符

每个对象对外给出 40 bit 描述符：

```text
[39:38] priority  0=背景 1=敌人 2=玩家 3=子弹
[37]    sign       动画帧选择：0 或 1
[36]    valid      此对象是否参与本次合成
[35:27] right X    包含边界（画布像素）
[26:18] bottom Y   包含边界
[17:9]  top Y
[8:0]   left X
```

所有活动对象始终完整位于 400×300 画布内，所以不需要裁剪器：玩家最大 `left=368`，`right=399`；敌人随机生成 `left∈[0,368]`，`right=left+31`。左上/右下坐标均由 FSM 显式保存并一起更新。

优先级不是由数值比较器动态排序，而是固定的四遍合成顺序：背景最先写，敌人覆盖背景，玩家覆盖敌人，子弹最后写。因此“背景 < 敌人 < 玩家 < 子弹”在每个像素上严格成立。`priority` 字段用于自描述和测试。

### 2.3 动画寻址

所有精灵 ROM 的地址都是：

```text
addr = {sign, y_offset, x_offset}
```

| ROM | 单帧尺寸 | 帧数 | 深度 | 地址位宽 | `sign` 高 bit |
|---|---:|---:|---:|---:|---|
| `obj_rom_background` | 64×64 | 2 | 8192 | 13 | bit 12 |
| `obj_rom_enemy` | 32×32 | 2 | 2048 | 11 | bit 10 |
| `obj_rom_player` | 32×32 | 2 | 2048 | 11 | bit 10 |
| `obj_rom_bullet` | 16×16 | 2 | 512 | 9 | bit 8 |

所有 ROM 均为**同步读、1 个时钟周期延迟**。背景是 64×64 无缝平铺图块，writer 用 `{bg_sign, canvas_y[5:0], canvas_x[5:0]}` 取样，铺满整个画布。四组动画 `sign` 来自 FSM 的 `anim_tick` 不同位：子弹 bit1、玩家 bit2、敌人 bit3、背景 bit4，所以闪烁频率不同。

## 3. VGA 时序

### 3.1 计数器

`vga_driver` 的参数为：

| 项 | 同步 | 后沿 | 有效 | 前沿 | 总计 |
|---|---:|---:|---:|---:|---:|
| 行 | 120 | 64 | 800 | 56 | 1040 |
| 场 | 6 | 23 | 600 | 37 | 666 |

行、场同步均为**正极性**。`h_cnt` 为 0..1039，`v_cnt` 为 0..665：

- `h_cnt < 120`：HSYNC=1；`h_cnt=184..983`：行有效。
- `v_cnt < 6`：VSYNC=1；`v_cnt=29..628`：场有效。
- `rgb` 在非有效像素、消隐期间和 `video_enable=0` 时为 0。

在 50.000 MHz 像素节拍下：

- 行频 = 50,000,000 / 1040 = 48.077 kHz
- 场频 = 50,000,000 / (1040×666) = **72.1876 Hz**（题目所称 72 Hz 模式的精确值）
- 场周期 = 13.8528 ms

### 3.2 单时钟域与 BRAM 读对齐

全设计只使用板载 100 MHz 时钟。`pix_ce` 是每个 100 MHz 周期翻转一次的寄存器，因此每两拍产生一个 50 MHz 像素节拍；没有逻辑分频时钟，也没有 VGA/游戏之间的 CDC。

读对齐由构造保证：

1. `canvas_raddr` 由当前 `h_cnt/v_cnt` 组合得到，坐标右移 1 位实现 2 倍放大。
2. 在 `pix_ce=1` 的时钟沿，`vga_driver` 把当前像素的 `hsync/vsync/active_video` 打一拍输出。
3. 同一个沿上，画布 BRAM 也在 `pix_ce` 使能下把 `canvas_mem[canvas_raddr]` 打进 `canvas_rdata`。
4. 因此沿过后，同步信号、`active_video` 和 `canvas_rdata` 对应同一个屏幕像素，不需要额外的延迟线补偿。

`active_video` 只在真正的可见像素为 1，行消隐时会变为 0。顶层调度器**不能**用它的下降沿判断场消隐开始；`vga_driver.field_active` 才是在有效场内跨行消隐保持为高、仅在一帧最后一个可见像素后（`v_cnt=628, h_cnt=983`）下降一次的标记。

## 4. 帧调度与无撕裂依据

### 4.1 为什么不用整帧清屏

若先单独发 120,000 次清屏写、再发 120,000 次背景写，就需要 240,000 个周期，超过消隐预算。本设计让背景 pass **每个像素都写且不透明**（`bg_valid=0` 时写黑色兜底），因此背景 pass 同时完成全画布覆盖和 owner mask 清零，不需要额外清屏。

### 4.2 60 Hz 游戏节拍与 72.19 Hz 显示解耦

- `FRAME_TICK_CYCLES = 1,666,667`，所以 `frame_tick` 频率 = 100,000,000 / 1,666,667 = **59.999988 Hz**。
- `frame_tick` 只把 2-bit 饱和计数器 `pending_ticks` 加一，不直接写 BRAM。
- `pending_ticks` 与握手事件由 `game_top` 的帧调度状态机消费：

```text
IDLE ──field_active 下降沿且有待渲染帧──> RENDER ──writer.done──> APPLY ──> STEP ──> IDLE
                                                                   │          │
                                                       提交像素碰撞结果   有待处理 tick 则
                                                                           game_step=1 一次
```

- `RENDER` 期间 `apply_hit=0, game_step=0`，FSM 的 560 bit 对象寄存器及其描述符完全冻结，writer 面对的是稳定快照。
- `done` 后先把 `hit_player / hit_bullets / hit_owners` 锁存到 `game_top`，下一拍 `APPLY` 写入 FSM；再下一拍 `STEP` 才消费 `pending_ticks` 里的一个 tick。
- 若 60 Hz tick 恰好在渲染期间到来，它留在 `pending_ticks`，等本帧碰撞提交完再记为一次逻辑步进；不会丢失，也不会改变渲染中的对象。
- 渲染耗时最坏 130,248 个 100 MHz 周期（约 1.3025 ms），小于消隐的 137,760 个周期（1.3776 ms）。渲染只发生在消隐期，且 `display_ready` 在第一次完整渲染前把 VGA 压成黑屏，所以单缓冲也不会显示半帧或 BRAM 上电随机内容。

仿真在 72.19 Hz 场频下进行了多帧真实顶层运行；`render_overrun` 保持 0。密集场景的最坏周期由 `tb_canvas_writer` 实测为 130,248。若从消隐起点（最后可见像素沿）算起，顶层到 writer 接受 `start` 还有 3 个 100 MHz 周期的检测/启动延迟，因此实际余量为 137,760 − 3 − 130,248 = **7,509 周期（约 75.1 µs）**。

## 5. canvas_writer 的内部流水线

### 5.1 Pass 顺序与周期

| Pass | 最多像素数 | 说明 |
|---|---:|---|
| 背景 | 120,000 | 每个画布像素写一次，同时把 mask 清 0 |
| 敌人 | 8×32×32 = 8,192 | 无效槽位 1 拍跳过；仅 alpha=1 写 |
| 玩家 | 32×32 = 1,024 | 无效则跳过；仅 alpha=1 写；读 mask 判玩家碰撞 |
| 子弹 | 4×16×16 = 1,024 | 无效槽位 1 拍跳过；仅 alpha=1 写；读 mask 判子弹碰撞 |
| **合计** | **130,240 issue** | 另加流水线排空/扫描开销，实测 130,248 周期 |

每个 pass 采用“发出地址 → 下一拍拿到 ROM/mask 数据并写 BRAM”的一级流水线，达到每拍一个像素的吞吐。因为 ROM 和 mask RAM 都是同步读，不能在同一个周期里既给新地址又用旧数据；流水线把这两件事在连续阶段中重叠起来。最后一个地址发出后，用一拍排空，再转下一个 pass。

### 5.2 写端口选择

- `pipe_kind` 指明当前返回的数据来自哪一个 ROM。
- 背景始终视为不透明；其他三类只有 `pixel[15]=1` 时才拉高 `canvas_we`。
- 同一像素上，高优先级 pass 因为时间上更晚执行，直接覆盖低优先级；透明像素根本不写，所以能看到下面一层。
- `mask_we` 仅在前两遍使用：背景把所有 owner mask 清 0；敌人的 alpha=1 像素写入 `{1'b1, enemy_slot[2:0]}`。玩家和子弹不改变 mask，避免把仍在敌人下面的覆盖信息抹掉。

### 5.3 像素级碰撞

敌人 pass 在画布上的每个不透明像素处留下 4 bit owner mask（有效位 + 哪个敌人槽位）。玩家 pass 和子弹 pass 发出像素读地址的同一拍也读 mask，下一拍 ROM 数据和 mask 数据同时返回：

```text
player_hit   = player_pixel.alpha & mask.valid
bullet_hit[j]= bullet_pixel.alpha & mask.valid    (对子弹 j 的任意不透明像素)
```

这等价于“子弹与敌人同时覆盖同一画布像素，且两者 alpha=1、valid=1、同属当前帧快照”，并且对玩家—敌人同样精确到像素，不是包围盒相交。`tb_canvas_writer` 专门构造了一个包围盒重叠 160 个像素但没有不透明像素重合的场景，确认不会误报。

若多颗子弹打中同一个敌人的不同像素，它们的 `hit_bullets` 都可置位，`hit_owners` 都指向同一个 owner；FSM 使用“命中掩码 & 当前 valid”并按 owner 合并，重复命中只扣一次敌人、只加一分。一个子弹的 `hit_owners` 记录它遇到的第一个不透明碰撞像素的 owner；重叠敌人中只有该 owner 会被这颗子弹击杀。

## 6. 游戏逻辑

| 项目 | 规则 |
|---|---|
| 状态 | `ST_START=0`、`ST_PLAYING=1`、`ST_GAME_OVER=2` |
| 开始/重开 | `ST_START` 或 `ST_GAME_OVER` 下收到已锁存的 START 事件，在 `game_step` 清空所有敌人/子弹并重置分数、玩家、LFSR、计时器 |
| 玩家 | `left=184`、`top=268`、32×32；每 tick 水平 ±4 画布像素，双键同时按不动，限位 `[0,368]` |
| 子弹 | `KEY2` 的上升沿锁存；冷却 7 个 tick 后下一拍可再发（`cooldown=0` 的 tick 生成，之后连续 8 tick 的间隔）；池 4 发；每 tick 上移 6 像素；`top<6` 时下一拍移出画布并失效 |
| 子弹出生点 | `left=p_left+8`, `top=252`, 16×16，因此水平居中于 32 宽玩家上方 1 像素处 |
| 敌人 | 8 槽；每 tick 下移 1 画布像素；到 `top=268` 时完整显示，下一 tick 失效离场；不扣分 |
| 生成 | 新局 `spawn_timer=20`，第 21 个 tick 首次生成；每次生成后 reload=`max(24, 54-2×score)`，下一次生成在 reload+1 个 tick 后，所以相邻间隔=`max(25,55-2×score)` tick；无空槽时保持计时 0，下一 tick 重试；横坐标来自 16-bit LFSR 的映射 `floor(x×370/256)`，范围 0..368 |
| 碰撞 | `apply_hit` 且 `state==ST_PLAYING`：命中子弹失效，对应 owner 敌人失效，按实际死亡敌人数增加 score（8 bit 饱和），若 `hit_player` 则同时进入 `ST_GAME_OVER` 并失效玩家精灵 |
| 结束 | 玩家不透明像素与任一有效敌人不透明像素重合；`ST_GAME_OVER` 冻结对象，但背景/动画及闪烁继续，分数保留 |
| 操作 | 左/右键用消抖后的电平（支持按住连续移动）；开火/开始用上升沿单脉冲并锁存到下一次 `game_step`，防止短按丢失 |

## 7. 复位、按键与 LED

- `cpu_resetn`（板上丝印 `CPU_RESETN`）低有效，经两级同步器产生全设计同步高有效复位。Nexys A7 的五个用户按键 `BTNU/BTNL/BTNR/BTND/BTNC` **是高有效**（按下时 FPGA 引脚为高）。为保持模块接口一致，`game_top` 先把原始按键取反，再送入仍以低有效 `key_n` 为接口的 `key_debounce`；消抖后统一得到高有效的 `level`、`press`、`release_pulse`，其中 `release_pulse` 避免使用 Verilog 关键字命名。`BTNC` 是独立暂停键，`BTNU` 保持开始/重开。`game_top` 的 `key_*_n` 端口名是历史命名，并不表示板上按键低有效。
- `LED[7:0]` 二进制分数；`LED[8]/[9]` 镜像键盘解码后的左/右方向电平，`LED[10]` 为键盘任意有效帧触发、约 150 ms 的活动灯；`LED[11]` 为暂停指示，`LED[12]` 为粘滞的 `render_overrun` 自检（正常应熄灭），`LED[13]=START`、`LED[14]=PLAYING`、`LED[15]=GAME_OVER`。

### 7.1 暂停、屏幕 HUD 与外接键盘

- **暂停**：顶层 `paused` 只允许在 `ST_PLAYING` 时置位。`BTNC` 消抖后的 `press` 或键盘 `P/Esc` 的单拍脉冲先写入 `pause_pending`，在调度器 `SCH_IDLE` 才真正翻转 `paused`；因此已经开始的渲染一定先完成。暂停期间不启动 writer、不累加 `pending_ticks`、不产生 `game_step`；再按一次清除 `paused`，从当前 frozen 画面继续，不补跑暂停期间的 tick。
- **屏幕 HUD**：`hud_overlay.v` 是 VGA 驱动后的组合叠加层，输入为与 `active_video`/`canvas_rdata` 同拍对齐的 `screen_x`/`screen_y`、`game_state`、`paused`、`score`。顶部显示 `SCORE nnn`；START/GAME_OVER/PAUSED 时显示英文提示。它不写 `canvas_mem`/mask，也不占场消隐写入预算。
- **外接 USB 键盘**：键盘插在 Nexys A7 的 `USB HOST`（J5）；板载 USB HID host 把报告转成 PS/2 Set 2，`PS2_CLK=F4`、`PS2_DATA=B2` 进 FPGA。`ps2_keyboard.v` 用 100 MHz 时钟同步两线，并做约 320 ns 数字去抖滤波（等同于 Digilent 参考设计的 debouncer，避免把一次边沿的抖动计成多次时钟）；之后在下降沿采样 11-bit 帧。为兼容板载 USB-HID 桥，11 位都按时钟推入但不校验收发方向/奇偶位（Digilent 原版 `PS2Receiver` 同样不校验），第 11 个时钟后直接提交 8-bit 扫描码。随后解码 Set-2 make/break 与 `E0` 扩展码。输出 `left_level/right_level`、`fire_press/start_press/pause_press` 单拍与 LED10 活动指示，顶层与板载按键 OR 合并。`LED[8]/[9]` 直接镜像解码后的左/右方向电平，`LED[10]` 在收到任意帧后亮约 150 ms，便于现场判断是输入端没收到还是游戏逻辑问题。键位：`A/D` 或 `←/→` 移动，`Space/J` 开火，`Enter` 开始/重开，`P/Esc` 暂停。

## 8. 资源映射（Vivado 2019.1，XC7A100T-1CSG324C）

综合日志的 Block RAM 推断表：

| 存储 | 逻辑深度×位宽 | 推断结果 |
|---|---:|---:|
| `canvas_mem` | 400×300=120000 × 12 | 128K×12 → **48 RAMB36** |
| `enemy_mask_mem` | 120000 × 4 | 128K×4 → **16 RAMB36** |
| `u_rom_bg` | 8192×16 | 3 RAMB36 + 1 RAMB18 |
| `u_rom_enemy` | 2048×16 | 1 RAMB36 |
| `u_rom_player` | 2048×16 | 1 RAMB36 |
| `u_rom_bullet` | 512×16 | 1 RAMB18 |
| 合计 | — | **69 RAMB36 + 2 RAMB18 = 70/135 Block RAM Tile（51.85%）** |

四块 ROM 的 `rom_style="block"` 被 Vivado 采纳，全部映射到 Block RAM。加入暂停、HUD、键盘解码、PS/2 滤波/诊断及按键极性修正后其余逻辑为 1269 LUT、705 FF、0 DSP；BRAM 仍为 70/135；精确结果见 `reports/post_impl_utilization.rpt` 和 `reports/post_impl_timing.rpt`。

该设计在 XC7A100T 上有约 48% 的 BRAM 余量，默认参数无需降配。若移植到更小器件，优先方案见 [Vivado 指南的降配表](vivado_guide.md#5-资源余量与降配方案)。
