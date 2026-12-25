`timescale 1ns / 1ps
// =============================================================================
// game_top.v  --  VGA_GAME / "Stellar Patrol" for Nexys A7-100T
// -----------------------------------------------------------------------------
// Architecture: Canvas + Objects + State machines
//
//   clk100 + pix_ce(50 MHz pixel tick) ---> vga_driver ---> HS/VS/RGB
//        |                                                     ^
//        |                                    400x300 RGB444 canvas BRAM
//        |                                      (VGA read, writer write)
//        v
//   frame_tick 60 Hz -> frame scheduler -> canvas_writer -> canvas/mask BRAM
//        |                    ^   |              ^
//        v                    |   | collision    | descriptor snapshots
//   space_shooter_fsm --------+   +-----------> game object registers
//        ^
//   key_debounce x5  (KEY0 left, KEY1 right, KEY2 fire, KEY3 start/restart,
//                     KEY_C pause/resume)
//   PS/2 keyboard via the Nexys A7 USB-HID host bridge (J5 "USB HOST")
//   optional HUD overlay + pause/start prompts added on the VGA output path
//   Keyboard M: toggle EASY/HARD mode on START / GAME_OVER (latched at start)
//     HARD adds enemy fire, 5 player HP, 1 HP lost per enemy/enemy-bolt hit
//     and 1 HP lost per enemy that escapes below the bottom edge.
//
// Clocking: the whole design runs on the 100 MHz board clock.  `pix_ce` is a
// registered clock enable that pulses every other cycle, so the VGA advances at
// 50.0 MHz without a fabric-generated clock or a second clock domain.  The 60 Hz
// game tick is independent of the 72.19 Hz video refresh.
//
// Frame scheduling / tear-free guarantee:
//   * A 60 Hz frame_tick only increments pending_ticks.  It never writes BRAM.
//   * active_video also drops during every horizontal blank, so the scheduler
//     uses vga_driver.field_active instead.  field_active falls once per frame,
//     right after the last visible pixel (line 628, x=983).  canvas_writer starts
//     on that falling edge and has 137,760 clk100 cycles before the next active
//     pixel.  The worst case is 131,264 pixel issues + pipeline overhead; the
//     measured dense render takes 131,274 clocks, leaving >6,400 clocks margin.
//   * While the writer is busy, game_step/apply_hit are held off, so descriptors
//     cannot change during a render.
//   * The writer's done pulse commits hit masks. Next clock the FSM applies them;
//     on the following clock it consumes one pending tick (if any).  The renderer
//     is idle again before active video starts, so VGA never sees a partially
//     composed frame. No double-buffer BRAM is required.
//
// On real hardware, `display_ready` keeps VGA black until the first complete
// canvas is drawn, so uninitialized BRAM contents are never shown.
//
// LED map:
//   LED[7:0]  score in binary (saturating at 255)
//   LED[8]    keyboard left level, LED[9] right level, LED[10] PS/2 activity
//   LED[11]   paused (PLAYING sub-mode; on-screen PAUSED + keyboard P/BTNC too)
//   LED[12]   render_overrun sticky fault (should always stay off)
//   LED[13]   ST_START
//   LED[14]   ST_PLAYING
//   LED[15]   ST_GAME_OVER
// =============================================================================
module game_top #(
    parameter integer DEBOUNCE_CYCLES   = 1_000_000,  // 10 ms at 100 MHz
    parameter integer FRAME_TICK_CYCLES = 1_666_667   // 100 MHz / 60 = 59.999988 Hz
) (
    input  wire        clk,          // 100 MHz, E3
    input  wire        rst_n,        // CPU_RESETN, C12, active-low
    // Nexys A7 user pushbuttons BTN* are ACTIVE-HIGH (pressing a button drives
    // the FPGA pin HIGH).  The legacy _n port names are kept for constraints /
    // existing testbench compatibility; each input is inverted below before
    // entering key_debounce, which expects an active-low raw pin.
    input  wire        key_left_n,   // BTNL / KEY0 (active-high pin, legacy name)
    input  wire        key_right_n,  // BTNR / KEY1 (active-high pin, legacy name)
    input  wire        key_fire_n,   // BTND / KEY2 (active-high pin, legacy name)
    input  wire        key_start_n,  // BTNU / KEY3, start & restart (active-high pin)
    input  wire        key_pause_n,  // BTNC, pause / resume (active-high pin)
    input  wire        ps2_clk,      // USB-HID host bridge PS/2 clock, F4
    input  wire        ps2_data,     // USB-HID host bridge PS/2 data, B2
    output wire [3:0]  vga_r,        // RGB444 red
    output wire [3:0]  vga_g,        // RGB444 green
    output wire [3:0]  vga_b,        // RGB444 blue
    output wire        vga_hs,       // positive HSYNC
    output wire        vga_vs,       // positive VSYNC
    // Onboard PWM audio amplifier (Nexys A7 3.5 mm mono audio jack).
    output wire        aud_pwm,
    output wire        aud_sd,
    // microSD card in SPI mode: raw 90-second BGM image.
    output wire        sd_sck,
    output wire        sd_cmd,
    input  wire        sd_dat0,
    output wire        sd_dat1,
    output wire        sd_dat2,
    output wire        sd_dat3,
    output wire        sd_reset,
    output wire [15:0] led
);

    localparam integer N_ENEMIES = 8;
    localparam integer N_BULLETS = 8;
    localparam integer N_EBULLETS = 6;
    localparam integer N_POWERUPS = 2;
    localparam integer N_DARTS = 4;
    localparam integer N_HELPERS = 2;
    localparam integer CANVAS_WIDTH  = 400;
    localparam integer CANVAS_HEIGHT = 300;
    localparam integer CANVAS_PIXELS = CANVAS_WIDTH * CANVAS_HEIGHT; // 120000

    localparam [1:0] ST_START     = 2'd0;
    localparam [1:0] ST_PLAYING   = 2'd1;
    localparam [1:0] ST_GAME_OVER = 2'd2;

    // -------------------------------------------------------------------------
    // Reset: two-FF synchronizer. CPU_RESETN is held by a human-scale pushbutton;
    // assertion and release are both synchronous to clk (20 ns latency). No LUT
    // or combinational logic is used on an asynchronous reset pin.
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] reset_sync;
    always @(posedge clk) begin
        if (!rst_n)
            reset_sync <= 2'b00;
        else
            reset_sync <= {reset_sync[0], 1'b1};
    end
    wire rst = ~reset_sync[1];

    // -------------------------------------------------------------------------
    // Clock enables
    // -------------------------------------------------------------------------
    // 时序逻辑：100 MHz 二分频使能，每个高电平周期即一个 50 MHz 像素节拍。
    // 使用 clock enable 而不是逻辑分频时钟，整个设计只有一个时钟域。
    reg pix_ce;
    always @(posedge clk) begin
        if (rst)
            pix_ce <= 1'b0;
        else
            pix_ce <= ~pix_ce;
    end

    // 时序逻辑：60 Hz 游戏节拍，1,666,667 个 100 MHz 周期产生一个单周期脉冲。
    reg [20:0] tick_counter;
    reg        frame_tick;
    always @(posedge clk) begin
        if (rst) begin
            tick_counter <= 21'd0;
            frame_tick   <= 1'b0;
        end else if (tick_counter == FRAME_TICK_CYCLES - 1) begin
            tick_counter <= 21'd0;
            frame_tick   <= 1'b1;
        end else begin
            tick_counter <= tick_counter + 21'd1;
            frame_tick   <= 1'b0;
        end
    end

    // -------------------------------------------------------------------------
    // Background music: independent of game state, so it starts with the first
    // clock after reset and keeps looping on PAUSED / GAME_OVER / VICTORY.
    // The microSD image is 22050 Hz mono s16le PCM. The onboard 3.5 mm jack
    // gets a first-order sigma-delta stream from aud_pwm; aud_sd enables it.
    // -------------------------------------------------------------------------
    assign sd_reset = 1'b0; // required by Nexys A7: 0 powers the microSD slot
    assign sd_dat1  = 1'b1;
    assign sd_dat2  = 1'b1;
    bgm_audio u_bgm (
        .clk(clk),
        .rst(rst),
        .sd_miso(sd_dat0),
        .sd_sck(sd_sck),
        .sd_mosi(sd_cmd),
        .sd_cs_n(sd_dat3),
        .aud_pwm(aud_pwm),
        .aud_sd(aud_sd)
    );

    // -------------------------------------------------------------------------
    // Debounced keys
    // -------------------------------------------------------------------------
    wire key_left_level,  key_left_press_unused,  key_left_release_unused;
    wire key_right_level, key_right_press_unused, key_right_release_unused;
    wire key_fire_press,  key_fire_level_unused,  key_fire_release_unused;
    wire key_start_press, key_start_level_unused, key_start_release_unused;
    wire key_pause_press, key_pause_level_unused, key_pause_release_unused;

    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) u_key_left (
        .clk(clk), .rst(rst), .key_n(~key_left_n),
        .level(key_left_level), .press(key_left_press_unused), .release_pulse(key_left_release_unused)
    );
    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) u_key_right (
        .clk(clk), .rst(rst), .key_n(~key_right_n),
        .level(key_right_level), .press(key_right_press_unused), .release_pulse(key_right_release_unused)
    );
    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) u_key_fire (
        .clk(clk), .rst(rst), .key_n(~key_fire_n),
        .level(key_fire_level_unused), .press(key_fire_press), .release_pulse(key_fire_release_unused)
    );
    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) u_key_start (
        .clk(clk), .rst(rst), .key_n(~key_start_n),
        .level(key_start_level_unused), .press(key_start_press), .release_pulse(key_start_release_unused)
    );
    key_debounce #(.DEBOUNCE_CYCLES(DEBOUNCE_CYCLES)) u_key_pause (
        .clk(clk), .rst(rst), .key_n(~key_pause_n),
        .level(key_pause_level_unused), .press(key_pause_press), .release_pulse(key_pause_release_unused)
    );

    // -------------------------------------------------------------------------
    // External keyboard through the USB-HID host bridge.
    // The on-board buttons and keyboard are OR-ed: either source can control
    // the game.  Keyboard make/break event logic is in ps2_keyboard.
    // -------------------------------------------------------------------------
    wire kb_left_level, kb_right_level;
    wire kb_fire_press, kb_start_press, kb_pause_press, kb_mode_press, kb_activity_led;
    ps2_keyboard u_keyboard (
        .clk(clk), .rst(rst),
        .ps2_clk(ps2_clk), .ps2_data(ps2_data),
        .left_level(kb_left_level), .right_level(kb_right_level),
        .fire_press(kb_fire_press), .start_press(kb_start_press), .pause_press(kb_pause_press),
        .mode_press(kb_mode_press),
        .activity_led(kb_activity_led)
    );
    wire left_level  = key_left_level | kb_left_level;
    wire right_level = key_right_level | kb_right_level;
    wire fire_press  = key_fire_press | kb_fire_press;
    wire start_press = key_start_press | kb_start_press;
    wire pause_press = key_pause_press | kb_pause_press;
    wire mode_press  = kb_mode_press;

    // -------------------------------------------------------------------------
    // VGA timing and canvas display path
    // -------------------------------------------------------------------------
    wire [16:0] canvas_raddr;
    reg  [11:0] canvas_rdata;
    wire [11:0] vga_rgb;
    wire        vga_active;
    wire        vga_field_active;
    wire        display_ready;
    wire [9:0]  vga_screen_x, vga_screen_y;
    wire        hud_active;
    wire [11:0] hud_rgb;
    wire [11:0] vga_rgb_out;

    vga_driver u_vga (
        .clk(clk),
        .rst(rst),
        .pix_ce(pix_ce),
        .video_enable(display_ready),
        .hsync(vga_hs),
        .vsync(vga_vs),
        .active_video(vga_active),
        .field_active(vga_field_active),
        .rgb(vga_rgb),
        .canvas_raddr(canvas_raddr),
        .canvas_rdata(canvas_rdata),
        .screen_x(vga_screen_x),
        .screen_y(vga_screen_y)
    );

    // The HUD is an overlay on the video output only; the canvas contents and
    // the 130,248-cycle vertical-blanking write budget are left untouched.
    assign vga_rgb_out = (vga_active && display_ready && hud_active) ? hud_rgb : vga_rgb;
    assign vga_r = vga_rgb_out[11:8];
    assign vga_g = vga_rgb_out[7:4];
    assign vga_b = vga_rgb_out[3:0];

    // -------------------------------------------------------------------------
    // 双端口画布 BRAM：Port A 由 VGA 读，Port B 由 canvas_writer 写。
    // 120000 x 12 bit RGB444。Vivado 2019.1 推断为 Block RAM。
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [11:0] canvas_mem [0:CANVAS_PIXELS-1];
    wire        canvas_we;
    wire [16:0] canvas_waddr;
    wire [11:0] canvas_wdata;

    // 时序逻辑：VGA 读端口，仅在 50 MHz 像素节拍采样。
    always @(posedge clk) begin
        if (pix_ce)
            canvas_rdata <= canvas_mem[canvas_raddr];
    end
    // 时序逻辑：游戏逻辑写端口，只在消隐期由 writer 使能。
    always @(posedge clk) begin
        if (canvas_we)
            canvas_mem[canvas_waddr] <= canvas_wdata;
    end

    // -------------------------------------------------------------------------
    // 敌人覆盖掩码 BRAM：{valid, owner_id[2:0]}，120000 x 4 bit。
    // 写入发生在背景/敌人像素遍历期间；读取发生在玩家/子弹像素遍历期间。
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg [3:0] enemy_mask_mem [0:CANVAS_PIXELS-1];
    wire        mask_re;
    wire [16:0] mask_raddr;
    reg  [3:0]  mask_rdata;
    wire        mask_we;
    wire [16:0] mask_waddr;
    wire [3:0]  mask_wdata;

    // 时序逻辑：掩码读端口（同步读，与精灵 ROM 同拍）。
    always @(posedge clk) begin
        if (mask_re)
            mask_rdata <= enemy_mask_mem[mask_raddr];
    end
    // 时序逻辑：掩码写端口（背景清零，敌人置位）。
    always @(posedge clk) begin
        if (mask_we)
            enemy_mask_mem[mask_waddr] <= mask_wdata;
    end

    // -------------------------------------------------------------------------
    // 玩家覆盖掩码 BRAM：1 bit/像素，玩家 pass 写入，敌弹 pass 读取。
    // 用于困难模式下敌机子弹与玩家的像素级碰撞判定。
    // -------------------------------------------------------------------------
    (* ram_style = "block" *) reg player_mask_mem [0:CANVAS_PIXELS-1];
    wire        pmask_re;
    wire [16:0] pmask_raddr;
    reg         pmask_rdata;
    wire        pmask_we;
    wire [16:0] pmask_waddr;
    wire        pmask_wdata;

    always @(posedge clk) begin
        if (pmask_re)
            pmask_rdata <= player_mask_mem[pmask_raddr];
    end
    always @(posedge clk) begin
        if (pmask_we)
            player_mask_mem[pmask_waddr] <= pmask_wdata;
    end

    // -------------------------------------------------------------------------
    // Game object state machine and its live descriptors
    // -------------------------------------------------------------------------
    wire [1:0]  game_state;
    wire [9:0]  score;
    wire [3:0]  health;
    wire [3:0]  shield_count;
    wire [8:0]  invincible_timer;
    wire        laser_active;
    wire [8:0]  laser_center;
    wire [2:0]  laser_level;
    wire        boss_active;
    wire [7:0]  boss_hp;
    wire [1:0]  boss_laser_state;
    wire [26:0] boss_laser_left;
    wire [26:0] boss_laser_right;
    wire        hard_mode;
    wire [39:0] bg_desc_live;
    wire [39:0] player_desc_live;
    wire [N_ENEMIES*40-1:0] enemies_desc_live;
    wire [N_BULLETS*40-1:0] bullets_desc_live;
    wire [N_EBULLETS*40-1:0] ebullets_desc_live;
    wire [N_POWERUPS*40-1:0] powerups_desc_live;
    wire [N_POWERUPS*3-1:0] powerup_types_live;
    wire [N_HELPERS*40-1:0] helpers_desc_live;
    wire [39:0] boss_desc_live;
    wire [N_DARTS*40-1:0] darts_desc_live;

    // Collision hand-off registers (captured when writer_done pulses).
    reg                         hit_player_q;
    reg [N_BULLETS-1:0]         hit_bullets_q;
    reg [N_BULLETS*3-1:0]       hit_owners_q;
    reg [N_ENEMIES-1:0]         hit_enemies_q;
    reg [N_EBULLETS-1:0]        hit_ebullets_q;

    // Scheduler-generated single-cycle events for the FSM.
    reg  [1:0] sched_state;
    localparam [1:0] SCH_IDLE   = 2'd0;
    localparam [1:0] SCH_RENDER = 2'd1;
    localparam [1:0] SCH_APPLY  = 2'd2;
    localparam [1:0] SCH_STEP   = 2'd3;

    reg [1:0] pending_ticks;    // saturating 0..3, 60 Hz ticks not yet consumed
    reg       init_pending;     // draw the first canvas after reset
    reg       start_latched;    // edge-latched start/restart event
    reg       fire_latched;     // edge-latched fire event
    reg       mode_latched;     // edge-latched keyboard M mode-toggle event
    reg       paused;           // 1 = freeze PLAYING (no ticks, no game_step)
    wire      menu_exit = paused && start_press;
    reg       pause_pending;    // pause/resume request waiting for scheduler IDLE

    wire fsm_apply = (sched_state == SCH_APPLY);
    wire fsm_step  = (sched_state == SCH_STEP) && (pending_ticks != 2'd0);

    space_shooter_fsm #(
        .N_ENEMIES(N_ENEMIES),
        .N_BULLETS(N_BULLETS),
        .N_EBULLETS(N_EBULLETS),
        .N_POWERUPS(N_POWERUPS),
        .N_DARTS(N_DARTS),
        .N_HELPERS(N_HELPERS)
    ) u_fsm (
        .clk(clk),
        .rst(rst),
        .game_step(fsm_step),
        .apply_hit(fsm_apply),
        .start_button(start_latched),
        .fire_button(fire_latched),
        .mode_toggle(mode_latched),
        .key_left(left_level),
        .key_right(right_level),
        .hit_player(hit_player_q),
        .hit_bullets(hit_bullets_q),
        .hit_owners(hit_owners_q),
        .hit_enemies(hit_enemies_q),
        .hit_ebullets(hit_ebullets_q),
        .exit_to_menu(menu_exit),
        .state(game_state),
        .score(score),
        .health(health),
        .shield_count(shield_count),
        .invincible_timer(invincible_timer),
        .hard_mode(hard_mode),
        .laser_active(laser_active),
        .laser_center(laser_center),
        .laser_level(laser_level),
        .boss_active(boss_active),
        .boss_hp(boss_hp),
        .boss_laser_state(boss_laser_state),
        .boss_laser_left(boss_laser_left),
        .boss_laser_right(boss_laser_right),
        .bg_desc(bg_desc_live),
        .player_desc(player_desc_live),
        .boss_desc(boss_desc_live),
        .enemies_desc(enemies_desc_live),
        .bullets_desc(bullets_desc_live),
        .ebullets_desc(ebullets_desc_live),
        .darts_desc(darts_desc_live),
        .powerups_desc(powerups_desc_live),
        .powerup_types(powerup_types_live),
        .helpers_desc(helpers_desc_live)
    );

    // -------------------------------------------------------------------------
    // Sprite ROMs (generated from the COE files by tools/coe_to_verilog.py)
    // -------------------------------------------------------------------------
    wire [12:0] bg_rom_addr;
    wire [10:0] enemy_rom_addr;
    wire [10:0] player_rom_addr;
    wire [8:0]  bullet_rom_addr;
    wire [8:0]  ebullet_rom_addr;
    wire [11:0] powerup_rom_addr;
    wire [10:0] boss_rom_addr;
    wire [8:0]  dart_rom_addr;
    wire [15:0] bg_rom_data;
    wire [15:0] enemy_rom_data;
    wire [15:0] player_rom_data;
    wire [15:0] bullet_rom_data;
    wire [15:0] ebullet_rom_data;
    wire [15:0] powerup_rom_data;
    wire [15:0] boss_rom_data;
    wire [15:0] dart_rom_data;

    obj_rom_background u_rom_bg    (.clk(clk), .addr(bg_rom_addr),     .dout(bg_rom_data));
    obj_rom_enemy      u_rom_enemy (.clk(clk), .addr(enemy_rom_addr),  .dout(enemy_rom_data));
    obj_rom_player     u_rom_player(.clk(clk), .addr(player_rom_addr), .dout(player_rom_data));
    obj_rom_bullet     u_rom_bullet(.clk(clk), .addr(bullet_rom_addr), .dout(bullet_rom_data));
    obj_rom_ebullet    u_rom_ebullet(.clk(clk), .addr(ebullet_rom_addr), .dout(ebullet_rom_data));
    obj_rom_powerup    u_rom_powerup(.clk(clk), .addr(powerup_rom_addr), .dout(powerup_rom_data));
    obj_rom_boss       u_rom_boss   (.clk(clk), .addr(boss_rom_addr),    .dout(boss_rom_data));
    obj_rom_dart       u_rom_dart   (.clk(clk), .addr(dart_rom_addr),    .dout(dart_rom_data));

    // -------------------------------------------------------------------------
    // Canvas composer
    // -------------------------------------------------------------------------
    wire writer_start;
    wire writer_busy;
    wire writer_done;
    wire writer_hit_player;
    wire [N_BULLETS-1:0]   writer_hit_bullets;
    wire [N_BULLETS*3-1:0] writer_hit_owners;
    wire [N_ENEMIES-1:0]   writer_hit_enemies;
    wire [N_EBULLETS-1:0]  writer_hit_ebullets;

    canvas_writer #(
        .N_ENEMIES(N_ENEMIES),
        .N_BULLETS(N_BULLETS),
        .N_EBULLETS(N_EBULLETS),
        .N_POWERUPS(N_POWERUPS),
        .N_DARTS(N_DARTS),
        .N_HELPERS(N_HELPERS)
    ) u_writer (
        .clk(clk),
        .rst(rst),
        .start(writer_start),
        .bg_desc(bg_desc_live),
        .player_desc(player_desc_live),
        .enemies_desc(enemies_desc_live),
        .bullets_desc(bullets_desc_live),
        .ebullets_desc(ebullets_desc_live),
        .powerups_desc(powerups_desc_live),
        .powerup_types(powerup_types_live),
        .helpers_desc(helpers_desc_live),
        // The expanded boss is drawn by the HUD; keep this dead pass idle.
        .boss_desc(40'd0),
        .darts_desc(darts_desc_live),
        .bg_rom_addr(bg_rom_addr),
        .bg_rom_data(bg_rom_data),
        .enemy_rom_addr(enemy_rom_addr),
        .enemy_rom_data(enemy_rom_data),
        .player_rom_addr(player_rom_addr),
        .player_rom_data(player_rom_data),
        .bullet_rom_addr(bullet_rom_addr),
        .bullet_rom_data(bullet_rom_data),
        .ebullet_rom_addr(ebullet_rom_addr),
        .ebullet_rom_data(ebullet_rom_data),
        .powerup_rom_addr(powerup_rom_addr),
        .powerup_rom_data(powerup_rom_data),
        .boss_rom_addr(boss_rom_addr),
        .boss_rom_data(boss_rom_data),
        .dart_rom_addr(dart_rom_addr),
        .dart_rom_data(dart_rom_data),
        .canvas_we(canvas_we),
        .canvas_waddr(canvas_waddr),
        .canvas_wdata(canvas_wdata),
        .mask_re(mask_re),
        .mask_raddr(mask_raddr),
        .mask_rdata(mask_rdata),
        .mask_we(mask_we),
        .mask_waddr(mask_waddr),
        .mask_wdata(mask_wdata),
        .pmask_re(pmask_re),
        .pmask_raddr(pmask_raddr),
        .pmask_rdata(pmask_rdata),
        .pmask_we(pmask_we),
        .pmask_waddr(pmask_waddr),
        .pmask_wdata(pmask_wdata),
        .busy(writer_busy),
        .done(writer_done),
        .hit_player(writer_hit_player),
        .hit_bullets(writer_hit_bullets),
        .hit_owners(writer_hit_owners),
        .hit_enemies(writer_hit_enemies),
        .hit_ebullets(writer_hit_ebullets)
    );

    // -------------------------------------------------------------------------
    // Vertical-blank start detection and frame scheduler
    // -------------------------------------------------------------------------
    reg vga_field_active_d;
    reg render_overrun;
    reg display_ready_r;
    assign display_ready = display_ready_r;

    wire blank_start = vga_field_active_d && !vga_field_active;

    // A render is started only at the exact start of the long blanking interval.
    // pending_ticks is deliberately NOT cleared here: one tick is consumed after
    // the render's collisions have been applied.
    assign writer_start = (sched_state == SCH_IDLE) && blank_start &&
                          !paused && !pause_pending &&
                          (init_pending || (pending_ticks != 2'd0));

    always @(posedge clk) begin
        if (rst) begin
            vga_field_active_d <= 1'b0;
        end else begin
            vga_field_active_d <= vga_field_active;
        end
    end

    // 时序逻辑：按键脉冲锁存。只有真正的 60 Hz game_step 才消费一次事件，
    // 因此即使在渲染/等待消隐期间按键，也不会丢失。
    always @(posedge clk) begin
        if (rst) begin
            start_latched <= 1'b0;
            fire_latched  <= 1'b0;
            mode_latched  <= 1'b0;
        end else if (paused) begin
            start_latched <= 1'b0;
        end else if (fsm_step) begin
            // 同一沿到来的新按键优先保留，供下一拍消费。
            start_latched <= start_press;
            fire_latched  <= fire_press;
            mode_latched  <= mode_press;
        end else begin
            if (start_press)
                start_latched <= 1'b1;
            if (fire_press)
                fire_latched <= 1'b1;
            if (mode_press)
                mode_latched <= 1'b1;
        end
    end

    // -------------------------------------------------------------------------
    // Pause/resume control (BTNC or keyboard P/Esc).
    // The request is latched and applied only when the scheduler is IDLE, so
    // a frame that is already being rendered always completes. While paused
    // frame_tick does not accumulate and game_step is never asserted.
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            paused        <= 1'b0;
            pause_pending <= 1'b0;
        end else if (game_state != ST_PLAYING) begin
            paused        <= 1'b0;
            pause_pending <= 1'b0;
        end else begin
            if (pause_press)
                pause_pending <= 1'b1;
            if (sched_state == SCH_IDLE && pause_pending) begin
                paused        <= ~paused;
                pause_pending <= 1'b0;
            end
        end
    end

    // 时序逻辑：帧调度状态机。
    //   IDLE --writer_start--> RENDER --writer_done--> APPLY --next--> STEP --> IDLE
    //   APPLY 提交本帧像素碰撞；STEP 在有待处理 60 Hz 节拍时推进一次游戏逻辑。
    always @(posedge clk) begin
        if (rst) begin
            sched_state     <= SCH_IDLE;
            pending_ticks   <= 2'd0;
            init_pending    <= 1'b1;
            display_ready_r <= 1'b0;
            render_overrun  <= 1'b0;
            hit_player_q    <= 1'b0;
            hit_bullets_q   <= {N_BULLETS{1'b0}};
            hit_owners_q    <= {(N_BULLETS*3){1'b0}};
            hit_enemies_q   <= {N_ENEMIES{1'b0}};
            hit_ebullets_q  <= {N_EBULLETS{1'b0}};
        end else begin
            // Saturating pending-tick counter. A tick arriving on the same clock
            // that one is consumed leaves the count unchanged.
            if (paused || pause_pending) begin
                pending_ticks <= 2'd0;
            end else begin
                case ({frame_tick, fsm_step})
                    2'b10: begin
                        if (pending_ticks != 2'd3)
                            pending_ticks <= pending_ticks + 2'd1;
                    end
                    2'b01: begin
                        pending_ticks <= pending_ticks - 2'd1;
                    end
                    default: begin
                        pending_ticks <= pending_ticks;
                    end
                endcase
            end

            // Fault monitor: writer must never still be busy once active video
            // begins. LED[12] is sticky until CPU_RESETN is pressed.
            if (vga_field_active && writer_busy)
                render_overrun <= 1'b1;

            case (sched_state)
                SCH_IDLE: begin
                    if (writer_start) begin
                        sched_state <= SCH_RENDER;
                        if (init_pending)
                            init_pending <= 1'b0;
                    end
                end
                SCH_RENDER: begin
                    if (writer_done) begin
                        hit_player_q  <= writer_hit_player;
                        hit_bullets_q <= writer_hit_bullets;
                        hit_owners_q  <= writer_hit_owners;
                        hit_enemies_q <= writer_hit_enemies;
                        hit_ebullets_q<= writer_hit_ebullets;
                        display_ready_r <= 1'b1;
                        sched_state <= SCH_APPLY;
                    end
                end
                SCH_APPLY: begin
                    sched_state <= SCH_STEP;
                end
                SCH_STEP: begin
                    sched_state <= SCH_IDLE;
                end
                default: begin
                    sched_state <= SCH_IDLE;
                end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Optional on-screen HUD: score, start/game-over prompts, paused banner.
    // It runs after the VGA driver and overlays only screen pixels.
    // -------------------------------------------------------------------------
    hud_overlay u_hud (
        .screen_x(vga_screen_x),
        .screen_y(vga_screen_y),
        .game_state(game_state),
        .paused(paused),
        .score(score),
        .health(health),
        .shield_count(shield_count),
        .invincible_timer(invincible_timer),
        .laser_active(laser_active),
        .laser_center(laser_center),
        .laser_level(laser_level),
        .boss_active(boss_active),
        .boss_hp(boss_hp),
        .boss_laser_state(boss_laser_state),
        .boss_laser_left(boss_laser_left),
        .boss_laser_right(boss_laser_right),
        .boss_left(boss_desc_live[8:0]),
        .boss_sign(boss_desc_live[37]),
        .hard_mode(hard_mode),
        .hud_active(hud_active),
        .hud_rgb(hud_rgb)
    );

    // -------------------------------------------------------------------------
    // Board LEDs
    // -------------------------------------------------------------------------
assign led[7:0]  = (score > 10'd255) ? 8'hFF : score[7:0];
    // Keyboard diagnostics: LED8/9 mirror decoded A/D levels, LED10 pulses on
    // any received PS/2 frame (~150 ms stretch).
    assign led[8]    = kb_left_level;
    assign led[9]    = kb_right_level;
    assign led[10]   = kb_activity_led;
    assign led[11]   = paused;
    assign led[12]   = render_overrun;
    assign led[13]   = (game_state == ST_START);
    assign led[14]   = (game_state == ST_PLAYING);
    assign led[15]   = (game_state == ST_GAME_OVER);

endmodule
