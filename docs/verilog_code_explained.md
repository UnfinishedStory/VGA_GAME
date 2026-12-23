# VGA_GAME Verilog 代码详解

> 对应工程：`VGA_GAME`（Nexys A7-100T，XC7A100T-1CSG324C）  
> 代码基线：提交 `e4dd982`（之后只新增本文档，RTL 未变）  
> 阅读对象：第一次接触本工程 RTL、需要向老师讲解或自行修改代码的同学

这份文档按“**先全局、再模块、最后串起来**”的顺序解释全部手写 Verilog。
文中的行号对应当前仓库里的源文件；每个模块都先说明职责和端口，再逐段拆解
关键代码，并给出容易误读的地方。四个 `obj_rom_*.v` 是工具生成的大块 ROM
数据，只在第 10 节统一说明。

## 目录

1. 先看全局：游戏是怎么“画”出来的
2. 读前须知：本工程用到的 Verilog 写法
3. 顶层 `game_top.v`
4. VGA 时序 `vga_driver.v`
5. 按键与去抖 `key_debounce.v`
6. 外接键盘 `ps2_keyboard.v`
7. 游戏逻辑 `space_shooter_fsm.v`
8. 画布合成与碰撞 `canvas_writer.v`
9. 屏幕 HUD `hud_overlay.v`
10. 生成式 ROM `obj_rom_*.v`
11. 把一次游戏过程串起来
12. 时序、资源与验证结果
13. 容易混淆的知识点与调试方法

---

## 1. 先看全局：游戏是怎么“画”出来的

### 1.1 一句话概括

这是一台**只有 100 MHz 时钟的同步数字系统**。它没有 CPU，所有事情都由
“计数器 + 状态机 + 存储器”完成：

- `vga_driver` 连续产生 800×600 的 VGA 扫描时序，并从一块 **400×300 的画布**
  里读取颜色，每个画布像素放大成 2×2 个屏幕像素；
- `space_shooter_fsm`（下称游戏 FSM）保存玩家、8 个敌人、4 发子弹的坐标、
  有效位和动画帧，并在每个 60 Hz 逻辑拍更新它们；
- 每帧最后的场消隐期间，`canvas_writer` 把背景、敌人、玩家、子弹按顺序
  “重画”到画布 BRAM，同时用 4-bit 的 owner mask 完成**像素级碰撞检测**；
- 顶层 `game_top` 负责把所有模块接起来，并用一个 4 状态的**帧调度器**
  保证：游戏逻辑只在安全的时候推进，画布只在消隐期被改写；
- 可选的 `ps2_keyboard` 读取外接 USB 键盘，`hud_overlay` 在 VGA 输出端叠加
  分数和提示文字（不写画布）。

### 1.2 顶层数据流

```text
                 +---------------- 100 MHz clk -----------------+
                 |                                             |
  50 MHz pix_ce -+-> vga_driver ---> vga_rgb ---> HUD mux ---> VGA 引脚
                 |        |          (400x300 x2)
                 |        v
                 |   canvas BRAM (400x300 RGB444)
                 |        ^ 写
  60 Hz frame_tick ---> 帧调度器 ---> canvas_writer ---> 画布 BRAM
                        |                 |  ^
                        | start/done      |  | 40-bit 描述符
                        v                 v  |
                   space_shooter_fsm <--- 碰撞结果
                        ^
        板载按键 -> 去抖 ->+
        USB 键盘 -> PS/2 解码 ->+
                 |                                             |
                 +---------------------------------------------+
```

### 1.3 四个关键时间尺度

| 时间尺度 | 怎么产生 | 用途 | 周期 |
|---|---|---|---:|
| 系统时钟 `clk` | 板载 100 MHz 晶振 | 所有寄存器都在它的上升沿动作 | 10 ns |
| 像素节拍 `pix_ce` | `pix_ce` 每两拍翻转一次 | VGA 计数、画布读出 | 50 MHz 有效节拍（20 ns） |
| 游戏节拍 `frame_tick` | `tick_counter` 数 1,666,667 拍 | 逻辑上每 1/60 s 产生一个单拍脉冲 | 16.667 ms |
| VGA 帧 | 1040×666 个像素节拍 | 显示器刷新 | 13.8528 ms（72.1876 Hz） |

> **关键思想**：`pix_ce` 是 clock enable（时钟使能），不是分频时钟。
> 整个设计所有 `always @(posedge clk)` 都只看同一个 `clk`，只是某些寄存器在
> `if (pix_ce)` 成立时才更新。这样避免多时钟域和门控时钟带来的时序问题。

### 1.4 文件清单

| 文件 | 行数（约） | 职责 |
|---|---:|---|
| [`rtl/game_top.v`](../rtl/game_top.v) | 542 | 顶层连线、复位同步、节拍产生、帧调度、暂停、HUD 叠加、LED |
| [`rtl/vga_driver.v`](../rtl/vga_driver.v) | 136 | 1040×666 扫描计数、同步/有效信号、画布读地址、2× 放大 |
| [`rtl/key_debounce.v`](../rtl/key_debounce.v) | 68 | 按键两级同步、10 ms 计数消抖、单拍 press/release |
| [`rtl/ps2_keyboard.v`](../rtl/ps2_keyboard.v) | 229 | PS/2 同步/滤波、11 位帧接收、Set-2 扫描码解码、LED 活动指示 |
| [`rtl/space_shooter_fsm.v`](../rtl/space_shooter_fsm.v) | 387 | 游戏三状态 FSM、对象寄存器、移动/开火/生成/计分/重开 |
| [`rtl/canvas_writer.v`](../rtl/canvas_writer.v) | 498 | 四遍合成、同步 ROM 流水线、owner mask、碰撞结果锁存 |
| [`rtl/hud_overlay.v`](../rtl/hud_overlay.v) | 528 | 5×7 点阵字库 + 纯组合 HUD 叠加（不改画布） |
| `rtl/obj_rom_background.v` | 8221 | 生成的背景 ROM，8192×16，2 帧 64×64 星图 |
| `rtl/obj_rom_enemy.v` / `player.v` | 2077 | 生成的敌人 / 玩家 ROM，2048×16（2 帧 32×32） |
| `rtl/obj_rom_bullet.v` | 541 | 生成的子弹 ROM，512×16（2 帧 16×16） |

### 1.5 建议的阅读顺序

1. 先读 [`vga_driver.v`](../rtl/vga_driver.v)，理解屏幕坐标和画布坐标；
2. 读 [`key_debounce.v`](../rtl/key_debounce.v) 和 [`ps2_keyboard.v`](../rtl/ps2_keyboard.v)，理解输入；
3. 读 [`space_shooter_fsm.v`](../rtl/space_shooter_fsm.v)，知道每个对象有哪些字段；
4. 读 [`canvas_writer.v`](../rtl/canvas_writer.v)，理解画布怎样生成、碰撞怎样判定；
5. 最后读 [`game_top.v`](../rtl/game_top.v)，把“节拍—调度—冻结—提交”串起来；
6. [`hud_overlay.v`](../rtl/hud_overlay.v) 可以最后看，它只影响显示输出，不影响游戏逻辑。

---

## 2. 读前须知：本工程用到的 Verilog 写法

本工程使用 Verilog-2001 风格，没有 SystemVerilog 的类、接口等高级特性。
读懂下面这些写法，就能读懂全部代码。

| 写法 | 含义 | 工程中的例子 |
|---|---|---|
| `wire` | 连线/组合信号，必须被 `assign` 或模块输出驱动 | `wire fsm_step = ...;` |
| `reg` | 可以在 `always` 里赋值的变量；不一定真是“寄存器”，组合 `always @(*)` 里的 `reg` 也会综合成组合逻辑 | `reg [1:0] sched_state;` |
| `localparam` | 模块内常量，不占硬件 | `localparam ST_START = 2'd0;` |
| `parameter` | 可在例化时覆盖的参数 | `game_top #(.FRAME_TICK_CYCLES(...))` 在测试里改成 500,000 |
| `always @(posedge clk)` | 时钟上升沿触发；里面用非阻塞赋值 `<=`，表示“同一拍先算右边，拍末统一更新” | 所有状态机、计数器 |
| `always @(*)` | 组合逻辑；左边任何输入变了就立即重算；必须给所有输出赋默认值，避免锁存器 | `canvas_writer` 的 issue 选择 |
| `assign A = 条件 ? B : C;` | 条件选择器，综合成多路器 | `writer_start = ...` |
| `(* ASYNC_REG = "TRUE" *)` | 告诉 Vivado 把这两个寄存器靠近放置，用于异步信号同步 | `reset_sync`、`key_sync`、PS/2 同步链 |
| `(* ram_style = "block" *)` | 要求 Vivado 把该数组综合成 Block RAM | `canvas_mem`、`enemy_mask_mem` |
| `generate for` | 在“生成阶段”展开多份硬件 | 把 8 个敌人的坐标打包成 8×40-bit 总线 |
| `function` | 纯组合函数，只能用于组合表达式 | `row_base(y)`、`glyph_row(ch,row)` |
| `case` | 多路选择；`default` 保证所有情况都有定义 | 游戏状态机、ROM 数据类型选择 |
| `initial begin ... end` | 初始化存储内容；对 ROM 来说可综合成上电初值 | `obj_rom_*.v` 的 `rom[n] = 16'h....` |

**非阻塞赋值 `<=` 的读法**：例如：

```verilog
always @(posedge clk) begin
    if (pix_ce) canvas_rdata <= canvas_mem[canvas_raddr];
end
```

表示“在 `pix_ce` 为 1 的那个上升沿，把 `canvas_raddr` 指向的存储内容
采样进来”，下一拍 `canvas_rdata` 才是新值。这个“一拍延迟”贯穿整个设计，
读 ROM、读画布、读 mask 时都必须对齐（第 4、8 节会反复解释）。

> 一个常见误区：`reg [11:0] canvas_mem [0:119999];` 是**存储器数组**，
> 不是 12 位的单个寄存器。它会被综合成 BRAM。不要把“数组”与“打包好的一长串
> 总线”混淆：`enemies_desc[g*40 +: 40]` 中的 `+: 40` 是**位选**，而
> `e_left[k]` 是**数组下标**。

---

## 3. 顶层 `game_top.v`

`game_top` 是“电路板上的总接线板 + 节拍指挥”。它本身不做像素计算，也不做
游戏规则判断；它负责：

1. 把异步复位 `rst_n` 同步成全设计使用的 `rst`；
2. 产生 `pix_ce`（50 MHz 像素节拍）和 `frame_tick`（60 Hz 逻辑节拍）；
3. 连接 5 个板载按键和 PS/2 键盘，并把两路控制信号 OR 起来；
4. 例化 `vga_driver`、`canvas_writer`、`space_shooter_fsm`、4 个 ROM、HUD；
5. 定义画布 BRAM 和 owner mask BRAM（存储器本体必须在顶层，读写端口分给子模块）；
6. 用调度器保证“渲染期间对象不变、逻辑步进只在渲染结束后发生”；
7. 处理暂停 / 继续，并驱动 LED。

### 3.1 端口和参数（第 54–77 行）

```verilog
module game_top #(
    parameter integer DEBOUNCE_CYCLES   = 1_000_000,  // 10 ms at 100 MHz
    parameter integer FRAME_TICK_CYCLES = 1_666_667   // ~60 Hz
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        key_left_n, key_right_n, key_fire_n, key_start_n, key_pause_n,
    input  wire        ps2_clk, ps2_data,
    output wire [3:0]  vga_r, vga_g, vga_b,
    output wire        vga_hs, vga_vs,
    output wire [15:0] led
);
```

两个参数的意义：

- `DEBOUNCE_CYCLES = 1_000_000`：10 ms @100 MHz。正常运行需要短按也能识别；
  仿真时改为 8 缩短时间。
- `FRAME_TICK_CYCLES = 1_666_667`：100 MHz ÷ 1,666,667 ≈ 59.999988 Hz，
  即游戏逻辑的 60 Hz 节拍。仿真改成 500,000 让它更快。

**端口命名注意（最近的 bug 就出在这里）**：

- `rst_n` 是低有效（按下 `CPU_RESETN` 为 0）；
- **Nexys A7 的五个用户按键 `BTNU/BTNL/BTNR/BTND/BTNC` 都是高有效**：
  松开时 FPGA 引脚读到 0，按下时读到 1；
- 所以 `key_left_n` 等端口虽然名字带 `_n`，实际上接的是高有效按键。
  `game_top` 在把它们送进 `key_debounce` 之前统一取反：

```verilog
key_debounce ... u_key_left (
    .clk(clk), .rst(rst),
    .key_n(~key_left_n),          // 引脚高有效 -> 取反后变低有效
    .level(key_left_level), ...
);
```

> 历史背景：最初的代码误以为按键低有效，结果松开 BTNL/BTNR 时消抖模块把
> 它们当成“按下”。左右两个方向同时为 1，游戏 FSM 的
> `if (key_left && !key_right) ... else if (key_right && !key_left)` 两条都不成立，
> 所以飞船只会在两个方向相互抵消时停住，表现为“键盘 A/D 已解码但飞船不动”。
> 修复后，板载按键和键盘都能正常控制。

### 3.2 复位同步（第 89–101 行）

```verilog
(* ASYNC_REG = "TRUE" *) reg [1:0] reset_sync;
always @(posedge clk) begin
    if (!rst_n) reset_sync <= 2'b00;
    else        reset_sync <= {reset_sync[0], 1'b1};
end
wire rst = ~reset_sync[1];
```

`CPU_RESETN` 是异步按键。直接拿它做所有寄存器的异步复位会导致释放边沿
在不同触发器上落在不同周期。这里只用它来同步地清零两级同步器：
当 `rst_n=0` 时 `reset_sync=00`，`rst=1`；释放后第一个时钟变成 `{reset_sync[0],1}`
（`01`），第二个时钟变成 `11`，`rst` 才变 0。所有子模块用的都是这个
**同步高有效复位 `rst`**。

### 3.3 时钟使能：`pix_ce` 与 `frame_tick`（第 103–130 行）

```verilog
reg pix_ce;
always @(posedge clk) begin
    if (rst) pix_ce <= 1'b0;
    else     pix_ce <= ~pix_ce;
end
```

`pix_ce` 每拍取反：`0,1,0,1,...`。只有它为 1 的那一拍，VGA 相关寄存器
才更新，等效于 50 MHz 的像素节拍；但是所有寄存器本身仍在 100 MHz 时钟下，
不存在一个真正的 50 MHz 时钟网络。

```verilog
reg [20:0] tick_counter;
reg        frame_tick;
always @(posedge clk) begin
    if (rst) begin
        tick_counter <= 21'd0; frame_tick <= 1'b0;
    end else if (tick_counter == FRAME_TICK_CYCLES - 1) begin
        tick_counter <= 21'd0; frame_tick <= 1'b1;
    end else begin
        tick_counter <= tick_counter + 21'd1; frame_tick <= 1'b0;
    end
end
```

