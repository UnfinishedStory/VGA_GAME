`timescale 1ns / 1ps
// =============================================================================
// canvas_writer.v
// -----------------------------------------------------------------------------
// Frame compositor: clears/builds the off-screen 400x300 canvas in VRAM during
// the 66-line vertical blanking interval (~1.377 ms at 100 MHz = ~137,760 clocks).
//
// Macro passes, from lowest to highest priority:
//   1. Background tile ROM: writes EVERY canvas pixel (all opaque) and clears the
//      enemy owner mask and player mask.  This is also the frame clear; no extra
//      clear pass is needed, which is what makes the full frame fit in blanking.
//   2. Enemies  : alpha=1 pixels overwrite canvas and write {owner[2:0], valid=1}
//                  into the per-pixel enemy coverage RAM.
//   3. Boss     : one 32x32 sprite drawn above enemies (fixed position).
//   4. Power-ups : alpha=1 pixels overwrite canvas (16x16 badges).
//   5. Player   : alpha=1 pixels overwrite canvas and set a bit in the player
//                  coverage RAM. If an opaque player pixel reads a valid enemy
//                  owner from the enemy mask, hit_player is set.
//   6. Helper   : wingman sprite drawn above the player (player ROM reused).
//   7. Darts    : up to 4 small seeker sprites.
//   8. Bullets  : alpha=1 pixels overwrite canvas. If an opaque bullet pixel
//                  reads a valid enemy owner, hit_bullets[slot]=1 and the first
//                  such owner is recorded in hit_owners[slot].
//   7. Enemy bullets: alpha=1 pixels overwrite canvas. If an opaque enemy-bullet
//                  pixel reads the player coverage mask, hit_player is set so a
//                  single hit ends the game.
//
// This is pixel-level collision: both sprites must have alpha=1 at the VERY SAME
// canvas coordinate of the same snapshot.  Transparent pixels in either sprite
// can never produce a hit.  Enemies are rendered before player/bullets, so their
// coverage mask is valid when those passes read it.
//
// Streaming pipeline
// ------------------
// Each ROM and the owner mask have one-clock synchronous read.  We issue one
// pixel address per clock and write the previous pixel while the next is read.
// After the last address is issued, two quiet clocks drain the pipeline and let
// the last pixel write complete.  Worst case work:
// game_top draws the expanded boss in the HUD, leaving the writer boss pass
// idle.  With that descriptor inactive and both helpers visible:
//   120000 background + 8*1024 enemy + 2*256 power-up + 1024 player
//   + 2*1024 helper + 4*256 dart + 8*256 bullet + 6*256 enemy bullet
//   = 136384 issues; the measured figure (including pipeline drain) is 136,402,
// leaving 1,358 clocks of blanking margin.  If every enemy/bullet slot is invalid
// the scanner skips it in one clock.
//
// Collision results are held stable after done until the next start; game_top
// captures them on done and the FSM consumes them before the following tick.
// start is only accepted while idle.  The writer MUST only be started at the
// beginning of vertical blanking, with the live descriptors frozen until done.
// =============================================================================
module canvas_writer #(
    parameter integer N_ENEMIES = 8,
    parameter integer N_BULLETS = 4,
    parameter integer N_EBULLETS = 4,
    parameter integer N_POWERUPS = 2,
    parameter integer N_DARTS = 4,
    parameter integer N_HELPERS = 2
) (
    input  wire                         clk,
    input  wire                         rst,
    input  wire                         start,

    // Object snapshots (from the FSM's live descriptors, frozen during a render)
    input  wire [39:0]                  bg_desc,
    input  wire [39:0]                  player_desc,
    input  wire [N_ENEMIES*40-1:0]      enemies_desc,
    input  wire [N_BULLETS*40-1:0]      bullets_desc,
    input  wire [N_EBULLETS*40-1:0]     ebullets_desc,
    input  wire [N_POWERUPS*40-1:0]     powerups_desc,
    input  wire [N_POWERUPS*3-1:0]      powerup_types,
    input  wire [N_HELPERS*40-1:0]      helpers_desc,
    input  wire [39:0]                  boss_desc,
    input  wire [N_DARTS*40-1:0]        darts_desc,

    // Synchronous sprite ROM read ports (one-clock latency)
    output wire [12:0]                  bg_rom_addr,
    input  wire [15:0]                  bg_rom_data,
    output wire [10:0]                  enemy_rom_addr,
    input  wire [15:0]                  enemy_rom_data,
    output wire [10:0]                  player_rom_addr,
    input  wire [15:0]                  player_rom_data,
    output wire [8:0]                   bullet_rom_addr,
    input  wire [15:0]                  bullet_rom_data,
    output wire [8:0]                   ebullet_rom_addr,
    input  wire [15:0]                  ebullet_rom_data,
    output wire [11:0]                  powerup_rom_addr,
    input  wire [15:0]                  powerup_rom_data,
    output wire [10:0]                  boss_rom_addr,
    input  wire [15:0]                  boss_rom_data,
    output wire [8:0]                   dart_rom_addr,
    input  wire [15:0]                  dart_rom_data,

    // Canvas BRAM write port (12-bit RGB444)
    output wire                         canvas_we,
    output wire [16:0]                  canvas_waddr,
    output wire [11:0]                  canvas_wdata,

    // Enemy owner mask RAM: {valid, enemy_id[2:0]}
    output wire                         mask_re,
    output wire [16:0]                  mask_raddr,
    input  wire [3:0]                   mask_rdata,
    output wire                         mask_we,
    output wire [16:0]                  mask_waddr,
    output wire [3:0]                   mask_wdata,

    // Player coverage mask RAM (1 bit per pixel, written by the player pass)
    output wire                         pmask_re,
    output wire [16:0]                  pmask_raddr,
    input  wire                         pmask_rdata,
    output wire                         pmask_we,
    output wire [16:0]                  pmask_waddr,
    output wire                         pmask_wdata,

    // Status and collision results
    output reg                          busy,
    output reg                          done,
    output reg                          hit_player,
    output reg  [N_BULLETS-1:0]         hit_bullets,
    output reg  [N_BULLETS*3-1:0]       hit_owners,
    output reg  [N_ENEMIES-1:0]         hit_enemies,
    output reg  [N_EBULLETS-1:0]        hit_ebullets
);

    // -------------------------------------------------------------------------
    // State and counter declarations
    // -------------------------------------------------------------------------
    localparam [3:0] S_IDLE    = 4'd0;
    localparam [3:0] S_BG      = 4'd1;
    localparam [3:0] S_ENEMY   = 4'd2;
    localparam [3:0] S_BOSS    = 4'd8;
    localparam [3:0] S_POWERUP = 4'd6;
    localparam [3:0] S_PLAYER  = 4'd3;
    localparam [3:0] S_HELPER  = 4'd7;
    localparam [3:0] S_DART    = 4'd9;
    localparam [3:0] S_BULLET  = 4'd4;
    localparam [3:0] S_EBULLET = 4'd5;

    localparam [3:0] K_BG      = 4'd0;
    localparam [3:0] K_ENEMY   = 4'd1;
    localparam [3:0] K_PLAYER  = 4'd2;
    localparam [3:0] K_BULLET  = 4'd3;
    localparam [3:0] K_EBULLET = 4'd4;
    localparam [3:0] K_POWERUP = 4'd5;
    localparam [3:0] K_HELPER  = 4'd6;
    localparam [3:0] K_BOSS    = 4'd7;
    localparam [3:0] K_DART    = 4'd8;

    localparam [16:0] CANVAS_PIXELS = 17'd120000;

    reg [3:0]  state;
    reg        work_done;

    // Background scan counters (tile address uses low six bits of x/y).
    reg [8:0]  bg_x, bg_y;
    reg [16:0] bg_px;

    // Enemy scan: up to 8 slots, each 32x32 with 5-bit x/y offsets.
    reg [3:0]  e_slot;
    reg [4:0]  e_ox, e_oy;

    // Player scan: one 32x32 sprite.
    reg [4:0]  p_ox, p_oy;

    // Bullet scan: up to 4 slots, each 16x16 with 4-bit x/y offsets.
    reg [2:0]  b_slot;
    reg [3:0]  b_ox, b_oy;

    // Enemy-bullet scan: up to 4 slots, each 16x16 with 4-bit x/y offsets.
    reg [2:0]  eb_slot;
    reg [3:0]  eb_ox, eb_oy;

    // Power-up scan: up to 2 slots, each 16x16 with 4-bit offsets.
    reg [2:0]  pu_slot;
    reg [3:0]  pu_ox, pu_oy;

    // Helper scan: up to N_HELPERS 32x32 sprites using the player ROM.
    reg [2:0]  h_slot;
    reg [4:0]  h_ox, h_oy;

    // Boss scan: one 32x32 sprite.
    reg [4:0]  boss_ox, boss_oy;

    // Dart scan: up to 4 slots, each 16x16.
    reg [2:0]  d_slot;
    reg [3:0]  d_ox, d_oy;

    // One-stage read pipeline metadata (aligned with ROM / mask output data).
    reg        pipe_valid;
    reg [3:0]  pipe_kind;
    reg [16:0] pipe_waddr;
    reg [2:0]  pipe_slot;

    // -------------------------------------------------------------------------
    // Descriptor field extraction (combinational)
    // Layout: {prio[1:0], sign, valid, right[8:0], bottom[8:0], top[8:0], left[8:0]}
    // -------------------------------------------------------------------------
    wire        bg_sign     = bg_desc[37];
    wire        bg_valid    = bg_desc[36];

    wire [8:0]  p_left      = player_desc[8:0];
    wire [8:0]  p_top       = player_desc[17:9];
    wire        p_valid     = player_desc[36];
    wire        p_sign      = player_desc[37];

    reg [39:0]  e_desc;
    reg [39:0]  b_desc;
    reg [39:0]  eb_desc;
    reg [39:0]  pu_desc;
    reg [39:0]  d_desc;
    always @(*) begin
        if (e_slot < N_ENEMIES)
            e_desc = enemies_desc[e_slot*40 +: 40];
        else
            e_desc = 40'd0;
        if (b_slot < N_BULLETS)
            b_desc = bullets_desc[b_slot*40 +: 40];
        else
            b_desc = 40'd0;
        if (eb_slot < N_EBULLETS)
            eb_desc = ebullets_desc[eb_slot*40 +: 40];
        else
            eb_desc = 40'd0;
        if (pu_slot < N_POWERUPS)
            pu_desc = powerups_desc[pu_slot*40 +: 40];
        else
            pu_desc = 40'd0;
        if (d_slot < N_DARTS)
            d_desc = darts_desc[d_slot*40 +: 40];
        else
            d_desc = 40'd0;
    end

    wire [8:0]  e_left      = e_desc[8:0];
    wire [8:0]  e_top       = e_desc[17:9];
    wire        e_valid     = e_desc[36];
    wire        e_sign      = e_desc[37];

    wire [8:0]  b_left      = b_desc[8:0];
    wire [8:0]  b_top       = b_desc[17:9];
    wire        b_valid     = b_desc[36];
    wire        b_sign      = b_desc[37];

    wire [8:0]  eb_left     = eb_desc[8:0];
    wire [8:0]  eb_top      = eb_desc[17:9];
    wire        eb_valid    = eb_desc[36];
    wire        eb_sign     = eb_desc[37];

    wire [8:0]  pu_left     = pu_desc[8:0];
    wire [8:0]  pu_top      = pu_desc[17:9];
    wire        pu_valid    = pu_desc[36];
    wire        pu_sign     = pu_desc[37];
    wire [2:0]  pu_type     = (pu_slot < N_POWERUPS) ?
                              powerup_types[pu_slot*3 +: 3] : 3'd0;

    reg [39:0]  h_desc;
    always @(*) begin
        if (h_slot < N_HELPERS)
            h_desc = helpers_desc[h_slot*40 +: 40];
        else
            h_desc = 40'd0;
    end
    wire [8:0]  h_left      = h_desc[8:0];
    wire [8:0]  h_top       = h_desc[17:9];
    wire        h_valid     = h_desc[36];
    wire        h_sign      = h_desc[37];

    wire [8:0]  boss_left   = boss_desc[8:0];
    wire [8:0]  boss_top    = boss_desc[17:9];
    wire        boss_valid  = boss_desc[36];
    wire        boss_sign   = boss_desc[37];

    wire [8:0]  d_left      = d_desc[8:0];
    wire [8:0]  d_top       = d_desc[17:9];
    wire        d_valid     = d_desc[36];
    wire        d_sign      = d_desc[37];

    // y * 400 = y * 256 + y * 128 + y * 16 (17 bits holds 0..119999).
    function [17:0] row_base;
        input [8:0] y;
        reg [17:0] y_ext;
        begin
            y_ext = {9'd0, y};
            row_base = (y_ext << 8) + (y_ext << 7) + (y_ext << 4);
        end
    endfunction

    wire [17:0] e_obj_base  = row_base(e_top) + {9'd0, e_left};
    wire [17:0] p_obj_base  = row_base(p_top) + {9'd0, p_left};
    wire [17:0] b_obj_base  = row_base(b_top) + {9'd0, b_left};
    wire [17:0] eb_obj_base = row_base(eb_top) + {9'd0, eb_left};
    wire [17:0] pu_obj_base = row_base(pu_top) + {9'd0, pu_left};
    wire [17:0] h_obj_base  = row_base(h_top) + {9'd0, h_left};
    wire [17:0] e_pix_full  = e_obj_base + row_base({4'd0, e_oy}) + {9'd0, e_ox};
    wire [17:0] p_pix_full  = p_obj_base + row_base({4'd0, p_oy}) + {9'd0, p_ox};
    wire [17:0] b_pix_full  = b_obj_base + row_base({5'd0, b_oy}) + {5'd0, b_ox};
    wire [17:0] eb_pix_full = eb_obj_base + row_base({5'd0, eb_oy}) + {5'd0, eb_ox};
    wire [17:0] pu_pix_full = pu_obj_base + row_base({5'd0, pu_oy}) + {5'd0, pu_ox};
    wire [17:0] h_pix_full  = h_obj_base + row_base({4'd0, h_oy}) + {4'd0, h_ox};
    wire [17:0] boss_obj_base = row_base(boss_top) + {9'd0, boss_left};
    wire [17:0] d_obj_base    = row_base(d_top) + {9'd0, d_left};
    wire [17:0] boss_pix_full = boss_obj_base + row_base({4'd0, boss_oy}) + {9'd0, boss_ox};
    wire [17:0] d_pix_full    = d_obj_base + row_base({5'd0, d_oy}) + {5'd0, d_ox};

    // -------------------------------------------------------------------------
    // ROM address generation (combinational; address = {sign, y_offset, x_offset})
    // Background uses a 64x64 seamless tile repeated across the 400x300 canvas.
    // -------------------------------------------------------------------------
    assign bg_rom_addr     = {bg_sign, bg_y[5:0], bg_x[5:0]};
    assign enemy_rom_addr  = {e_sign, e_oy[4:0], e_ox[4:0]};
    assign bullet_rom_addr = {b_sign, b_oy[3:0], b_ox[3:0]};
    assign ebullet_rom_addr = {eb_sign, eb_oy[3:0], eb_ox[3:0]};
    assign powerup_rom_addr = {pu_type, pu_sign, pu_oy[3:0], pu_ox[3:0]};
    assign boss_rom_addr    = {boss_sign, boss_oy[4:0], boss_ox[4:0]};
    assign dart_rom_addr    = {d_sign, d_oy[3:0], d_ox[3:0]};
    // The helper reuses the player ROM's read port; the pass state selects
    // which sprite address is presented.
    assign player_rom_addr = (state == S_HELPER && !work_done && h_valid)
                           ? {h_sign, h_oy[4:0], h_ox[4:0]}
                           : {p_sign, p_oy[4:0], p_ox[4:0]};

    // -------------------------------------------------------------------------
    // Issue logic (combinational): exactly one pixel address per active clock.
    // -------------------------------------------------------------------------
    reg        issue_en;
    reg [3:0]  issue_kind;
    reg [16:0] issue_waddr;
    reg [2:0]  issue_slot;

    always @(*) begin
        issue_en    = 1'b0;
        issue_kind  = K_BG;
        issue_waddr = 17'd0;
        issue_slot  = 3'd0;
        case (state)
            S_BG: begin
                if (!work_done) begin
                    issue_en    = 1'b1;
                    issue_kind  = K_BG;
                    issue_waddr = bg_px;
                end
            end
            S_ENEMY: begin
                if (!work_done && e_valid) begin
                    issue_en    = 1'b1;
                    issue_kind  = K_ENEMY;
                    issue_waddr = e_pix_full[16:0];
                    issue_slot  = e_slot;
                end
            end
            S_BOSS: begin
                if (!work_done && boss_valid) begin
                    issue_en    = 1'b1;
                    issue_kind  = K_BOSS;
                    issue_waddr = boss_pix_full[16:0];
                end
            end
            S_PLAYER: begin
                if (!work_done && p_valid) begin
                    issue_en    = 1'b1;
                    issue_kind  = K_PLAYER;
                    issue_waddr = p_pix_full[16:0];
                    issue_slot  = 3'd0;
                end
            end
            S_BULLET: begin
                if (!work_done && b_valid) begin
                    issue_en    = 1'b1;
                    issue_kind  = K_BULLET;
                    issue_waddr = b_pix_full[16:0];
                    issue_slot  = b_slot;
                end
            end
            S_EBULLET: begin
                if (!work_done && eb_valid) begin
                    issue_en    = 1'b1;
                    issue_kind  = K_EBULLET;
                    issue_waddr = eb_pix_full[16:0];
                    issue_slot  = eb_slot;
                end
            end
            S_POWERUP: begin
                if (!work_done && pu_valid) begin
                    issue_en    = 1'b1;
                    issue_kind  = K_POWERUP;
                    issue_waddr = pu_pix_full[16:0];
                end
            end
            S_HELPER: begin
                if (!work_done && h_valid) begin
                    issue_en    = 1'b1;
                    issue_kind  = K_HELPER;
                    issue_waddr = h_pix_full[16:0];
                end
            end
            S_DART: begin
                if (!work_done && d_valid) begin
                    issue_en    = 1'b1;
                    issue_kind  = K_DART;
                    issue_waddr = d_pix_full[16:0];
                end
            end
            default: begin
                // IDLE or illegal state: no ROM issue.
            end
        endcase
    end

    // -------------------------------------------------------------------------
    // Read pipeline registers (sequential)
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            pipe_valid <= 1'b0;
            pipe_kind  <= K_BG;
            pipe_waddr <= 17'd0;
            pipe_slot  <= 3'd0;
        end else begin
            pipe_valid <= issue_en;
            if (issue_en) begin
                pipe_kind  <= issue_kind;
                pipe_waddr <= issue_waddr;
                pipe_slot  <= issue_slot;
            end
        end
    end

    // Mask read is synchronous, requested only while issuing player/bullet pixels.
    // Address/data therefore line up with the one-clock ROM data pipeline.
    // Keep the read address at zero outside those two passes.  Without this
    // isolation, the enemy-slot descriptor mux would also feed the mask BRAM's
    // read address and become an unnecessarily long timing path every cycle.
    wire mask_read_active = ((state == S_PLAYER) && !work_done && p_valid) ||
                            ((state == S_BULLET) && !work_done && b_valid);
    assign mask_re    = mask_read_active;
    assign mask_raddr = mask_read_active
                      ? ((state == S_PLAYER) ? p_pix_full[16:0] : b_pix_full[16:0])
                      : 17'd0;

    // Player mask read: requested only while issuing enemy-bullet pixels.
    wire pmask_read_active = (state == S_EBULLET) && !work_done && eb_valid;
    assign pmask_re       = pmask_read_active;
    assign pmask_raddr    = pmask_read_active ? eb_pix_full[16:0] : 17'd0;

    // -------------------------------------------------------------------------
    // Output pixel select and BRAM controls (combinational from pipeline data)
    // -------------------------------------------------------------------------
    reg [15:0] pipe_pixel;
    always @(*) begin
        case (pipe_kind)
            K_BG:     pipe_pixel = bg_rom_data;
            K_ENEMY:  pipe_pixel = enemy_rom_data;
            K_PLAYER: pipe_pixel = player_rom_data;
            K_BULLET: pipe_pixel = bullet_rom_data;
            K_EBULLET: pipe_pixel = ebullet_rom_data;
            K_POWERUP: pipe_pixel = powerup_rom_data;
            K_HELPER: pipe_pixel = player_rom_data;
            K_BOSS: pipe_pixel = boss_rom_data;
            K_DART: pipe_pixel = dart_rom_data;
            default:  pipe_pixel = 16'd0;
        endcase
    end

    wire        pipe_is_bg     = (pipe_kind == K_BG);
    wire        pipe_is_enemy  = (pipe_kind == K_ENEMY);
    wire        pipe_is_player = (pipe_kind == K_PLAYER);
    wire        pipe_is_bullet = (pipe_kind == K_BULLET);
    wire        pipe_is_ebullet = (pipe_kind == K_EBULLET);
    wire        pipe_is_powerup = (pipe_kind == K_POWERUP);
    wire        pipe_is_helper = (pipe_kind == K_HELPER);
    wire        pipe_is_boss = (pipe_kind == K_BOSS);
    wire        pipe_is_dart = (pipe_kind == K_DART);

    // Background is always opaque (invalid background descriptor fills black);
    // every other sprite is written only when alpha (bit 15) is one.
    wire        pipe_opaque = pipe_is_bg ? 1'b1 : pipe_pixel[15];
    wire [11:0] pipe_color  = pipe_is_bg
                            ? (bg_valid ? pipe_pixel[14:3] : 12'h000)
                            : pipe_pixel[14:3];

    assign canvas_we    = pipe_valid && pipe_opaque;
    assign canvas_waddr = pipe_waddr;
    assign canvas_wdata = pipe_color;

    // Clear owner mask on every background pixel, then set it for opaque enemies.
    assign mask_we      = pipe_valid && (pipe_is_bg || (pipe_is_enemy && pipe_pixel[15]));
    assign mask_waddr   = pipe_waddr;
    assign mask_wdata   = pipe_is_enemy ? {1'b1, pipe_slot} : 4'b0000;

    // Clear the player mask on every background pixel, then set it for opaque
    // player pixels.  The enemy-bullet pass reads it for pixel-exact hits.
    assign pmask_we     = pipe_valid &&
                          (pipe_is_bg || (pipe_is_player && pipe_pixel[15]));
    assign pmask_waddr  = pipe_waddr;
    assign pmask_wdata  = pipe_is_player;

    // -------------------------------------------------------------------------
    // Control FSM, scan counters and collision capture (sequential)
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            state        <= S_IDLE;
            busy         <= 1'b0;
            done         <= 1'b0;
            work_done    <= 1'b0;
            hit_player   <= 1'b0;
            hit_bullets  <= {N_BULLETS{1'b0}};
            hit_owners   <= {(N_BULLETS*3){1'b0}};
            hit_enemies  <= {N_ENEMIES{1'b0}};
            hit_ebullets <= {N_EBULLETS{1'b0}};
            bg_x         <= 9'd0;
            bg_y         <= 9'd0;
            bg_px        <= 17'd0;
            e_slot       <= 4'd0;
            e_ox         <= 5'd0;
            e_oy         <= 5'd0;
            p_ox         <= 5'd0;
            p_oy         <= 5'd0;
            b_slot       <= 3'd0;
            b_ox         <= 4'd0;
            b_oy         <= 4'd0;
            eb_slot      <= 3'd0;
            eb_ox        <= 4'd0;
            eb_oy        <= 4'd0;
            pu_slot      <= 3'd0;
            pu_ox        <= 4'd0;
            pu_oy        <= 4'd0;
            h_ox         <= 5'd0;
            h_oy         <= 5'd0;
            h_slot       <= 3'd0;
            boss_ox      <= 5'd0;
            boss_oy      <= 5'd0;
            d_slot       <= 3'd0;
            d_ox         <= 4'd0;
            d_oy         <= 4'd0;
        end else begin
            done <= 1'b0;   // one-clock pulse by default

            // Consume the pixel returned by last cycle's ROM/mask read.
            if (pipe_valid) begin
                if (pipe_is_player && pipe_pixel[15] && mask_rdata[3]) begin
                    hit_player <= 1'b1;
                    if (mask_rdata[2:0] < N_ENEMIES)
                        hit_enemies[mask_rdata[2:0]] <= 1'b1;
                end
                if (pipe_is_bullet && pipe_pixel[15] && mask_rdata[3]) begin
                    hit_bullets[pipe_slot] <= 1'b1;
                    // Keep the first colliding enemy as this bullet's owner.
                    if ((pipe_slot < N_BULLETS) && !hit_bullets[pipe_slot])
                        hit_owners[pipe_slot*3 +: 3] <= mask_rdata[2:0];
                end
                if (pipe_is_ebullet && pipe_pixel[15] && pmask_rdata) begin
                    hit_player <= 1'b1;
                    if (pipe_slot < N_EBULLETS)
                        hit_ebullets[pipe_slot] <= 1'b1;
                end
            end

            case (state)
                S_IDLE: begin
                    busy <= 1'b0;
                    if (start) begin
                        state       <= S_BG;
                        busy        <= 1'b1;
                        work_done   <= 1'b0;
                        hit_player  <= 1'b0;
                        hit_bullets <= {N_BULLETS{1'b0}};
                        hit_owners  <= {(N_BULLETS*3){1'b0}};
                        hit_enemies <= {N_ENEMIES{1'b0}};
                        hit_ebullets<= {N_EBULLETS{1'b0}};
                        bg_x        <= 9'd0;
                        bg_y        <= 9'd0;
                        bg_px       <= 17'd0;
                        e_slot      <= 4'd0;
                        e_ox        <= 5'd0;
                        e_oy        <= 5'd0;
                        p_ox        <= 5'd0;
                        p_oy        <= 5'd0;
                        b_slot      <= 3'd0;
                        b_ox        <= 4'd0;
                        b_oy        <= 4'd0;
                        eb_slot     <= 3'd0;
                        eb_ox       <= 4'd0;
                        eb_oy       <= 4'd0;
                        pu_slot     <= 3'd0;
                        pu_ox       <= 4'd0;
                        pu_oy       <= 4'd0;
                        h_ox        <= 5'd0;
                        h_oy        <= 5'd0;
                        h_slot      <= 3'd0;
                        boss_ox     <= 5'd0;
                        boss_oy     <= 5'd0;
                        d_slot      <= 3'd0;
                        d_ox        <= 4'd0;
                        d_oy        <= 4'd0;
                    end
                end

                // -------------------------------------------------------------
                // Background: 120000 consecutive pixels, x fastest.
                // -------------------------------------------------------------
                S_BG: begin
                    if (!work_done) begin
                        bg_px <= bg_px + 17'd1;
                        if (bg_x == 9'd399) begin
                            bg_x <= 9'd0;
                            if (bg_y == 9'd299) begin
                                work_done <= 1'b1;
                            end else begin
                                bg_y <= bg_y + 9'd1;
                            end
                        end else begin
                            bg_x <= bg_x + 9'd1;
                        end
                    end else if (!pipe_valid) begin
                        // All background pixels written and mask fully cleared.
                        state     <= S_ENEMY;
                        work_done <= 1'b0;
                        e_slot    <= 4'd0;
                        e_ox      <= 5'd0;
                        e_oy      <= 5'd0;
                    end
                end

                // -------------------------------------------------------------
                // Enemies: skip invalid slot in one clock; valid slot = 32x32.
                // -------------------------------------------------------------
                S_ENEMY: begin
                    if (!work_done) begin
                        if (!e_valid) begin
                            e_ox <= 5'd0;
                            e_oy <= 5'd0;
                            if (e_slot == (N_ENEMIES - 1))
                                work_done <= 1'b1;
                            else
                                e_slot <= e_slot + 4'd1;
                        end else begin
                            if (e_ox == 5'd31) begin
                                e_ox <= 5'd0;
                                if (e_oy == 5'd31) begin
                                    e_oy <= 5'd0;
                                    if (e_slot == (N_ENEMIES - 1))
                                        work_done <= 1'b1;
                                    else
                                        e_slot <= e_slot + 4'd1;
                                end else begin
                                    e_oy <= e_oy + 5'd1;
                                end
                            end else begin
                                e_ox <= e_ox + 5'd1;
                            end
                        end
                    end else if (!pipe_valid) begin
                        state     <= S_BOSS;
                        work_done <= 1'b0;
                        boss_ox   <= 5'd0;
                        boss_oy   <= 5'd0;
                    end
                end

                // -------------------------------------------------------------
                // Boss: one fixed 32x32 sprite, skipped when inactive.
                // -------------------------------------------------------------
                S_BOSS: begin
                    if (!work_done) begin
                        if (!boss_valid) begin
                            work_done <= 1'b1;
                        end else if (boss_ox == 5'd31) begin
                            boss_ox <= 5'd0;
                            if (boss_oy == 5'd31)
                                work_done <= 1'b1;
                            else
                                boss_oy <= boss_oy + 5'd1;
                        end else begin
                            boss_ox <= boss_ox + 5'd1;
                        end
                    end else if (!pipe_valid) begin
                        state     <= S_POWERUP;
                        work_done <= 1'b0;
                        pu_slot   <= 3'd0;
                        pu_ox     <= 4'd0;
                        pu_oy     <= 4'd0;
                    end
                end

                // -------------------------------------------------------------
                // Power-ups: skip invalid slot in one clock; valid = 16x16.
                // -------------------------------------------------------------
                S_POWERUP: begin
                    if (!work_done) begin
                        if (!pu_valid) begin
                            pu_ox <= 4'd0;
                            pu_oy <= 4'd0;
                            if (pu_slot == (N_POWERUPS - 1))
                                work_done <= 1'b1;
                            else
                                pu_slot <= pu_slot + 3'd1;
                        end else begin
                            if (pu_ox == 4'd15) begin
                                pu_ox <= 4'd0;
                                if (pu_oy == 4'd15) begin
                                    pu_oy <= 4'd0;
                                    if (pu_slot == (N_POWERUPS - 1))
                                        work_done <= 1'b1;
                                    else
                                        pu_slot <= pu_slot + 3'd1;
                                end else begin
                                    pu_oy <= pu_oy + 4'd1;
                                end
                            end else begin
                                pu_ox <= pu_ox + 4'd1;
                            end
                        end
                    end else if (!pipe_valid) begin
                        state     <= S_PLAYER;
                        work_done <= 1'b0;
                        p_ox      <= 5'd0;
                        p_oy      <= 5'd0;
                    end
                end

                // -------------------------------------------------------------
                // Player: one 32x32 sprite, or an immediate skip when invalid.
                // -------------------------------------------------------------
                S_PLAYER: begin
                    if (!work_done) begin
                        if (!p_valid) begin
                            work_done <= 1'b1;
                        end else if (p_ox == 5'd31) begin
                            p_ox <= 5'd0;
                            if (p_oy == 5'd31)
                                work_done <= 1'b1;
                            else
                                p_oy <= p_oy + 5'd1;
                        end else begin
                            p_ox <= p_ox + 5'd1;
                        end
                    end else if (!pipe_valid) begin
                        state     <= S_HELPER;
                        work_done <= 1'b0;
                        h_slot    <= 3'd0;
                        h_ox      <= 5'd0;
                        h_oy      <= 5'd0;
                    end
                end

                // -------------------------------------------------------------
                // Helpers: up to N_HELPERS 32x32 sprites using the player ROM.
                // -------------------------------------------------------------
                S_HELPER: begin
                    if (!work_done) begin
                        if (!h_valid) begin
                            h_ox <= 5'd0;
                            h_oy <= 5'd0;
                            if (h_slot == (N_HELPERS - 1))
                                work_done <= 1'b1;
                            else
                                h_slot <= h_slot + 3'd1;
                        end else if (h_ox == 5'd31) begin
                            h_ox <= 5'd0;
                            if (h_oy == 5'd31) begin
                                h_oy <= 5'd0;
                                if (h_slot == (N_HELPERS - 1))
                                    work_done <= 1'b1;
                                else
                                    h_slot <= h_slot + 3'd1;
                            end else begin
                                h_oy <= h_oy + 5'd1;
                            end
                        end else begin
                            h_ox <= h_ox + 5'd1;
                        end
                    end else if (!pipe_valid) begin
                        state     <= S_DART;
                        work_done <= 1'b0;
                        d_slot    <= 3'd0;
                        d_ox      <= 4'd0;
                        d_oy      <= 4'd0;
                    end
                end

                // -------------------------------------------------------------
                // Darts: skip invalid slot in one clock; valid = 16x16.
                // -------------------------------------------------------------
                S_DART: begin
                    if (!work_done) begin
                        if (!d_valid) begin
                            d_ox <= 4'd0;
                            d_oy <= 4'd0;
                            if (d_slot == (N_DARTS - 1))
                                work_done <= 1'b1;
                            else
                                d_slot <= d_slot + 3'd1;
                        end else begin
                            if (d_ox == 4'd15) begin
                                d_ox <= 4'd0;
                                if (d_oy == 4'd15) begin
                                    d_oy <= 4'd0;
                                    if (d_slot == (N_DARTS - 1))
                                        work_done <= 1'b1;
                                    else
                                        d_slot <= d_slot + 3'd1;
                                end else begin
                                    d_oy <= d_oy + 4'd1;
                                end
                            end else begin
                                d_ox <= d_ox + 4'd1;
                            end
                        end
                    end else if (!pipe_valid) begin
                        state     <= S_BULLET;
                        work_done <= 1'b0;
                        b_slot    <= 3'd0;
                        b_ox      <= 4'd0;
                        b_oy      <= 4'd0;
                    end
                end

                // -------------------------------------------------------------
                // Bullets: skip invalid slot in one clock; valid slot = 16x16.
                // -------------------------------------------------------------
                S_BULLET: begin
                    if (!work_done) begin
                        if (!b_valid) begin
                            b_ox <= 4'd0;
                            b_oy <= 4'd0;
                            if (b_slot == (N_BULLETS - 1))
                                work_done <= 1'b1;
                            else
                                b_slot <= b_slot + 3'd1;
                        end else begin
                            if (b_ox == 4'd15) begin
                                b_ox <= 4'd0;
                                if (b_oy == 4'd15) begin
                                    b_oy <= 4'd0;
                                    if (b_slot == (N_BULLETS - 1))
                                        work_done <= 1'b1;
                                    else
                                        b_slot <= b_slot + 3'd1;
                                end else begin
                                    b_oy <= b_oy + 4'd1;
                                end
                            end else begin
                                b_ox <= b_ox + 4'd1;
                            end
                        end
                    end else if (!pipe_valid) begin
                        state     <= S_EBULLET;
                        work_done <= 1'b0;
                        eb_slot   <= 3'd0;
                        eb_ox     <= 4'd0;
                        eb_oy     <= 4'd0;
                    end
                end

                // -------------------------------------------------------------
                // Enemy bullets: skip invalid slot in one clock; valid = 16x16.
                // -------------------------------------------------------------
                S_EBULLET: begin
                    if (!work_done) begin
                        if (!eb_valid) begin
                            eb_ox <= 4'd0;
                            eb_oy <= 4'd0;
                            if (eb_slot == (N_EBULLETS - 1))
                                work_done <= 1'b1;
                            else
                                eb_slot <= eb_slot + 3'd1;
                        end else begin
                            if (eb_ox == 4'd15) begin
                                eb_ox <= 4'd0;
                                if (eb_oy == 4'd15) begin
                                    eb_oy <= 4'd0;
                                    if (eb_slot == (N_EBULLETS - 1))
                                        work_done <= 1'b1;
                                    else
                                        eb_slot <= eb_slot + 3'd1;
                                end else begin
                                    eb_oy <= eb_oy + 4'd1;
                                end
                            end else begin
                                eb_ox <= eb_ox + 4'd1;
                            end
                        end
                    end else if (!pipe_valid) begin
                        // Pipeline is empty: the final pixel has been written and
                        // all collision flags are final. Hold them until next start.
                        state <= S_IDLE;
                        busy  <= 1'b0;
                        done  <= 1'b1;
                    end
                end

                default: begin
                    state <= S_IDLE;
                    busy  <= 1'b0;
                end
            endcase
        end
    end

endmodule
