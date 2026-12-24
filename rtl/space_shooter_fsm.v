`timescale 1ns / 1ps
// =============================================================================
// space_shooter_fsm.v
// -----------------------------------------------------------------------------
// "Stellar Patrol" game state and object registers.
//
//   ST_START     : attract screen. Player ship visible; press START to play.
//   ST_PLAYING   : 60 Hz game logic: move player, fire bullets, descend enemies,
//                  spawn enemies; the renderer reports pixel-exact collisions.
//                  In HARD mode enemies also fire plasma bolts; the player has
//                  5 HP, and each enemy/enemy-bolt hit or escaped enemy costs
//                  one HP. The game ends when HP reaches zero. Power-up drops
//                  (multi-shot, rapid fire, heal, helper) appear once at the
//                  start of a HARD game and again at every 10-point milestone.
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
// Limits: N_ENEMIES = 1..8, N_BULLETS = 1..8, N_EBULLETS = 1..4,
//         N_POWERUPS = 1..4.
// =============================================================================
module space_shooter_fsm #(
    parameter integer N_ENEMIES = 8,
    parameter integer N_BULLETS = 4,
    parameter integer N_EBULLETS = 4,
    parameter integer N_POWERUPS = 2
) (
    input  wire                         clk,
    input  wire                         rst,
    input  wire                         game_step,     // one-clock 60 Hz logic advance
    input  wire                         apply_hit,     // one-clock collision commit strobe
    input  wire                         start_button,  // event latched by top, valid at game_step
    input  wire                         fire_button,   // event latched by top, valid at game_step
    input  wire                         mode_toggle,   // M key pulse: toggle EASY/HARD on START/GAME_OVER
    input  wire                         key_left,      // debounced held level
    input  wire                         key_right,     // debounced held level
    input  wire                         hit_player,    // from canvas_writer
    input  wire [N_BULLETS-1:0]         hit_bullets,   // per-bullet collision flags
    input  wire [N_BULLETS*3-1:0]       hit_owners,    // owner enemy index for each bullet
    input  wire [N_ENEMIES-1:0]         hit_enemies,   // enemies whose opaque pixels hit the player
    input  wire [N_EBULLETS-1:0]        hit_ebullets,  // enemy bolts that hit the player

    output reg  [1:0]                   state,
    output reg  [7:0]                   score,         // binary score, saturates at 255
    output reg  [2:0]                   health,        // 5 HP in HARD mode
    output reg                          hard_mode,     // latched mode for the current game
    output wire [39:0]                  bg_desc,
    output wire [39:0]                  player_desc,
    output wire [N_ENEMIES*40-1:0]      enemies_desc,
    output wire [N_BULLETS*40-1:0]      bullets_desc,
    output wire [N_EBULLETS*40-1:0]     ebullets_desc,
    output wire [N_POWERUPS*40-1:0]     powerups_desc,
    output wire [N_POWERUPS*2-1:0]      powerup_types,
    output wire [39:0]                  helper_desc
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
    localparam [8:0] EBULLET_STEP   = 9'd3;    // enemy bullets descend slower than player fire
    localparam [8:0] EBULLET_TOP_PAD = 9'd16;  // room needed below an enemy to spawn a bolt
    localparam [8:0] POWERUP_MAX_TOP = 9'd284; // last fully visible top row for a 16-px pickup
    localparam [9:0] BUFF_TICKS     = 10'd600; // 10 s at 60 Hz
    localparam [3:0] HELPER_COOLDOWN = 4'd12;  // helper auto-fire interval in ticks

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

    reg [8:0]  eb_left   [0:N_EBULLETS-1];
    reg [8:0]  eb_right  [0:N_EBULLETS-1];
    reg [8:0]  eb_top    [0:N_EBULLETS-1];
    reg [8:0]  eb_bottom [0:N_EBULLETS-1];
    reg        eb_valid  [0:N_EBULLETS-1];

    reg [8:0]  pu_left   [0:N_POWERUPS-1];
    reg [8:0]  pu_right  [0:N_POWERUPS-1];
    reg [8:0]  pu_top    [0:N_POWERUPS-1];
    reg [8:0]  pu_bottom [0:N_POWERUPS-1];
    reg        pu_valid  [0:N_POWERUPS-1];
    reg [1:0]  pu_type   [0:N_POWERUPS-1];

    // Animation counter: individual bits drive the "sign" bit of each object.
    //   bit 1 -> bullets, bit 2 -> player, bit 3 -> enemies, bit 4 -> background
    reg [4:0]  anim_tick;
    reg [7:0]  spawn_timer;
    reg [2:0]  fire_cooldown;
    reg [7:0]  efire_timer;    // hard-mode enemy fire pacing
    reg [9:0]  multi_timer;    // multi-shot buff countdown
    reg [9:0]  rapid_timer;    // rapid-fire buff countdown
    reg [9:0]  helper_timer;   // wingman helper countdown
    reg [3:0]  helper_cooldown;
    reg [8:0]  next_drop_score; // next score milestone that drops a power-up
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

    // Wingman helper stays 40 px beside the player, 16 px above it.
    wire [8:0] helper_left = (p_left > 9'd328) ? (p_left - 9'd40) : (p_left + 9'd40);
    wire [8:0] helper_top  = PLAYER_TOP - 9'd16;
    wire       helper_live = (helper_timer != 10'd0);
    assign helper_desc = {
        PRIO_PLAYER, anim_tick[2], helper_live,
        helper_left + 9'd31, helper_top + 9'd31, helper_top, helper_left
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
        for (g = 0; g < N_EBULLETS; g = g + 1) begin : GEN_EBULLET_DESC
            assign ebullets_desc[g*40 +: 40] = {
                PRIO_BULLET, anim_tick[1], eb_valid[g],
                eb_right[g], eb_bottom[g], eb_top[g], eb_left[g]
            };
        end
        for (g = 0; g < N_POWERUPS; g = g + 1) begin : GEN_POWERUP_DESC
            assign powerups_desc[g*40 +: 40] = {
                PRIO_PLAYER, anim_tick[0], pu_valid[g],
                pu_right[g], pu_bottom[g], pu_top[g], pu_left[g]
            };
            assign powerup_types[g*2 +: 2] = pu_type[g];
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

    // List of free bullet slots in ascending order (up to N_BULLETS). Multi-shot
    // and the wingman helper draw from this list without colliding on a slot.
    integer fb;
    reg [2:0] free_slots [0:N_BULLETS-1];
    reg [3:0] free_count;
    always @(*) begin
        // Default every entry so Vivado infers no latches (and therefore no
        // gated-clock cells) for this combinational slot list.
        for (fb = 0; fb < N_BULLETS; fb = fb + 1)
            free_slots[fb] = fb[2:0];
        free_count = 4'd0;
        for (fb = 0; fb < N_BULLETS; fb = fb + 1) begin
            if (!b_valid[fb]) begin
                if (free_count < N_BULLETS) begin
                    free_slots[free_count] = fb[2:0];
                    free_count = free_count + 4'd1;
                end
            end
        end
    end

    wire player_fire_req = fire_button && (fire_cooldown == 3'd0) && (free_count != 4'd0);
    wire [1:0] player_shot_count = !player_fire_req ? 2'd0 :
        ((multi_timer != 10'd0) ?
            ((free_count >= 4'd3) ? 2'd3 : free_count[1:0]) : 2'd1);
    wire helper_fire_req = (helper_timer != 10'd0) && (helper_cooldown == 4'd0) &&
                           (free_count > {2'b00, player_shot_count});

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

    // Lowest-index free power-up slot.
    integer fp;
    reg       pu_slot_found;
    reg [2:0] pu_free_slot;
    always @(*) begin
        pu_slot_found = 1'b0;
        pu_free_slot  = 3'd0;
        for (fp = N_POWERUPS - 1; fp >= 0; fp = fp - 1) begin
            if (!pu_valid[fp]) begin
                pu_slot_found = 1'b1;
                pu_free_slot  = fp[2:0];
            end
        end
    end

    // Power-up pickup detection (AABB, generous for a fast-moving ship).
    integer pk;
    reg [N_POWERUPS-1:0] pu_overlap;
    reg [1:0] heal_pickup_count;
    reg multi_pickup, rapid_pickup, helper_pickup;
    always @(*) begin
        pu_overlap = {N_POWERUPS{1'b0}};
        heal_pickup_count = 2'd0;
        multi_pickup = 1'b0;
        rapid_pickup = 1'b0;
        helper_pickup = 1'b0;
        for (pk = 0; pk < N_POWERUPS; pk = pk + 1) begin
            if (pu_valid[pk] && p_valid &&
                (p_left <= pu_right[pk]) && (p_right >= pu_left[pk]) &&
                (p_top <= pu_bottom[pk]) && (p_bottom >= pu_top[pk])) begin
                pu_overlap[pk] = 1'b1;
                case (pu_type[pk])
                    2'd0: multi_pickup  = 1'b1;
                    2'd1: rapid_pickup  = 1'b1;
                    2'd2: heal_pickup_count = heal_pickup_count + 2'd1;
                    2'd3: helper_pickup = 1'b1;
                endcase
            end
        end
    end

    // Damage from the renderer's collision snapshot: each enemy and each enemy
    // bolt whose opaque pixels overlap the player costs exactly one HP.
    integer dm;
    reg [3:0] player_damage;
    always @(*) begin
        player_damage = 4'd0;
        for (dm = 0; dm < N_ENEMIES; dm = dm + 1) begin
            if (hit_enemies[dm] && e_valid[dm])
                player_damage = player_damage + 4'd1;
        end
        for (dm = 0; dm < N_EBULLETS; dm = dm + 1) begin
            if (hit_ebullets[dm] && eb_valid[dm])
                player_damage = player_damage + 4'd1;
        end
    end

    // Combined HP update for apply_hit (damage and healing can arrive together).
    wire [3:0] health_plus_heal = {1'b0, health} + {2'b00, heal_pickup_count};
    wire [3:0] health_after_net = health_plus_heal - player_damage;

    // Map an 8-bit LFSR value x to 0..368 without a multiplier:
    //   floor(x * 370 / 256) = x + floor(x * 114 / 256), 114 = 64+32+16+2.
    wire [15:0] lfsr_byte = {8'd0, lfsr[7:0]};
    wire [15:0] lfsr_x114 = (lfsr_byte << 6) + (lfsr_byte << 5) +
                            (lfsr_byte << 4) + (lfsr_byte << 1);
    wire [8:0]  enemy_rand_left = {1'b0, lfsr[7:0]} + {1'b0, lfsr_x114[15:8]};

    // Enemies that have reached their last visible row will leave on this tick.
    integer xe;
    reg [3:0] enemy_exit_count;
    always @(*) begin
        enemy_exit_count = 4'd0;
        for (xe = 0; xe < N_ENEMIES; xe = xe + 1) begin
            if (e_valid[xe] && (e_top[xe] >= ENEMY_MAX_TOP))
                enemy_exit_count = enemy_exit_count + 4'd1;
        end
    end

    // Lowest-index free enemy-bullet slot.
    integer feb;
    reg       eb_slot_found;
    reg [2:0] eb_free_slot;
    always @(*) begin
        eb_slot_found = 1'b0;
        eb_free_slot  = 3'd0;
        for (feb = N_EBULLETS - 1; feb >= 0; feb = feb - 1) begin
            if (!eb_valid[feb]) begin
                eb_slot_found = 1'b1;
                eb_free_slot  = feb[2:0];
            end
        end
    end

    // Pick a pseudo-random live enemy as the shooter (rotating start from LFSR).
    integer pe;
    reg       eb_enemy_found;
    reg [2:0] eb_enemy_pick;
    reg [2:0] eb_idx;
    always @(*) begin
        eb_enemy_found = 1'b0;
        eb_enemy_pick  = 3'd0;
        for (pe = 0; pe < N_ENEMIES; pe = pe + 1) begin
            eb_idx = lfsr[2:0] + pe[2:0];
            if (!eb_enemy_found && (eb_idx < N_ENEMIES) && e_valid[eb_idx]) begin
                eb_enemy_found = 1'b1;
                eb_enemy_pick  = eb_idx;
            end
        end
    end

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

    // Hard-mode enemy fire interval: 88 ticks at 0, 40 ticks from 12 kills on
    // (attack frequency halved from the earlier 44 -> 20 tick schedule).
    function [7:0] enemy_fire_interval;
        input [7:0] sc;
        begin
            if (sc >= 8'd12)
                enemy_fire_interval = 8'd40;
            else
                enemy_fire_interval = 8'd88 - {sc[6:0], 1'b0};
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
            health         <= 3'd5;
            anim_tick      <= 5'd0;
            spawn_timer    <= 8'd0;
            fire_cooldown  <= 3'd0;
            lfsr           <= 16'hACE1;
            hard_mode      <= 1'b0;
            efire_timer    <= 8'd0;
            multi_timer    <= 10'd0;
            rapid_timer    <= 10'd0;
            helper_timer   <= 10'd0;
            helper_cooldown<= 4'd0;
            next_drop_score<= 9'd10;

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
            for (k = 0; k < N_EBULLETS; k = k + 1) begin
                eb_left[k]   <= 9'd0;
                eb_right[k]  <= 9'd0;
                eb_top[k]    <= 9'd0;
                eb_bottom[k] <= 9'd0;
                eb_valid[k]  <= 1'b0;
            end
            for (k = 0; k < N_POWERUPS; k = k + 1) begin
                pu_left[k]   <= 9'd0;
                pu_right[k]  <= 9'd0;
                pu_top[k]    <= 9'd0;
                pu_bottom[k] <= 9'd0;
                pu_valid[k]  <= 1'b0;
                pu_type[k]   <= 2'd0;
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
                    if (hard_mode) begin
                        // Remove enemies / enemy bolts that just hit the player
                        // and deduct one HP for each one.
                        for (k = 0; k < N_ENEMIES; k = k + 1) begin
                            if (hit_enemies[k] && e_valid[k])
                                e_valid[k] <= 1'b0;
                        end
                        for (k = 0; k < N_EBULLETS; k = k + 1) begin
                            if (hit_ebullets[k] && eb_valid[k])
                                eb_valid[k] <= 1'b0;
                        end
                        // Pick up any power-ups overlapping the player.
                        if (multi_pickup)
                            multi_timer <= BUFF_TICKS;
                        if (rapid_pickup)
                            rapid_timer <= BUFF_TICKS;
                        if (helper_pickup) begin
                            helper_timer    <= BUFF_TICKS;
                            helper_cooldown <= 4'd0;
                        end
                        for (k = 0; k < N_POWERUPS; k = k + 1) begin
                            if (pu_overlap[k])
                                pu_valid[k] <= 1'b0;
                        end
                        // Combined HP update: damage and healing may coincide.
                        if ((player_damage != 4'd0) || (heal_pickup_count != 2'd0)) begin
                            if (player_damage >= health_plus_heal) begin
                                health  <= 3'd0;
                                state   <= ST_GAME_OVER;
                                p_valid <= 1'b0;
                            end else if (health_after_net > 4'd5) begin
                                health <= 3'd5;
                            end else begin
                                health <= health_after_net[2:0];
                            end
                        end
                    end else if (hit_player && p_valid) begin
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

                    // Buff countdowns.
                    if (multi_timer != 10'd0)
                        multi_timer <= multi_timer - 10'd1;
                    if (rapid_timer != 10'd0)
                        rapid_timer <= rapid_timer - 10'd1;
                    if (helper_timer != 10'd0)
                        helper_timer <= helper_timer - 10'd1;
                    if (helper_cooldown != 4'd0)
                        helper_cooldown <= helper_cooldown - 4'd1;

                    // Power-ups fall straight down like enemies.
                    for (k = 0; k < N_POWERUPS; k = k + 1) begin
                        if (pu_valid[k]) begin
                            if (pu_top[k] >= POWERUP_MAX_TOP) begin
                                pu_valid[k] <= 1'b0;
                            end else begin
                                pu_top[k]    <= pu_top[k] + 9'd1;
                                pu_bottom[k] <= pu_bottom[k] + 9'd1;
                            end
                        end
                    end

                    // HARD mode: one random drop at game start (spawned in the
                    // start branch) and another for every 10 points scored.
                    if (hard_mode && ({1'b0, score} >= next_drop_score) && pu_slot_found) begin
                        pu_valid[pu_free_slot]  <= 1'b1;
                        pu_left[pu_free_slot]   <= enemy_rand_left;
                        pu_right[pu_free_slot]  <= enemy_rand_left + 9'd15;
                        pu_top[pu_free_slot]    <= 9'd0;
                        pu_bottom[pu_free_slot] <= 9'd15;
                        pu_type[pu_free_slot]   <= lfsr[3:2];
                        next_drop_score         <= next_drop_score + 9'd10;
                    end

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

                    // Hard mode: each enemy that crosses the bottom edge costs 1 HP.
                    if (hard_mode && (enemy_exit_count != 4'd0)) begin
                        if (enemy_exit_count >= {1'b0, health}) begin
                            health  <= 3'd0;
                            state   <= ST_GAME_OVER;
                            p_valid <= 1'b0;
                        end else begin
                            health <= health - enemy_exit_count[2:0];
                        end
                    end

                    // Hard mode: enemy bolts descend until they leave the canvas.
                    for (k = 0; k < N_EBULLETS; k = k + 1) begin
                        if (eb_valid[k]) begin
                            if (eb_bottom[k] > (CANVAS_BOTTOM - EBULLET_STEP))
                                eb_valid[k] <= 1'b0;
                            else begin
                                eb_top[k]    <= eb_top[k] + EBULLET_STEP;
                                eb_bottom[k] <= eb_bottom[k] + EBULLET_STEP;
                            end
                        end
                    end

                    // Hard mode: enemies periodically fire a bolt from their nose.
                    if (hard_mode) begin
                        if (efire_timer != 8'd0) begin
                            efire_timer <= efire_timer - 8'd1;
                        end else if (eb_enemy_found && eb_slot_found &&
                                     (e_bottom[eb_enemy_pick] <= (CANVAS_BOTTOM - EBULLET_TOP_PAD))) begin
                            eb_valid[eb_free_slot]  <= 1'b1;
                            eb_left[eb_free_slot]   <= e_left[eb_enemy_pick] + 9'd8;
                            eb_right[eb_free_slot]  <= e_left[eb_enemy_pick] + 9'd23;
                            eb_top[eb_free_slot]    <= e_bottom[eb_enemy_pick] + 9'd1;
                            eb_bottom[eb_free_slot] <= e_bottom[eb_enemy_pick] + 9'd16;
                            efire_timer             <= enemy_fire_interval(score);
                        end
                    end else begin
                        efire_timer <= 8'd0;
                    end

                    // Fire button is edge-latched in game_top. Cooldown limits rate.
                    if (fire_cooldown != 3'd0)
                        fire_cooldown <= fire_cooldown - 3'd1;

                    // Player fire: 1 center bullet normally, or 3 parallel lanes
                    // while the multi-shot buff is active. Rapid-fire shortens
                    // the reload from 7 ticks to 2 ticks.
                    if (player_fire_req) begin
                        if (multi_timer != 10'd0) begin
                            for (k = 0; k < 3; k = k + 1) begin
                                if (k < player_shot_count) begin
                                    b_valid[free_slots[k]]  <= 1'b1;
                                    b_left[free_slots[k]]   <= p_left + {k[2:0], 3'b000};
                                    b_right[free_slots[k]]  <= p_left + {k[2:0], 3'b000} + 9'd15;
                                    b_top[free_slots[k]]    <= BULLET_START_Y;
                                    b_bottom[free_slots[k]] <= BULLET_START_Y + 9'd15;
                                end
                            end
                        end else begin
                            b_valid[free_slots[0]]  <= 1'b1;
                            b_left[free_slots[0]]   <= p_left + 9'd8;
                            b_right[free_slots[0]]  <= p_left + 9'd23;
                            b_top[free_slots[0]]    <= BULLET_START_Y;
                            b_bottom[free_slots[0]] <= BULLET_START_Y + 9'd15;
                        end
                        fire_cooldown <= (rapid_timer != 10'd0) ? 3'd2 : 3'd7;
                    end

                    // Wingman auto-fire while the helper buff is active.
                    if (helper_fire_req) begin
                        b_valid[free_slots[player_shot_count]]  <= 1'b1;
                        b_left[free_slots[player_shot_count]]   <= helper_left + 9'd8;
                        b_right[free_slots[player_shot_count]]  <= helper_left + 9'd23;
                        b_top[free_slots[player_shot_count]]    <= helper_top - 9'd16;
                        b_bottom[free_slots[player_shot_count]] <= helper_top - 9'd1;
                        helper_cooldown <= HELPER_COOLDOWN;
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
                end else begin
                    // The M key toggles the mode on START / GAME_OVER so the HUD
                    // reflects the mode that the next game will use.
                    if (mode_toggle)
                        hard_mode <= ~hard_mode;
                    if (start_button) begin
                        // START or GAME_OVER -> new game. This is also the only
                        // place (besides reset) where all mutable state is
                        // re-initialized. The mode is latched for this game.
                        state         <= ST_PLAYING;
                        score         <= 8'd0;
                        health        <= 3'd5;
                        anim_tick     <= 5'd0;
                        lfsr          <= 16'hACE1;
                        spawn_timer   <= 8'd20;
                        fire_cooldown <= 3'd0;
                        efire_timer   <= 8'd0;
                        multi_timer   <= 10'd0;
                        rapid_timer   <= 10'd0;
                        helper_timer  <= 10'd0;
                        helper_cooldown <= 4'd0;
                        next_drop_score <= 9'd10;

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
                        for (k = 0; k < N_EBULLETS; k = k + 1) begin
                            eb_valid[k]  <= 1'b0;
                            eb_left[k]   <= 9'd0;
                            eb_right[k]  <= 9'd0;
                            eb_top[k]    <= 9'd0;
                            eb_bottom[k] <= 9'd0;
                        end
                        for (k = 0; k < N_POWERUPS; k = k + 1) begin
                            pu_valid[k]  <= 1'b0;
                            pu_left[k]   <= 9'd0;
                            pu_right[k]  <= 9'd0;
                            pu_top[k]    <= 9'd0;
                            pu_bottom[k] <= 9'd0;
                            pu_type[k]   <= 2'd0;
                        end
                        // HARD mode starts with one random power-up drop.
                        if (hard_mode) begin
                            pu_valid[0]  <= 1'b1;
                            pu_left[0]   <= enemy_rand_left;
                            pu_right[0]  <= enemy_rand_left + 9'd15;
                            pu_top[0]    <= 9'd0;
                            pu_bottom[0] <= 9'd15;
                            pu_type[0]   <= lfsr[3:2];
                        end
                    end
                end
            end
        end
    end

endmodule