`tick_counter` 从 0 数到 `FRAME_TICK_CYCLES-1`，到终点时自己清零并让
`frame_tick` 拉高**恰好一个 100 MHz 时钟周期**；其余周期 `frame_tick=0`。
这个“单拍脉冲”后面只会令 `pending_ticks` 加一，而不会直接写 BRAM。

### 3.4 板载按键、外接键盘与 OR 合并（第 132–180 行）

5 个 `key_debounce` 例化分别把引脚变成：

- `key_left_level` / `key_right_level`：**电平**，按住一直为 1；
- `key_fire_press` / `key_start_press` / `key_pause_press`：**单拍脉冲**，
  只在“松开 → 按下”的干净边沿产生一次。

外接键盘模块输出：

- `kb_left_level` / `kb_right_level`：A/←、D/→ 的按住电平；
- `kb_fire_press` / `kb_start_press` / `kb_pause_press`：Space/J、Enter、P/Esc
  的按下单拍。

两路输入用按位 OR 合并（第 176–180 行）：

```verilog
wire left_level  = key_left_level | kb_left_level;
wire right_level = key_right_level | kb_right_level;
wire fire_press  = key_fire_press | kb_fire_press;
wire start_press = key_start_press | kb_start_press;
wire pause_press = key_pause_press | kb_pause_press;
```

这就是“板载按键和键盘可以同时用，任何一个按都算”的实现。注意方向用**电平**，
开火/开始/暂停用**脉冲**：前者需要长时间按住连续移动，后者只希望按一次
触发一次动作。

### 3.5 VGA 与 HUD 输出路径（第 182–217 行）

`vga_driver` 的 `rgb` 先进入 `vga_rgb`；顶层再根据 HUD 是否覆盖该屏幕像素
选择最终颜色：

```verilog
assign vga_rgb_out = (vga_active && display_ready && hud_active)
                   ? hud_rgb : vga_rgb;
assign vga_r = vga_rgb_out[11:8];
assign vga_g = vga_rgb_out[7:4];
assign vga_b = vga_rgb_out[3:0];
```

- `hud_active` 来自 `hud_overlay`：在顶部状态栏和中央提示框区域为 1；
- `vga_active` 保证只在可见像素区输出；
- `display_ready` 在第一帧完整画布画完之前为 0，让屏幕保持黑，避免把未初始化
  BRAM 的内容显示出来；
- HUD 只是**输出端多路器**，没有写 `canvas_mem`，所以不增加 `canvas_writer`
  的写像素数量，也不占用场消隐的 137,760 个周期预算。

### 3.6 画布 BRAM 与 owner mask（第 219–260 行）

顶层直接声明两块存储阵列：

```verilog
(* ram_style = "block" *) reg [11:0] canvas_mem [0:119999];
(* ram_style = "block" *) reg [3:0]  enemy_mask_mem [0:119999];
```

**画布 `canvas_mem`**：400×300 = 120,000 个 12-bit RGB444 像素。

```verilog
// VGA 读端口：只在像素节拍采样
always @(posedge clk) if (pix_ce) canvas_rdata <= canvas_mem[canvas_raddr];
// writer 写端口：只在画布写使能时写
always @(posedge clk) if (canvas_we) canvas_mem[canvas_waddr] <= canvas_wdata;
```

两个 `always` 描述了一个**简单双端口 BRAM**：一个读口给 VGA，一个写口给
`canvas_writer`。读地址 `canvas_raddr` 由 `vga_driver` 给出，写地址/数据由
writer 给出。因为读写都是同步的（时钟沿采样），Vivado 可以把它们推断成
Block RAM，而不是 120,000 个寄存器。

**掩码 `enemy_mask_mem`** 的每个像素只有 4 bit：

| 位 | 含义 |
|---|---|
| `[3]` | 这个画布像素是否有不透明敌人覆盖（valid） |
| `[2:0]` | 覆盖它的敌人槽位号 0..7 |

它不需要“有效位 + 3-bit owner”之外的更多信息；同一像素被多个敌人覆盖时，
后画的敌人会覆盖写 owner，但 collision 只关心“至少有一个有效的不透明敌人”。
背景 pass 会把所有 120,000 个 mask 像素写 0；敌人 pass 只在 alpha=1 的像素
写 `{1'b1, enemy_slot}`。

### 3.7 游戏 FSM、描述符与碰撞交接（第 262–377 行）

```verilog
wire [1:0]  game_state;
wire [7:0]  score;
wire [39:0] bg_desc_live, player_desc_live;
wire [N_ENEMIES*40-1:0] enemies_desc_live;
wire [N_BULLETS*40-1:0] bullets_desc_live;
```

`space_shooter_fsm` 的“活对象”通过 40-bit 描述符送给 `canvas_writer`，不是
直接让 writer 去访问 FSM 内部寄存器。描述符的格式在 FSM 一节详细列表。
writer 在渲染期间只读这些组合描述符；由于调度器在渲染中禁止 `game_step`，
描述符在整次渲染里保持不变。

碰撞结果先由 writer 的 `writer_done` 单拍捕获到顶层寄存器：

```verilog
hit_player_q  <= writer_hit_player;
hit_bullets_q <= writer_hit_bullets;
hit_owners_q  <= writer_hit_owners;
```

下一拍进入 `SCH_APPLY`，`fsm_apply` 有效，FSM 用这三组 `_q` 提交“谁被打中、
玩家是否被撞”。之所以要先捕获再交给 FSM，是因为 writer 的 `done` 脉冲
和 FSM 的 `apply_hit` 不在同一拍；顶层用 q 寄存器把数据稳定地跨过去。

`u_fsm` 的四个事件/输入：

- `game_step = (sched_state == SCH_STEP) && (pending_ticks != 0)`：一次逻辑推进；
- `apply_hit = (sched_state == SCH_APPLY)`：提交上一帧碰撞；
- `start_button = start_latched`、`fire_button = fire_latched`：已锁存的按键事件；
- `key_left = left_level`、`key_right = right_level`：合并后的方向电平。

### 3.8 帧调度器：不撕裂的核心（第 379–511 行）

这是整个工程最需要理解的一段控制逻辑。

#### （1）如何找到场消隐的开始？

```verilog
wire blank_start = vga_field_active_d && !vga_field_active;
```

`vga_field_active` 在场消隐开始的最后一个可见像素之后就变低。
对上一拍取反、当前拍为低，得到**一个时钟宽的下降沿检测** `blank_start`。
为什么不用 `active_video`？因为它每行水平消隐都会掉下来一次；用它会把
“每帧一次”的调度变成“每行一次”。`vga_driver` 里的 `field_active` 专门
供这个调度器使用。

```verilog
assign writer_start = (sched_state == SCH_IDLE) && blank_start &&
                      !paused && !pause_pending &&
                      (init_pending || (pending_ticks != 2'd0));
```

四个条件同时成立才启动渲染：

1. 当前是 `IDLE`；
2. 正好落在场消隐开始的边沿；
3. 没有暂停，也没有正在等待处理的暂停请求；
4. 要么是复位后的第一次绘制（`init_pending`），要么有还没消费的 60 Hz 节拍。

#### （2）`pending_ticks`：60 Hz 与 72 Hz 的缓冲器

`pending_ticks` 是 2-bit、0..3 的**饱和计数器**：

- 每来一个 `frame_tick`：若还没到 3，加 1；
- 每消费一个 `game_step`：减 1；
- 两者同一拍到来：保持不变（`case` 的默认分支）；
- 暂停或暂停请求挂起时：强制清 0；
- 渲染/应用碰撞期间没有 `game_step`，新的 60 Hz 脉冲先存在这里，不丢失。

> 60 Hz 和 72.19 Hz 互不相同。假设某个 60 Hz 节拍在上一帧渲染时到达，
> 它只让 `pending_ticks` 加一；等下一次场消隐开始，writer 画完当前对象，
> 再 APPLY→STEP 消费它。`pending_ticks` 允许最多积压 3 拍，仿真里还故意用
> 更快的 tick 让它饱和，验证不会溢出丢帧或撕裂。

#### （3）四个调度状态

```text
SCH_IDLE --writer_start--> SCH_RENDER --writer_done--> SCH_APPLY --> SCH_STEP --> SCH_IDLE
```

| 状态 | 含义 | 本拍动作 |
|---|---|---|
| `SCH_IDLE` | 等场消隐/等 tick | 若 `writer_start` 则拉高 `busy`、启动 writer，清 `init_pending` |
| `SCH_RENDER` | writer 正在写画布 | 等 `writer_done`；捕获碰撞结果、置 `display_ready_r=1` |
| `SCH_APPLY` | 提交碰撞 | `fsm_apply=1`；下一拍无条件到 `SCH_STEP` |
| `SCH_STEP` | 推进 60 Hz 逻辑 | `fsm_step=1` 仅当 `pending_ticks!=0`；下一拍回 IDLE |

注意 `fsm_step` 的条件是 `(sched_state == SCH_STEP) && (pending_ticks != 0)`。
如果这次渲染只是因为 `init_pending`（复位后第一次画图），`pending_ticks` 可能
还是 0，此时 `SCH_STEP` 不产生 `game_step`，只回到 IDLE。之后第一个
`frame_tick` 到来才会推进游戏逻辑。

#### （4）`start_latched` / `fire_latched` 的锁存语义（第 404–420 行）

开火、开始是短脉冲，但游戏只在 60 Hz 的 `game_step` 时检查它们。如果在
渲染途中按了一下，脉冲早就消失了。所以顶层做了**事件锁存**：

```verilog
always @(posedge clk) begin
    if (rst) begin start_latched <= 0; fire_latched <= 0; end
    else if (fsm_step) begin
        start_latched <= start_press;  // 本拍的新按键优先留给下一拍
        fire_latched  <= fire_press;
    end else begin
        if (start_press) start_latched <= 1'b1;
        if (fire_press)  fire_latched  <= 1'b1;
    end
end
```

读法：平时收到脉冲就置 1 并保持；当 `fsm_step` 真正消费一次时，锁存器
被“清成该拍是否又来了一个新脉冲”。所以短按不会漏，也不会在渲染中途
被清掉。

#### （5）暂停控制（第 422–443 行）

```verilog
always @(posedge clk) begin
    if (rst) ... 
    else if (game_state != ST_PLAYING) begin
        paused <= 0; pause_pending <= 0;
    end else begin
        if (pause_press) pause_pending <= 1'b1;
        if (sched_state == SCH_IDLE && pause_pending) begin
            paused <= ~paused; pause_pending <= 1'b0;
        end
    end
end
```

- 暂停不是游戏 FSM 的第四个状态，而是顶层的 `paused` 标志；
  `game_state` 仍是 PLAYING，所以暂停时 LED14 还亮，另有 LED11 表示暂停；
- 暂停请求先存入 `pause_pending`，只在调度器 `IDLE` 时翻转 `paused`；
  已经在 `RENDER` 的这一帧会完整画完，不会出现画到一半停住；
- `paused=1` 时 `writer_start` 被禁止，`pending_ticks` 每拍清 0，`game_step`
  不会出现，所以对象坐标和动画计数都冻结，VGA 继续刷新最后一张完整画布；
- 暂停期间按 P/Esc 或 BTNC 只是把 `pause_pending` 置 1，下一次 IDLE 时再翻转
  回 0，恢复后从当前状态继续，不补跑暂停期间错过的 tick；
- 退出 PLAYING（重开/复位/游戏结束）自动清 `paused`。

#### （6）`render_overrun` 与 `display_ready`（第 478–498 行）

```verilog
if (vga_field_active && writer_busy) render_overrun <= 1'b1;
```

如果活动显示期间 writer 还在忙，说明渲染没有在消隐内完成，会出现撕裂。
这是一个**粘滞故障位**，亮 LED12 后要按 CPU_RESETN 才清。正常应始终为 0。
`display_ready_r` 在第一次 writer_done 后置 1，之前 VGA 输出黑屏。

### 3.9 HUD 与 LED（第 513–540 行）

`u_hud` 接收 VGA 给出的当前屏幕坐标、`game_state`、`paused`、`score`，输出
`hud_active`/`hud_rgb`。最后 LED 映射：

| LED | 含义 |
|---|---|
| `LED[7:0]` | 8-bit 二进制分数（饱和在 255） |
| `LED[8]` | 键盘解码后的左方向电平（按 A 或 ← 时为 1，诊断用） |
| `LED[9]` | 键盘解码后的右方向电平（按 D 或 → 时为 1，诊断用） |
| `LED[10]` | 收到任意有效 PS/2 帧后亮约 150 ms（键盘活动灯） |
| `LED[11]` | `paused`：仅 PLAYING 暂停时亮 |
| `LED[12]` | `render_overrun` 粘滞故障 |
| `LED[13]` | `game_state == ST_START` |
| `LED[14]` | `game_state == ST_PLAYING` |
| `LED[15]` | `game_state == ST_GAME_OVER` |

> 调试小技巧：按 A/D 时先看 LED8/LED9 是否亮，可以区分“键盘扫描码没有收到”
> 与“已经解码但游戏状态/移动逻辑没响应”。LED8/LED9 只镜像键盘电平，不镜像
> 板载按键，所以它们亮但船不动时，优先查 `game_state`、`paused` 和 FSM 方向
> 条件；不亮则查键盘输入通路。历史上这两个灯就是定位“两个方向同时为高”的
> 关键证据。

---

## 4. VGA 时序 `vga_driver.v`

### 4.1 参数与时序常数（第 24–60 行）

VGA 不是“每扫到一个像素就画”的帧缓存接口，而是需要严格按时钟数产生
同步信号。Nexys A7 的 VGA DAC 是 12-bit（RGB444），本工程采用
**800×600 @ 72 Hz**：

| 区域 | 行（水平）像素数 | 场（垂直）行数 |
|---|---:|---:|
| 同步脉冲 sync | 120 | 6 |
| 后肩 back porch | 64 | 23 |
| 有效显示 active | 800 | 600 |
| 前肩 front porch | 56 | 37 |
| **总计** | **1040** | **666** |

同步脉冲为正极性：HS 在行计数 `0..119` 为高，VS 在场计数 `0..5` 为高。
（有些显示器要求负极性，那是别的时序标准；这里按 Nexys A7 这个 800×600
模式使用正极性，故 `hsync = (h_cnt < H_SYNC)`。）

50 MHz 像素节拍下：

- 一行 = 1040 像素 × 20 ns = **20.8 µs**；
- 一帧 = 1040 × 666 像素 = **692,640 像素节拍**；
- 一帧时间 = 13.8528 ms → 刷新率 **72.1876 Hz**。

### 4.2 计数器和“有效区”窗口（第 62–83 行）

