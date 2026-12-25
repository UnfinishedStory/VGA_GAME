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
//                  8 HP, and each enemy/enemy-bolt hit or escaped enemy costs
//                  one HP. The game ends when HP reaches zero. Power-up drops
//                  appear once at game start and again every 10 points; buffs
//                  persist for the whole game and stack. Type 7 is the
//                  invincible shield: 5 s (300 ticks) with no damage. A 200-HP
//                  boss spawns every 50 points; killing it restores HP to 8.
//   ST_GAME_OVER : frozen scene after an enemy pixel overlaps the player.
//   ST_VICTORY   : 500 points. Hold VICTORY! until Enter returns to ST_START.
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
// Limits: N_ENEMIES = 1..8, N_BULLETS = 1..8, N_EBULLETS = 1..8,
//         N_POWERUPS = 1..4, N_DARTS = 1..4, N_HELPERS = 1..3.
// =============================================================================
module space_shooter_fsm #(
    parameter integer N_ENEMIES = 8,
    parameter integer N_BULLETS = 4,
    parameter integer N_EBULLETS = 4,
    parameter integer N_POWERUPS = 2,
    parameter integer N_DARTS = 4,
    parameter integer N_HELPERS = 2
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
    input  wire                         exit_to_menu,   // pause-menu EXIT pulse

    output reg  [1:0]                   state,
    output reg  [9:0]                   score,         // binary score, saturates at 500
    output reg  [3:0]                   health,        // 8 HP in HARD mode
    output reg  [3:0]                   shield_count,
    output wire [8:0]                   invincible_timer,
    output reg                          hard_mode,     // latched mode for the current game
    output wire                         laser_active,
    output wire [8:0]                   laser_center,
    output wire [2:0]                   laser_level,
    output wire                         boss_active,
    output wire [7:0]                   boss_hp,
    output wire [1:0]                   boss_laser_state,
    output wire [26:0]                  boss_laser_left,
    output wire [26:0]                  boss_laser_right,
    output wire [39:0]                  bg_desc,
    output wire [39:0]                  player_desc,
    output wire [39:0]                  boss_desc,
    output wire [N_ENEMIES*40-1:0]      enemies_desc,
    output wire [N_BULLETS*40-1:0]      bullets_desc,
    output wire [N_EBULLETS*40-1:0]     ebullets_desc,
    output wire [N_DARTS*40-1:0]        darts_desc,
    output wire [N_POWERUPS*40-1:0]     powerups_desc,
    output wire [N_POWERUPS*3-1:0]      powerup_types,
    output wire [N_HELPERS*40-1:0]      helpers_desc
);

    // -------------------------------------------------------------------------
    // Constants
    // -------------------------------------------------------------------------
    localparam [1:0] ST_START     = 2'd0;
    localparam [1:0] ST_PLAYING   = 2'd1;
    localparam [1:0] ST_GAME_OVER = 2'd2;
    localparam [1:0] ST_VICTORY   = 2'd3;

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
    // The boss is a 128x128 sprite that slides horizontally inside the canvas.
    localparam [8:0] BOSS_TOP       = 9'd40;
    localparam [8:0] BOSS_BOTTOM    = 9'd167;
    localparam [8:0] BOSS_START_LEFT = 9'd136;
    localparam [8:0] BOSS_MAX_LEFT  = 9'd272;
    localparam [8:0] BOSS_WIDTH_M1  = 9'd127;
    localparam [7:0] BOSS_MAX_HP    = 8'd200;
    localparam [9:0] MAX_SCORE      = 10'd500;
    localparam [8:0] INVINCIBLE_TICKS = 9'd300; // 5 s at the 60 Hz logic tick
    localparam [8:0] BOSS_SPEED     = 9'd2;
    localparam [7:0] BOSS_LASER_CHARGE = 8'd60;
    localparam [7:0] BOSS_LASER_FIRE   = 8'd30;
    localparam [7:0] BOSS_LASER_COOL   = 8'd120;
    localparam [7:0] BOSS_BURST_COOL   = 8'd180;
    localparam [9:0] DART_STEP      = 10'd4;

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
    reg [2:0]  pu_type   [0:N_POWERUPS-1];

    reg [8:0]  dart_x    [0:N_DARTS-1];
    reg [8:0]  dart_y    [0:N_DARTS-1];
    reg        dart_dir  [0:N_DARTS-1];
    reg [8:0]  dart_tgt_x [0:N_DARTS-1];
    reg [8:0]  dart_tgt_y [0:N_DARTS-1];
    reg [2:0]  dart_tgt_slot [0:N_DARTS-1];
    reg        dart_tgt_valid [0:N_DARTS-1];
    reg [N_DARTS-1:0] dart_hit_pend;
    reg [2:0]  dart_hit_slot [0:N_DARTS-1];

    // Animation counter: individual bits drive the "sign" bit of each object.
    //   bit 1 -> bullets, bit 2 -> player, bit 3 -> enemies, bit 4 -> background
    reg [4:0]  anim_tick;
    reg [7:0]  spawn_timer;
    reg [2:0]  fire_cooldown;
    reg [7:0]  efire_timer;    // hard-mode enemy fire pacing
    reg [3:0]  helper_cooldown;
    reg [9:0]  next_drop_score; // next score milestone that drops a power-up
    reg [9:0]  next_boss_score; // next score milestone that spawns a boss
    reg [8:0]  invincible_timer_r; // 0 = vulnerable, 300..1 = invincible
    reg        boss_drop_pending;
    reg [8:0]  boss_left_r;
    reg        boss_dir_r;
    reg [2:0]  multi_level;    // permanent multi-shot stacks (lanes = 1+2*min(L,3))
    reg [2:0]  rapid_level;    // permanent rapid-fire stacks
    reg [2:0]  helper_level;   // permanent wingman stacks
    reg [2:0]  laser_level_r;  // permanent laser stacks
    reg [2:0]  dart_count;     // 0..N_DARTS active darts
    reg        boss_active_r;
    reg [7:0]  boss_hp_r;
    reg [1:0]  boss_laser_state_r;
    reg [7:0]  boss_laser_timer;
    reg [8:0]  boss_laser_left_r [0:2];
    reg [8:0]  boss_laser_right_r [0:2];
    reg        boss_laser_hit;
    reg [7:0]  boss_burst_cool;
    reg [2:0]  boss_burst_left;
    reg [3:0]  boss_burst_timer;
    reg [8:0]  boss_burst_x;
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

    // Up to two visible wingmen; helpers shift by 32 px near an edge so no
    // two sprites occupy the same 32x32 box.
    wire [8:0] helper0_left = (p_left > 9'd328) ? (p_left - 9'd40) : (p_left + 9'd40);
    wire [8:0] helper0_top  = PLAYER_TOP - 9'd16;
    wire [8:0] helper1_left = (p_left < 9'd40) ? (p_left + 9'd72) :
                              ((p_left > 9'd328) ? (p_left - 9'd72) : (p_left - 9'd40));
    wire [8:0] helper1_top  = PLAYER_TOP - 9'd16;
    wire helper0_live = (helper_level > 3'd0);
    wire helper1_live = (helper_level > 3'd1);
    assign helpers_desc = {
        PRIO_PLAYER, anim_tick[2], helper1_live,
        helper1_left + 9'd31, helper1_top + 9'd31, helper1_top, helper1_left,
        PRIO_PLAYER, anim_tick[2], helper0_live,
        helper0_left + 9'd31, helper0_top + 9'd31, helper0_top, helper0_left
    };

    assign boss_active      = boss_active_r;
    assign boss_hp          = boss_hp_r;
    assign boss_laser_state = boss_laser_state_r;
    assign boss_laser_left  = {boss_laser_left_r[2], boss_laser_left_r[1], boss_laser_left_r[0]};
    assign boss_laser_right = {boss_laser_right_r[2], boss_laser_right_r[1], boss_laser_right_r[0]};
    assign laser_active     = (laser_level_r != 3'd0);
    assign laser_center     = p_left + 9'd16;
    assign laser_level      = laser_level_r;
    assign invincible_timer = invincible_timer_r;
    wire   invincible_active = (invincible_timer_r != 9'd0);

    wire [8:0] boss_right_now = boss_left_r + BOSS_WIDTH_M1;
    assign boss_desc = {
        PRIO_ENEMY, anim_tick[3], boss_active_r,
        boss_right_now, BOSS_BOTTOM, BOSS_TOP, boss_left_r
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
            assign powerup_types[g*3 +: 3] = pu_type[g];
        end
        for (g = 0; g < N_DARTS; g = g + 1) begin : GEN_DART_DESC
            assign darts_desc[g*40 +: 40] = {
                PRIO_BULLET, anim_tick[0], (g < dart_count),
                dart_x[g] + 9'd15, dart_y[g] + 9'd15, dart_y[g], dart_x[g]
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
    reg [3:0]           kill_count;
    integer hk;
    always @(*) begin
        enemy_kill_mask = enemy_hit_by_bullet & enemy_valid_vec;
        kill_count = 4'd0;
        for (hk = 0; hk < N_ENEMIES; hk = hk + 1) begin
            if (enemy_kill_mask[hk])
                kill_count = kill_count + 4'd1;
        end
    end

    wire [10:0] score_sum = {1'b0, score} + {7'd0, kill_count};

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
    // Permanent multi-shot stacks: 1, 3, 5, or 7 parallel lanes.
    wire [2:0] multi_lanes = (multi_level == 3'd0) ? 3'd1 :
                             (multi_level == 3'd1) ? 3'd3 :
                             (multi_level == 3'd2) ? 3'd5 : 3'd7;
    wire [3:0] player_shot_count = !player_fire_req ? 4'd0 :
        ((free_count < {1'b0, multi_lanes}) ? free_count : {1'b0, multi_lanes});
    // The helper count is capped at two; helper items stop dropping after that.
    wire [2:0] helper_count = (helper_level > 3'd2) ? 3'd2 : helper_level;
    wire [3:0] free_after_player = free_count - player_shot_count;
    wire [3:0] helper_shot_count = ({1'b0, helper_count} < free_after_player) ?
                                    {1'b0, helper_count} : free_after_player;
    wire helper_fire_req = (helper_count != 3'd0) && (helper_cooldown == 4'd0) &&
                           (free_after_player != 4'd0);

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
    reg [1:0] shield_pickup_count;
    reg [1:0] laser_pickup_count;
    reg [1:0] dart_pickup_count;
    reg [1:0] multi_pickup_count;
    reg [1:0] rapid_pickup_count;
    reg [1:0] helper_pickup_count;
    reg [1:0] invincible_pickup_count;
    always @(*) begin
        pu_overlap = {N_POWERUPS{1'b0}};
        heal_pickup_count = 2'd0;
        shield_pickup_count = 2'd0;
        laser_pickup_count = 2'd0;
        dart_pickup_count = 2'd0;
        multi_pickup_count = 2'd0;
        rapid_pickup_count = 2'd0;
        helper_pickup_count = 2'd0;
        invincible_pickup_count = 2'd0;
        for (pk = 0; pk < N_POWERUPS; pk = pk + 1) begin
            if (pu_valid[pk] && p_valid &&
                (p_left <= pu_right[pk]) && (p_right >= pu_left[pk]) &&
                (p_top <= pu_bottom[pk]) && (p_bottom >= pu_top[pk])) begin
                pu_overlap[pk] = 1'b1;
                case (pu_type[pk])
                    3'd0: multi_pickup_count = multi_pickup_count + 2'd1;
                    3'd1: rapid_pickup_count = rapid_pickup_count + 2'd1;
                    3'd2: heal_pickup_count  = heal_pickup_count + 2'd1;
                    3'd3: helper_pickup_count = helper_pickup_count + 2'd1;
                    3'd4: shield_pickup_count = shield_pickup_count + 2'd1;
                    3'd5: laser_pickup_count  = laser_pickup_count + 2'd1;
                    3'd6: dart_pickup_count   = dart_pickup_count + 2'd1;
                    3'd7: invincible_pickup_count = invincible_pickup_count + 2'd1;
                    default: ;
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
        // If invincible, touching enemies/bolts are still removed by the
        // collision commit, but they never consume a shield or HP.
        if (invincible_active)
            player_damage = 4'd0;
    end

    // Combined shield/HP update for apply_hit: pickups, healing and damage can
    // arrive in the same commit. Shields absorb damage before HP.
    // One shield layer blocks one entire damage event (not just one point);
    // this matters for the boss laser's 3-HP hit.
    wire shield_blocks = (player_damage != 4'd0) && (shield_count != 4'd0);
    wire [3:0] dmg_to_hp = shield_blocks ? 4'd0 : player_damage;
    wire [4:0] health_plus_heal = {1'b0, health} + {3'b0, heal_pickup_count};
    wire [3:0] health_healed = (health_plus_heal > 5'd8) ? 4'd8 : health_plus_heal[3:0];
    wire [4:0] shield_net = {1'b0, shield_count} - (shield_blocks ? 5'd1 : 5'd0) +
                            {3'b0, shield_pickup_count};
    wire [3:0] shield_after = (shield_net > 5'd9) ? 4'd9 : shield_net[3:0];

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

    // First two free enemy-bullet slots (enemy fire and boss bursts can occur
    // in the same tick without overwriting one another).
    integer feb;
    reg [2:0] eb_free_slots [0:1];
    reg [1:0] eb_free_count;
    always @(*) begin
        eb_free_slots[0] = 3'd0;
        eb_free_slots[1] = 3'd0;
        eb_free_count = 2'd0;
        for (feb = 0; feb < N_EBULLETS; feb = feb + 1) begin
            if (!eb_valid[feb] && (eb_free_count < 2)) begin
                eb_free_slots[eb_free_count] = feb[2:0];
                eb_free_count = eb_free_count + 2'd1;
            end
        end
    end

    // Pick the lowest-index enemy that is still high enough to fire safely.
    // Computing the bottom check in parallel with the valid bits keeps the
    // e_valid -> fire -> enemy-bullet register path short.
    integer pe;
    reg [N_ENEMIES-1:0] enemy_can_fire;
    reg       eb_enemy_found;
    reg [2:0] eb_enemy_pick;
    always @(*) begin
        enemy_can_fire = {N_ENEMIES{1'b0}};
        for (pe = 0; pe < N_ENEMIES; pe = pe + 1) begin
            enemy_can_fire[pe] = e_valid[pe] &&
                                 (e_bottom[pe] <= (CANVAS_BOTTOM - EBULLET_TOP_PAD));
        end
        eb_enemy_found = 1'b0;
        eb_enemy_pick  = 3'd0;
        for (pe = 0; pe < N_ENEMIES; pe = pe + 1) begin
            if (!eb_enemy_found && enemy_can_fire[pe]) begin
                eb_enemy_found = 1'b1;
                eb_enemy_pick  = pe[2:0];
            end
        end
    end

    // Spawn faster as score grows: 54 ticks at 0, 24 ticks from 15 kills onward.
    function [7:0] spawn_interval;
        input [9:0] sc;
        begin
            if (sc >= 10'd15)
                spawn_interval = 8'd24;
            else
                spawn_interval = 8'd54 - {sc[6:0], 1'b0};
        end
    endfunction

    function [8:0] rand_left_fn;
        input [7:0] b;
        reg [15:0] x114;
        begin
            x114 = ({8'd0, b} << 6) + ({8'd0, b} << 5) +
                   ({8'd0, b} << 4) + ({8'd0, b} << 1);
            rand_left_fn = {1'b0, b} + {1'b0, x114[15:8]};
        end
    endfunction

    // Hard-mode enemy fire interval: 88 ticks at 0, 40 ticks from 12 kills on
    // (attack frequency halved from the earlier 44 -> 20 tick schedule).
    function [7:0] enemy_fire_interval;
        input [9:0] sc;
        begin
            if (sc >= 10'd12)
                enemy_fire_interval = 8'd40;
            else
                enemy_fire_interval = 8'd88 - {sc[6:0], 1'b0};
        end
    endfunction

    // Wingmen auto-fire interval: 12 ticks with one helper, 8 with two.
    function [3:0] helper_interval;
        input [2:0] lvl;
        begin
            case (lvl)
                3'd1: helper_interval = 4'd12;
                3'd2: helper_interval = 4'd8;
                default: helper_interval = 4'd8;
            endcase
        end
    endfunction

    // Pick a 0..7 drop type. 7 is the 5 s invincible shield. Once both wingmen
    // exist, helper drops are removed.
    function [2:0] drop_type_fn;
        input [2:0] r;
        input       helper_full;
        reg [2:0] t;
        begin
            t = r;
            if (helper_full && (t == 3'd3))
                t = 3'd0;
            drop_type_fn = t;
        end
    endfunction

    // Clamp a multi-shot lane's left X into the canvas.
    function [8:0] lane_left_fn;
        input [8:0] pleft;
        input [2:0] lanes;
        input [3:0] idx;
        integer tmp;
        begin
            tmp = pleft + 8 - ((lanes - 1) / 2) * 8 + idx * 8;
            if (tmp < 0)
                lane_left_fn = 9'd0;
            else if (tmp > 384)
                lane_left_fn = 9'd384;
            else
                lane_left_fn = tmp[8:0];
        end
    endfunction

    wire [2:0] rapid_reload = (rapid_level == 3'd0) ? 3'd7 :
                              (rapid_level == 3'd1) ? 3'd2 : 3'd1;

    // Number of live normal enemies (used to halve the spawn population
    // during a boss fight).
    integer ec;
    reg [3:0] enemy_active_count;
    always @(*) begin
        enemy_active_count = 4'd0;
        for (ec = 0; ec < N_ENEMIES; ec = ec + 1)
            if (e_valid[ec])
                enemy_active_count = enemy_active_count + 4'd1;
    end

    // Permanent player laser: each stack adds one parallel 8-px-wide beam,
    // centred 20 px apart; the outer envelope is therefore 10*level-6 px
    // either side of the player centre.  (Enemies are 32 px wide, so they can
    // never hide inside the 4-px gaps between adjacent thin beams.)
    wire [7:0] laser_half_span = ({2'b0, laser_level_r, 3'b000} +
                                  {2'b0, laser_level_r, 1'b0}) - 8'd6;
    wire [9:0] laser_left_wide  = {1'b0, laser_center} - {2'b0, laser_half_span};
    wire [9:0] laser_right_wide = {1'b0, laser_center} + {2'b0, laser_half_span};
    wire [8:0] laser_left_c = laser_left_wide[9] ? 9'd0 : laser_left_wide[8:0];
    wire [8:0] laser_right_c = (laser_right_wide > 10'd399) ? 9'd399 : laser_right_wide[8:0];
    integer lk;
    reg [N_ENEMIES-1:0] laser_kill_mask;
    always @(*) begin
        laser_kill_mask = {N_ENEMIES{1'b0}};
        if (laser_active) begin
            for (lk = 0; lk < N_ENEMIES; lk = lk + 1) begin
                if (e_valid[lk] && (e_left[lk] <= laser_right_c) &&
                    (e_right[lk] >= laser_left_c))
                    laser_kill_mask[lk] = 1'b1;
            end
        end
    end

    // Boss: sliding position, bullet damage and three telegraphed laser lanes.
    wire boss_laser_charging = boss_active_r && (boss_laser_state_r == 2'd1);
    wire boss_laser_firing   = boss_active_r && (boss_laser_state_r == 2'd2);
    integer bl;
    reg player_hits_boss_laser;
    always @(*) begin
        player_hits_boss_laser = 1'b0;
        if (boss_laser_firing) begin
            for (bl = 0; bl < 3; bl = bl + 1) begin
                if ((p_right >= boss_laser_left_r[bl]) &&
                    (p_left <= boss_laser_right_r[bl]))
                    player_hits_boss_laser = 1'b1;
            end
        end
    end
    wire boss_laser_dmg_now = player_hits_boss_laser && !boss_laser_hit && p_valid;
    wire boss_body_touch = boss_active_r &&
                           (p_left <= boss_right_now) && (p_right >= boss_left_r) &&
                           (p_top <= BOSS_BOTTOM) && (p_bottom >= BOSS_TOP);

    integer bb;
    reg [3:0] boss_bullet_hits;
    reg [N_BULLETS-1:0] boss_bullet_hit_mask;
    reg [3:0] boss_hit_pend;
    reg [N_BULLETS-1:0] boss_hit_mask_pend;
    always @(*) begin
        boss_bullet_hits = 4'd0;
        boss_bullet_hit_mask = {N_BULLETS{1'b0}};
        if (boss_active_r) begin
            for (bb = 0; bb < N_BULLETS; bb = bb + 1) begin
                if (b_valid[bb] &&
                    (b_left[bb] <= boss_right_now) && (b_right[bb] >= boss_left_r) &&
                    (b_top[bb] <= BOSS_BOTTOM) && (b_bottom[bb] >= BOSS_TOP)) begin
                    boss_bullet_hits = boss_bullet_hits + 4'd1;
                    boss_bullet_hit_mask[bb] = 1'b1;
                end
            end
        end
    end

    // One-clock pipeline stage for boss bullet contacts.  This breaks the
    // boss-position -> bullet compare -> 8-bit HP subtract/reset path.
    always @(posedge clk) begin
        if (rst || (state != ST_PLAYING)) begin
            boss_hit_pend <= 4'd0;
            boss_hit_mask_pend <= {N_BULLETS{1'b0}};
        end else begin
            boss_hit_pend <= boss_bullet_hits;
            boss_hit_mask_pend <= boss_bullet_hit_mask;
        end
    end
    wire boss_kill_now = boss_active_r && (boss_hit_pend != 4'd0) &&
                         ({4'd0, boss_hit_pend} >= boss_hp_r);

    // Darts are pipelined for timing:
    //   A: pick the k-th live enemy and register its centre (dart_tgt_*);
    //   B: move 4 px toward the registered centre and register contact;
    //   C: apply pending contacts to e_valid/score on the following tick.
    integer dk, ek, dcnt;
    reg [2:0] dart_target_idx [0:N_DARTS-1];
    reg       dart_target_found [0:N_DARTS-1];
    always @(*) begin
        for (dk = 0; dk < N_DARTS; dk = dk + 1) begin
            dart_target_found[dk] = 1'b0;
            dart_target_idx[dk] = 3'd0;
            dcnt = 0;
            for (ek = 0; ek < N_ENEMIES; ek = ek + 1) begin
                if (e_valid[ek]) begin
                    if (!dart_target_found[dk] && (dcnt == dk)) begin
                        dart_target_found[dk] = 1'b1;
                        dart_target_idx[dk] = ek[2:0];
                    end
                    dcnt = dcnt + 1;
                end
            end
        end
    end

    reg [8:0] dart_nx [0:N_DARTS-1];
    reg [8:0] dart_ny [0:N_DARTS-1];
    reg       dart_ndir [0:N_DARTS-1];
    reg [N_DARTS-1:0] dart_hit_now;
    always @(*) begin
        dart_hit_now = {N_DARTS{1'b0}};
        for (dk = 0; dk < N_DARTS; dk = dk + 1) begin
            dart_nx[dk] = dart_x[dk];
            dart_ny[dk] = dart_y[dk];
            dart_ndir[dk] = dart_dir[dk];
            if (dk < dart_count) begin
                if (dart_tgt_valid[dk]) begin
                    if (dart_x[dk] < dart_tgt_x[dk])
                        dart_nx[dk] = dart_x[dk] + DART_STEP[8:0];
                    else if (dart_x[dk] > dart_tgt_x[dk])
                        dart_nx[dk] = dart_x[dk] - DART_STEP[8:0];
                    if (dart_y[dk] < dart_tgt_y[dk])
                        dart_ny[dk] = dart_y[dk] + DART_STEP[8:0];
                    else if (dart_y[dk] > dart_tgt_y[dk])
                        dart_ny[dk] = dart_y[dk] - DART_STEP[8:0];
                    if (dart_nx[dk] > 9'd384)
                        dart_nx[dk] = 9'd384;
                    if (dart_ny[dk] > 9'd284)
                        dart_ny[dk] = 9'd284;
                    if ((dart_nx[dk] <= (dart_tgt_x[dk] + 9'd15)) &&
                        ((dart_nx[dk] + 9'd15) >= (dart_tgt_x[dk] - 9'd16)) &&
                        (dart_ny[dk] <= (dart_tgt_y[dk] + 9'd15)) &&
                        ((dart_ny[dk] + 9'd15) >= (dart_tgt_y[dk] - 9'd16)))
                        dart_hit_now[dk] = 1'b1;
                end else if (dart_dir[dk]) begin
                    if (dart_x[dk] >= 9'd380) begin
                        dart_nx[dk] = 9'd380;
                        dart_ndir[dk] = 1'b0;
                    end else begin
                        dart_nx[dk] = dart_x[dk] + DART_STEP[8:0];
                    end
                end else begin
                    if (dart_x[dk] <= 9'd4) begin
                        dart_nx[dk] = 9'd4;
                        dart_ndir[dk] = 1'b1;
                    end else begin
                        dart_nx[dk] = dart_x[dk] - DART_STEP[8:0];
                    end
                end
            end
        end
    end

    reg [N_ENEMIES-1:0] dart_kill_mask;
    always @(*) begin
        dart_kill_mask = {N_ENEMIES{1'b0}};
        for (dk = 0; dk < N_DARTS; dk = dk + 1) begin
            if (dart_hit_pend[dk] && (dart_hit_slot[dk] < N_ENEMIES) &&
                e_valid[dart_hit_slot[dk]])
                dart_kill_mask[dart_hit_slot[dk]] = 1'b1;
        end
    end

    // Register the beam/dart kill mask before the score add; this breaks the
    // long laser_level_r -> laser column compare -> popcount -> score path.
    wire [N_ENEMIES-1:0] field_kill_now_mask = laser_kill_mask | dart_kill_mask;
    reg  [N_ENEMIES-1:0] field_kill_pend;
    wire [N_ENEMIES-1:0] field_kill_mask = field_kill_pend & enemy_valid_vec;
    reg [3:0] field_kill_count;
    integer fk;
    always @(*) begin
        field_kill_count = 4'd0;
        for (fk = 0; fk < N_ENEMIES; fk = fk + 1)
            if (field_kill_mask[fk])
                field_kill_count = field_kill_count + 4'd1;
    end
    wire [10:0] field_score_sum = {1'b0, score} + {7'd0, field_kill_count};
    wire field_victory_now = (field_kill_count != 4'd0) &&
                             (field_score_sum >= {1'b0, MAX_SCORE});

    // Combined damage in a 60 Hz step (escaped enemies + boss laser/body).
    // Invincibility blocks every HARD-mode damage source: escaped enemies,
    // boss laser and boss body contact.
    wire [4:0] step_damage_raw = {1'b0, enemy_exit_count} +
                                 (boss_laser_dmg_now ? 5'd3 : 5'd0) +
                                 (boss_body_touch ? 5'd3 : 5'd0);
    wire [4:0] step_damage = invincible_active ? 5'd0 : step_damage_raw;
    wire step_shield_blocks = (step_damage != 5'd0) && (shield_count != 4'd0);
    wire [4:0] step_dmg_to_hp = step_shield_blocks ? 5'd0 : step_damage;
    wire [3:0] step_shield_after = shield_count - (step_shield_blocks ? 4'd1 : 4'd0);

    // Boss burst has priority over normal enemy fire on a shared ebullet slot.
    // This removes the e_valid -> enemy fire -> boss burst dependency chain.
    wire boss_burst_fire_now = hard_mode && boss_active_r &&
                               (boss_burst_left != 3'd0) && (boss_burst_timer == 4'd0) &&
                               (eb_free_count != 2'd0);
    wire eb_enemy_fire_now = hard_mode && (efire_timer == 8'd0) &&
                             eb_enemy_found && (eb_free_count != 2'd0) &&
                             !boss_burst_fire_now;

    // -------------------------------------------------------------------------
    // Sequential logic: state, objects, timers.
    // -------------------------------------------------------------------------
    integer k;
    always @(posedge clk) begin
        if (rst) begin
            state          <= ST_START;
            score          <= 10'd0;
            health         <= 4'd8;
            shield_count   <= 4'd0;
            invincible_timer_r <= 9'd0;
            anim_tick      <= 5'd0;
            spawn_timer    <= 8'd0;
            fire_cooldown  <= 3'd0;
            lfsr           <= 16'hACE1;
            hard_mode      <= 1'b0;
            efire_timer    <= 8'd0;
            helper_cooldown<= 4'd0;
            next_drop_score<= 10'd10;
            next_boss_score<= 10'd50;
            boss_drop_pending <= 1'b0;
            field_kill_pend <= {N_ENEMIES{1'b0}};
            multi_level    <= 3'd0;
            rapid_level    <= 3'd0;
            helper_level   <= 3'd0;
        laser_level_r  <= 3'd0;
            dart_count     <= 3'd0;
            boss_active_r  <= 1'b0;
            boss_hp_r      <= 8'd0;
            boss_laser_state_r <= 2'd0;
            boss_laser_timer   <= 8'd0;
            boss_left_r    <= BOSS_START_LEFT;
            boss_dir_r     <= 1'b1;
            boss_laser_left_r[0]  <= 9'd0;
            boss_laser_left_r[1]  <= 9'd0;
            boss_laser_left_r[2]  <= 9'd0;
            boss_laser_right_r[0] <= 9'd23;
            boss_laser_right_r[1] <= 9'd23;
            boss_laser_right_r[2] <= 9'd23;
            boss_laser_hit     <= 1'b0;
            boss_burst_cool    <= 8'd0;
            boss_burst_left    <= 3'd0;
            boss_burst_timer   <= 4'd0;
            boss_burst_x       <= 9'd0;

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
                pu_type[k]   <= 3'd0;
            end
            for (k = 0; k < N_DARTS; k = k + 1) begin
                dart_x[k]   <= 9'd60 + k * 9'd80;
                dart_y[k]   <= 9'd80 + k * 9'd40;
                dart_dir[k] <= 1'b1;
                dart_tgt_x[k]     <= 9'd0;
                dart_tgt_y[k]     <= 9'd0;
                dart_tgt_slot[k]  <= 3'd0;
                dart_tgt_valid[k] <= 1'b0;
                dart_hit_pend[k]  <= 1'b0;
                dart_hit_slot[k]  <= 3'd0;
            end
        end else if (exit_to_menu) begin
            // Pause-menu EXIT: return to a clean main menu without starting
            // a new game.
            state          <= ST_START;
            score          <= 10'd0;
            health         <= 4'd8;
            shield_count   <= 4'd0;
            invincible_timer_r <= 9'd0;
            anim_tick      <= 5'd0;
            spawn_timer    <= 8'd0;
            fire_cooldown  <= 3'd0;
            lfsr           <= 16'hACE1;
            efire_timer    <= 8'd0;
            helper_cooldown<= 4'd0;
            next_drop_score<= 10'd10;
            next_boss_score<= 10'd50;
            boss_drop_pending <= 1'b0;
            field_kill_pend<= {N_ENEMIES{1'b0}};
            multi_level    <= 3'd0;
            rapid_level    <= 3'd0;
            helper_level   <= 3'd0;
            laser_level_r  <= 3'd0;
            dart_count     <= 3'd0;
            boss_active_r  <= 1'b0;
            boss_hp_r      <= 8'd0;
            boss_left_r    <= BOSS_START_LEFT;
            boss_dir_r     <= 1'b1;
            boss_laser_state_r <= 2'd0;
            boss_laser_timer   <= 8'd0;
            boss_laser_left_r[0]  <= 9'd0;
            boss_laser_left_r[1]  <= 9'd0;
            boss_laser_left_r[2]  <= 9'd0;
            boss_laser_right_r[0] <= 9'd23;
            boss_laser_right_r[1] <= 9'd23;
            boss_laser_right_r[2] <= 9'd23;
            boss_laser_hit     <= 1'b0;
            boss_burst_cool    <= 8'd0;
            boss_burst_left    <= 3'd0;
            boss_burst_timer   <= 4'd0;
            boss_burst_x       <= 9'd0;
            p_valid        <= 1'b1;
            p_left         <= PLAYER_START_X;
            p_right        <= PLAYER_START_X + 9'd31;
            p_top          <= PLAYER_TOP;
            p_bottom       <= CANVAS_BOTTOM;
            for (k = 0; k < N_ENEMIES; k = k + 1)
                e_valid[k] <= 1'b0;
            for (k = 0; k < N_BULLETS; k = k + 1)
                b_valid[k] <= 1'b0;
            for (k = 0; k < N_EBULLETS; k = k + 1)
                eb_valid[k] <= 1'b0;
            for (k = 0; k < N_POWERUPS; k = k + 1)
                pu_valid[k] <= 1'b0;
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
                    if (kill_count != 4'd0) begin
                        if (score_sum >= {1'b0, MAX_SCORE}) begin
                            score <= MAX_SCORE;
                            state <= ST_VICTORY;
                        end else
                            score <= score_sum[9:0];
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
                        // Pick up power-ups: buffs are permanent for this game
                        // and every extra copy stacks.
                        if (multi_pickup_count != 2'd0) begin
                            if ({1'b0, multi_level} + {2'b0, multi_pickup_count} >= 4'd3)
                                multi_level <= 3'd3;
                            else
                                multi_level <= multi_level + multi_pickup_count;
                        end
                        if (rapid_pickup_count != 2'd0) begin
                            if ({1'b0, rapid_level} + {2'b0, rapid_pickup_count} >= 4'd2)
                                rapid_level <= 3'd2;
                            else
                                rapid_level <= rapid_level + rapid_pickup_count;
                        end
                        if (helper_pickup_count != 2'd0) begin
                            if ({1'b0, helper_level} + {2'b0, helper_pickup_count} >= 4'd2)
                                helper_level <= 3'd2;
                            else
                                helper_level <= helper_level + helper_pickup_count;
                            helper_cooldown <= 4'd0;
                        end
                        if (laser_pickup_count != 2'd0) begin
        if (laser_level_r >= 3'd6)
            laser_level_r <= 3'd7;
                            else
            laser_level_r <= laser_level_r + laser_pickup_count;
                        end
                        if (dart_pickup_count != 2'd0) begin
                            if (dart_count >= 3'd3)
                                dart_count <= 3'd4;
                            else
                                dart_count <= dart_count + dart_pickup_count;
                        end
                        // Type 7: invincible shield. Re-picking refreshes the
                        // five-second window; it does not consume any buffs.
                        if (invincible_pickup_count != 2'd0)
                            invincible_timer_r <= INVINCIBLE_TICKS;
                        for (k = 0; k < N_POWERUPS; k = k + 1) begin
                            if (pu_overlap[k])
                                pu_valid[k] <= 1'b0;
                        end
                        // Shields absorb damage before HP; healing is applied
                        // first and capped at 8.
                        if ((player_damage != 4'd0) || (heal_pickup_count != 2'd0) ||
                            (shield_pickup_count != 2'd0)) begin
                            shield_count <= shield_after;
                            if ((player_damage != 4'd0) && (dmg_to_hp >= health_healed)) begin
                                health  <= 4'd0;
                                state   <= ST_GAME_OVER;
                                p_valid <= 1'b0;
                            end else begin
                                health <= health_healed - dmg_to_hp;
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
                    field_kill_pend <= field_kill_now_mask;

                    if (invincible_timer_r != 9'd0)
                        invincible_timer_r <= invincible_timer_r - 9'd1;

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
                    if (hard_mode && (score >= next_drop_score) && pu_slot_found && !boss_drop_pending) begin
                        pu_valid[pu_free_slot]  <= 1'b1;
                        pu_left[pu_free_slot]   <= enemy_rand_left;
                        pu_right[pu_free_slot]  <= enemy_rand_left + 9'd15;
                        pu_top[pu_free_slot]    <= 9'd0;
                        pu_bottom[pu_free_slot] <= 9'd15;
                        pu_type[pu_free_slot]   <= drop_type_fn(lfsr[2:0], helper_level >= 3'd2);
                        next_drop_score         <= next_drop_score + 10'd10;
                    end

                    // A defeated boss always leaves one power-up behind;
                    // if both slots were full, keep the reward pending.
                    if (boss_drop_pending && pu_slot_found) begin
                        pu_valid[pu_free_slot]  <= 1'b1;
                        pu_left[pu_free_slot]   <= boss_left_r + 9'd56;
                        pu_right[pu_free_slot]  <= boss_left_r + 9'd71;
                        pu_top[pu_free_slot]    <= BOSS_BOTTOM - 9'd16;
                        pu_bottom[pu_free_slot] <= BOSS_BOTTOM - 9'd1;
                        pu_type[pu_free_slot]   <= drop_type_fn(lfsr[2:0], helper_level >= 3'd2);
                        boss_drop_pending       <= 1'b0;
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
                        end else if (eb_enemy_fire_now) begin
                            eb_valid[eb_free_slots[0]]  <= 1'b1;
                            eb_left[eb_free_slots[0]]   <= e_left[eb_enemy_pick] + 9'd8;
                            eb_right[eb_free_slots[0]]  <= e_left[eb_enemy_pick] + 9'd23;
                            eb_top[eb_free_slots[0]]    <= e_bottom[eb_enemy_pick] + 9'd1;
                            eb_bottom[eb_free_slots[0]] <= e_bottom[eb_enemy_pick] + 9'd16;
                            efire_timer                 <= enemy_fire_interval(score);
                        end
                    end else begin
                        efire_timer <= 8'd0;
                    end

                    // Fire button is edge-latched in game_top. Cooldown limits rate.
                    if (fire_cooldown != 3'd0)
                        fire_cooldown <= fire_cooldown - 3'd1;

                    // Player fire: 1 center bullet normally, or 3 parallel lanes
                    // per permanent multi-shot stack (1/3/5/7 lanes). Rapid-fire
                    // stacks shorten the reload from 7 to 2 and then 1 tick.
                    if (player_fire_req) begin
                        for (k = 0; (k < N_BULLETS) && (k < 7); k = k + 1) begin
                            if (k < player_shot_count) begin
                                b_valid[free_slots[k]]  <= 1'b1;
                                b_left[free_slots[k]]   <= lane_left_fn(p_left, multi_lanes, k[3:0]);
                                b_right[free_slots[k]]  <= lane_left_fn(p_left, multi_lanes, k[3:0]) + 9'd15;
                                b_top[free_slots[k]]    <= BULLET_START_Y;
                                b_bottom[free_slots[k]] <= BULLET_START_Y + 9'd15;
                            end
                        end
                        fire_cooldown <= rapid_reload;
                    end

                    // Wingmen auto-fire together while the helper buff is active.
                    if (helper_fire_req) begin
                        for (k = 0; k < N_HELPERS; k = k + 1) begin
                            if (k < helper_shot_count) begin
                                b_valid[free_slots[player_shot_count + k]]  <= 1'b1;
                                b_left[free_slots[player_shot_count + k]]   <=
                                    (k == 0) ? helper0_left + 9'd8 :
                                               helper1_left + 9'd8;
                                b_right[free_slots[player_shot_count + k]]  <=
                                    (k == 0) ? helper0_left + 9'd23 :
                                               helper1_left + 9'd23;
                                b_top[free_slots[player_shot_count + k]]    <=
                                    (k == 0) ? helper0_top - 9'd16 :
                                               helper1_top - 9'd16;
                                b_bottom[free_slots[player_shot_count + k]] <=
                                    (k == 0) ? helper0_top - 9'd1 :
                                               helper1_top - 9'd1;
                            end
                        end
                        helper_cooldown <= helper_interval(helper_level);
                    end

                    // HARD mode boss: spawns at each 50-point milestone with
                    // 200 HP, slides left/right and fires three laser lanes.
                    if (hard_mode) begin
                        if (!boss_active_r && (score >= next_boss_score)) begin
                            boss_active_r      <= 1'b1;
                            boss_hp_r          <= BOSS_MAX_HP;
                            next_boss_score    <= next_boss_score + 10'd50;
                            boss_left_r        <= BOSS_START_LEFT;
                            boss_dir_r         <= 1'b1;
                            boss_laser_state_r <= 2'd0;
                            boss_laser_timer   <= BOSS_LASER_CHARGE;
                            boss_laser_left_r[0]  <= 9'd0;
                            boss_laser_left_r[1]  <= 9'd0;
                            boss_laser_left_r[2]  <= 9'd0;
                            boss_laser_right_r[0] <= 9'd23;
                            boss_laser_right_r[1] <= 9'd23;
                            boss_laser_right_r[2] <= 9'd23;
                            boss_laser_hit     <= 1'b0;
                            boss_burst_cool    <= 8'd60;
                            boss_burst_left    <= 3'd0;
                            boss_burst_timer   <= 4'd0;
                        end
                        if (boss_active_r && (boss_hit_pend != 4'd0)) begin
                            for (k = 0; k < N_BULLETS; k = k + 1) begin
                                if (boss_hit_mask_pend[k])
                                    b_valid[k] <= 1'b0;
                            end
                            if ({4'd0, boss_hit_pend} >= boss_hp_r) begin
                                boss_hp_r          <= 8'd0;
                                boss_active_r      <= 1'b0;
                                boss_laser_state_r <= 2'd0;
                                boss_burst_left    <= 3'd0;
                                boss_drop_pending  <= 1'b1;
                                // Defeating the boss restores full HARD HP.
                                health             <= 4'd8;
                            end else begin
                                boss_hp_r <= boss_hp_r - boss_hit_pend;
                            end
                        end
                        if (boss_active_r) begin
                            // Slide horizontally, bouncing at the canvas edges.
                            if (boss_dir_r) begin
                                if (boss_left_r >= BOSS_MAX_LEFT) begin
                                    boss_dir_r <= 1'b0;
                                    boss_left_r <= BOSS_MAX_LEFT - BOSS_SPEED;
                                end else begin
                                    boss_left_r <= boss_left_r + BOSS_SPEED;
                                end
                            end else begin
                                if (boss_left_r <= BOSS_SPEED) begin
                                    boss_dir_r <= 1'b1;
                                    boss_left_r <= BOSS_SPEED;
                                end else begin
                                    boss_left_r <= boss_left_r - BOSS_SPEED;
                                end
                            end
                            // Laser cycle: idle -> charge (telegraph) -> fire -> cooldown.
                            case (boss_laser_state_r)
                                        2'd0: begin
                                    if (boss_laser_timer != 8'd0)
                                        boss_laser_timer <= boss_laser_timer - 8'd1;
                                    else begin
                                        boss_laser_left_r[0]  <= enemy_rand_left;
                                        boss_laser_right_r[0] <= enemy_rand_left + 9'd23;
                                        boss_laser_left_r[1]  <= rand_left_fn(lfsr[15:8]);
                                        boss_laser_right_r[1] <= rand_left_fn(lfsr[15:8]) + 9'd23;
                                        boss_laser_left_r[2]  <= rand_left_fn(lfsr[7:0] ^ lfsr[15:8]);
                                        boss_laser_right_r[2] <= rand_left_fn(lfsr[7:0] ^ lfsr[15:8]) + 9'd23;
                                        boss_laser_state_r <= 2'd1;
                                        boss_laser_timer   <= BOSS_LASER_CHARGE;
                                        boss_laser_hit     <= 1'b0;
                                    end
                                end
                                2'd1: begin
                                    if (boss_laser_timer != 8'd0)
                                        boss_laser_timer <= boss_laser_timer - 8'd1;
                                    else begin
                                        boss_laser_state_r <= 2'd2;
                                        boss_laser_timer   <= BOSS_LASER_FIRE;
                                    end
                                end
                                default: begin
                                    if (boss_laser_timer != 8'd0)
                                        boss_laser_timer <= boss_laser_timer - 8'd1;
                                    else begin
                                        boss_laser_state_r <= 2'd0;
                                        boss_laser_timer   <= BOSS_LASER_COOL;
                                    end
                                end
                            endcase
                            if (boss_laser_dmg_now)
                                boss_laser_hit <= 1'b1;
                            // Random-lane triple-bolt burst.
                            if (boss_burst_cool != 8'd0)
                                boss_burst_cool <= boss_burst_cool - 8'd1;
                            if (boss_burst_left == 3'd0) begin
                                if (boss_burst_cool == 8'd0) begin
                                    boss_burst_left  <= 3'd3;
                                    boss_burst_x     <= enemy_rand_left;
                                    boss_burst_timer <= 4'd0;
                                    boss_burst_cool  <= BOSS_BURST_COOL;
                                end
                            end else if (boss_burst_timer != 4'd0) begin
                                boss_burst_timer <= boss_burst_timer - 4'd1;
                            end else if (boss_burst_fire_now) begin
                                eb_valid[eb_free_slots[0]]  <= 1'b1;
                                eb_left[eb_free_slots[0]]   <= boss_burst_x;
                                eb_right[eb_free_slots[0]]  <= boss_burst_x + 9'd15;
                                eb_top[eb_free_slots[0]]    <= BOSS_BOTTOM + 9'd1;
                                eb_bottom[eb_free_slots[0]] <= BOSS_BOTTOM + 9'd16;
                                boss_burst_left  <= boss_burst_left - 3'd1;
                                boss_burst_timer <= 4'd10;
                            end
                        end
                    end else begin
                        boss_active_r      <= 1'b0;
                        boss_laser_state_r <= 2'd0;
                    end

                    // Player laser and darts clear normal enemies along their paths.
                    if (field_kill_count != 4'd0) begin
                        for (k = 0; k < N_ENEMIES; k = k + 1) begin
                            if (field_kill_mask[k])
                                e_valid[k] <= 1'b0;
                        end
                        if (field_score_sum >= {1'b0, MAX_SCORE}) begin
                            score <= MAX_SCORE;
                            state <= ST_VICTORY;
                        end else
                            score <= field_score_sum[9:0];
                    end
                    // Darts: pipeline target selection (A), movement/contact (B)
                    // and pending-hit application (C, combinationally above).
                    for (k = 0; k < N_DARTS; k = k + 1) begin
                        if (dart_target_found[k]) begin
                            dart_tgt_valid[k] <= 1'b1;
                            dart_tgt_slot[k]  <= dart_target_idx[k];
                            dart_tgt_x[k]     <= e_left[dart_target_idx[k]] + 9'd16;
                            dart_tgt_y[k]     <= e_top[dart_target_idx[k]] + 9'd16;
                        end else begin
                            dart_tgt_valid[k] <= 1'b0;
                        end
                        if (k < dart_count) begin
                            dart_x[k]        <= dart_nx[k];
                            dart_y[k]        <= dart_ny[k];
                            dart_dir[k]      <= dart_ndir[k];
                            dart_hit_pend[k] <= dart_hit_now[k];
                            dart_hit_slot[k] <= dart_tgt_slot[k];
                        end else begin
                            dart_hit_pend[k] <= 1'b0;
                        end
                    end

                    // Damage in this tick: escaped enemies, boss laser, boss body.
                    if (hard_mode && (step_damage != 5'd0) &&
                        !boss_kill_now && !field_victory_now) begin
                        shield_count <= step_shield_after;
                        if (step_dmg_to_hp >= {1'b0, health}) begin
                            health  <= 4'd0;
                            state   <= ST_GAME_OVER;
                            p_valid <= 1'b0;
                        end else begin
                            health <= health - step_dmg_to_hp[3:0];
                        end
                    end

                    // Spawn timer. If every enemy slot is busy (or 4 enemies are
                    // alive during a boss fight), keep timer at 0 and retry.
                    if (spawn_timer == 8'd0) begin
                        if (enemy_slot_found && (!boss_active_r || (enemy_active_count < 4))) begin
                            e_valid[enemy_free_slot]  <= 1'b1;
                            e_left[enemy_free_slot]   <= enemy_rand_left;
                            e_right[enemy_free_slot]  <= enemy_rand_left + 9'd31;
                            e_top[enemy_free_slot]    <= 9'd0;
                            e_bottom[enemy_free_slot] <= 9'd31;
                            spawn_timer <= boss_active_r ? (spawn_interval(score) << 1)
                                                         : spawn_interval(score);
                        end
                    end else begin
                        spawn_timer <= spawn_timer - 8'd1;
                    end
                end else if (state == ST_VICTORY) begin
                    // Hold VICTORY! until Enter (or BTNU) clicks once. The
                    // next game then starts from a clean START screen.
                    if (start_button) begin
                        state          <= ST_START;
                        score          <= 10'd0;
                        health         <= 4'd8;
                        shield_count   <= 4'd0;
                        invincible_timer_r <= 9'd0;
                        p_valid        <= 1'b1;
                        p_left         <= PLAYER_START_X;
                        p_right        <= PLAYER_START_X + 9'd31;
                        p_top          <= PLAYER_TOP;
                        p_bottom       <= CANVAS_BOTTOM;
                        boss_active_r  <= 1'b0;
                        boss_hp_r      <= 8'd0;
                        boss_laser_state_r <= 2'd0;
                        boss_drop_pending <= 1'b0;
                        helper_level   <= 3'd0;
                        helper_cooldown<= 4'd0;
                        multi_level    <= 3'd0;
                        rapid_level    <= 3'd0;
                        laser_level_r  <= 3'd0;
                        dart_count     <= 3'd0;
                        for (k = 0; k < N_ENEMIES; k = k + 1)
                            e_valid[k] <= 1'b0;
                        for (k = 0; k < N_BULLETS; k = k + 1)
                            b_valid[k] <= 1'b0;
                        for (k = 0; k < N_EBULLETS; k = k + 1)
                            eb_valid[k] <= 1'b0;
                        for (k = 0; k < N_POWERUPS; k = k + 1)
                            pu_valid[k] <= 1'b0;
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
                        score         <= 10'd0;
                        health        <= 4'd8;
                        shield_count  <= 4'd0;
                        invincible_timer_r <= 9'd0;
                        anim_tick     <= 5'd0;
                        lfsr          <= 16'hACE1;
                        spawn_timer   <= 8'd20;
                        fire_cooldown <= 3'd0;
                        efire_timer   <= 8'd0;
                        helper_cooldown <= 4'd0;
                        next_drop_score <= 10'd10;
                        next_boss_score <= 10'd50;
                        boss_drop_pending <= 1'b0;
                        field_kill_pend <= {N_ENEMIES{1'b0}};
                        multi_level   <= 3'd0;
                        rapid_level   <= 3'd0;
                        helper_level  <= 3'd0;
        laser_level_r <= 3'd0;
                        dart_count    <= 3'd0;
                        boss_active_r <= 1'b0;
                        boss_hp_r     <= 8'd0;
                        boss_left_r   <= BOSS_START_LEFT;
                        boss_dir_r    <= 1'b1;
                        boss_laser_state_r <= 2'd0;
                        boss_laser_timer   <= 8'd0;
                        boss_laser_left_r[0]  <= 9'd0;
                        boss_laser_left_r[1]  <= 9'd0;
                        boss_laser_left_r[2]  <= 9'd0;
                        boss_laser_right_r[0] <= 9'd23;
                        boss_laser_right_r[1] <= 9'd23;
                        boss_laser_right_r[2] <= 9'd23;
                        boss_laser_hit     <= 1'b0;
                        boss_burst_cool    <= 8'd0;
                        boss_burst_left    <= 3'd0;
                        boss_burst_timer   <= 4'd0;
                        boss_burst_x       <= 9'd0;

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
                            pu_type[k]   <= 3'd0;
                        end
                        for (k = 0; k < N_DARTS; k = k + 1) begin
                            dart_x[k]   <= 9'd60 + k * 9'd80;
                            dart_y[k]   <= 9'd80 + k * 9'd40;
                            dart_dir[k] <= 1'b1;
                            dart_tgt_x[k]     <= 9'd0;
                            dart_tgt_y[k]     <= 9'd0;
                            dart_tgt_slot[k]  <= 3'd0;
                            dart_tgt_valid[k] <= 1'b0;
                            dart_hit_pend[k]  <= 1'b0;
                            dart_hit_slot[k]  <= 3'd0;
                        end
                        // HARD mode starts with one random power-up drop.
                        if (hard_mode) begin
                            pu_valid[0]  <= 1'b1;
                            pu_left[0]   <= enemy_rand_left;
                            pu_right[0]  <= enemy_rand_left + 9'd15;
                            pu_top[0]    <= 9'd0;
                            pu_bottom[0] <= 9'd15;
        pu_type[0]   <= drop_type_fn(lfsr[2:0], 1'b0);
                        end
                    end
                end
            end
        end
    end

endmodule
