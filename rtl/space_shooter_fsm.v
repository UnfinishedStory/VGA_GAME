`timescale 1ns / 1ps
// =============================================================================
// space_shooter_fsm.v
// -----------------------------------------------------------------------------
// "Stellar Patrol" game state and object registers.
//
//   ST_START     : attract screen. Player ship visible; press START to play.
//   ST_PLAYING   : 60 Hz game logic: move player, fire bullets, descend enemies,
//                  spawn enemies; the renderer reports pixel-exact collisions.
//   ST_GAME_OVER : frozen scene after an enemy pixel overlaps the player.
//
// The module owns ALL mutable object state.  Its three input events are pulsed
// by game_top's frame scheduler:
//   apply_hit : consume the previous render's collision results
//   game_step : advance one 60 Hz logic tick (uses latched start/fire buttons)
// apply_hit and game_step are never asserted on the same clock.
//
// Object descriptor (40 bits), also consumed by canvas_writer:
//   [39:38] priority   (0 background, 1 enemy, 2 player, 3 bullet)
//   [37]    sign       (animation frame: 0 or 1)
//   [36]    valid      (snapshot valid bit)
//   [35:27] right X    (inclusive, canvas pixels)
//   [26:18] bottom Y   (inclusive)
//   [17:9]  top Y
//   [8:0]   left X
//
// Limits tied to the fixed port widths: N_ENEMIES = 1..8, N_BULLETS = 1..4.
// =============================================================================
module space_shooter_fsm #(
    parameter integer N_ENEMIES = 8,
    parameter integer N_BULLETS = 4
) (
    input  wire                         clk,
    input  wire                         rst,
    input  wire                         game_step,     // one-clock 60 Hz logic advance
    input  wire                         apply_hit,     // one-clock collision commit strobe
    input  wire                         start_button,  // event latched by top, valid at game_step
    input  wire                         fire_button,   // event latched by top, valid at game_step
    input  wire                         key_left,      // debounced held level
    input  wire                         key_right,     // debounced held level
    input  wire                         hit_player,    // from canvas_writer
    input  wire [N_BULLETS-1:0]         hit_bullets,   // per-bullet collision flags
    input  wire [N_BULLETS*3-1:0]       hit_owners,    // owner enemy index for each bullet

    output reg  [1:0]                   state,
    output reg  [7:0]                   score,         // binary score, saturates at 255
    output wire [39:0]                  bg_desc,
    output wire [39:0]                  player_desc,
    output wire [N_ENEMIES*40-1:0]      enemies_desc,
    output wire [N_BULLETS*40-1:0]      bullets_desc
);

    // -------------------------------------------------------------------------
    // Constants
    // -------------------------------------------------------------------------
    localparam [1:0] ST_START     = 2'd0;
    localparam [1:0] ST_PLAYING   = 2'd1;
    localparam [1:0] ST_GAME_OVER = 2'd2;

    localparam [1:0] PRIO_BACKGROUND = 2'd0;
    localparam [1:0] PRIO_ENEMY      = 2'd1;
    localparam [1:0] PRIO_PLAYER     = 2'd2;
    localparam [1:0] PRIO_BULLET     = 2'd3;

    localparam [8:0] CANVAS_RIGHT   = 9'd399;
    localparam [8:0] CANVAS_BOTTOM  = 9'd299;
    localparam [8:0] PLAYER_START_X = 9'd184;  // (400 - 32) / 2
    localparam [8:0] PLAYER_TOP     = 9'd268;  // 300 - 32
    localparam [8:0] PLAYER_MAX_X   = 9'd368;
    localparam [8:0] PLAYER_STEP    = 9'd4;
    localparam [8:0] BULLET_STEP    = 9'd6;
    localparam [8:0] BULLET_START_Y = 9'd252;  // PLAYER_TOP - 16
    localparam [8:0] ENEMY_MAX_TOP  = 9'd268;  // last fully visible row before exit

    // -------------------------------------------------------------------------
    // Mutable object registers
    // -------------------------------------------------------------------------
    reg        p_valid;
    reg [8:0]  p_left, p_right, p_top, p_bottom;

    reg [8:0]  e_left   [0:N_ENEMIES-1];
    reg [8:0]  e_right  [0:N_ENEMIES-1];
    reg [8:0]  e_top    [0:N_ENEMIES-1];
    reg [8:0]  e_bottom [0:N_ENEMIES-1];
    reg        e_valid  [0:N_ENEMIES-1];

    reg [8:0]  b_left   [0:N_BULLETS-1];
    reg [8:0]  b_right  [0:N_BULLETS-1];
    reg [8:0]  b_top    [0:N_BULLETS-1];
    reg [8:0]  b_bottom [0:N_BULLETS-1];
    reg        b_valid  [0:N_BULLETS-1];

    // Animation counter: individual bits drive the "sign" bit of each object.
    //   bit 1 -> bullets, bit 2 -> player, bit 3 -> enemies, bit 4 -> background
    reg [4:0]  anim_tick;
    reg [7:0]  spawn_timer;
    reg [2:0]  fire_cooldown;
    reg [15:0] lfsr;           // 16-bit maximal LFSR, x^16+x^14+x^13+x^11+1

    // -------------------------------------------------------------------------
    // Descriptor assembly for the renderer (combinational)
    // -------------------------------------------------------------------------
    assign bg_desc = {
        PRIO_BACKGROUND, anim_tick[4], 1'b1,
        CANVAS_RIGHT, CANVAS_BOTTOM, 9'd0, 9'd0
    };

    assign player_desc = {
        PRIO_PLAYER, anim_tick[2], p_valid,
        p_right, p_bottom, p_top, p_left
    };

    wire [N_ENEMIES-1:0] enemy_valid_vec;
    genvar g;
    generate
        for (g = 0; g < N_ENEMIES; g = g + 1) begin : GEN_ENEMY_DESC
            assign enemies_desc[g*40 +: 40] = {
                PRIO_ENEMY, anim_tick[3], e_valid[g],
                e_right[g], e_bottom[g], e_top[g], e_left[g]
            };
            assign enemy_valid_vec[g] = e_valid[g];
        end
        for (g = 0; g < N_BULLETS; g = g + 1) begin : GEN_BULLET_DESC
            assign bullets_desc[g*40 +: 40] = {
                PRIO_BULLET, anim_tick[1], b_valid[g],
                b_right[g], b_bottom[g], b_top[g], b_left[g]
            };
        end
    endgenerate

    // -------------------------------------------------------------------------
    // Collision resolution lookup (combinational)
    // A bullet dies when its hit bit is set. It kills the owner enemy recorded
    // at the first opaque overlap pixel. Duplicate bullets on the same enemy
    // are OR-ed into one kill bit, so that enemy scores exactly one point.
    // -------------------------------------------------------------------------
    integer hb;
    reg [N_ENEMIES-1:0] enemy_hit_by_bullet;
    always @(*) begin
        enemy_hit_by_bullet = {N_ENEMIES{1'b0}};
        for (hb = 0; hb < N_BULLETS; hb = hb + 1) begin
            if (hit_bullets[hb] && b_valid[hb] &&
                (hit_owners[hb*3 +: 3] < N_ENEMIES)) begin
                enemy_hit_by_bullet[hit_owners[hb*3 +: 3]] = 1'b1;
            end
        end
    end

    reg [N_ENEMIES-1:0] enemy_kill_mask;
    reg [2:0]           kill_count;
    integer hk;
    always @(*) begin
        enemy_kill_mask = enemy_hit_by_bullet & enemy_valid_vec;
        kill_count = 3'd0;
        for (hk = 0; hk < N_ENEMIES; hk = hk + 1) begin
            if (enemy_kill_mask[hk])
                kill_count = kill_count + 3'd1;
        end
    end

    wire [8:0] score_sum = {1'b0, score} + {6'd0, kill_count};

    // Lowest-index free bullet slot (descending loop -> last write is lowest index).
    integer fb;
    reg       bullet_slot_found;
    reg [1:0] bullet_free_slot;
    always @(*) begin
        bullet_slot_found = 1'b0;
        bullet_free_slot  = 2'd0;
        for (fb = N_BULLETS - 1; fb >= 0; fb = fb - 1) begin
            if (!b_valid[fb]) begin
                bullet_slot_found = 1'b1;
                bullet_free_slot  = fb[1:0];
            end
        end
    end

    // Lowest-index free enemy slot.
    integer fe;
    reg       enemy_slot_found;
    reg [2:0] enemy_free_slot;
    always @(*) begin
        enemy_slot_found = 1'b0;
        enemy_free_slot  = 3'd0;
        for (fe = N_ENEMIES - 1; fe >= 0; fe = fe - 1) begin
            if (!e_valid[fe]) begin
                enemy_slot_found = 1'b1;
                enemy_free_slot  = fe[2:0];
            end
        end
    end

    // Map an 8-bit LFSR value x to 0..368 without a multiplier:
    //   floor(x * 370 / 256) = x + floor(x * 114 / 256), 114 = 64+32+16+2.
    wire [15:0] lfsr_byte = {8'd0, lfsr[7:0]};
    wire [15:0] lfsr_x114 = (lfsr_byte << 6) + (lfsr_byte << 5) +
                            (lfsr_byte << 4) + (lfsr_byte << 1);
    wire [8:0]  enemy_rand_left = {1'b0, lfsr[7:0]} + {1'b0, lfsr_x114[15:8]};

    // Spawn faster as score grows: 54 ticks at 0, 24 ticks from 15 kills onward.
    function [7:0] spawn_interval;
        input [7:0] sc;
        begin
            if (sc >= 8'd15)
                spawn_interval = 8'd24;
            else
                spawn_interval = 8'd54 - {sc[6:0], 1'b0};
        end
    endfunction

    // -------------------------------------------------------------------------
    // Sequential logic: state, objects, timers.
    // -------------------------------------------------------------------------
    integer k;
    always @(posedge clk) begin
        if (rst) begin
            state          <= ST_START;
            score          <= 8'd0;
            anim_tick      <= 5'd0;
            spawn_timer    <= 8'd0;
            fire_cooldown  <= 3'd0;
            lfsr           <= 16'hACE1;

            p_valid        <= 1'b1;       // show the ship on the attract screen
            p_left         <= PLAYER_START_X;
            p_right        <= PLAYER_START_X + 9'd31;
            p_top          <= PLAYER_TOP;
            p_bottom       <= CANVAS_BOTTOM;

            for (k = 0; k < N_ENEMIES; k = k + 1) begin
                e_left[k]   <= 9'd0;
                e_right[k]  <= 9'd0;
                e_top[k]    <= 9'd0;
                e_bottom[k] <= 9'd0;
                e_valid[k] <= 1'b0;
            end
            for (k = 0; k < N_BULLETS; k = k + 1) begin
                b_left[k]   <= 9'd0;
                b_right[k]  <= 9'd0;
                b_top[k]    <= 9'd0;
                b_bottom[k] <= 9'd0;
                b_valid[k]  <= 1'b0;
            end
        end else begin
            // -----------------------------------------------------------------
            // 时序逻辑：渲染器回报的碰撞结果提交（优先于下一拍移动）。
            // -----------------------------------------------------------------
            if (apply_hit) begin
                if (state == ST_PLAYING) begin
                    for (k = 0; k < N_ENEMIES; k = k + 1) begin
                        if (enemy_kill_mask[k])
                            e_valid[k] <= 1'b0;
                    end
                    for (k = 0; k < N_BULLETS; k = k + 1) begin
                        if (hit_bullets[k] && b_valid[k])
                            b_valid[k] <= 1'b0;
                    end
                    if (kill_count != 3'd0) begin
                        if (score_sum[8])
                            score <= 8'hFF;
                        else
                            score <= score_sum[7:0];
                    end
                    if (hit_player && p_valid) begin
                        state   <= ST_GAME_OVER;
                        p_valid <= 1'b0;
                    end
                end
            end

            // -----------------------------------------------------------------
            // 时序逻辑：60 Hz 游戏步进。渲染期间顶层不会拉高 game_step，因此
            // 渲染快照在整帧刷写期间保持不变。
            // -----------------------------------------------------------------
            if (game_step) begin
                anim_tick <= anim_tick + 5'd1;

                if (state == ST_PLAYING) begin
                    // Advance shared pseudo-random generator every tick.
                    lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};

                    // Player horizontal movement, both keys cancels, clamped in canvas.
                    if (key_left && !key_right) begin
                        if (p_left >= PLAYER_STEP) begin
                            p_left  <= p_left - PLAYER_STEP;
                            p_right <= p_left + 9'd27;   // old_left - 4 + 31
                        end else begin
                            p_left  <= 9'd0;
                            p_right <= 9'd31;
                        end
                    end else if (key_right && !key_left) begin
                        if (p_left >= 9'd364) begin
                            p_left  <= PLAYER_MAX_X;
                            p_right <= CANVAS_RIGHT;
                        end else begin
                            p_left  <= p_left + PLAYER_STEP;
                            p_right <= p_left + 9'd35;   // old_left + 4 + 31
                        end
                    end

                    // Existing enemies descend one canvas pixel per 60 Hz tick.
                    for (k = 0; k < N_ENEMIES; k = k + 1) begin
                        if (e_valid[k]) begin
                            if (e_top[k] >= ENEMY_MAX_TOP) begin
                                e_valid[k] <= 1'b0;
                            end else begin
                                e_top[k]    <= e_top[k] + 9'd1;
                                e_bottom[k] <= e_bottom[k] + 9'd1;
                            end
                        end
                    end

                    // Existing bullets climb six canvas pixels per 60 Hz tick.
                    for (k = 0; k < N_BULLETS; k = k + 1) begin
                        if (b_valid[k]) begin
                            if (b_top[k] < BULLET_STEP) begin
                                b_valid[k] <= 1'b0;
                            end else begin
                                b_top[k]    <= b_top[k] - BULLET_STEP;
                                b_bottom[k] <= b_bottom[k] - BULLET_STEP;
                            end
                        end
                    end

                    // Fire button is edge-latched in game_top. Cooldown limits rate.
                    if (fire_cooldown != 3'd0)
                        fire_cooldown <= fire_cooldown - 3'd1;

                    if (fire_button && (fire_cooldown == 3'd0) && bullet_slot_found) begin
                        b_valid[bullet_free_slot]  <= 1'b1;
                        b_left[bullet_free_slot]   <= p_left + 9'd8;   // centered under ship
                        b_right[bullet_free_slot]  <= p_left + 9'd23;  // left + 15
                        b_top[bullet_free_slot]    <= BULLET_START_Y;
                        b_bottom[bullet_free_slot] <= BULLET_START_Y + 9'd15;
                        fire_cooldown              <= 3'd7;
                    end

                    // Spawn timer. If every enemy slot is busy, keep timer at 0
                    // and retry on the next tick.
                    if (spawn_timer == 8'd0) begin
                        if (enemy_slot_found) begin
                            e_valid[enemy_free_slot]  <= 1'b1;
                            e_left[enemy_free_slot]   <= enemy_rand_left;
                            e_right[enemy_free_slot]  <= enemy_rand_left + 9'd31;
                            e_top[enemy_free_slot]    <= 9'd0;
                            e_bottom[enemy_free_slot] <= 9'd31;
                            spawn_timer               <= spawn_interval(score);
                        end
                    end else begin
                        spawn_timer <= spawn_timer - 8'd1;
                    end
                end else if (start_button) begin
                    // START or GAME_OVER -> new game. This is also the only place
                    // (besides reset) where all mutable state is re-initialized.
                    state         <= ST_PLAYING;
                    score         <= 8'd0;
                    anim_tick     <= 5'd0;
                    lfsr          <= 16'hACE1;
                    spawn_timer   <= 8'd20;
                    fire_cooldown <= 3'd0;

                    p_valid       <= 1'b1;
                    p_left        <= PLAYER_START_X;
                    p_right       <= PLAYER_START_X + 9'd31;
                    p_top         <= PLAYER_TOP;
                    p_bottom      <= CANVAS_BOTTOM;

                    for (k = 0; k < N_ENEMIES; k = k + 1) begin
                        e_valid[k] <= 1'b0;
                        e_left[k]   <= 9'd0;
                        e_right[k]  <= 9'd0;
                        e_top[k]    <= 9'd0;
                        e_bottom[k] <= 9'd0;
                    end
                    for (k = 0; k < N_BULLETS; k = k + 1) begin
                        b_valid[k]  <= 1'b0;
                        b_left[k]   <= 9'd0;
                        b_right[k]  <= 9'd0;
                        b_top[k]    <= 9'd0;
                        b_bottom[k] <= 9'd0;
                    end
                end
            end
        end
    end

endmodule