`h_cnt` 是 11-bit，数 0..1039；`v_cnt` 是 10-bit，数 0..665。
每个 `pix_ce` 上升沿让 `h_cnt` 加一；到 1039 归零并让 `v_cnt` 加一；
`v_cnt` 到 665 后下一帧回到 0。

```verilog
wire h_active_now = (h_cnt >= 184) && (h_cnt < 984);  // 120+64 ... +800
wire v_active_now = (v_cnt >= 29)  && (v_cnt < 629);  // 6+23 ... +600
wire [10:0] h_offset = h_cnt - 184;   // 有效区内 0..799
wire [9:0]  v_offset = v_cnt - 29;    // 有效区内 0..599
wire [9:0]  canvas_x = h_offset[10:1]; // 屏幕 x 右移 1 位
wire [8:0]  canvas_y = v_offset[9:1];  // 屏幕 y 右移 1 位
```

这就是**2× 放大**：屏幕上的 `(2*cx, 2*cy)` 和 `(2*cx+1, 2*cy)` 等四个像素都读
同一个画布坐标 `(cx,cy)`。因为画布是 400×300，屏幕有效区是 800×600。

### 4.3 画布地址为什么能每个像素前进而不乘 400（第 85–97 行）

普通写法是 `canvas_y * 400 + canvas_x`。在 FPGA 里乘法器有延迟和资源开销，
这里用移位加法：

```text
400 = 256 + 128 + 16
y * 400 = (y << 8) + (y << 7) + (y << 4)
```

`canvas_row_base(y)` 就是这一串移位加法，17-bit 足够表示 0..119,999。
`canvas_raddr` 在有效区等于 `row_base(canvas_y) + canvas_x`；非有效区输出 0。
它是**组合逻辑**，由当前 `h_cnt/v_cnt` 直接算出。

### 4.4 三个容易混淆的信号

| 信号 | 何时为 1 | 用途 |
|---|---|---|
| `active_video` | 有效区 800×600 内的像素（行消隐、场消隐时为 0） | 决定 `rgb` 是否输出、控制 HUD 是否显示 |
| `field_active` | 从 v_cnt=29 开始，一直到 v_cnt=628 行的第 984 个像素之前 | 给调度器做“一帧只下降一次”的场有效/场消隐分界 |
| `video_enable`（顶层 `display_ready`） | 第一次完整画布写完后 | 之前强制黑屏，避免显示 BRAM 上电内容 |

```verilog
wire last_active_line = (v_cnt == 628);
wire field_active_now = v_active_now && !(last_active_line && h_cnt >= 984);
```

所以 `field_active` 是“整帧画完才开始下降”，而不是每行水平消隐都下降。
顶层的 `blank_start = vga_field_active_d && !vga_field_active` 才能准确得到
每帧一次的启动时刻。

### 4.5 时序对齐：为什么不需要额外打一拍（第 99–134 行）

在 `pix_ce` 的那个上升沿，三件事同时发生：

1. `hsync/vsync/active_video/field_active/screen_x/screen_y` 被更新为
   当前 `h_cnt/v_cnt` 所表示像素的值；
2. 顶层的画布 BRAM 根据当前的 `canvas_raddr`（组合）同步读出数据到
   `canvas_rdata`；
3. `h_cnt/v_cnt` 前进到下一个像素。

时钟沿之后，`canvas_rdata`、`active_video`、`screen_x/screen_y` 都对应
同一个刚被计数的像素。因此顶层可以直接：

```verilog
assign rgb = (active_video && video_enable) ? canvas_rdata : 12'd0;
```

而不需要再延迟 `active_video`。`screen_x/screen_y` 也是同一拍寄存的屏幕
坐标，给 HUD 组合逻辑用，保证 HUD 文本与画布像素对齐。

`rgb` 在消隐或 `video_enable=0` 时为 0，所以消隐期间 VGA 引脚上是黑电平，
不会把画布地址 0 的内容显示出来。

---

## 5. 按键去抖 `key_debounce.v`

### 5.1 为什么需要消抖

机械按键按下/松开时金属触点会弹跳几次，FPGA 的 100 MHz 时钟会把这些抖动
采成连续的 0/1 变化。如果直接拿原始引脚当“按一次开火”，一次按下可能发
好几发。`key_debounce` 做三件事：

1. 两级同步降低异步信号进入 FPGA 的亚稳态风险；
2. 只有输入连续保持一致 `DEBOUNCE_CYCLES` 拍，才改变稳定输出；
3. 额外产生一个单拍的 `press` 和一个单拍的 `release_pulse`。

### 5.2 端口与极性（第 20–40 行）

```verilog
module key_debounce #(parameter DEBOUNCE_CYCLES = 1_000_000) (
    input  wire clk, rst,
    input  wire key_n,        // 低有效原始引脚（已同步/消抖前的约定）
    output wire level,        // 消抖后的高有效按住电平
    output wire press,        // 上升沿单拍
    output wire release_pulse // 下降沿单拍
);
wire pressed_sample = ~key_sync[1]; // 低有效 -> 高有效
```

本模块接口的 `key_n` 约定是低有效；而 Nexys A7 板载 BTN 实际高有效，所以
顶层在例化时写了 `.key_n(~key_left_n)` 等（见第 3.1 节）。这样保持模块
自身和它的单元测试契约不变，也在注释中明确标注了物理极性。

### 5.3 消抖状态机（第 42–66 行）

```verilog
always @(posedge clk) begin
    if (rst) begin
        key_sync <= 2'b11; count <= 0; stable_level <= 0; stable_level_d <= 0;
    end else begin
        key_sync <= {key_sync[0], key_n};       // 两级同步
        stable_level_d <= stable_level;         // 上一拍的稳定值
        if (pressed_sample == stable_level) begin
            count <= 20'd0;                     // 和稳定值相同，清计数
        end else if (count >= COUNT_LAST) begin
            count <= 0;
            stable_level <= pressed_sample;     // 连续 N 拍不同，才接受新值
        end else begin
            count <= count + 20'd1;
        end
    end
end
assign level = stable_level;
assign press = stable_level & ~stable_level_d;
assign release_pulse = ~stable_level & stable_level_d;
```

假设当前松开（`stable_level=0`），按下瞬间 `pressed_sample` 变 1：
计数器开始从 0 加到 `DEBOUNCE_CYCLES-1`（1,000,000 拍 =10 ms）；中间任何
抖动让 `pressed_sample` 回到 0，计数就被清零；只有连续 10 ms 保持 1，
`stable_level` 才变 1。松开同理变回 0。

`stable_level_d` 是 `stable_level` 再延迟一拍：

- 从 0→1 的那一拍：`stable_level=1, stable_level_d=0` ⇒ `press=1` 单拍；
- 从 1→0 的那一拍：`stable_level=0, stable_level_d=1` ⇒ `release_pulse=1` 单拍；
- 其他时候 `press/release_pulse` 都为 0。

单拍脉冲非常短（10 ns），所以顶层才需要 `start_latched/fire_latched`
把事件保持到下一次 60 Hz 的 `game_step`。

---

## 6. 外接键盘 `ps2_keyboard.v`

### 6.1 硬件背景：为什么插 USB 键盘却用 PS/2 模块

Nexys A7 的 `USB HOST`（J5）口后面有一颗板载 USB HID Host 芯片。它负责 USB
枚举和 HID 报告解析，然后**把按键转换成 PS/2 Scan Code Set 2**，通过
`PS2_CLK`（F4）和 `PS2_DATA`（B2）送给 FPGA。所以：

- 用户把普通 USB 键盘插在 J5；
- FPGA 内不需要实现 USB 协议，只需要读 PS/2 的时钟/数据线；
- 这也是 Digilent 官方 `Nexys-A7-100T-Keyboard` demo 的做法，我们参考了
  它的接收时序和“不要因为奇偶/停止位错误直接丢整帧”的宽容策略。

### 6.2 输入同步与数字滤波（第 42–85 行）

```verilog
(* ASYNC_REG = "TRUE" *) reg [1:0] clk_sync, data_sync;
reg [5:0] clk_filter_cnt, data_filter_cnt;
reg clk_filtered, data_filtered, clk_filtered_d;
always @(posedge clk) begin
    ...
    clk_sync  <= {clk_sync[0], ps2_clk};
    data_sync <= {data_sync[0], ps2_data};
    if (clk_sync[1] == clk_filtered) clk_filter_cnt <= 0;
    else if (clk_filter_cnt == 6'd31) begin
        clk_filtered <= clk_sync[1]; clk_filter_cnt <= 0;
    end else clk_filter_cnt <= clk_filter_cnt + 1;
    ...
    clk_filtered_d <= clk_filtered;
end
wire clk_fall = clk_filtered_d && !clk_filtered;
```

`ps2_clk`/`ps2_data` 对 100 MHz 时钟是异步的，先各打两拍同步。随后每个
信号都有一个 6-bit 计数器：若新电平只维持不到 32 个时钟（320 ns），就
当作毛刺丢弃；连续稳定 32 拍才更新 `*_filtered`。真正 PS/2 时钟周期是
几十微秒，320 ns 的滤波不会吞掉正常边沿，却能过滤线间串扰/振铃，防止
把一次时钟沿数成多次。

`clk_fall` 就是 `clk_filtered` 的高→低变化检测：PS/2 是在时钟下降沿之后
数据稳定，我们在下降沿采样。

### 6.3 11 位帧接收（第 87–134 行）

PS/2 每传一个字节是 11 个时钟（设备驱动时钟）：

```text
bit0=start(0), bit1..8=data[0..7] (LSB first), bit9=parity, bit10=stop(1)
```

`bit_count` 从 0 开始：

- `0`：等起始位，只有 `data_filtered==0` 才进入下一状态；
- `1..8`：`shift[bit_count-1] <= data_filtered;` 把 8 个数据位依次放入；
- `9`：消耗奇偶位（**不检查**，与 Digilent 参考一致）；
- `10`：第 11 个时钟到，把 `rx_data <= shift; rx_valid <= 1;`，回到 0。

`rx_valid` 是单拍脉冲，`rx_data` 同时更新。下一节解码器在下一拍 `if (rx_valid)`
看到这一帧。为什么要“忽略奇偶/停止位不拒收”？因为板载 USB-HID 桥输出
的帧曾可能在某些参数上与传统键盘略有差异；官方 `PS2Receiver` 本来也不检查
parity，照它的宽容方式做兼容性最好。如果未来要严格校验，也可以在 `bit9`
保存 parity、`bit10` 检查 stop，但这不是当前可工作需要的行为。

### 6.4 Set-2 扫描码解码（第 157–229 行）

PC 键盘的 PS/2 Set-2 有前缀机制：

- `F0` = break 前缀，表示**松开**；后面那个字节才是键码；
- `E0` = 扩展前缀，例如方向键是 `E0 6B`（左）、`E0 74`（右）；
- 普通按下只有键码，例如 A=`1C`、D=`23`、Space=`29`、Enter=`5A`、P=`4D`。

解码器两个状态位 `ext_prefix`、`break_prefix`：

```verilog
if (rx_data == 8'hE0)      ext_prefix <= 1'b1;
else if (rx_data == 8'hF0) break_prefix <= 1'b1;
else begin
    if (!break_prefix) begin              // make：按下/自动重复
        if (!ext_prefix) case (rx_data)
            8'h1C: left_level <= 1'b1;    // A
            8'h23: right_level <= 1'b1;   // D
            8'h29: fire_press <= 1'b1;    // Space
            8'h3B: fire_press <= 1'b1;    // J
            8'h5A: start_press <= 1'b1;   // Enter
            8'h4D: pause_press <= 1'b1;   // P
            8'h76: pause_press <= 1'b1;   // Esc
        endcase
        else case (rx_data)
            8'h6B: left_level <= 1'b1;    // E0 6B ← 
            8'h74: right_level <= 1'b1;   // E0 74 →
        endcase
    end else begin                        // break：松开
        if (!ext_prefix) case (rx_data)
            8'h1C: left_level <= 1'b0;
            8'h23: right_level <= 1'b0;
        endcase
        else case (rx_data)
            8'h6B: left_level <= 1'b0;
            8'h74: right_level <= 1'b0;
        endcase
    end
    ext_prefix <= 0; break_prefix <= 0;   // 消费完两个前缀
end
```

设计要点：

- 方向带“按住保持”：`left_level` 在 make 置 1，一直保持到 break 才清 0；
- 开火/开始/暂停只产生一拍 `*_press`，默认在 `always` 开头先清 0，
  只有对应 make 才置 1；break 不再重复触发；
- 重复 make（键盘按住时的自动连发）对方向只是重复置 1，对开火则会被
  `fire_cooldown` 限速；
- 其他没映射的键进入 `default: ;`，既不影响方向状态，也会消耗掉前缀；
- `E0 6B`/`E0 74` 是方向键的扩展码，已经和 A/D 一起测试。

### 6.5 LED10 活动指示（第 136–155 行）

`activity_led` 是一个 24-bit 计数器驱动的“脉冲展宽”：收到任意有效的
`rx_valid`，就置 1、计数清 0；之后每拍加一，数到 14,999,999（约150 ms）
才清 0。这样一次单拍接收事件在 LED 上可见，便于现场判断：

- LED10 不闪：键盘数据没有到 `rx_valid`，问题在 USB 键盘/接口/比特流；
- LED10 闪但 LED8/9 不亮：帧到了，但 A/D 的扫描码可能不同；
- LED8/9 亮但游戏不动：去看 `paused`、`game_state`、FSM 方向条件。

`game_top` 把 `kb_left_level`、`kb_right_level`、`kb_activity_led` 直接接到
LED8/9/10。

---

## 7. 游戏逻辑 `space_shooter_fsm.v`

### 7.1 模块定位与端口（第 29–51 行）

`space_shooter_fsm` 是整个工程里**唯一保存可变化游戏对象**的模块。它不做
像素运算，也不直接访问 BRAM：它只保存“玩家在哪、每颗子弹在哪、每只敌人
在哪、当前分数是多少”，再用 40-bit 描述符把这些信息交给 `canvas_writer`。

| 端口 | 宽度 | 含义 |
|---|---:|---|
| `clk` / `rst` | 1 / 1 | 100 MHz 时钟、同步高有效复位 |
| `game_step` | 1 | 单拍脉冲：推进一个 60 Hz 游戏逻辑拍 |
| `apply_hit` | 1 | 单拍脉冲：提交上一帧渲染得到的碰撞结果 |
| `start_button` / `fire_button` | 1 / 1 | 顶层锁存后、只在逻辑拍有效的“开始/开火”事件 |
| `key_left` / `key_right` | 1 / 1 | 合并后的按住电平（板载按键 OR 键盘） |
| `hit_player` | 1 | 渲染器报告：玩家任一不透明像素被敌人不透明像素覆盖 |
| `hit_bullets[N_BULLETS-1:0]` | 4 | 每颗子弹是否撞到敌人 |
| `hit_owners[N_BULLETS*3-1:0]` | 12 | 每颗子弹命中的敌人槽位号（0..7） |
| `state` | 2 | `ST_START=0`、`ST_PLAYING=1`、`ST_GAME_OVER=2` |
| `score` | 8 | 当前分数，0..255，255 后饱和 |
| `bg_desc`、`player_desc` | 40 | 背景、玩家的渲染描述符 |
| `enemies_desc` / `bullets_desc` | 8×40 / 4×40 | 8 个敌人 / 4 发子弹的描述符总线 |

