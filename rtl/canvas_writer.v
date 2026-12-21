`timescale 1ns / 1ps
// =============================================================================
// canvas_writer.v
// -----------------------------------------------------------------------------
// Frame compositor: clears/builds the off-screen 400x300 canvas in VRAM during
// the 66-line vertical blanking interval (~1.377 ms at 100 MHz = ~137,760 clocks).
//
// Macro passes, from lowest to highest priority:
//   1. Background tile ROM: writes EVERY canvas pixel (all opaque) and clears the
//      enemy owner mask.  This is also the frame clear; no extra clear pass is
//      needed, which is what makes the full frame fit in vertical blanking.
//   2. Enemies  : alpha=1 pixels overwrite canvas and write {owner[2:0], valid=1}
//                  into the per-pixel enemy coverage RAM.
//   3. Player   : alpha=1 pixels overwrite canvas. If an opaque player pixel
//                  reads a valid enemy owner from the mask, hit_player is set.
//   4. Bullets  : alpha=1 pixels overwrite canvas. If an opaque bullet pixel
//                  reads a valid enemy owner, hit_bullets[slot]=1 and the first
//                  such owner is recorded in hit_owners[slot].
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
//   120000 background + 8*1024 enemy + 1024 player + 4*256 bullet = 130240 issues
// plus <= ~20 drain/scan clocks.  The measured figure is asserted in the testbench
// and is far below 137,760 clocks.  If every enemy/bullet slot is invalid the
// scanner skips it in one clock.
//
// Collision results are held stable after done until the next start; game_top
// captures them on done and the FSM consumes them before the following tick.
// start is only accepted while idle.  The writer MUST only be started at the
// beginning of vertical blanking, with the live descriptors frozen until done.
// =============================================================================
module canvas_writer #(
    parameter integer N_ENEMIES = 8,
    parameter integer N_BULLETS = 4
) (
    input  wire                         clk,
    input  wire                         rst,
    input  wire                         start,

    // Object snapshots (from the FSM's live descriptors, frozen during a render)
    input  wire [39:0]                  bg_desc,
    input  wire [39:0]                  player_desc,
    input  wire [N_ENEMIES*40-1:0]      enemies_desc,
    input  wire [N_BULLETS*40-1:0]      bullets_desc,

    // Synchronous sprite ROM read ports (one-clock latency)
    output wire [12:0]                  bg_rom_addr,
    input  wire [15:0]                  bg_rom_data,
    output wire [10:0]                  enemy_rom_addr,
    input  wire [15:0]                  enemy_rom_data,
    output wire [10:0]                  player_rom_addr,
    input  wire [15:0]                  player_rom_data,
    output wire [8:0]                   bullet_rom_addr,
    input  wire [15:0]                  bullet_rom_data,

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

    // Status and collision results
    output reg                          busy,
    output reg                          done,
    output reg                          hit_player,
    output reg  [N_BULLETS-1:0]         hit_bullets,
    output reg  [N_BULLETS*3-1:0]       hit_owners
);

    // -------------------------------------------------------------------------
    // State and counter declarations
    // -------------------------------------------------------------------------
    localparam [2:0] S_IDLE   = 3'd0;
    localparam [2:0] S_BG     = 3'd1;
    localparam [2:0] S_ENEMY  = 3'd2;
    localparam [2:0] S_PLAYER = 3'd3;
    localparam [2:0] S_BULLET = 3'd4;

    localparam [1:0] K_BG     = 2'd0;
    localparam [1:0] K_ENEMY  = 2'd1;
    localparam [1:0] K_PLAYER = 2'd2;
    localparam [1:0] K_BULLET = 2'd3;

    localparam [16:0] CANVAS_PIXELS = 17'd120000;

    reg [2:0]  state;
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

    // One-stage read pipeline metadata (aligned with ROM / mask output data).
    reg        pipe_valid;
    reg [1:0]  pipe_kind;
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
    always @(*) begin
        if (e_slot < N_ENEMIES)
            e_desc = enemies_desc[e_slot*40 +: 40];
        else
            e_desc = 40'd0;
        if (b_slot < N_BULLETS)
            b_desc = bullets_desc[b_slot*40 +: 40];
        else
            b_desc = 40'd0;
    end

    wire [8:0]  e_left      = e_desc[8:0];
    wire [8:0]  e_top       = e_desc[17:9];
    wire        e_valid     = e_desc[36];
    wire        e_sign      = e_desc[37];

    wire [8:0]  b_left      = b_desc[8:0];
    wire [8:0]  b_top       = b_desc[17:9];
    wire        b_valid     = b_desc[36];
    wire        b_sign      = b_desc[37];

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
    wire [17:0] e_pix_full  = e_obj_base + row_base({4'd0, e_oy}) + {9'd0, e_ox};
    wire [17:0] p_pix_full  = p_obj_base + row_base({4'd0, p_oy}) + {9'd0, p_ox};
    wire [17:0] b_pix_full  = b_obj_base + row_base({5'd0, b_oy}) + {5'd0, b_ox};

    // -------------------------------------------------------------------------
    // ROM address generation (combinational; address = {sign, y_offset, x_offset})
    // Background uses a 64x64 seamless tile repeated across the 400x300 canvas.
    // -------------------------------------------------------------------------
    assign bg_rom_addr     = {bg_sign, bg_y[5:0], bg_x[5:0]};
    assign enemy_rom_addr  = {e_sign, e_oy[4:0], e_ox[4:0]};
    assign player_rom_addr = {p_sign, p_oy[4:0], p_ox[4:0]};
    assign bullet_rom_addr = {b_sign, b_oy[3:0], b_ox[3:0]};

    // -------------------------------------------------------------------------
    // Issue logic (combinational): exactly one pixel address per active clock.
    // -------------------------------------------------------------------------
    reg        issue_en;
    reg [1:0]  issue_kind;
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
                    issue_slot  = {1'b0, b_slot[1:0]};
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
            default:  pipe_pixel = 16'd0;
        endcase
    end

    wire        pipe_is_bg     = (pipe_kind == K_BG);
    wire        pipe_is_enemy  = (pipe_kind == K_ENEMY);
    wire        pipe_is_player = (pipe_kind == K_PLAYER);
    wire        pipe_is_bullet = (pipe_kind == K_BULLET);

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
        end else begin
            done <= 1'b0;   // one-clock pulse by default

            // Consume the pixel returned by last cycle's ROM/mask read.
            if (pipe_valid) begin
                if (pipe_is_player && pipe_pixel[15] && mask_rdata[3])
                    hit_player <= 1'b1;
                if (pipe_is_bullet && pipe_pixel[15] && mask_rdata[3]) begin
                    hit_bullets[pipe_slot] <= 1'b1;
                    // Keep the first colliding enemy as this bullet's owner.
                    if ((pipe_slot < N_BULLETS) && !hit_bullets[pipe_slot])
                        hit_owners[pipe_slot*3 +: 3] <= mask_rdata[2:0];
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
