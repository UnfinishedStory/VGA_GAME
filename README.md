# VGA_GAME — Nexys A7 FPGA 太空射击游戏

> 中科大数字电路实验 Lab8「通用游戏设计」完整工程  
> 目标板：Digilent Nexys A7-100T（XC7A100T-1CSG324C）  
> 工具链：Vivado 2019.1 / 2020.2，Verilog-2001，VGA 800×600@72 Hz

![真实 RTL 渲染的游戏画面](docs/images/gameplay_screenshot.png)

*上图由实际的 `canvas_writer` + COE 生成的 ROM + 400×300 画布在 Icarus 中渲染并 2 倍放大得到，不是手绘概念图；生成方式见 [验证记录](docs/verification.md#附加的仿真产物真实-rtl-渲染截图)。*

## 项目状态

| 项目 | 结果 |
|---|---|
| RTL 回归（Icarus Verilog 12） | **7/7 PASS**（含新增 `bgm_audio`） |
| Python 素材工具链测试 | **8/8 OK** |
| Vivado 2019.1 综合 + 实现 + 写比特流 | **成功**，`synth_design Complete!` / `write_bitstream Complete!` |
| 100 MHz 建立/保持时间 | **WNS +0.019 ns / WHS +0.041 ns**，TNS=THS=0（布线后物理优化 `phys_opt_design -directive AggressiveExplore` 收敛） |
| 资源占用 | LUT 6163（9.72%）、FF 2073（1.63%）、BRAM Tile **78.5/135（58.15%）**、DSP 0 |
| DRC | **0 Error / 2 Warning**（`IOSR-1` sd_dat0 I/O 与 `PLBUFGOPT-1` BUFG 副本；均非功能错误） |
| 已附带比特流 | [`artifacts/vga_game.bit`](artifacts/vga_game.bit)（3,825,893 bytes，SHA-256 `c07944c0…c9530`，见 [`SHA256SUMS.txt`](artifacts/SHA256SUMS.txt)） |
| 实体板卡验证 | **尚未执行**（本机未操作实体开发板）；仿真的顶层图像/时序、真实 Vivado 布局布线与比特流生成均已完成 |

仓库地址：<https://github.com/UnfinishedStory/VGA_GAME>

> 本分支已合并 `k-wx-sys/VGA_GAME` 最新主线（200 HP 移动 Boss、三路激光、512 分 CLEAR 等），并在此基础上完成最终版需求：500 分 VICTORY! 常驻等待 Enter、Boss 击败回满 HP、新增 5 秒无敌护盾（道具扩为 8 种）、完整 ENTER 暂停提示、更不遮挡视野的虚线激光，以及独立循环 90 秒的 microSD 背景音乐。

## 游戏内容与操作

玩家驾驶屏幕底部的蓝色飞船，在星空中左右移动并向上发射等离子子弹；红色敌机不断从顶部随机位置生成并下降。子弹与敌人按**像素级透明轮廓**判定碰撞：命中后子弹和敌人同时消失并加 1 分。玩家飞船的任一不透明像素被敌人不透明像素覆盖即游戏结束。游戏支持暂停/继续，并在屏幕上直接显示分数与操作提示。

### 难度模式（新增）

用外接 USB 键盘上的 **`M`** 键切换难度（仅在 `START` / `GAME_OVER` 界面有效），该选择在**开始新游戏时锁存**，游戏中途按 `M` 不会改变当前这一局；复位后默认为 `EASY`。

| 模式 | 规则 |
|---|---|
| `EASY`（默认） | 原版规则：只有玩家能开火；敌机越过底线不扣血不扣分；玩家被敌机命中即立刻 `GAME OVER` |
| `HARD` | 敌机也会向下发射子弹（攻击频率已减半）；玩家有 **8 HP**，被敌机或敌机子弹的任一不透明像素命中扣 1 HP 并移除该敌机/子弹，每只敌机越过底部边线扣 1 HP；HP 降到 0 时 `GAME OVER`。得分仍只由击毁敌机增加，不受扣血影响；困难模式还会掉落并叠加永久增益道具，每 50 分出现一个 Boss |

`HUD` 顶部实时显示当前模式 `MODE EASY` / `MODE HARD`、`HP n` 与护盾层数 `SH n`（仅困难模式显示）。困难模式的敌机子弹 16×16，每 60 Hz tick 下移 3 画布像素，最多同时 6 发；开火间隔从 **88 tick（0 分）缩短到 40 tick（12 分及以上）**，敌机槽位或子弹槽位已满时等待下一 tick 重试。

### 增益道具（困难模式，新增）

道具为 16×16 随机徽章，从屏幕顶部垂直下落（每 tick 1 画布像素），玩家机身包围盒触碰后立即获得并消耗。**所有增益在本局内永久存在，不会倒计时，重复拾取同类道具会依次叠加**（换局/复位时清零）：

| 类型 | 图标 | 效果（永久，可叠加） |
|---|---|---|
| 多弹道 | 青色三发 | 每层增加 2 条平行弹道：1 → 3 → 5 → 7 条（上限 3 层）；子弹从玩家中心向两侧展开，间距 8 画布像素 |
| 高攻速 | 琥珀色闪电 | 第 1 层把开火冷却从 7 tick 降到 2 tick，第 2 层降到 1 tick（上限 2 层） |
| 回血 | 绿色十字 | 立即恢复 1 HP（上限 8；HP 已满时道具仍会消耗，不属于永久叠加） |
| 帮手 | 紫色小飞船 | 每层多召唤一个可见僚机（左右各一个，**最多 2 个**）；1 个/2 个僚机的自动开火间隔为 12/8 tick；达到 2 个后不再掉落帮手道具，使用玩家子弹池 |
| 护盾 | 蓝色盾牌 | 每层获得 1 层护盾（上限 9）；每层完整抵挡一次受到的伤害事件（包括 Boss 激光的 3 点伤害）后消失，多层可连续抵挡多次，护盾耗尽后才扣 HP |
| 激光 | 红色竖条 | 获得从玩家位置垂直向上的永久激光，清除路径上的普通敌机；每层增加一条 **5 屏幕像素宽的青色虚线光柱**（比旧版 16 像素窄得多，3 行亮 / 5 行暗），间隔 20 画布像素，最多 7 条；光柱画在 Boss 激光与 Boss 本体之下，不再挡住敌方攻击 |
| 飞镖 | 金色飞镖 | 增加 1 枚永久飞镖（上限 4 枚）；飞镖全图游走，锁定不同敌机并以 4 画布像素/tick 追踪，接触即击落并加 1 分；无目标时左右巡逻 |
| **无敌护盾** | **金色盾牌 + 白色星芒** | 拾取后获得 **5 秒（300 个 60 Hz tick）无敌**：期间敌机、敌机子弹、Boss 激光、Boss 本体和漏敌都不扣 HP，也不消耗普通护盾层数；再次拾取会把 5 秒刷新。HARD 顶部显示 `INV 5…1` 倒计时 |

掉落规则：困难模式**开局即从顶部掉落 1 个**；之后**每获得 10 分**（10、20、…、490）再掉落 1 个，类型在 **8 种**中随机；已经拥有 2 个僚机后，帮手道具不再出现（随机到帮手时改掉多弹道）。同屏最多 2 个未拾取道具，槽位满时等待空位再掉落。道具在简单模式不会生成。

### Boss（困难模式）

- **每获得 50 分**出现一个 Boss（50、100、…、500），同一时间只存在一个；Boss 拥有 **200 HP**，在画面上方左右移动（每 tick 2 画布像素，碰到 0/272 边界折返），顶部状态栏下方显示红色血条。Boss 模型由原来的 32×32 画布像素放大为 **128×128 画布像素（线性 4 倍，屏幕 256×256）**，由 HUD 用同一张 Boss ROM 做 8 倍最近邻放大绘制，因此不占画布刷写预算，命中判定框跟着 Boss 水平移动（`top=40..167`，宽度 128）。
- Boss 战期间普通敌机的**生成间隔加倍**，且同屏普通敌机数量上限从 8 降到 4（刷新数量减半）。
- Boss 周期性地使用**多条激光攻击**：每次随机选择 **3 条不同横向通道**并进入约 1 秒的充能前摇（HUD 显示 3 条细琥珀色预警线），随后约 0.5 秒同时发射 3 条宽光束；玩家只要在任意一条光束内，每次激光攻击只扣一次 **3 HP**，可被护盾抵消。Boss 本体与玩家重叠时也扣 3 HP（本体在上方，正常不可达）。
- Boss 还会随机选择一条通道，连续发射 **3 发子弹**（每 10 tick 一发，使用敌机子弹池），每发命中扣 1 HP；Boss 子弹与普通敌机子弹共用 6 个槽位。
- 玩家子弹（包括僚机子弹）命中 Boss 时每发扣 1 HP；玩家激光/飞镖只清除普通敌机，不伤害 Boss。Boss 不给分；**击败 Boss 后 HP 立刻回满到 8**，并必定掉落 1 个道具（槽位满时挂起，等空位出现后落下）。
- **500 分获胜**：分数达到 500 后进入常驻 `VICTORY!` 画面（`ENTER TO MENU`），不会自动消失；键盘 **Enter 再点一下**（或 BTNU）回到干净的 START 主界面并清零本局，之后可以重新开始。这是最终 500 分通关版替代旧 512 分自动 CLEAR。

### 屏幕 HUD（新增）

- 顶部状态栏实时显示 `SCORE nnn`（三位十进制，0..500）、困难模式的 `HP n`、`SH n` 与无敌剩余秒数 `INV n`（仅无敌期间显示），右侧显示 `MODE EASY` / `MODE HARD`。
- Boss 战期间在状态栏下方显示 Boss 血条；放大后的 Boss 本体、Boss 激光充能/发射和玩家的一条或多条细激光都由 HUD 叠加显示。
- 主菜单（START）在提示框上方用 32×32 中文字模显示游戏名 **雷霆战机**；提示框内为 `THUNDER FIGHTER / PRESS BTNU OR ENTER`。GAME_OVER 显示 `GAME OVER / PRESS BTNU OR ENTER`；暂停显示 `PAUSED  BTNC RESUME / ENTER TO MENU`（按 Enter 或 BTNU 退出到主菜单并清空本局；补上了字体里缺失的 `I`、`!` 字形，右侧不再被截成 `ET`）；通关显示 `VICTORY! / ENTER TO MENU`。
- HUD 是在 VGA 输出端叠加的屏幕空间图层，不写画布，也不占用场消隐写入预算；原来的画布、碰撞与帧调度逻辑不变。

### 背景音乐与音响接口（新增）

背景音乐已下载并处理为 **90.000 秒** 循环：网易云音乐 **《boss》— Jamesketed（专辑《雷霆战机》，id 498731779）**，原始 44.1 kHz MP3 截取前 90.000 s，转成 22.05 kHz 单声道 16-bit PCM。原曲文件、处理后的 MP3 试听版和原始 SD 镜像都在 [`assets/audio/`](assets/audio/README.md)。

- **播放范围**：从复位释放后立即开始，一直循环；暂停、GAME_OVER、VICTORY 都不停；读完 7,752 个 512 字节扇区自动从扇区 0 重来（硬件重放周期约 89.998 s）。
- **音响接口**：新增 `aud_pwm`（A11 / AUD_PWM）和 `aud_sd`（D12 / AUD_SD）两路输出。`aud_pwm` 是 100 MHz 一级 sigma-delta 位流，`aud_sd` 在首块音频缓冲就绪后拉高以打开板载音频放大器；把 **有源音箱** 的 3.5 mm 线插到 Nexys A7 的 **AUDIO OUT** 单声道插孔即可，不需要外接 DAC 或焊接。
- **音源接口**：复用板载 microSD 卡座 J1 的 SPI 模式（`SD_SCK=B1, SD_CMD=C1, SD_DAT0=C2, SD_DAT3=D2, SD_RESET=E2`；`SD_RESET` 由 FPGA 拉低给卡供电）。把 [`assets/audio/boss_bgm_90s.img`](assets/audio/boss_bgm_90s.img) 用 Win32DiskImager / balenaEtcher 写到一张**专用 microSD 卡**，插到 J1；这是原始扇区镜像（不是 FAT 文件，会清空卡）。如果没插卡，游戏仍正常运行，只是没有声音。
- **实现**：`rtl/bgm_audio.v` 内含 `sd_spi_phy`、SD 初始化（CMD0 → CMD8 → CMD55/ACMD41 → CMD58 → CMD17）、双 256-sample ping-pong BRAM 缓冲和 sigma-delta 输出。它只依赖 100 MHz 单一时钟，和游戏 FSM 解耦。完整接线表、时序和测试说明见 [背景音乐与音响接口](docs/audio.md)。

### 按键（Nexys A7 实物丝印对应）

| 需求名称 | 板上按键 | 引脚 | 作用 |
|---|---|---|---|
| KEY0 | **BTNL** | P17 | 按住左移，可连续移动 |
| KEY1 | **BTNR** | M17 | 按住右移，可连续移动 |
| KEY2 | **BTND** | P18 | 按一次发射一发；7 tick 冷却 + 8 发弹池 |
| KEY3 | **BTNU** | M18 | START 界面开始 / GAME_OVER 后重新开始；**暂停时退出到主菜单** |
| 暂停 | **BTNC** | N17 | PLAYING 中按一次暂停，再按一次继续；暂停时场景冻结 |
| 复位 | **CPU_RESETN** | C12 | 低有效，回 START 并清空全部游戏状态与自检故障位 |

> Nexys A7 板面没有印“KEY0/1/2”，它们分别对应上表的 `BTNL/BTNR/BTND`；开始键额外映射到 `BTNU`。
>
> **电平说明**：除 `CPU_RESETN` 低有效外，Nexys A7 的 `BTN*` 用户按键均为**高有效**（按下 = 1）。顶层把引脚取反后送入原 `key_debounce`，因此 `key_*_n` 端口名只是历史命名。

### 外接键盘（新增）

把 **USB 键盘接到 Nexys A7 的 `USB HOST`（J5）接口**。板载 USB HID Host 芯片会把键盘报告转换为 PS/2 Scan Code Set 2，经 `PS2_CLK`（F4）/`PS2_DATA`（B2）送入 FPGA；FPGA 内由 `rtl/ps2_keyboard.v` 同步采样并解码，不需要在 FPGA 内实现 USB 协议栈。

| 键盘键 | 功能 |
|---|---|
| `A` / `D` 或 `←` / `→` | 左移 / 右移（按住生效） |
| `Space` 或 `J` | 开火 |
| `Enter` | 开始 / 重新开始；暂停或 VICTORY 时退出到主菜单 |
| `P` 或 `Esc` | 暂停 / 继续 |
| `M` | 在 START / GAME_OVER 界面切换 EASY / HARD；开始新局时锁存 |

板载按键与键盘可以同时使用，两路输入在顶层按位 OR 合并。方向键按住为连续电平，开火、开始、暂停为单拍事件。

> 现场排查：先看屏幕是否出现 `SCORE 000` 与 `PRESS BTNU OR ENTER`（确认已烧录新版比特流）；A/D 只在 `PLAYING` 状态生效，START 状态先按 BTNU/Enter。按住 A 或 D 时看 **LED8/LED9**：不亮说明板载 USB HID 桥没有把该键扫描码送到 FPGA（检查键盘是否插在 `USB HOST` J5）；**LED10** 在收到任意有效 PS/2 帧后会亮约 150 ms，可作为“有没有收到键盘数据”的直接指示。LED8/LED9 亮但飞船不动时，再检查是否处于暂停（LED11）或 GAME_OVER。

### LED 显示

| LED | 含义 |
|---|---|
| `LED[7:0]` | 当前分数，二进制（LED0 为最低位，如 5 分 = LED2+LED0 亮）；到 255 饱和 |
| `LED[8]` | 键盘方向诊断：按住 A/← 时亮（解码后的 `left_level`） |
| `LED[9]` | 键盘方向诊断：按住 D/→ 时亮（解码后的 `right_level`） |
| `LED[10]` | 键盘活动：收到任意有效 PS/2 帧后亮约 150 ms |
| `LED[11]` | 暂停指示（PLAYING 且暂停时为 1） |
| `LED[12]` | **render_overrun** 自检：画布未在消隐期内完成时置 1 并粘滞到复位；正常应始终熄灭 |
| `LED[13]` | START / 等待开始 |
| `LED[14]` | PLAYING / 游戏进行中 |
| `LED[15]` | GAME_OVER / 游戏结束 |

上电后的极小瞬间 VGA 为黑屏，第一帧完整画布在消隐期画完后才打开显示。看到星空与底部蓝色飞船、顶部 `SCORE 000` 和中央提示、LED13 亮即处于 START，按 **BTNU** 或键盘 **Enter** 开始（LED14 亮）。PLAYING 中按 **BTNC** 或 **P/Esc** 暂停，画面显示 `PAUSED`、LED11 亮；再按一次继续。游戏结束后显示 `GAME OVER`、LED15 亮；再按 **BTNU** 或 **Enter** 清零重开。

### 玩法参数

- 玩家 32×32 画布像素；每 60 Hz tick 水平移动 4 画布像素（屏幕 8 像素），限位 `x=0..368`；左右同按抵消。
- 玩家子弹 16×16，每 tick 上移 6 画布像素；从玩家正上方 `top=252` 出发；最多 8 发同时存在（多弹道/帮手共享此池）。
- 敌人 32×32，共 8 个槽位；每 tick 下移 1 画布像素，走到底部后离场（EASY 不扣血；HARD 每只扣 1 HP）。
- 新局 0.35 s（第 21 个 tick）后出现第一只敌人；相邻敌人生成间隔 `max(24, 54 - 2×score)` tick，随分数从 54 tick 缩短到 24 tick（约 0.9 s → 0.4 s）；Boss 战期间翻倍且同屏普通敌机最多 4 只。
- 分数只统计被子弹击杀的敌人；同一敌人被多颗子弹同帧命中只加 1 分；游戏结束时分数保留显示在 LED[7:0]。
- 困难模式中，玩家初始 8 HP；敌机/敌机子弹命中扣 1 HP 并消失，敌机越过底线扣 1 HP；HP 为 0 时结束游戏。敌机子弹每 tick 下移 3 画布像素，最多 6 发，开火间隔从 88 tick（0 分）缩短到 40 tick（12 分及以上）；碰撞同样按不透明像素判定。
- 困难模式增益道具：开局 1 个、每 10 分 1 个，从顶部下落；多弹道/高攻速/帮手/护盾/激光/飞镖永久生效并叠加，回血 +1 HP（上限 8），无敌护盾提供 5 秒免伤；同屏最多 2 个未拾取道具。
- 困难模式 Boss：每 50 分出现，200 HP、左右移动、3 条不同路径激光、血条；Boss 战敌机刷新间隔加倍、同时最多 4 只；Boss 激光有前摇、命中扣 3 HP，三连子弹每发扣 1 HP；**击败后 HP 回满 8**并掉落道具。**500 分进入 VICTORY! 常驻画面，再按一次 Enter 回 START**。

## 快速上手

### 1. 直接下载比特流（推荐先试）

下载 [`artifacts/vga_game.bit`](artifacts/vga_game.bit)，用 Vivado Hardware Manager 对 `xc7a100t_0` 执行 Program Device。然后把写好的 `boss_bgm_90s.img` microSD 卡插入 J1，用 3.5 mm 线把有源音箱接到板载 **AUDIO OUT**；上电/Program 后音乐自动开始循环。完整上板步骤、Tcl 命令见 [Vivado 指南](docs/vivado_guide.md#6-引脚与板上操作)，音频接口见 [背景音乐与音响接口](docs/audio.md)。

### 2. 一条命令重新构建工程与比特流

```powershell
# 在仓库根目录；vivado 需在 PATH 中，或改用完整路径 E:\...\bin\vivado.bat
vivado -mode batch -source vivado/build.tcl -nojournal -nolog -tclargs -jobs 6
```

脚本自动建立 `build/vivado_project/vga_game.xpr`，加入 17 个 RTL 文件与约束，做综合、实现、写比特流，把报告写到 `build/reports/`，并复制最终文件到 `artifacts/vga_game.bit`。没有需要手工生成的 IP 核。

想用 GUI 查看：先运行脚本，然后打开 `build/vivado_project/vga_game.xpr`。也可以按 [Vivado 指南](docs/vivado_guide.md) 手工新建工程或生成可选 IP。

### 3. 重跑仿真

```powershell
pip install pillow                     # 只有改素材/截图才必须；跑 RTL 仿真不需要
python tools/run_sim.py                # 需先安装 Icarus Verilog 并在 PATH
# 或指定：python tools/run_sim.py --iverilog-dir C:\iverilog\bin
python -m unittest discover -s tools -p "test_*.py" -v
```

当前回归结果与证据在 [验证记录](docs/verification.md) 及 [`reports/sim/`](reports/sim/)：

```text
PASS key_debounce
PASS vga_driver        完整 692,640 像素时隙逐拍核对；帧=1,385,280 个 clk100
PASS canvas_writer     最坏 136,402 周期 < 消隐 137,760 周期，余量 1,358 周期
PASS hud_overlay       8 HP、护盾、Boss 血条/3 路激光、5-px 虚线激光、INV 倒计时、VICTORY!、完整 ENTER 提示
PASS space_shooter_fsm 移动/开火/生成/计分、200 HP 移动 Boss、8 种道具、5 秒无敌、Boss 击败回血、500 分 VICTORY、暂停退出
PASS bgm_audio         SD SPI 初始化/CMD17、双缓冲 PCM、sigma-delta、7,752 扇区回绕循环
PASS game_top          黑屏启动、真实按键、真实像素碰撞、LED、重开、暂停退出、含音频实例
```

### 4. 修改像素图并重新生成 COE/ROM

使用内置原创素材时运行 `python tools/build_assets.py`；**使用自己画的 PNG 时**，替换 `assets/png/*_sheet.png`（纵向排列：上帧 `sign=0`，下帧 `sign=1`），然后加 `--skip-art`：

```powershell
python tools/build_assets.py --skip-art   # 保留你替换的 PNG，仅重建 COE/ROM/预览
```

脚本流程：

1. `tools/gen_art.py`：程序化绘制内置原始像素 PNG 与精灵预览图（`--skip-art` 时跳过，改为从现有 PNG 刷新预览）。
2. `tools/png_to_coe.py`：把 PNG 按 `{sign, y_offset, x_offset}` 地址顺序写成 16 位 COE。
3. `tools/coe_to_verilog.py`：把 COE 转成自包含、可综合的 `rtl/obj_rom_*.v`；COE 仍是权威图像源。

注意：不加 `--skip-art` 会用内置程序化素材覆盖同名 PNG。

单独转换一个 PNG：

```powershell
python tools/png_to_coe.py assets/png/player_sheet.png ^
  --width 32 --height 32 --frames 2 --layout vertical ^
  -o assets/coe/player.coe
python tools/coe_to_verilog.py -i assets/coe/player.coe ^
  -m obj_rom_player -o rtl/obj_rom_player.v
```

COE 像素字为 **RGBA4440**：`alpha[15], R[14:11], G[10:7], B[6:3], 低位[2:0]=000`。PNG alpha 默认以 128 为阈值转 1-bit alpha；透明像素写 `0x0000`。PNG 需恰好为单帧尺寸，或 2 帧的纵向/横向 sheet；也支持“每帧一个 PNG”。详见脚本 `--help`。

原始素材预览：

![精灵与背景预览](docs/images/sprites_preview.png)

## 设计架构

严格采用 **Canvas + GameObject + FSM** 三层：

```text
 60 Hz frame_tick ──> 帧调度器 ──> canvas_writer ──写──> 画布 BRAM 400×300 RGB444
                          ▲              │                + 敌人 owner mask / 玩家 mask BRAM
                          │              │ 读 ROM (1 拍)
                    space_shooter_fsm <──┘ 像素碰撞结果
                          │
                          └── 40-bit 对象描述符：左右上下坐标 / valid / sign / priority

 VGA 读画布 BRAM ──> vga_driver (1040×666 @ 50 MHz) ──> 800×600 @ 72.1876 Hz
```

- **画布**：400×300 RGB444（120,000×12 bit），VGA 读、游戏逻辑写；VGA 坐标右移 1 位得到 2 倍放大。另有 120,000×4 bit 的 owner mask 记录敌人覆盖，以及 120,000×1 bit 的玩家 mask 记录玩家覆盖。
- **对象**：背景（64×64 可平铺星图）、玩家、最多 8 个敌人、1 个 Boss、最多 8 发玩家子弹、最多 6 发敌机子弹、最多 2 个未拾取增益道具、最多 4 枚飞镖，以及困难模式的 1–2 个可见僚机帮手；每对象保留 `left/top/right/bottom/valid/sign/priority`，使用 16 位 RGBA4440 ROM（道具另带 3-bit 类型，ROM 地址为 `{type[2:0], sign, y_offset, x_offset}`）。Boss 本体在顶层改由 HUD 以 4 倍尺寸绘制，其 32×32 原始 ROM 的同步版本仍保留给通用 writer 测试；普通画布合成顺序为 背景 → 敌人 → 道具 → 玩家 → 帮手 → 飞镖 → 玩家子弹 → 敌机子弹，只有 `alpha=1` 才覆盖。
- **核心游戏 FSM**：START / PLAYING / GAME_OVER / VICTORY；管理移动、开火、生成、计分、结束、通关与重开；困难模式下管理 8 HP、敌机开火、永久叠加增益道具（多弹道/高攻速/回血/最多 2 个帮手/普通护盾/激光/飞镖/5 秒无敌护盾）、每 50 分的 200 HP 移动 Boss（血条、3 条激光路径、三连子弹、敌机刷新减半、死亡掉落并回满 HP），并在开局时锁存键盘 `M` 选择的模式；达到 500 分停在 VICTORY!，再按 Enter 回 START。
- **刷写 FSM**：背景 pass 同时充当清屏（每个像素必写），随后敌人/道具/玩家/帮手/飞镖/玩家子弹/敌机子弹；全部像素吞吐 1 pixel/clock（一级同步 ROM 流水线）。游戏顶层将 writer 的 Boss 描述符置空（Boss 由 HUD 绘制），在最坏 2 个僚机同屏时实测 **136,402** 个 100 MHz 周期，小于 66 行场消隐加前后沿的 **137,760** 个周期（1.3776 ms），余量 1,358 周期。
- **无撕裂**：writer 仅在每帧最后一个可见像素之后的 `field_active` 下降沿启动；`RENDER` 期间冻结对象、禁止 `game_step`，`done` 后先 APPLY 碰撞，再 STEP 消费 60 Hz tick。VGA 72.1876 Hz 与游戏 60 Hz 解耦，单缓冲已足够，不需要双份显存。
- **像素级碰撞**：敌人 pass 将 `{valid, enemy_id}` 写入覆盖掩码；玩家/玩家子弹 pass 对同一像素读 enemy mask，只有精灵 `alpha=1` 且 mask 有效才命中；玩家 pass 还写入玩家 mask，敌机子弹 pass 读取它，敌机子弹与玩家同样按不透明像素判定。不是包围盒近似；透明边缘不会误判。
- **单时钟域**：整个设计跑在板载 100 MHz；`pix_ce` 每两拍使能一次形成 50 MHz 像素节拍，避免逻辑分频时钟和跨时钟域。VGA 时序助记：行 `120+64+800+56=1040`，场 `6+23+600+37=666`，同步均正极性。
- **60 Hz tick**：`1,666,667` 个 100 MHz 周期 → 59.999988 Hz；与 50 MHz 像素时钟及 72.19 Hz 刷新率都独立。

更详细的数据格式、逐周期时序、状态转移、无撕裂证明见 **[架构设计说明](docs/architecture.md)**。

## 文件清单

| 路径 | 说明 |
|---|---|
| [`rtl/game_top.v`](rtl/game_top.v) | 顶层：复位/时钟使能、60 Hz tick、帧调度器、暂停控制、键盘/按键合并、画布/掩码 BRAM、VGA/writer/FSM/ROM 实例化、HUD 与 LED |
| [`rtl/vga_driver.v`](rtl/vga_driver.v) | 1040×666 时序、正极性同步、2 倍坐标映射、RGB 对齐、场消隐标记 |
| [`rtl/canvas_writer.v`](rtl/canvas_writer.v) | 九 pass 合成 FSM（背景/敌人/Boss/道具/玩家/帮手/飞镖/玩家子弹/敌机子弹）、同步流水线、敌人 owner mask 与玩家 mask、逐像素碰撞、命中锁存；支持最多 2 个 32×32 帮手，Boss pass 在游戏顶层闲置 |
| [`rtl/space_shooter_fsm.v`](rtl/space_shooter_fsm.v) | 对象寄存器与游戏 FSM、LFSR、生成/冷却/计分/结束/重开；困难模式（8 HP、敌机开火、越线扣血）、永久叠加增益道具（新增 type 7 无敌护盾，5 s/300 tick）、普通护盾/激光/飞镖、Boss 血条与攻击、Boss 击败回满 HP、500 分 VICTORY 等待 Enter、模式锁存 |
| [`rtl/key_debounce.v`](rtl/key_debounce.v) | 两级同步 + 计数消抖 + level/press/release_pulse |
| [`rtl/ps2_keyboard.v`](rtl/ps2_keyboard.v) | PS/2 同步采样 + 约 320 ns 去抖滤波、11-bit 帧接收（与 Digilent 参考一致不因奇偶/停止位拒收整帧）、Set-2 make/break 与 E0 扩展码解码；输出方向电平、动作单拍与 LED 活动指示 |
| [`rtl/hud_overlay.v`](rtl/hud_overlay.v) | 纯组合屏幕空间 HUD：顶部 `SCORE nnn`、`HP n`、`SH n`、`INV n` 与 `MODE EASY/HARD`，4 倍放大 Boss 精灵、Boss 血条、Boss 激光前摇/光束、玩家 1–7 条 5-px 青色虚线激光（在 Boss 攻击之下），START/GAME_OVER/PAUSED/VICTORY 居中提示；不修改画布 |
| [`rtl/bgm_audio.v`](rtl/bgm_audio.v) | 背景音乐：SPI 模式 SD 卡初始化/CMD17 扇区读取、双缓冲 PCM BRAM、22.05 kHz sigma-delta；7,752 个扇区循环 90 s，独立于游戏状态持续播放 |
| [`rtl/obj_rom_player.v`](rtl/obj_rom_player.v) | 玩家 ROM，2048×16，1 拍同步读，由 COE 生成 |
| [`rtl/obj_rom_enemy.v`](rtl/obj_rom_enemy.v) | 敌人 ROM，2048×16 |
| [`rtl/obj_rom_bullet.v`](rtl/obj_rom_bullet.v) | 子弹 ROM，512×16 |
| [`rtl/obj_rom_ebullet.v`](rtl/obj_rom_ebullet.v) | 敌机子弹 ROM，512×16（由 `assets/coe/ebullet.coe` 生成） |
| [`rtl/obj_rom_powerup.v`](rtl/obj_rom_powerup.v) | 增益道具 ROM，4096×16（8 槽位 × 2 帧动画，8 种类型全部启用，第 8 种为金色无敌护盾；由 `assets/coe/powerup.coe` 生成） |
| [`rtl/obj_rom_boss.v`](rtl/obj_rom_boss.v) | Boss ROM，2048×16（32×32 × 2 帧，由 `assets/coe/boss.coe` 生成） |
| [`rtl/boss_hud_rom.v`](rtl/boss_hud_rom.v) | 由同一 `boss.coe` 生成的**组合读** HUD 版 Boss ROM（2048×16），让 4 倍放大 Boss 在当前屏幕像素周期直接叠加；由 `tools/coe_to_verilog.py --comb` 生成 |
| [`rtl/obj_rom_dart.v`](rtl/obj_rom_dart.v) | 飞镖 ROM，512×16（16×16 × 2 帧，由 `assets/coe/dart.coe` 生成） |
| [`rtl/obj_rom_background.v`](rtl/obj_rom_background.v) | 背景图块 ROM，8192×16 |
| [`constraints/nexys_a7.xdc`](constraints/nexys_a7.xdc) | Nexys A7-100T 时钟、复位、4 键、VGA、16 LED、板载 PWM 音频（A11/D12）与 microSD SPI（B1/C1/C2/E1/F1/D2/E2）约束，CFGBVS/CONFIG_VOLTAGE，异步输入 false path |
| [`assets/png/`](assets/png/) | 8 张原始 RGBA PNG sheet（玩家/敌人/玩家子弹/敌机子弹/增益道具/Boss/飞镖/背景） |
| [`assets/coe/`](assets/coe/) | 8 份 16 位十六进制 COE |
| [`assets/audio/`](assets/audio/README.md) | 下载的《boss》音频：90 s MP3 试听版、22.05 kHz 单声道 s16le 原始 microSD 镜像 `boss_bgm_90s.img`（7,752×512 B）与素材说明 |
| [`tools/png_to_coe.py`](tools/png_to_coe.py) | PNG→RGBA4440 COE，支持 alpha、纵向/横向 sheet、多文件 |
| [`tools/coe_to_verilog.py`](tools/coe_to_verilog.py) | COE→可综合 ROM `.v` |
| [`tools/gen_art.py`](tools/gen_art.py) / [`tools/build_assets.py`](tools/build_assets.py) | 生成原创像素素材 / 一键重建素材链和预览图 |
| [`tools/run_sim.py`](tools/run_sim.py) | 编译并运行全部 Icarus 测试，写日志与摘要 |
| [`sim/`](sim/) | 7 个自检测试平台 + 可选截图平台 `tb_capture_scene.v`；新增 `tb_bgm_audio.v` 用 SPI SD 卡行为模型检查初始化、CMD17、双缓冲和循环回绕 |
| [`vivado/build.tcl`](vivado/build.tcl) | Vivado 批处理工程/综合/实现/比特流脚本 |
| [`artifacts/vga_game.bit`](artifacts/vga_game.bit) | 本机 Vivado 2019.1 生成的最终比特流（校验值见 `artifacts/SHA256SUMS.txt`） |
| [`reports/`](reports/) | 最终 Vivado 报告摘录与仿真回归日志 |
| [`docs/`](docs/) | 架构、Vivado/IP/上板指南、验证记录、音频接口说明 `audio.md`、图片 |
| [`docs/verilog_code_explained.md`](docs/verilog_code_explained.md) | **Verilog 代码详解（Markdown，约 100 KB / 2,000+ 行）**：13 章逐模块、逐段讲解手写 RTL，含帧调度、像素碰撞、PS/2 键盘、HUD、调试与修改指南 |
| [`docs/VGA_GAME_Verilog代码详解.docx`](docs/VGA_GAME_Verilog代码详解.docx) | 上述代码详解的 Word 排版版：封面、目录、章节分页、代码灰底、表格、页眉页脚 |
| [`docs/VGA_GAME_答辩汇报_最终版_修订版.pptx`](docs/VGA_GAME_答辩汇报_最终版_修订版.pptx) | **16:9 · 16 页最终版答辩（修订稿，可编辑）**：沿用学校 `USTC_PPT模板005`、减字风格；以定性解释为主，不再堆性能指标数字；覆盖双模式、道具、无敌护盾、Boss 回血、胜利界面、细虚线激光、循环音乐与音响接口；讲者备注与修订版讲稿同步 |
| [`docs/VGA_GAME_答辩发言稿_最终版_修订版.docx`](docs/VGA_GAME_答辩发言稿_最终版_修订版.docx) | **约 5 分 50 秒的最终版逐页答辩稿（修订稿）**：口径同步改成少数字、重解释；保留时间分配、逐页口语稿、现场控时提示、可能追问；Markdown 源文件为 [`docs/VGA_GAME_答辩发言稿_最终版_修订版.md`](docs/VGA_GAME_答辩发言稿_最终版_修订版.md) |
| [`docs/VGA_GAME_原理与展示_详细版.pptx`](docs/VGA_GAME_原理与展示_详细版.pptx) | **合并前旧版 44 页详细讲解（16:9）**：保留作早期基线参考；四遍合成等内容已被当前分支的九遍合成/HARD 扩展更新 |
| [`docs/VGA_GAME_原理与展示_详细版_预览.pdf`](docs/VGA_GAME_原理与展示_详细版_预览.pdf) | 旧版 44 页快速预览（非 PowerPoint 导出） |
| [`docs/VGA_GAME_课程汇报_简洁版.pptx`](docs/VGA_GAME_课程汇报_简洁版.pptx) | **合并前旧版 15 页教师汇报（16:9）**：保留作历史参考，最新答辩请使用上面的 16 页最终版修订稿 |
| [`docs/VGA_GAME_课程汇报_简洁版_预览.pdf`](docs/VGA_GAME_课程汇报_简洁版_预览.pdf) | 旧版 15 页快速预览（非 PowerPoint 导出） |

## Vivado IP 核要点

**默认工程需要生成的 IP 核数量为 0。** 画布/掩码/八块同步 ROM 全部由行为级 RTL 推断为 Block RAM；Vivado 日志已确认八块 ROM 因 `rom_style="block"` 被映射到 BRAM。HUD 用的 `boss_hud_rom` 是组合读 LUT-ROM（2048×16），不占用 Block RAM。你不需要在 IP Catalog 里点任何 Generate。

如果课程报告要求说明 IP 参数（或你想替换为 IP），[Vivado 指南 §3.1](docs/vivado_guide.md#31-若课程要求必须用-ip-catalog参考配置) 给出了 Block Memory Generator 的完整配置：

| 存储 | 类型 | 位宽×深度 | 地址 | 说明 |
|---|---|---:|---|---|
| 画布 | Simple Dual Port RAM | 12 × 120000 | 17 bit | Port A 写，Port B 读；1 拍同步读；同一 100 MHz 时钟 |
| owner mask | Simple Dual Port RAM | 4 × 120000 | 17 bit | 写/读各一端口，1 拍同步读 |
| 玩家 mask | Simple Dual Port RAM | 1 × 120000 | 17 bit | 玩家 pass 写、敌弹 pass 读；1 拍同步读，用于敌弹-玩家像素碰撞 |
| 背景 ROM | Single Port ROM（加载 COE） | 16 × 8192 | 13 bit `{sign,y[5:0],x[5:0]}` | 保持 1 拍读延迟 |
| 敌人/玩家 ROM | Single Port ROM（加载 COE） | 16 × 2048 | 11 bit `{sign,y[4:0],x[4:0]}` | 保持 1 拍读延迟 |
| 子弹 ROM | Single Port ROM（加载 COE） | 16 × 512 | 9 bit `{sign,y[3:0],x[3:0]}` | 保持 1 拍读延迟 |
| 敌机子弹 ROM | Single Port ROM（加载 COE） | 16 × 512 | 9 bit `{sign,y[3:0],x[3:0]}` | 保持 1 拍读延迟 |
| 增益道具 ROM | Single Port ROM（加载 COE） | 16 × 4096 | 12 bit `{type[2:0],sign,y[3:0],x[3:0]}` | 保持 1 拍读延迟 |
| Boss ROM | Single Port ROM（加载 COE） | 16 × 2048 | 11 bit `{sign,y[4:0],x[4:0]}` | 保持 1 拍读延迟 |
| Boss HUD 组合 ROM | 组合 LUT-ROM（非 BMG） | 16 × 2048 | 11 bit `{sign,y[4:0],x[4:0]}` | 屏幕像素同拍读；由同一 `boss.coe` 以 `--comb` 生成 |
| 飞镖 ROM | Single Port ROM（加载 COE） | 16 × 512 | 9 bit `{sign,y[3:0],x[3:0]}` | 保持 1 拍读延迟 |

**注意**：若改用 BMG IP，需关闭输出寄存器以保持 1 拍读延迟（或相应加拍调整 writer 流水线）；ROM 的 COE 选择 `assets/coe/*.coe`，Radix=16。默认已生成的 `.v` ROM 无需 IP 配置，推荐直接用默认工程。

### 显存容量结论

XC7A100T 有 135 个 36 Kb Block RAM Tile，本设计占 **78 个（57.78%）**（76 个 RAMB36 + 4 个 RAMB18），**不超容量，无需降分辨率**。画布实际推断为 48 个 RAMB36、敌人 owner mask 为 16 个 RAMB36、玩家 mask 约 4 个 RAMB36；八块同步 ROM 合 10 个 Tile（8 个 RAMB36 + 4 个 RAMB18）。HUD 的 Boss 组合 ROM 用约 828 个 LUT，不计入 BRAM。

若要移植到更小器件：优先考虑 **200×150 RGB444 + 4× 放大**（约 22 个 BRAM Tile，最省），或保留 400×300 但把颜色降到 **RGB332**（约 54 个 Tile）。完整对比、为什么不能简单双缓冲，见 [Vivado 指南 §5 资源余量与降配方案](docs/vivado_guide.md#5-资源余量与降配方案)。

## 验证、时序与可重复性

- 所有 RTL 测试为自检式，不是只看波形：VGA 的 692,640 个像素时隙逐拍对比；writer 用独立黄金模型检查全部 120,000 个像素和 mask；FSM 检查首生/次生 tick、冷却边界、弹池满、重复 owner 计分、GAME_OVER/重开。
- 顶层集成测试只加速 tick/消抖参数，保留真实 VGA 时序、真实 400×300 画布和真实 ROM，并实例化音频模块（无卡时后台重试）；覆盖从按键→bullet→真实像素碰撞→分数→真实玩家碰撞→GAME_OVER→重开，以及 BTNC 暂停/键盘 P 恢复、Enter 重开、A/右方向键/Space 键盘控制、HUD 叠加，以及键盘 M 选择困难模式、敌机真实开火、敌机子弹真实像素命中扣 1 HP 和 HP 归零才结束。详见 [验证记录](docs/verification.md)。
- 最终 Vivado 默认参数为准确 part `xc7a100tcsg324-1`：初次布线后 WNS −0.109 ns（TNS −0.193 ns），脚本自动执行布线后 `phys_opt_design -directive AggressiveExplore`，最终 **100 MHz WNS +0.019 ns / WHS +0.041 ns，TNS/THS=0**；DRC **0 Error / 2 Warning**（IOSR-1、PLBUFGOPT-1，均为非功能性提示），没有 DRC Error。完整报告在 [`reports/`](reports/)。当前比特流已包含：困难模式 8 HP、敌机开火、越线扣血；8 种永久增益（新增金色无敌护盾 5 s/300 tick）；200 HP 可左右移动 Boss、3 条随机激光路径、三连子弹、击败回满 HP 并掉落道具；500 分 VICTORY! 常驻等待 Enter 回 START；完整 ENTER 暂停提示；5-px 青色虚线玩家激光（在 Boss 攻击之下）；PS/2 输入滤波/LED 诊断及 BTN* 按键极性修正；以及 `bgm_audio` microSD 90 秒循环背景音乐和板载 PWM 音频输出。
- **未做实体上板测试**：本机没有连接真实 Nexys A7 的显示器/按键/音箱，也没有实体 microSD 卡；音频的 SD 协议、PCM 缓冲和循环由行为级 SD 模型仿真验证，板载输出/板级时序仍需上板确认。比特流由 Vivado 实际写出，可直接烧录验证。若上板遇到现象，请把 LED/屏幕/音频具体表现告诉我。

## 常见问题

1. **显示器无画面 / 提示不支持**：确认程序已下载到 `xc7a100t_0` 且下载后未断电；确保 VGA 线插在板上 VGA 口，显示器支持 800×600@72 Hz。正常在 START 时 LED13 亮。
2. **为什么 60 Hz 和 72 Hz 不一致还能稳定？** 60 Hz 只是游戏逻辑节拍；画布只在 72.19 Hz 帧消隐的 1.3776 ms 里更新完，之后整帧显示，因此不要求两者同频。若改成 16.67 ms 整帧写入，会撕裂；本设计没有这么做。
3. **`active_video` 为什么不能用来检测场消隐？** 它在每行行消隐都会下降。顶层的调度用 `field_active`，每帧只在最后一个可见像素后下降一次；这是顶层集成测试抓到的真实易错点，已覆盖在 `tb_vga_driver`。
4. **COE 里 alpha 和低位怎么放？** bit15=alpha，bit14:11=R，bit10:7=G，bit6:3=B，bit2:0=0。`png_to_coe.py` 会处理 8→4 bit（取高半字节）及 alpha 阈值；透明像素直接为 0。
5. **找不到 KEY0/KEY1/KEY2？** 板上没有这个丝印；KEY0=BTNL，KEY1=BTNR，KEY2=BTND，开始/重开=BTNU，暂停=BTNC，复位=CPU_RESETN。见上文引脚表。**外接键盘没反应？** 确认键盘插在 `USB HOST`（J5）而不是 PROG/UART 口；键盘模块使用 F4/B2 引脚，插上后不需要额外驱动。
6. **LED12 亮了？** 表示自定义修改后 `render_overrun=1`（画布未在消隐期完成）。原版在回归和实现中不会亮；若改过参数，先重跑 `tb_canvas_writer` 与 `tb_game_top`，保证最坏渲染 <137,760 周期，再按 CPU_RESETN 清故障位。
7. **能改难度/速度/槽位数吗？** 移动/子弹/敌人速度、初位、冷却和生成间隔集中在 `space_shooter_fsm.v` 的 `localparam` 与逻辑中；`N_ENEMIES<=8`、`N_BULLETS<=8` 受固定 owner 位宽/writer 参数约束。改槽位数还要同步检查顶层/writer 的参数和时序预算。

## 素材与许可

所有像素图由本仓库 `tools/gen_art.py` 程序化原创绘制；`assets/coe/*.coe` 与 `rtl/obj_rom_*.v` 为对应生成结果。背景音乐为按用户指定的第三方曲目 **《boss》— Jamesketed（专辑《雷霆战机》，网易云音乐 id 498731779）**，版权属于原作者/权利人，仅作为本项目学习用的用户指定背景音，不应再分发或商用；详见 [`assets/audio/README.md`](assets/audio/README.md)。工程供数字电路实验学习使用；未附许可证，若需对外分发请自行添加合适许可证。