注意两个事件的分工：`apply_hit` 负责“结算上一帧打中了谁”，`game_step` 负责
“移动/开火/生成新对象”。顶层调度器保证这两个脉冲永远不会在同一拍出现，
因此 FSM 里不需要给它们做复杂的优先级仲裁。

### 7.2 状态常量与对象寄存器（第 56–98 行）

状态只有三个：

| 状态 | 含义 | 行为概要 |
|---|---|---|
| `ST_START` | 待开始画面（attract） | 玩家飞船可见；没有敌人/子弹；只响应开始事件 |
| `ST_PLAYING` | 正式游戏 | 每个 `game_step` 移动、发射、下降、生成，并接受碰撞提交 |
| `ST_GAME_OVER` | 结算画面 | 玩家已失效，对象坐标冻结；仍可响应重新开始 |

与画布坐标对应的常量（第 65–73 行）：

```verilog
localparam [8:0] CANVAS_RIGHT   = 9'd399;
localparam [8:0] CANVAS_BOTTOM  = 9'd299;
localparam [8:0] PLAYER_START_X = 9'd184;  // (400 - 32) / 2，水平居中
localparam [8:0] PLAYER_TOP     = 9'd268;  // 300 - 32，贴着画布底部
localparam [8:0] PLAYER_MAX_X   = 9'd368;  // 400 - 32
localparam [8:0] PLAYER_STEP    = 9'd4;
localparam [8:0] BULLET_STEP    = 9'd6;
localparam [8:0] BULLET_START_Y = 9'd252;  // 玩家顶部 268 - 16
localparam [8:0] ENEMY_MAX_TOP  = 9'd268;
```

对象寄存器（第 78–98 行）：

- 玩家：`p_valid` 与 `p_left/p_right/p_top/p_bottom`，32×32；
- 敌人：8 组 `e_left/e_right/e_top/e_bottom/e_valid`，每只 32×32；
- 子弹：4 组 `b_left/b_right/b_top/b_bottom/b_valid`，每颗 16×16；
- 时间与随机数：`anim_tick[4:0]`、`spawn_timer[7:0]`、`fire_cooldown[2:0]`、
  `lfsr[15:0]`。

坐标采用**闭区间** `left..right`、`top..bottom`。例如玩家的
`left=184, right=215`，宽度是 `215-184+1=32` 像素。所有坐标都是 9 bit
（0..511），足够覆盖 400×300 画布。

`anim_tick` 的五个低位被分别借给不同对象做动画帧选择：

| 位 | 控制对象 |
|---|---|
| `anim_tick[1]` | 子弹 `sign` |
| `anim_tick[2]` | 玩家 `sign` |
| `anim_tick[3]` | 敌人 `sign` |
| `anim_tick[4]` | 背景 `sign` |

所以每个 60 Hz tick 里对象动画会按位翻转；不同对象用不同位，视觉上不会
整齐划一地同帧跳动。`anim_tick[0]` 未使用。

### 7.3 40-bit 描述符的打包（第 101–129 行）

`canvas_writer` 不直接读取 FSM 内部的二维寄存器数组，而是通过 40-bit
描述符交互。一个对象的字段排列是：

```text
 [39:38]  优先级 priority: 0 背景 / 1 敌人 / 2 玩家 / 3 子弹
 [37]     动画帧 sign
 [36]     valid
 [35:27]  right  (包含端点)
 [26:18]  bottom (包含端点)
 [17:9]   top
 [8:0]    left
```

`{ }` 拼接按“左高右低”排列，所以 `player_desc` 写成：

```verilog
assign player_desc = {PRIO_PLAYER, anim_tick[2], p_valid,
                      p_right, p_bottom, p_top, p_left};
```

背景描述符比较特殊：它固定使用 `PRIO_BACKGROUND`、`anim_tick[4]`、
`valid=1`，并把整张画布的范围 `399,299,0,0` 填进去；`bg_valid=0` 时
writer 仍会写满全屏但填黑色，用来做初始化保护。

8 个敌人 / 4 发子弹通过 `generate for` 展开成扁平总线：

```verilog
assign enemies_desc[g*40 +: 40] = { ... e_valid[g], ... };
```

`g*40 +: 40` 是“从第 g*40 位开始的 40 位位选”，等价于
`[g*40+39 : g*40]`。于是 writer 只要用 `slot*40 +: 40` 就能取到第
`slot` 个对象，不需要处理二维数组端口。

**为什么不需要显式快照寄存器？** 顶层在 `SCH_RENDER` 状态禁止
`game_step`，FSM 的对象寄存器在整个渲染期间不会变；所以这份“实时描述符”
在这约 1.3 ms 内就是天然的快照。渲染结束后才 `APPLY`、再 `STEP`。

### 7.4 碰撞组合解析与分数饱和（第 132–161 行）

这段全部是**组合循环**，不是时序逻辑：它根据 writer 回报的
`hit_bullets/hit_owners` 算出“这一帧总共该死哪些敌人、加多少分”。

```verilog
always @(*) begin
    enemy_hit_by_bullet = 0;
    for (hb = 0; hb < N_BULLETS; hb = hb + 1)
        if (hit_bullets[hb] && b_valid[hb] &&
            (hit_owners[hb*3 +: 3] < N_ENEMIES))
            enemy_hit_by_bullet[hit_owners[hb*3 +: 3]] = 1'b1;
end
```

要点：

1. `hit_bullets[hb]` 表示该子弹撞了；`b_valid[hb]` 再确认它仍是有效子弹，
   防止过期的命中位误伤；
2. owner 只有 3 bit，本工程敌人正好 8 个（0..7），所以 `owner < N_ENEMIES`
   是必要的防越界条件；若 owner 越界则不处理；
3. 同一敌人被多颗子弹同时命中时，`enemy_hit_by_bullet` 的同一个位被多次
   写 1，最终只算一个敌人；
4. `enemy_kill_mask = enemy_hit_by_bullet & enemy_valid_vec`，只统计当前
   仍有效的敌人；`kill_count` 最多 8，用 3-bit 足够；
5. `score_sum = {1'b0, score} + {6'd0, kill_count}` 是 9 bit。若最高位
   `score_sum[8]` 为 1（相加超过 255），就写 `8'hFF` 饱和；否则取低 8 位。

这解释了规则：**只有被子弹击杀的敌人才加分；一帧内同一敌人无论被几颗
子弹覆盖最多只加 1 分；不同敌人可同帧各加 1 分；玩家被撞与击杀同一帧时
分数照加。**

### 7.5 空闲槽位扫描与随机位置（第 163–209 行）

**找空闲槽位**都用同一个技巧：从最大下标**倒序**扫到 0，每次遇到空闲就覆盖
`*_free_slot` 和 `*_found`。因为循环最后写入的是最小下标，所以最终选中
“编号最小的空闲槽位”。

```verilog
for (fb = N_BULLETS - 1; fb >= 0; fb = fb - 1)
    if (!b_valid[fb]) begin
        bullet_slot_found = 1'b1;
        bullet_free_slot  = fb[1:0];
    end
```

`bullet_free_slot` 是 2 bit（4 发），`enemy_free_slot` 是 3 bit（8 个）。
如果全部槽位都忙：`*_found=0`，开火条件不满足、这次开火机会被忽略；
敌人生成则在 `spawn_timer==0` 时保持 0，下一 tick 再试。

**伪随机横坐标**没有用乘法器。`lfsr` 是 16-bit 最大长度 LFSR，每个
PLAYING tick 按抽头 `x^16+x^14+x^13+x^11+1` 移位：

```verilog
lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
```

生成敌人时只取低 8 位 `x=lfsr[7:0]`（0..255），希望映射到
`floor(x × 370 / 256)`，这样范围是 0..368（因为敌人宽 32，最右 left=368）。
它把 370 写成 `256+114`，`114=64+32+16+2`，于是：

```verilog
lfsr_x114 = (x<<6)+(x<<5)+(x<<4)+(x<<1);       // 114*x
enemy_rand_left = x + lfsr_x114[15:8];         // x + floor(114*x/256)
```

这正是整除 256 的移位技巧；它比写一个真正的乘法器省资源，也避免长组合
路径。x=0 时 left=0，x=255 时 left=255+floor(29070/256)=368。

**生成间隔**（第 200–209 行）：

```verilog
function [7:0] spawn_interval(input [7:0] sc);
    if (sc >= 15) spawn_interval = 24;
    else spawn_interval = 54 - 2*sc[6:0];
endfunction
```

这里返回的是 `spawn_timer` 的**重装值**。生成当拍重装 N；之后 N 个 tick
逐拍减到 0，再下一拍才再次生成。因此相邻两次生成的间隔是 `N+1` 个 tick：

- 0 分：N=54，间隔 55 tick ≈ 0.92 s；
- 14 分：N=26，间隔 27 tick ≈ 0.45 s；
- ≥15 分：N=24，间隔 25 tick ≈ 0.42 s。

新局 `spawn_timer=20`，所以第 21 个 tick 第一次生成（约 0.35 s 后）。
分数越高，敌人出现越密，难度逐渐上升。

### 7.6 复位：先进入 START（第 215–244 行）

复位时同时做三件事：

1. `state<=ST_START`、`score<=0`，所有计时/随机数回到初值
   （`anim_tick=0`、`spawn_timer=0`、`fire_cooldown=0`、`lfsr=16'hACE1`）；
2. 玩家 `p_valid=1`，位置贴着底部中心（left=184,top=268）——开始画面上
   也要看到飞船；
3. 8 个敌人和 4 发子弹的 valid 全部清 0，坐标也清零。

注意：复位到 START 时玩家可见，但 FSM 不会在 START 中处理移动/开火，只有
收到开始事件才进入 PLAYING。

### 7.7 `apply_hit`：结算上一帧的碰撞（第 248–269 行）

`apply_hit` 是单拍脉冲，只在 `state==ST_PLAYING` 时生效：

1. 用组合算好的 `enemy_kill_mask[k]` 清除被击杀敌人的 `e_valid`；
2. 对每颗 `hit_bullets[k] && b_valid[k]` 的子弹清 `b_valid`；
3. `kill_count!=0` 时把分数更新为饱和后的 `score_sum`；
4. 若 `hit_player && p_valid`：`state<=ST_GAME_OVER`、`p_valid<=0`。

这里的所有赋值都是非阻塞 `<=`，右边读到的都是**这一拍之前的旧值**。所以
同一次 `apply_hit` 里，清除敌人、清除子弹、加分数、置 GAME_OVER 可以
同时发生，不会出现“先改了敌人导致后面判断不到”的顺序问题。

`hit_player && p_valid` 是防守性条件：玩家可能已经被另一帧置为无效，避免
重复进入 GAME_OVER 或重复清分。

### 7.8 `game_step`：一个 60 Hz 逻辑拍做什么（第 275–383 行）

`if (game_step)` 一开始就令 `anim_tick <= anim_tick+1`，因此：

- START 和 GAME_OVER 状态下动画帧也会继续变化（星空、敌机动图仍显示）；
- PLAYING 才执行下面的移动/开火/生成逻辑。

**（1）开始或重开（非 PLAYING 状态）**

```verilog
if (state == ST_PLAYING) begin
    ...
end else if (start_button) begin
    state <= ST_PLAYING; score <= 0; ... spawn_timer <= 20; ...
    // 玩家回中，敌人/子弹 valid 清 0
end
```

START 和 GAME_OVER 都走这个 `else if`，所以同一个 `start_button` 事件在
两个状态都能开始/重开。PLAYING 状态下按开始键被忽略（游戏不会因误触
重开）。

**（2）PLAYING：伪随机数推进**

`lfsr <= {lfsr[14:0], lfsr[15]^lfsr[13]^lfsr[12]^lfsr[10]};`

每拍移一位，用来生成下一只敌人的横坐标。它是硬件里的确定性伪随机序列，
种子固定，所以每次开局的敌人序列相同——对课堂演示和调试有利，也意味着
它不是用于安全目的的“真随机”。

**（3）PLAYING：玩家水平移动（第 282–299 行）**

```verilog
if (key_left && !key_right) begin
    if (p_left >= 4) begin
        p_left  <= p_left - 4;
        p_right <= p_left + 27;       // old_left - 4 + 31
    end else begin
        p_left <= 0; p_right <= 31;
    end
end else if (key_right && !key_left) begin
    if (p_left >= 364) begin
        p_left <= 368; p_right <= 399;
    end else begin
        p_left  <= p_left + 4;
        p_right <= p_left + 35;       // old_left + 4 + 31
    end
end
```

- 每拍移动 4 个画布像素（2× 放大后屏幕上是 8 像素）；
- 只有**恰好一个方向**有效才移动；左右同时为 1 或同时为 0 都不动；
- 左边界：`p_left>=4` 时才减 4，否则钳在 0；右边 `p_right=31`；
- 右边界：`p_left>=364` 时直接钳到 368，右边 399；否则加 4；
- 由于非阻塞赋值，`p_right` 的右边 `p_left` 是**移动前**的旧值，所以写成
  `old_left + 27` / `old_left + 35`，正好等于“新 left + 31”。

**（4）PLAYING：敌人下降（第 301–311 行）**

遍历 8 个槽位，只有 `e_valid` 才处理：

- 若 `e_top >= 268`：这个 tick 把 `e_valid` 清 0（从底部完整显示一行后离场）；
- 否则 `e_top`、`e_bottom` 同时加 1（整体下移 1 画布像素）。

出生时 `top=0,bottom=31`；到 `top=268,bottom=299` 刚好覆盖玩家所在的
最后一行，下一次 `game_step` 才失效。是否撞到玩家由像素级 mask 判断，
不是仅靠坐标重叠。

**（5）PLAYING：子弹上移（第 313–323 行）**

只有 `b_valid` 才处理：

- `b_top < 6`：下一拍直接失效（再往上就完全出画布了）；
- 否则 `b_top`、`b_bottom` 同时减 6。

子弹出生 `top=252,bottom=267`，与玩家不重叠，位于玩家正上方 1 像素；
每 tick 上升 6 个画布像素（屏幕 12 像素）。

**（6）开火冷却与子弹生成（第 325–336 行）**

