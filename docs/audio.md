# 背景音乐与音响接口

## 1. 实现概览

背景音乐是网易云音乐歌曲 **《boss》— Jamesketed（专辑《雷霆战机》，歌曲 id 498731779）**。  
原曲约 90.63 秒；工程截取前 **90.000 秒**，做成 22.05 kHz、单声道、
signed 16-bit little-endian PCM，并加 20 ms 淡入淡出。

```
 assets/audio/boss_bgm_90s.img  (raw, 7,752 sectors)
              |
          microSD J1  --SPI-->  bgm_audio.v  --PCM-->  sigma-delta  --AUD_PWM(A11)--> 板载功放/滤波
                                   |                                      |
                              ping-pong BRAM                         AUD_SD(D12)=使能
                                                                             |
                                                                     3.5 mm 音频座 --> 有源音箱
```

播放器完全独立于游戏 FSM：

- `CPU_RESETN` 释放后约 20 ms 开始初始化，初始化完成约 0.7 s 内出声；  
- 上电后一直播放；`PAUSED`、`GAME_OVER`、`VICTORY!` 都不会停；  
- 读完 7,752 个扇区自动回到扇区 0；播放周期 89.998 s；  
- 快速复位会让音乐从曲首重新开始。

## 2. 接口与接线

### 2.1 外接音箱（板载音频座）

FPGA 只输出两路单端 PWM 控制脚，不直接驱动喇叭：

| 顶层端口 | Nexys A7 引脚 | 方向 | 作用 |
|---|---|---|---|
| `aud_pwm` | **A11 / AUD_PWM** | out | 100 MHz 一级 sigma-delta 音频位流 |
| `aud_sd` | **D12 / AUD_SD** | out | 高电平使能板载音频功放；首个缓冲块就绪后拉高 |

把 **有源音箱 / 带功放的桌面小音箱** 的 3.5 mm 输入接到 Nexys A7 板载
**AUDIO OUT**（单声道）插孔即可。3.5 mm 口输出的是经板载滤波和音频放大器的
线路/耳机电平，不能直接接无源喇叭或直接把一颗小喇叭怼到 A11 引脚。
板载放大器已经由 `AUD_SD` 打开，无需额外焊接或外接电源。

信号链：16-bit 有符号 PCM → 加上 0x8000 转无符号 → 100 MHz 一阶
sigma-delta（平均占空比 = sample/65536）→ 板载滤波/功放。
静音样本的占空比为 50%，经电容隔直后就是交流静音；没有用电源轨直接做 DAC。

### 2.2 microSD 卡（SPI 模式）

工程直接复用 Nexys A7 板载 microSD 卡座 J1，没有额外音频芯片、I2S 模块、
文件系统解码器或 CPU。

| 顶层端口 | 引脚 | FPGA 方向 | SPI 角色 |
|---|---|---|---|
| `sd_reset` | E2 / SD_RESET | out | 必须为 **0** 才能给卡座供电 |
| `sd_sck` | B1 / SD_SCK | out | 初始化 400 kHz，读数据 6.25 MHz |
| `sd_cmd` | C1 / SD_CMD | out | MOSI |
| `sd_dat0` | C2 / SD_DAT0 | in | MISO |
| `sd_dat1` | E1 / SD_DAT1 | out | 固定 1（SPI 模式不用） |
| `sd_dat2` | F1 / SD_DAT2 | out | 固定 1（SPI 模式不用） |
| `sd_dat3` | D2 / SD_DAT3 | out | 片选 CS，低有效 |

**卡必须使用 `assets/audio/boss_bgm_90s.img` 这张原始镜像（会清空整张卡）**，
因为它从扇区 0 直接开始放 PCM，没有 FAT/WAV 头。推荐用一张旧的小容量
microSD，通过 Win32DiskImager 或 balenaEtcher 写入镜像，再把卡插入 J1。
详细说明和重新生成素材的命令见
[`assets/audio/README.md`](../assets/audio/README.md)。

如果没插卡：游戏仍可正常玩和显示，音频控制器会在后台重试初始化，只是没有声音。

## 3. RTL 结构

### `sd_spi_phy`（在 `rtl/bgm_audio.v` 内）

单字节 SPI 主设备，时钟由 100 MHz 系统时钟分频（`half_period=125` 为
400 kHz，`half_period=8` 为 6.25 MHz），下降沿改 MOSI，上升沿采 MISO。

### `bgm_audio` 初始化

```
上电等 20 ms
  -> CS=1 发 >= 74 个 0xFF 时钟
  -> CMD0  GO_IDLE_STATE      (期望 R1=0x01)
  -> CMD8  SEND_IF_COND       (期望 R1=0x01，读 4 字节 R7)
  -> CMD55 + ACMD41 循环       (HCS=1，直到 R1=0x00)
  -> CMD58 READ_OCR            (读 OCR，取 CCS=bit31；SDHC 用扇区寻址)
  -> CMD17 READ_SINGLE_BLOCK   (每 512 字节换一块)
```

`S_RETRY` 对超时/坏响应做 10 ms 退避后自动重新初始化，不会卡死游戏逻辑。

### 双缓冲播放

- `pcm_mem[0:511]` 是 512×16-bit 简单双端口 BRAM，分为两块各 256 个样本；  
- SD 读扇区按偶/奇字节写入 `{phy_rx, low_hold}`；  
- 播放块用完才清 `buf_full[play_sel]` 并切换；读侧块满了就等这个标志释放，  
  形成自然背压，不会覆盖正在播放的块，也没有总线仲裁；  
- 每 4,535 个 100 MHz 时钟取一个样本，`sample_play` 送 sigma-delta；  
- `TOTAL_SECTORS=7752` 是偶数，和双缓冲轮转同相；到末扇区后 `block_addr`
  回到 0 并继续用同一个偶/奇缓冲轮转，不需要重新初始化卡。

在 6.25 MHz SPI 下读一个 516 字节响应（1 R1 + 1 token + 512 data + 2 CRC）
远快于播放 256 个样本的 11.61 ms，所以稳态连续。

## 4. 资源与约束

- 只使用 100 MHz 单一时钟域，没有生成音频时钟或异步 FIFO；
- `pcm_mem` 预计占用 1 个 RAMB36 或等价 BRAM；实际最终数字见
  `reports/build_summary.txt` 与 `reports/post_impl_utilization.rpt`；
- 时钟约束仍在 `constraints/nexys_a7.xdc` 中，音频/SD 输出为低速控制信号；
  `sd_dat0` 加入异步输入 false path，和按键/PS2 输入一致。

## 5. 验证

`sim/tb_bgm_audio.v` 用一个 SPI 模式 SD 卡行为模型，自检：

- CMD0/CMD8/CMD55/ACMD41/CMD58 初始化序列；
- CMD17 返回 512 字节，低端在前拼成 16-bit 样本；
- 双缓冲、sigma-delta 有翻转、跨 4-sector 测试镜像回绕到扇区 0；
- 回绕后缓冲 0 重新装入原第一样本 `0x0100`。

运行：

```powershell
python tools/run_sim.py --test bgm_audio
```