```verilog
if (fire_cooldown != 0) fire_cooldown <= fire_cooldown - 1;
if (fire_button && fire_cooldown == 0 && bullet_slot_found) begin
    b_valid[...] <= 1; b_left[..] <= p_left+8; b_right[..] <= p_left+23;
    b_top[..] <= 252; b_bottom[..] <= 267;
    fire_cooldown <= 7;
end
```

- 开火成功当拍把冷却置 7；之后 7 个 `game_step` 递减到 0，再下一个逻辑拍
  才能再次发（两次发射的最小间隔是 8 tick，约 133 ms）；
- 即使冷却为 0，也要有空闲子弹槽才生成；4 发池满时本次 `fire_button` 被
  消费但不出弹；
- 子弹水平范围 `left = p_left+8`、`right = p_left+23`，宽 16，正好在 32 宽
  玩家正中间（左右各留 8 像素）。

**（7）敌人生成（第 338–351 行）**

```verilog
if (spawn_timer == 0) begin
    if (enemy_slot_found) begin
        e_valid[..] <= 1; e_left[..] <= enemy_rand_left;
        e_right[..] <= enemy_rand_left + 31;
        e_top[..] <= 0; e_bottom[..] <= 31;
        spawn_timer <= spawn_interval(score);
    end
end else spawn_timer <= spawn_timer - 1;
```

三种情况：

1. `timer>0`：减 1，继续等待；
2. `timer==0` 且有空槽：立刻生成一只，重装为当前分数对应的 N；
3. `timer==0` 且无空槽：保持 0，每 tick 重试，有空位立即生成。

`score` 用的是本拍移动/计分之前的值（apply 已在前面独立完成），生成间隔
由当前分数决定。

### 7.9 状态转换总结

| 原状态 | 事件 | 新状态 | 额外动作 |
|---|---|---|---|
| 任意 | `rst=1` | `ST_START` | 分数、对象、计时、LFSR 全部复位；玩家可见 |
| `ST_START` | `game_step && start_button` | `ST_PLAYING` | 新局：分数 0、玩家居中、子弹/敌人清空、`spawn_timer=20`、`lfsr=ACE1` |
| `ST_PLAYING` | `game_step` | `ST_PLAYING` | 移动/下降/上升/开火/生成 |
| `ST_PLAYING` | `apply_hit && hit_player && p_valid` | `ST_GAME_OVER` | `p_valid<=0`；同拍击杀仍计分 |
| `ST_GAME_OVER` | `game_step && start_button` | `ST_PLAYING` | 与 START 开始相同的完整初始化 |
| `ST_GAME_OVER` | 其他 `game_step` | `ST_GAME_OVER` | 坐标冻结，`anim_tick` 仍递增 |

暂停不属于这个状态机：暂停时 `state` 仍是 `ST_PLAYING`，只是顶层不送
`game_step`/`apply_hit`，所以这里不需要第四种状态。这也解释了为什么暂停时
LED14 仍亮、另有 LED11 表示暂停。

### 7.10 读这段代码时最容易忽略的点

- **非阻塞队列**：`p_right <= p_left + 27` 右边是旧 `p_left`，这不是
  “先赋值再计算”，而是同一拍并行计算、拍末统一更新；
- **边界写法**：因为“移动后 left + 31 = right”，所以旧 left +27 对应左移
  4；旧 left +35 对应右移 4。若把常数背成就容易写错；
- **PLAYING 下 start_button 被忽略**，不会重新开始；要重开必须先死或复位；
- **动画仍在动 ≠ 坐标还在变**：GAME_OVER 只冻结位置、有效位，`anim_tick`
  每拍仍加，所以画面上的动画帧在闪烁；
- **真随机 vs 伪随机**：LFSR 种子固定，演示可复现；若需要不同开局，可以
  用按键时间/计数器低位去异或种子，但这不是当前需求。

---

## 8. 画布合成与碰撞 `canvas_writer.v`

### 8.1 模块定位与端口（第 41–84 行）

`canvas_writer` 是“每帧只在消隐期工作的软件光栅器（但全部是硬件）”。
它收到一份对象描述符快照后，依次重画背景、敌人、玩家、子弹，并在此过程
中完成像素级碰撞判定。模块没有自己的大存储器：画布 BRAM、mask BRAM 和
四块 ROM 都在顶层/独立模块，writer 只给出地址和读写控制。

| 端口组 | 方向 | 说明 |
|---|---|---|
| `start` / `busy` / `done` | 输入/输出 | 启动、忙指示、单拍完成脉冲 |
| `bg_desc/player_desc/enemies_desc/bullets_desc` | 输入 | 当前对象快照（40-bit ×对象数） |
| `*_rom_addr` / `*_rom_data` | 输出/输入 | 四块 ROM 的读地址与同步读数据 |
| `canvas_we/waddr/wdata` | 输出 | 画布 RGB444 写端口 |
| `mask_re/raddr/rdata` | 输出/输入 | owner mask 读端口 |
| `mask_we/waddr/wdata` | 输出 | owner mask 写端口 |
| `hit_player`、`hit_bullets`、`hit_owners` | 输出 | 本次渲染的碰撞结果，保持到下次 start |

### 8.2 四遍合成：为什么“清屏”不用单独一遍

四遍的顺序是**低优先级先画、高优先级后画**：

```text
第 1 遍 背景（120000 像素）  -> 画满全屏，同时把 mask 全部写 0
第 2 遍 敌人（最多 8×1024）  -> alpha=1 的像素覆盖画布并写 owner mask
第 3 遍 玩家（1024）         -> alpha=1 覆盖画布；读 mask 判 hit_player
第 4 遍 子弹（最多 4×256）   -> alpha=1 覆盖画布；读 mask 判 hit_bullets
```

**背景遍兼任清屏**：画面每一帧都被完整的 400×300 背景覆盖，所以不需要
先花 120,000 个时钟把画布清成黑。背景遍还负责把 120,000 个 mask 像素全部
清 0，为这一帧的敌人 pass 准备干净掩码。若没有这一遍，120,000 的清屏
开销会让整个渲染超过消隐预算。

背景像素全部按不透明处理（即使描述符 valid=0，也只是用黑色写满），所以
画布上不会残留上一帧的旧像素。敌人/玩家/子弹只在 `alpha=1`（位 15=1）时
才写画布；透明像素不写入，因此不会覆盖后面的背景。

> `prio[1:0]` 字段虽然在描述符里，但 writer 实际没有解码它；绘制顺序是
> 由四个固定 pass 的先后决定的。保留 prio 字段只是让描述符格式自说明。

### 8.3 坐标、行基址与 ROM 地址（第 127–185 行）

描述符里 writer 用到的是 `left/top/valid/sign`；`right/bottom` 在 FSM 里用于
维护包围盒/描述完整，writer 不拿它做裁剪。由于 FSM 保证对象完整位于
0..399、0..299 内，writer 直接从 `top,left` 开始写满固定大小即可：

```verilog
wire [17:0] e_obj_base = row_base(e_top) + {9'd0, e_left};
wire [17:0] e_pix_full = e_obj_base + row_base({4'd0, e_oy}) + {9'd0, e_ox};
```

`e_oy/e_ox` 是对象内部偏移（0..31），`e_pix_full` 就是画布线性地址
`(e_top+e_oy)*400 + (e_left+e_ox)`。注意这里**没有裁剪器**：若传入
`left=390` 的 32 宽敌人，会写到下一行。这是当前设计的安全边界由 FSM 的
限位保证，修改生成逻辑时必须自己维持这个不变量。

`row_base` 同样用移位加法代替乘法：

```verilog
row_base = (y<<8) + (y<<7) + (y<<4);   // y*(256+128+16)=y*400
```

使用 18-bit 是让中间加法不溢出，最终写地址时取 `[16:0]`（17 bit 可表示
0..131071，覆盖 119,999）。

四块 ROM 的地址拼接方式：

```text
背景  : {bg_sign, bg_y[5:0], bg_x[5:0]}      13 bit = 2×64×64 = 8192
敌人  : {e_sign, e_oy[4:0], e_ox[4:0]}       11 bit = 2×32×32 = 2048
玩家  : {p_sign, p_oy[4:0], p_ox[4:0]}       11 bit = 2×32×32 = 2048
子弹  : {b_sign, b_oy[3:0], b_ox[3:0]}       9 bit  = 2×16×16 = 512
```

背景画布坐标只取低 6 位，所以 64×64 的星图瓦片无缝平铺到 400×300 的整个
画布（x 方向重复 6.25 次，边界自然截断）。`sign` 来自对应 `anim_tick` 位，
所以同一张精灵有两帧动画可选。

### 8.4 一拍一个像素的同步读流水线（第 120–255 行）

每个 ROM 和 mask 的读都是 **1 拍同步读**：`dout` 在时钟沿之后才对应上一拍
给出的地址。为了让 1 拍延迟不丢像素，writer 维护一组与读数据同拍的元数据
寄存器：

```verilog
reg pipe_valid;       // 上一拍确实发出了一个地址
reg [1:0] pipe_kind;  // 这个像素来自哪块 ROM
reg [16:0] pipe_waddr;// 这个像素要写到画布的哪
reg [2:0] pipe_slot;  // 若是敌人/子弹，是哪个槽位
```

`issue_en/issue_kind/issue_waddr/issue_slot` 是组合逻辑，由当前状态和扫描
计数器决定；每个时钟沿做两件事：

1. 把当前 `issue_*` 填入 `pipe_*`，同时 ROM 采样当前 `*_rom_addr`；
2. 扫描计数器前进，准备下一个地址。

下个周期，ROM 输出 `*_rom_data` 对应 `pipe_kind`，mask 输出 `mask_rdata`
对应同一个 `pix_full`；组合逻辑据此产生画布写使能/数据，在**再下一个时钟沿**
写入 BRAM 并更新碰撞位。写成时序就是：

```text
沿 n   ：发出像素 A 的 ROM/mask 地址；pipe_* 记录 A
周期 n ：ROM/mask 正在读；pipe_* == A
沿 n+1 ：把 A 写入画布/更新 hit；同时发下一个像素 B
```

所有读写仍在同一个 100 MHz `clk` 上，没有真正的第二时钟，也没有跨时钟域。

### 8.5 数据颜色、alpha 与写控制（第 270–302 行）

```verilog
pipe_pixel = case(pipe_kind) ... endcase;
pipe_opaque = pipe_is_bg ? 1'b1 : pipe_pixel[15];
pipe_color  = pipe_is_bg
            ? (bg_valid ? pipe_pixel[14:3] : 12'h000)
            : pipe_pixel[14:3];
assign canvas_we    = pipe_valid && pipe_opaque;
assign canvas_waddr = pipe_waddr;
assign canvas_wdata = pipe_color;
```

16-bit 像素字的格式是 `A[15],R[14:11],G[10:7],B[6:3],000`。取
`[14:3]` 正好拼成 12-bit RGB444；bit15 只用来做“是否写入”的透明开关。

mask 写口的规则：

```verilog
assign mask_we    = pipe_valid && (pipe_is_bg ||
                                  (pipe_is_enemy && pipe_pixel[15]));
assign mask_waddr = pipe_waddr;
assign mask_wdata = pipe_is_enemy ? {1'b1, pipe_slot} : 4'b0000;
```

- 背景的每个像素都写 mask=0（清空）；
- 敌人不透明像素写 `{valid=1, owner[2:0]=slot}`；
- 玩家/子弹不写 mask，只读 mask；
- 如果两个敌人的不透明像素重叠同一坐标，后画的槽位会覆盖前一个 owner。
  mask 只记录“最近画到这个像素的那个敌人”，足以判断有效覆盖；具体归谁
  会影响“同一像素被两颗子弹同时命中”的 owner 归属，但不会漏掉碰撞。

### 8.6 碰撞判定：注意到 alpha 与 mask 的有效位（第 330–339 行）

时序块在每个 `pipe_valid` 周期读取刚返回的像素：

```verilog
if (pipe_is_player && pipe_pixel[15] && mask_rdata[3])
    hit_player <= 1'b1;
if (pipe_is_bullet && pipe_pixel[15] && mask_rdata[3]) begin
    hit_bullets[pipe_slot] <= 1'b1;
    if ((pipe_slot < N_BULLETS) && !hit_bullets[pipe_slot])
        hit_owners[pipe_slot*3 +: 3] <= mask_rdata[2:0];
end
```

只有三个条件同时成立才算像素碰撞：

1. 当前像素属于玩家或子弹；
2. 该精灵像素 `alpha=1`（不透明）；
3. 该画布坐标的 mask `valid=1`（这里有某个不透明敌人）。

因此“包围盒重叠 160 个像素但没有任何共同不透明像素”时不会命中。`hit_player`
是粘性的（本帧任一像素命中即置 1）。`hit_bullets[slot]` 每颗子弹一位；
owner 记录**第一次**命中该子弹的 mask owner，后续命中不会改写它，避免一个
子弹把多个敌人都杀掉。若同一颗子弹先穿过一只敌人的透明边缘、再碰到另一只
敌人的实心像素，记的是第一个“实心重合”像素的 owner，符合“先碰到的敌人
先死”的直觉。

所有 `hit_*` 只在 `start` 时清零，在整次渲染结束时保持稳定；顶层用
`writer_done` 把它们锁进 `_q` 寄存器，等下一拍 `fsm_apply` 提交。

### 8.7 mask 读地址隔离：为什么 WNS 能提高（第 257–267 行）

```verilog
wire mask_read_active = ((state == S_PLAYER) && !work_done && p_valid) ||
                        ((state == S_BULLET) && !work_done && b_valid);
assign mask_re    = mask_read_active;
assign mask_raddr = mask_read_active
                  ? ((state == S_PLAYER) ? p_pix_full[16:0]
                                         : b_pix_full[16:0])
                  : 17'd0;
```

mask BRAM 的读地址在 player/bullet pass 才需要；背景/enemy pass 以及空闲时
强制为 0。若不加 `mask_read_active`，地址多路器会始终连着 `e_slot` 描述的
长组合路径，即使该周期根本不读，也形成很长的时序路径，降低 100 MHz 下的
建立余量。这是工程中“功能一样但时序更好”的一个典型优化。

### 8.8 控制状态机与扫描计数器（第 307–496 行）

writer 的控制状态只有五个：

| 状态 | 工作 |
|---|---|
| `S_IDLE` | `busy=0`，等 `start`；启动时清空所有 hit 位和计数器 |
| `S_BG` | 背景扫描：`bg_px` 0..119999，`bg_x/bg_y` 同步维护 |
| `S_ENEMY` | `e_slot` 0..7，每槽 32×32 扫描；无效槽 1 拍跳过 |
| `S_PLAYER` | 一个 32×32；若 `p_valid=0` 直接跳 |
| `S_BULLET` | `b_slot` 0..3，每槽 16×16；无效槽 1 拍跳过 |

背景的 `bg_px` 是线性地址，`bg_x/bg_y` 只用于生成 ROM 的局部坐标；到
`(399,299)` 时 `work_done<=1`。敌人/玩家/子弹用 `*_ox/*_oy` 二维嵌套计数，
到右下角时递增 `*_slot` 或置 `work_done`。

每个 pass 在 `work_done=1` 后不会立刻切状态，而是等 **`pipe_valid==0`**：
这表示最后一个像素已经从 ROM 返回、写入画布并完成碰撞更新。最后一个 pass
等到流水线清空后：

```verilog
state <= S_IDLE; busy <= 0; done <= 1;
```

`done` 只拉高一拍（`done <= 1'b0` 在时钟块开头默认执行），`hit_*` 不清零，
一直保持到下次 `start`。这就是“done 后结果稳定”的契约。

### 8.9 时间预算：130,248 与 137,760 这两个数

最坏情况是所有 8 个敌人、4 发子弹都有效：

```text
背景       120,000
敌人    8 × 32×32 = 8,192
玩家       32×32   = 1,024
子弹    4 × 16×16 = 1,024
--------------------------------
合计              = 130,240 个像素发射
```

再加上流水线排空/状态切换的 8 个时钟，仿真实测为 **130,248 个 clk100**。

场消隐窗口从 `field_active` 下降沿到下一次有效视频开始：共 137,760 个
clk100（68,880 个 50 MHz 像素节拍，**1.3776 ms**）。因此：

```text
余量 = 137,760 − 130,248 = 7,512 个 clk100 = 75.12 µs
```

这给 100 MHz 下 +0.449 ns 的建立时间裕量与约 5.4% 的周期余量。固定参数下
该渲染不会跨入有效显示区，故单缓冲也不会撕裂；若增加对象/分辨率/每槽像素
数，必须先重新核算这个预算，并用 `tb_canvas_writer` 的最坏场景回归。

### 8.10 修改 writer 时必须保持的不变量

- 背景 pass 必须覆盖全部 120,000 像素并清 mask；
- 敌人 pass 必须在玩家/子弹 pass 之前，否则 mask 不完整；
- 每个 pass 的 issue、ROM 地址、`pipe_kind`、`pipe_waddr`、mask 地址必须
  同拍对应；不要漏掉任何一路元数据；
- `pipe_valid` 要覆盖最后写入的排空拍，且 `done` 只能在 pipeline 空了以后
  发；
- 所有 `hit_*` 在 `start` 清、在 `done` 前稳定、在下次 start 前保持；
- `mask_read_active` 的隔离不能删，否则时序余量可能变差。

---

## 9. 屏幕 HUD `hud_overlay.v`

### 9.1 为什么在输出端叠加，而不是写进画布

HUD 要显示 `SCORE 000` 以及 START/GAME_OVER/PAUSED 提示。如果让它成为
`canvas_writer` 的第五个 pass，每画一个 HUD 像素都要额外占用场消隐的写周期，
很容易把原本只剩 7,512 个时钟的余量用光；而且 HUD 的文字会挤占原本的
400×300 画布区域。

`hud_overlay.v` 选择了另一条路：它是 **VGA 输出端的组合多路器**。
`vga_driver` 输出屏幕坐标 `screen_x/screen_y`、画布颜色 `vga_rgb`；HUD 根据
坐标判断“这个屏幕像素是否在 HUD 区域”，若在就返回一个 HUD 颜色，否则透明。
顶层：

```verilog
assign vga_rgb_out = (vga_active && display_ready && hud_active)
                   ? hud_rgb : vga_rgb;
```

它**完全组合、不写任何 BRAM、不加时钟周期**，所以 `canvas_writer` 的写预算
一点没变；而且屏幕是 800×600，HUD 直接在屏幕像素空间排版，不受画布 2×
放大的限制。第一帧画布尚未就绪时 `display_ready=0`，HUD 也不会提前显示。

### 9.2 端口与颜色约定（第 19–36 行）

| 端口 | 说明 |
|---|---|
| `screen_x[9:0]`、`screen_y[9:0]` | 当前输出像素的屏幕坐标；与 `active_video`/`rgb` 同拍对齐 |
| `game_state[1:0]` | 来自 FSM 的 0 START / 1 PLAYING / 2 GAME_OVER |
| `paused` | 来自顶层的暂停标志（只在 PLAYING 时可能为 1） |
| `score[7:0]` | 0..255 的二进制分数 |
| `hud_active` | 1 表示该像素被 HUD 占用，顶层应选 `hud_rgb` |
| `hud_rgb[11:0]` | RGB444 颜色：`HUD_BG=112`（深蓝）、`HUD_TEXT=FFF`（白）、`HUD_ACCENT=3DF`（青） |

`banner_mode` 用两位编码当前该显示哪个中央提示：

```verilog
wire [1:0] banner_mode = paused ? 2'd3 :
                         (game_state == ST_START)     ? 2'd1 :
                         (game_state == ST_GAME_OVER) ? 2'd2 : 2'd0;
```

即 `paused=1` 时暂停提示优先级最高（3），START 为 1，GAME_OVER 为 2，
正常 PLAYING 为 0（不画中央提示框）。

### 9.3 二进制分数转十进制（第 38–50 行）

屏幕想显示 `SCORE 137`，而 `score` 是二进制 `8'd137`。组合逻辑先拆出百/十/
个位：

```verilog
wire [3:0] hundreds = (score>=200) ? 2 : (score>=100) ? 1 : 0;
wire [7:0] rem100   = score - hundreds*100;
wire [3:0] tens     = rem100 / 10;
wire [3:0] ones     = rem100 - tens*10;
```

因为分数只有 0..255，百位只需比较 100/200 两档；`rem100/10` 是除以常量 10，
Vivado 会综合成比较/移位加减的小组合逻辑，不需要实际的除法器 IP 或 DSP。
`score_char()` 再把 `hundreds/tens/ones` 加上 `8'h30` 转成 ASCII 数字字符。
结果固定打印三位（`0` 显示为 `000`，`7` 显示为 `007`），位置不会随位数
左右抖动。

### 9.4 小程序点阵字库（第 55–428 行）

文件里最长的两个 `function` 不是存储 ROM，而是两个组合查找表：

**`glyph_row(ch,row)`：字符的一行像素**

- `ch` 是 8-bit ASCII 码，`row` 是 0..6（共 7 行）；
- 返回值是 5-bit，代表该行 5 列中哪些列点亮；
- 注释说明 **bit 4 是最左列**（MSB 对应屏幕左侧）；渲染时用
  `g[4-col]` 取出 `col=0..4` 的那一列；
- 只收录本工程提示文字用到的字符：大写字母 A–Z 中的
  A/B/C/D/E/G/L/M/N/O/P/R/S/T/U/V，以及数字 0–9。没有收录的字符返回 0；
- 例如字符 `'P'` 的 7 行是 `11110,10001,10001,11110,10000,10000,10000`。

**`text_char(text_id,index)`：字符串的第 index 个字符**

| `text_id` | 字符串 | 使用场景 |
|---:|---|---|
| 1 | `STELLAR PATROL` | START 标题（14 字符） |
| 2 | `PRESS BTNU OR ENTER` | START / GAME_OVER 第二行（19 字符） |
| 3 | `GAME OVER` | GAME_OVER 标题（9 字符） |
| 4 | `PAUSED` | 暂停标题（6 字符） |
| 5 | `PRESS BTNC OR P` | 暂停第二行（15 字符） |

`score_char(index)` 单独处理 9 个字符的 `SCORE nnn`：前 6 个是固定的
`S,C,O,R,E,空格`，后 3 个动态取数百/十/个位 ASCII。

这样做的好处是：字库、字符串都在 RTL 内部，不依赖外部字库文件、不占一块
额外的 BRAM；代价是这套 5×7 字体只有大写字母和数字，且必须手动补齐所有
用到的字形。以后新增文字时要同时往 `glyph_row` 加每个字母的 7 行图案，并在
`text_char` 增加字符串条目。

### 9.5 像素怎样变成一个字符位（第 430–474 行）

HUD 的坐标系是屏幕坐标（800×600），不是画布坐标（400×300）。每个字符：

- 5×7 点阵**横纵各放大 2 倍**，所以字形实际是 10×14 屏幕像素；
- 字符格宽度取 16 个屏幕像素（10 像素字形 + 6 像素间距），高度 16；
- 索引 `idx = xoff[8:4]`，即 `xoff/16`（右移 4 位）；
- 列 `col = xoff[3:1]`，即 `(xoff & 15)/2`，取 0..7；
- 行 `row = (y-y0)>>1`，取 0..6；
- 只有 `col<5 && row<7 && glyph_row(...)[4-col]` 才把像素涂成字符色。

具体区域：

| 区域 | 屏幕条件 | 颜色/行为 |
|---|---|---|
| 顶部状态栏 | `screen_y < 32` | 整行铺 `HUD_BG` |
| 分数文字 | `y=9..22`、`x=16..159` | `SCORE` 为青色，三位数字为白色 |
| 中央提示框 | `banner_mode!=0` 且 `x=208..591`、`y=242..337` | 深蓝底、2 像素青色描边 |
| 提示第一行 | `y=254..267` | 白色；START 标题 x=288、GAME_OVER x=328、PAUSED x=352 |
| 提示第二行 | `y=286..299` | 青色；`PRESS BTNU OR ENTER` x=248、`PRESS BTNC OR P` x=280 |

`base_x`、`text_id`、`text_len` 根据 `banner_mode` 由 `case` 选择；右边界用
`base_x + text_len*16` 防止读取字符串表之外的字符（超出部分被忽略）。
文字颜色与提示框边界是纯组合赋值：默认先设底色，然后按条件覆盖成描边色/
文字色，最后 `always @(*)` 输出。

### 9.6 和顶层、VGA 的配合（为什么没有额外延迟）

`vga_driver` 在 `pix_ce` 沿把 `screen_x/screen_y` 和 `active_video` 一起
寄存输出，所以 HUD 用这两个坐标算 `hud_rgb` 时，它对应的正是当前
`canvas_rdata` 像素。顶层只用 `vga_active && display_ready && hud_active`
做一个组合选择，没有额外打拍，因此不会出现“文字比画面晚一个像素”或错位。

注意 `hud_overlay` 本身 **没有 reset**，也没有寄存器；这对纯组合模块是正常
的。它的 `hud_active/hud_rgb` 只依赖输入，若输入 X 可能导致仿真 X，但综合
后是纯组合逻辑。对于实际硬件，屏幕上电时 `display_ready=0` 会直接将输出遮
成黑色，避免显示未定义内容。

### 9.7 改 HUD 时的操作建议

- 只改显示：修改 `banner_mode`、字符串表、`base_x/text_len` 或颜色常量；
- 加新字符：在 `glyph_row` 中按 `case(ch)` 加 7 行 pattern；
- 加新提示状态：给 `banner_mode` 增加编码，并在两行 `case` 中给出
  base_x/text_id/text_len；别忘了同步宽度；
- 改完必须重新跑顶层仿真（`tb_game_top` 会检查 HUD 在可见区叠加）并看
  一帧实际输出，因为字宽/坐标是手算的，容易出一两个像素偏差；
- 如果只是改字库图案，建议优先改生成脚本并重新生成，避免在 23 KB 的
  字库函数里手工翻找。

---

## 10. 生成式 ROM `obj_rom_*.v`

### 10.1 四块 ROM 的规格

| 文件 | 尺寸 | 地址位宽 | `DEPTH` | 内容 |
|---|---:|---:|---:|---|
| `obj_rom_background.v` | 64×64×2 帧 | 13 | 8192 | 无缝星空瓦片 |
| `obj_rom_enemy.v` | 32×32×2 帧 | 11 | 2048 | 敌人两帧精灵 |
| `obj_rom_player.v` | 32×32×2 帧 | 11 | 2048 | 玩家两帧精灵 |
| `obj_rom_bullet.v` | 16×16×2 帧 | 9 | 512 | 子弹两帧精灵 |

这四个文件都很大（背景 8,221 行；敌人/玩家 2,077 行；子弹 541 行），
但结构完全一样：

```verilog
module obj_rom_bullet (
    input  wire        clk,
    input  wire [8:0]  addr,
    output reg  [15:0] dout
);
    localparam integer DEPTH = 512;
    (* rom_style = "block" *) reg [15:0] rom [0:DEPTH-1];
    initial begin
        rom[0] = 16'h0000;
        ...
        rom[511] = 16'h....
    end
    always @(posedge clk) dout <= rom[addr];
endmodule
```

`initial` 里的 `rom[n] = ...` 是**综合用初始化常量**，Vivado 会把整块数组
推断成 Block ROM；不是“只能在仿真用”的语句。文件头明确写着
`AUTO-GENERATED FILE - DO NOT EDIT MANUALLY`，请勿直接手动修改像素值。

### 10.2 像素字 RGBA4440 与地址顺序

每个像素 16 bit：

```text
 bit15  alpha（1=不透明，0=透明）
 bits14:11 R（4-bit）
 bits10:7  G（4-bit）
 bits6:3   B（4-bit）
 bits2:0   保留，恒为 000
```

所以 `16'hBFF` 对应“alpha=1, R=B, G=F, B=F”；`16'h0000` 是透明像素。
透明像素的颜色是什么并不重要，因为 writer 只在 alpha=1 时写画布/写 mask。

地址不是简单的线性 `y*宽+x`，而是按帧/坐标拼出来的：

```text
背景  addr = {sign, y[5:0], x[5:0]}       （sign=1 位）
敌人  addr = {sign, y[4:0], x[4:0]}
玩家  addr = {sign, y[4:0], x[4:0]}
子弹  addr = {sign, y[3:0], x[3:0]}
```

`sign` 是最高位，表示动画帧 0/1。例如敌人的 `sign=1, oy=3, ox=5` 对应
地址 `1*1024 + 3*32 + 5 = 1061`。这就是为什么 FSM 的 `anim_tick` 位的名字
在描述符中叫 `sign`——它既是 animate 也是帧选择位。

背景在画布上并不是只画 64×64，而是取 `bg_x[5:0]/bg_y[5:0]` 反复平铺；
所以 `bg_y` 即使到 299 也只取低 6 位，不会越界，也不会重复分配 400×300
像素 ROM。

### 10.3 生成链：PNG → COE → Verilog

仓库中权威的像素源是 `assets/png/*_sheet.png` 和由它们生成的
`assets/coe/*.coe`；RTL 里的 ROM 是最后一步产物。工具链：

```text
tools/gen_art.py        程序化绘制内置原创 PNG（背景、敌人、玩家、子弹）
        ↓
tools/png_to_coe.py     PNG → 16-bit COE（RGBA4440，按 sign/y/x 排列）
        ↓
tools/coe_to_verilog.py COE → 自包含的 obj_rom_*.v
```

一键重建：

```powershell
cd VGA_GAME
python tools/build_assets.py            # 会重新生成内置 PNG、COE、ROM
python tools/build_assets.py --skip-art # 保留你替换的 PNG，只重建 COE/ROM
```

如果自己画 PNG：一张 sheet 要按纵向排列两帧（`sign=0` 在上、`sign=1` 在下），
尺寸要匹配（背景 64×64 每帧、敌人/玩家 32×32 每帧、子弹 16×16 每帧），
然后跑 `--skip-art`。默认 alpha 阈值 128 会转成 1-bit alpha。务必让
`python -m unittest discover -s tools -p "test_*.py"` 通过，它会检查 PNG、
COE 与生成 ROM 三者一致，防止只改了一半。

### 10.4 为什么 ROM 是同步读的

`always @(posedge clk) dout <= rom[addr];` 是标准同步 ROM 模板。与异步读
（`assign dout = rom[addr]`）相比，同步读更容易被 Vivado 映射为
BRAM 并具有更好时序；整个 `canvas_writer` 的流水线就是围绕“一拍后数据
才有效”设计的。若把 ROM 改成异步读，`pipe_valid` 与 counter 的配合会错位
一个像素，造成整帧向右/向下偏移。

---

## 11. 把一次游戏过程串起来

这一节按时间顺序把前面的模块串起来，适合照着讲一遍。

### 11.1 上电/复位：为什么先黑一下

1. 板子加载比特流后，`CPU_RESETN` 默认按下或上电复位，`rst_n=0`；
   `reset_sync` 两级清零，`rst=1`；所有寄存器进入初值：
   - FSM：`ST_START`、分数 0、玩家可见居中、无敌/弹；
   - writer：`S_IDLE`、`busy=0`、`hit_*=0`；
   - VGA：计数器 0，`active_video=0`、`field_active=0`；
   - `display_ready_r=0`、`init_pending=1`。
2. 复位释放后，VGA 从头开始扫第一帧。因为 `display_ready=0`，即使有效区
   的 `active_video=1`，`vga_rgb` 也被强制为 0——屏幕是黑的，不会把
   BRAM 上电随机值显示出来。
3. 第一帧走到 `field_active` 下降沿，`blank_start` 出现。此时
   `init_pending=1`，即使 `pending_ticks=0` 也会 `writer_start=1`。
4. writer 在约 1.3 ms 内画完背景、玩家，并把 `done` 拉高一拍；顶层捕获
   零碰撞结果，`display_ready_r<=1`。从下一帧开始，屏幕出现星空、底部飞船、
   顶部 `SCORE 000` 和中央 `STELLAR PATROL / PRESS BTNU OR ENTER` 提示
   （HUD 也受 `display_ready` 门控）。

### 11.2 按下开始：从 START 到 PLAYING

无论用户按板载 **BTNU** 还是键盘 **Enter**：

1. 按下产生一个 100 MHz 单拍 `press`（板载还会经过 10 ms 消抖；键盘是
   10 ms 内的多次扫描码只保留一次单拍）；
2. 如果当前不是 `fsm_step` 拍，顶层把事件写入 `start_latched=1`，一直保持；
3. 等到一个 `frame_tick` 到来，它只让 `pending_ticks` 增加；下一次场消隐
   开始，writer 先把当前 START 画面再画一遍；
4. `writer_done` 后依次 `APPLY`（无碰撞）→ `STEP`（`fsm_step=1`）。FSM
   在 START 状态看到 `start_button`，把 `state` 改为 `ST_PLAYING`，清空分数、
   敌人、子弹，玩家回中，`spawn_timer=20`；`anim_tick` 重新从 0 开始；
5. 这个 tick 不会立刻被显示：它发生在本帧消隐末尾，下一帧的消隐期才开始
   按新状态重画；所以视觉上玩家会在下一个更新帧看到提示框消失/LED14 亮。

### 11.3 移动一次：A 键从键盘到玩家坐标

```text
USB 键盘
  → 板载 USB HID Host（J5）把 HID 报告转成 PS/2 Set-2
  → ps2_clk/data 同步、滤波
  → ps2_keyboard 收到 make A = 1C
  → left_level <= 1（一直保持，直到 break F0 1C）
  → game_top: left_level = key_left_level | kb_left_level
  → FSM 的 key_left 输入
  → 每个 game_step：若 key_left && !key_right 则 p_left -= 4
  → 下一次 writer 渲染时按新 p_left/p_top 读玩家 ROM 并重画
```

如果按的是板载 **BTNL**，则先经过 `key_debounce`：原始引脚高有效 → 顶层
取反 → 两级同步 + 10 ms 稳定 → `key_left_level=1`，之后同样进入 FSM。

可见移动不是按键直接改屏幕，而是“按键电平 → 下一个 60 Hz tick 改坐标 →
下一个 VGA 帧的消隐期重画”三步。人眼看起来是连续的 60 Hz 平滑移动。

### 11.4 发一发子弹：坐标从玩家继承

1. 按 **BTND** 或键盘 **Space/J** → `fire_press` 单拍 → `fire_latched=1`；
2. 下一次 `game_step`，FSM 的 PLAYING 分支检查
   `fire_button && fire_cooldown==0 && bullet_slot_found`；
3. 成功则选最小空闲槽，设 `b_top=252,b_bottom=267`，
   `b_left=p_left+8,b_right=p_left+23`，`b_valid=1`，`fire_cooldown=7`；
4. 以后每个 `game_step` 子弹 `top/bottom` 减 6；到 `b_top<6` 时下一个
   tick 清 valid；
5. 每个 game_step 会消耗 `fire_latched`（顶层用 `fire_latched<=fire_press`
   更新），所以上一发不会在下一拍重复发射。

### 11.5 一次命中：渲染器发现、FSM 结算

```text
game_step 移动完对象
        ↓（下一帧消隐）
writer：背景 → 敌人 → 玩家 → 子弹
        ↓ 子弹 pass 的某个不透明像素和 enemy mask 重合
hit_bullets[slot]=1, hit_owners[slot]=首个重合敌人的槽位
        ↓ writer_done（一拍）
game_top 把 hit_* 存进 hit_*_q，进入 SCH_APPLY
        ↓ fsm_apply
FSM：清被击中敌人和子弹的 valid，score += kill_count（饱和 255）
        ↓ 下一拍 SCH_STEP
若有 pending tick：game_step，继续移动/生成
        ↓ 下一帧消隐
writer 重画：被击中的敌人和子弹已不再出现，HUD 读到的 score 已加 1
```

如果同一次渲染里既击杀了敌人又撞到了玩家：`apply_hit` 同时清敌人/子弹、
加分、置玩家无效和 `ST_GAME_OVER`；分数保留，下一帧 HUD 显示 GAME_OVER
和最终分数。

### 11.6 暂停与恢复

PLAYING 中按 **BTNC** 或 **P/Esc**：

1. `pause_press` 把 `pause_pending` 置 1（若当前 `RENDER`，这一帧仍会画完）；
2. 调度器回到 `SCH_IDLE` 后，`paused <= ~paused`、`pause_pending<=0`；
3. `paused=1` 时：`writer_start` 被禁止，`pending_ticks` 每拍清 0，
   `fsm_step` 永不出现；FSM 的对象、分数、动画计数都不变；
4. VGA 仍以 72.19 Hz 读取最后一次完整画布，只是 HUD 根据 `banner_mode`
   叠出 `PAUSED` 框；LED11 亮；
5. 再按一次同一键，IDLE 时 `paused` 翻回 0，下一 tick 才继续累加；暂停期间
   错过的 ticks 不会补跑，所以恢复是从原位继续。

### 11.7 GAME_OVER → 重开

1. 玩家被撞的同一帧：`apply_hit` 置 `state=ST_GAME_OVER`、`p_valid=0`；
2. 此后 `game_step` 仍可能出现：`anim_tick` 递增、背景/敌人动画继续变化，
   但坐标不再更新；HUD 显示 `GAME OVER / PRESS BTNU OR ENTER`；
3. 按 BTNU/Enter：`start_latched=1`；下一个 `game_step` 在 GAME_OVER 分支
   中执行与 START 相同的初始化，`state=ST_PLAYING`，分数回到 0；
4. 从下一帧开始，画面中玩家回到中心、敌人/子弹全部消失。

### 11.8 60 Hz 与 72.19 Hz 为什么能共存

一次 `frame_tick` 只做 `pending_ticks++`，绝不直接写画布。VGA 的每一帧
72.19 Hz，每到场消隐才问一次“有没有待处理 tick”；若有就渲染当前对象，
渲染结束后再消费一个 tick。因此：

- 显示端仍是连续的 72.19 Hz 扫描，不会因为游戏是 60 Hz 出现同步问题；
- 游戏逻辑推进频率平均 60 Hz，偶尔某帧没有新 tick 就重复显示上一张画布；
- 渲染和修改对象严格分开：`RENDER` 期间对象禁止变，`APPLY` 后才 `STEP`；
- 两个帧率不同不会在同一帧里一边读一边写画布，因为所有写都发生在
  `field_active=0` 的场消隐窗口内。

---

## 12. 时序、资源与验证结果

### 12.1 时钟域与复位

整个设计只有一个 100 MHz 时钟 `clk`（E3）。`pix_ce`、`frame_tick`、
`game_step`、`apply_hit` 全都是**同步逻辑产生的时钟使能/单拍脉冲**，不是
真正的分频时钟。这样做的意义：

- 不需要写跨时钟域约束，Vivado 只需分析一个时钟；
- 避免 fabricated clock（逻辑产生的时钟）造成 skew/门控问题；
- `pix_ce` 只是在 `always @(posedge clk)` 里的 `if` 条件，寄存器仍按
  100 MHz 触发，但每两拍才更新一次，效果等于 50 MHz 像素时钟。

异步输入只有：`CPU_RESETN`（两级同步）、5 个 BTN（同步+10 ms 消抖）、
PS/2 两线（两级同步+320 ns 数字滤波）；这些端口在 XDC 中加了 `set_false_path`。

### 12.2 最终 Vivado 结果（2019.1，xc7a100tcsg324-1）

| 指标 | 结果 |
|---|---:|
| 综合 | `synth_design Complete!` |
| 实现+写比特流 | `write_bitstream Complete!` |
| WNS（建立） | **+0.449 ns**（MET），TNS 0.000 ns，0 failing endpoints（4188） |
| WHS（保持） | **+0.109 ns**（MET），THS 0.000 ns，0 failing endpoints |
| Slice LUT | 1269 / 63,400（2.00%） |
| Slice FF | 705 / 126,800（0.56%） |
| Block RAM Tile | 70 / 135（51.85%）：69 RAMB36E1 + 2 RAMB18E1 |
| DSP | 0 / 240 |
| DRC | **0 violations** |
| Methodology | 无 Error/Critical Warning；28 条 SYNTH-6（BRAM 可选输出寄存器提示）、30 条 TIMING-18（VGA/LED 输出无外部延迟约束） |
| 比特流 | `artifacts/vga_game.bit`，3,825,893 bytes，SHA-256 `b240fab0…44674e2` |

最终版本的最差建立路径是
`u_writer/b_slot_reg[1]/C → enemy_mask_mem_reg_0_2/ENBWREN`（+0.449 ns）；
最差保持路径是 `u_writer/hit_bullets_reg[1]/C → hit_bullets_q_reg[1]/D`
（+0.109 ns）。完整报告在仓库 `reports/`，这里的数值以文档生成时的
`reports/build_summary.txt` 为准。

### 12.3 验证矩阵

| 验证 | 结果 | 证据 |
|---|---|---|
| Icarus Verilog RTL 回归 | **5/5 PASS** | `reports/sim/`、`build/sim/` |
| Python 素材工具链测试 | **8/8 OK** | `tools/test_tools.py` |
| 最坏画布渲染 | 130,248 周期 < 137,760 周期，余量 7,512（75.12 µs） | `tb_canvas_writer` |
| 100 MHz 时序 | WNS +0.449 ns / WHS +0.109 ns，0 failing endpoints | `reports/post_impl_timing*.rpt` |
| DRC | 0 violations | `reports/post_impl_drc.rpt` |

五个 RTL 测试的分工：

1. **`tb_key_debounce`**：两级同步；少于 4 个采样的抖动不产生 press；
   一次干净按下产生恰好一个单拍 press/release；复位和重复按下行为正确。
2. **`tb_vga_driver`**：完整 692,640 个像素时隙逐拍对照参考模型；
   480,000 个 active 像素；hsync/vsync、field_active、2× 画布地址、
   RGB 颜色、`screen_x/screen_y` 对齐全部检查。
3. **`tb_canvas_writer`**：独立黄金模型逐像素对照 120,000 个 RGB 和 mask；
   检查 alpha、优先级、重复 owner 只加 1 分、包围盒重叠 160 像素但无共同
   不透明像素的负例；最坏时间 130,248 周期。
4. **`tb_space_shooter_fsm`**：复位/START、左右移动与 0..368 限位、双键
   抵消、开火冷却、4 发池、LFSR 首生/次生间隔、子弹/敌人移动与失效、
   单杀/多杀计分、玩家命中 GAME_OVER、重开清零。
5. **`tb_game_top`**：使用真实 VGA 时序、真实 400×300 画布、真实 ROM 和
   writer/FSM，仅把消抖改成 8 拍、`FRAME_TICK_CYCLES` 改成 500,000 来加快
   仿真。覆盖：黑屏保护；按真实高有效极性释放 BTNL/BTNR 为 0；BTNU 开始；
   BTND 发弹；真实像素管线命中/加分/移除；BTNC 暂停后超过一个 tick 仍冻结；
   键盘 P 恢复；玩家真实碰撞 GAME_OVER；键盘 Enter 重开；键盘方向键/ A /
   Space；LED8/9/10 诊断；HUD 叠加；全程 `render_overrun=0`。

`tb_game_top` 的加速只用于仿真；**上板默认** `FRAME_TICK_CYCLES=1,666,667`
（59.999988 Hz，100 MHz÷1,666,667），`DEBOUNCE_CYCLES=1,000,000`（10 ms）。
仿真不能替代实体板卡验证：截至本文档，硬件上的最终回归仍需把最新
`artifacts/vga_game.bit` 重新烧录后确认（此前用户已实测并定位到 BTN*
高有效极性问题，这版已修正）。

### 12.4 复现命令

```powershell
cd VGA_GAME

# 1) RTL 回归（Icarus 在 PATH；Windows 上如临时目录不可写请设 TMP/TEMP）
python tools/run_sim.py
# 2) 素材工具链测试
python -m unittest discover -s tools -p "test_*.py"
# 3) Vivado 重新综合/实现/写 bit
vivado -mode batch -source vivado/build.tcl -nojournal -nolog -tclargs -jobs 6
```

---

## 13. 容易混淆的知识点与调试方法

### 13.1 读本工程必须分清的 Verilog 语义

| 容易混淆的点 | 正确理解 | 本工程例子 |
|---|---|---|
| `=` 与 `<=` | 时序 `always @(posedge clk)` 里用非阻塞 `<=`，右边先算、拍末更新；组合 `always @(*)`/`assign` 用组合语义 | `p_right <= p_left + 27` 用的是旧 `p_left` |
| `reg` 不一定是寄存器 | `always @(*)` 的 `reg` 是组合变量，综合成 LUT/多路器；只有时钟沿赋值的才变触发器 | `pipe_pixel`、`issue_waddr` 都是组合 `reg` |
| 数组 vs 位选 | `reg [8:0] e_left [0:7]` 是 8 个 9-bit 数组元素；`enemies_desc[g*40 +:40]` 是 40 位位选 | FSM 的 `e_left[g]`、writer 的 `enemies_desc` |
| `{a,b,c}` | 拼接，左高右低；写描述符时顺序必须和取位一致 | `{PRIO_PLAYER, anim_tick[2], p_valid, p_right, ...}` |
| 位宽 | 加法结果要留进位；比较长度要一致 | `score_sum` 9 bit 用 bit8 判断 255 饱和；`p_right <= p_left + 9'd35` 用 9 bit |
| 有符号 | 本工程所有坐标、计数器都是无符号；不要随意用 `integer` 做硬件数据通路 | 循环变量 `integer` 只用于展开/遍历 |
| 阻塞赋值写组合默认值 | `always @(*)` 开头先给所有输出赋初值，避免生成 latch | writer `issue_en=0`；HUD `hud_active=0`；FSM 的查询循环先清 0 |
| `initial` 在可综合 ROM 里 | 对 FPGA Block ROM 可综合为初始化内容；不是 testbench 专用 | `obj_rom_*.v` 的 `rom[n]=16'h...` |
| `generate for` | 在编译/综合前展开成多份并行硬件；不能像软件循环一样写顺序状态 | 8 个敌人描述符、4 个子弹描述符 |

一个小练习：若把 `p_right <= p_left + 9'd35;` 改成
`p_right <= p_left + 9'd4 + 9'd31;` 结果一样；但若写成
`p_left <= p_left + 4; p_right <= p_left + 31;` 由于两行都是非阻塞，
`p_right` 仍用旧 `p_left`，右边会少 4。理解这一点就知道为什么原代码写
`old_left + 35`。

### 13.2 架构与时序 FAQ

**Q1：为什么不用 `active_video` 检测一帧结束？**

`active_video` 在每个行消隐（水平 blank）都会变 0，一帧会掉 600 多次。
`field_active` 是专门为调度器生成的：只在最后一个可见像素
（第 628 行、x≥984）之后掉一次，到下一帧第 29 行开始才升。
`blank_start = field_active_d && !field_active` 才是每帧唯一一次的启动边沿。

**Q2：为什么单缓冲可以无撕裂？**

撕裂来自“显示控制器正在读某帧时，另一路同时改写它”。本设计只在
`field_active=0` 的 1.3776 ms 场消隐内改写画布，writer 最坏 1.30248 ms 完成，
下一行有效视频回来前已经停止；有效显示期间 `canvas_writer` 不写。于是
VGA 在整个可见帧里读的是同一份完整画布，不需要双缓冲。

**Q3：为什么不直接用 60 Hz 刷新？**

VGA 的 800×600@72 Hz 时序要求固定 1040×666 计数；游戏按 60 Hz 节拍。
如果每次都等 60 Hz 整帧刷新，就需要在 16.67 ms 内分配读写，容易出现
资源/读写冲突且显示会闪。本设计让显示固定 72.19 Hz，游戏逻辑用
`pending_ticks` 在每次消隐“按需”更新；两者解耦，画面稳定、逻辑频率准确。

**Q4：为什么要 `pending_ticks` 而不直接用一个 60 Hz 的标志？**

60 Hz tick 可能落在一帧的任意时刻，包括 writer 正在 RENDER 时。此时不能
立即改对象（会破坏渲染快照），也不能丢弃 tick（游戏速度会变慢）。所以只
累加一个 0..3 的饱和计数器；等到下一次可写窗口结束再消费一个。最多积压 3
拍，仿真故意用更快的 tick 使其饱和，验证不会溢出。

**Q5：为什么 `score_sum[8]` 是 1 就写 255？**

`score` 是 8-bit（0..255），`kill_count` 最多 8；9-bit 相加结果的 bit8 代表
“≥256”。正常饱和到 255；例如 score=254 时同帧击杀 2 只，和=256 → 255；
score=255 时再击杀仍 255。

**Q6：`hit_owners` 的一颗子弹只记一个 owner，够吗？**

游戏规则是一发子弹击中一个敌人后自己消失，不能穿透多个敌人。渲染时
按像素扫描，记录第一个实心重叠像素处的敌人 mask owner；若第二只敌人
也重叠同一颗子弹，因为 `hit_bullets[slot]` 已经为 1，不再改 owner，FSM
只杀第一只。之后子弹在该次 `apply_hit` 被清除。这与单发子弹规则一致。

**Q7：为什么描述符里的 `priority` 看起来没用到？**

writer 的绘制先后是硬编码的：背景（0）→敌人（1）→玩家（2）→子弹（3）。
这些值留在描述符里表达“期望的层级”，但当前合成器不读取 `[39:38]`；
所以顺序画错了（例如把子弹 pass 放到敌人前）不能靠 prio 字段修正，必须改
状态机 pass 顺序。保留的字段可以给示波器/调试/后续扩展读取。

**Q8：键盘明明插 USB，为什么 RTL 叫 PS/2？**

Nexys A7 板上的 USB HID Host 芯片负责 USB 枚举；对 FPGA 它只输出
PS/2 兼容的 `PS2_CLK/PS2_DATA` 扫描码。FPGA 不需要 USB 协议栈，只需读
这两根线；这与 Digilent 官方 Keyboard demo 的架构一致。

**Q9：用户曾按 A/D 时 LED8/9 亮但飞船不动，为什么？**

这是本工程一次真实的极性 bug：Nexys A7 的五个 BTN* 都是**高有效**，但
最早代码把它当低有效。松开 BTNL/BTNR 时，两级同步读到高电平，取反后
被消抖当成“按下”，所以 `key_left_level=key_right_level=1`。键盘解码出
的 `kb_left_level` 即使为 1，经 OR 后两边也同时为 1；FSM 的“左且非右/
右且非左”两条都不成立，船当然不动。而那些“单拍事件”开火/开始/暂停
不受影响，所以看起来只有移动出问题。修复方法是把所有 BTN* 先取反再送
到低有效接口的 `key_debounce`；并在测试平台中按真实高有效极性建模。

**Q10：为什么暂停不在 `space_shooter_fsm` 里增加一个 `ST_PAUSED`？**

暂停需要冻结的是“对象更新”，但 VGA 还要继续读旧画布；把这个全局门控
放在顶层更自然。全部逻辑冻结只需 `writer_start=0`、`pending_ticks=0`、
`fsm_step=0`；状态仍是 PLAYING，所以不需改 FSM 的任何规则。恢复时无特殊
清场，天然从原位继续。暂停期间 `pause_pending` 又只在 IDLE 生效，避免把
正在渲染的一帧截断。

### 13.3 LED 与键盘诊断表

| 位置 | 含义 |
|---|---|
| `LED[7:0]` | 分数二进制（低到高，饱和 255）；例如 5 分=LED2+LED0 |
| `LED[8]` | `kb_left_level`：按 A/← 时为 1（只反映键盘，不反映板载 BTNL） |
| `LED[9]` | `kb_right_level`：按 D/→ 时为 1（只反映键盘） |
| `LED[10]` | 任意有效 PS/2 帧的 150 ms 活动灯 |
| `LED[11]` | `paused`（PLAYING 暂停时亮） |
| `LED[12]` | `render_overrun` 粘滞故障（正常始终 0；按 CPU_RESETN 才清） |
| `LED[13]` | START 状态 |
| `LED[14]` | PLAYING 状态（暂停时也亮） |
| `LED[15]` | GAME_OVER 状态 |

键盘灯与板载按键无关，这是故意设计的：LED8/9 亮说明键盘扫描码/解码正常；
如果船不动，就先看 `LED11` 是否暂停、`LED15` 是否结束、`LED14` 是否为
PLAYING，再看方向逻辑。若按任意键 LED10 都不亮，问题在 USB 键盘/端口、
旧比特流或 PS/2 接收，而非 A/D 这一路。

### 13.4 故障现象 → 优先检查

| 现象 | 优先检查 |
|---|---|
| 上电一直黑屏 | `CPU_RESETN` 是否仍按下（`rst_n=0`）；`display_ready` 是否在第一次 `done` 后置 1；VGA 线/显示器是否支持 800×600@72 Hz；`LED13` 是否亮 |
| 屏幕有 START 但没有 `SCORE 000` | 是否烧了最新比特流；`display_ready`（之前黑/当前)；`u_hud` 的输入 `game_state/paused/score`；屏幕顶部 y<32 被遮挡的风格是否可接受 |
| 键盘 Enter/P 有用，A/D 不动或板载左右键异常 | 看 LED8/9；历史根因是 BTN* 高有效极性；当前代码 `game_top` 是否对 5 个 BTN 都取反；在 PLAYING 且 LED11 灭；两方向是否同时为高 |
| 按任意键 LED10 完全不闪 | USB 键盘是否插 `USB HOST` J5；换一个不需驱动的普通 USB 键盘；是否旧 bitstream；`ps2_clk/data` 引脚 F4/B2 |
| 板载按键完全反逻辑/上电自动开始 | 检查 key_debounce 输入极性；Nexys A7 BTN* 高有效，顶层必须 `~key_*_n` |
| LED12 亮（自检故障） | 说明 `field_active=1` 时 `writer_busy` 仍 1；修改对象数/分辨率后超时；按 CPU_RESETN 清；重新跑 `tb_canvas_writer` |
| 没加分/击中不消失 | 测试平台全过则查硬件是否有旧 bitstream；看 renderer alpha/mask 是否被误改；`hit_bullets` 是否因同一帧多颗子弹/同 owner 被合并且分数规则；是否分数已到 255 饱和 |
| 文字缺字/错位 | `glyph_row` 是否含该字母；`text_char` 的 index/长度；`base_x/text_len` 是否算对；是否撞到另一 HUD 区域；重新生成/查看仿真截图 |
| 画面左右/上下偏移 1 像素 | 是否把同步 ROM 改成异步读；`screen_x/screen_y` 是否与 active 同拍；`pipe_valid` 是否多/少一拍 |

### 13.5 想改功能时应改哪里

| 目标 | 修改点与注意事项 |
|---|---|
| 玩家/子弹/敌人速度 | `space_shooter_fsm.v` 的 `PLAYER_STEP/BULLET_STEP` 及敌人 +1；修改速度后重新检查限位公式与最坏渲染时间 |
| 生成难度 | `spawn_interval()` 的 54/24/15 阈值；新局初值 `spawn_timer=20`；间隔是重装值+1 |
| 分数上限/显示格式 | FSM `score` 是 8-bit，自动饱和 255；要超过 255 需扩展位宽，并同步 HUD `hundreds/tens/ones` 的位数、LED 二进制位宽 |
| 增加敌人/子弹槽位 | 同时改 FSM 参数与 `e_* / b_*` 数组、描述符总线宽度、writer 的 `e_slot/b_slot` 位宽/循环上限、顶层 `N_ENEMIES/N_BULLETS`、mask owner 3-bit（敌人最多8）与测试；不是只改一个参数 |
| 换/加像素图 | 改 PNG/COE，用 `build_assets.py` 生成 ROM；尺寸与帧数必须匹配 writer 的地址拼接（32/16/64），不要直接改 `obj_rom_*.v` |
| 加键盘键 | 在 `ps2_keyboard.v` 的 make case 中加扫描码；持续方向输出 `level`，一次性动作输出单拍 `press`；在 `game_top` 里 OR 并连到 FSM/新逻辑；补测试 |
| 加/改 HUD 文案 | 加 `glyph_row` 的字形与 `text_char` 的字符串；调整 `banner_mode` 的 `base_x/text_len`；注意 HUD 是屏幕坐标（800×600），不是画布坐标 |
| 改画布分辨率/色深 | 需要同时改 VGA 时序参数、`canvas_mem` 尺寸与 RAM 推断、`canvas_writer` 地址/行宽常数、FSM 坐标边界及大量测试；会改变 BRAM 占用，必须先核算资源与消隐预算 |
| 只想“能跑”的新外设 | 新引脚要加 XDC 的 PACKAGE_PIN/IOSTANDARD，异步输入要同步（两级 FF），必要时设 false_path；不要直接把异步信号当逻辑使用 |

### 13.6 给老师讲解时的一分钟版

> 本工程只有 100 MHz 一个时钟。VGA 驱动每两拍产生一个 50 MHz 的像素使能，
> 连续扫描 1040×666，把 400×300 画布 2× 放大成全屏。游戏逻辑每 1,666,667
> 拍产生一个 60 Hz 的 `game_step`，更新玩家、子弹和敌人的坐标。真正的
> 图像不是逐像素实时算出来的，而是每帧场消隐期间由 `canvas_writer` 用四遍
> 状态机把背景、敌人、玩家、子弹重画到画布；背景遍同时清空 4-bit 的
> owner mask，后面在画敌人时写 mask，画玩家/子弹时读 mask，只有两边
> 同坐标都 alpha=1 才判碰撞。最坏渲染 130,248 个时钟，小于 137,760 的
> 消隐窗口，所以单缓冲也不会撕裂。暂停由顶层 gate 掉 `game_step` 和写
> 使能；HUD 在 VGA 输出端叠加，不占写入预算；外接 USB 键盘由板载
> USB-HID Host 转成 PS/2 Set-2，再由 `ps2_keyboard` 解码成方向和单拍事件。
> 曾经板载按键极性写反导致左右方向同时为高，现已修正并用测试平台按真实
> 高有效建模。

### 13.7 文档维护说明

- 本文件对应 RTL 提交 `e4dd982`（只有文档变更时无需改 RTL 行号）；
- 如果以后修改了 RTL 行号，请同步更新每节括号里的“第 x–y 行”引用，
  或用编辑器搜索函数/信号名定位（行号仅辅助，信号名才是稳定锚点）；
- 配套文档：
  - [`architecture.md`](architecture.md)：架构设计、帧调度、资源表；
  - [`verification.md`](verification.md)：每一项验证的原始输出/环境；
  - [`vivado_guide.md`](vivado_guide.md)：Vivado 构建、引脚、上板步骤；
  - 仓库根 [`README.md`](../README.md)：功能、按键、键盘、快速上手；
  - `reports/`：Vivado 报告与回归日志原件。

---

**文档结束。**
