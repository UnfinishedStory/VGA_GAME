`timescale 1ns / 1ps
// =============================================================================
// hud_overlay.v -- combinational, screen-space HUD for VGA_GAME
// -----------------------------------------------------------------------------
// The HUD sits on the OUTPUT side of the VGA path.  It does not write the
// canvas, so the 136,402-cycle blanking write budget is unchanged.
//
// Visual layout (800x600 RGB444 output, 2x-scaled 5x7 font):
//   * top status bar:  SCORE nnn, HP n, SH n, MODE EASY / MODE HARD
//   * 4x-scaled moving boss sprite, boss health bar under the status bar,
//     3 boss laser telegraph/beam lanes and the player's thin laser beams
//   * main-menu Chinese title (32x32 glyphs scaled 2x)
//   * centered prompt banner:
//       START      : THUNDER FIGHTER / PRESS BTNU OR ENTER
//       GAME_OVER  : GAME OVER      / PRESS BTNU OR ENTER
//       PAUSED     : PAUSED  BTNC RESUME / ENTER TO MENU
//       VICTORY    : VICTORY!       / ENTER TO MENU
//
// A USER-DEFINED font covers the upper-case letters and decimal digits in the
// strings above.  The overlay is purely combinational so that screen_x/y,
// active_video and canvas_rdata remain pixel aligned.
// =============================================================================
module hud_overlay (
    input  wire [9:0]  screen_x,     // 0..799, aligned with active_video / rgb
    input  wire [9:0]  screen_y,     // 0..599
    input  wire [1:0]  game_state,   // 0 START, 1 PLAYING, 2 GAME_OVER
    input  wire        paused,       // 1 only while PLAYING
    input  wire [9:0]  score,        // 0..512, shown as zero-padded decimal
    input  wire [3:0]  health,       // 0..8 HP, shown in HARD mode
    input  wire [3:0]  shield_count, // stacked shields
    input  wire [8:0]  invincible_timer, // 0 = off, 1..300 = INV countdown
    input  wire        laser_active,
    input  wire [8:0]  laser_center, // player laser center, canvas pixels
    input  wire [2:0]  laser_level,  // number of parallel thin laser beams
    input  wire        boss_active,
    input  wire [7:0]  boss_hp,
    input  wire [1:0]  boss_laser_state,
    input  wire [26:0] boss_laser_left,
    input  wire [26:0] boss_laser_right,
    input  wire [8:0]  boss_left,      // canvas x of the sliding boss
    input  wire        boss_sign,     // boss animation frame
    input  wire        hard_mode,    // 0 = EASY, 1 = HARD
    output reg         hud_active,   // 1 => use hud_rgb instead of canvas RGB
    output reg  [11:0] hud_rgb       // RGB444 overlay colour
);

    localparam [1:0] ST_START     = 2'd0;
    localparam [1:0] ST_PLAYING   = 2'd1;
    localparam [1:0] ST_GAME_OVER = 2'd2;
    localparam [1:0] ST_VICTORY   = 2'd3;

    // Dark navy HUD plate, white primary text, cyan accents.
    localparam [11:0] HUD_BG     = 12'h112;
    localparam [11:0] HUD_TEXT   = 12'hFFF;
    localparam [11:0] HUD_ACCENT = 12'h3DF;
    localparam [9:0] TITLE_X0 = 10'd272;
    localparam [9:0] TITLE_Y0 = 10'd144;

    // ---------------------------------------------------------------------
    // Binary score -> three decimal digits (score is 0..512).
    // ---------------------------------------------------------------------
    wire [3:0] hundreds = (score >= 10'd500) ? 4'd5 :
                          (score >= 10'd400) ? 4'd4 :
                          (score >= 10'd300) ? 4'd3 :
                          (score >= 10'd200) ? 4'd2 :
                          (score >= 10'd100) ? 4'd1 : 4'd0;
    wire [9:0] rem100   = score - (hundreds * 10'd100);
    wire [3:0] tens     = rem100 / 10'd10;
    wire [3:0] ones     = rem100 - (tens * 4'd10);

    // Banner mode: 1 START, 2 GAME_OVER, 3 PAUSED, 4 VICTORY, 0 PLAYING.
    wire [2:0] banner_mode = paused ? 3'd3 :
                             (game_state == ST_START)     ? 3'd1 :
                             (game_state == ST_GAME_OVER) ? 3'd2 :
                             (game_state == ST_VICTORY)   ? 3'd4 : 3'd0;

    wire invincible_active = (invincible_timer != 9'd0);
    // Displayed countdown: 5,4,3,2,1 seconds (ceil of the 60 Hz timer).
    wire [3:0] invincible_secs = (invincible_timer > 9'd240) ? 4'd5 :
                                 (invincible_timer > 9'd180) ? 4'd4 :
                                 (invincible_timer > 9'd120) ? 4'd3 :
                                 (invincible_timer > 9'd60)  ? 4'd2 : 4'd1;

    // Boss health bar geometry: 300 px fill area, HP 0..200 -> 0..300 px.
    wire [10:0] boss_bar_fill = 11'd250 + (({3'd0, boss_hp} * 11'd3) >> 1);
    wire [10:0] boss_laser_lo_s [0:2];
    wire [10:0] boss_laser_hi_s [0:2];
    wire [10:0] boss_laser_mid_s [0:2];
    genvar bi;
    generate
        for (bi = 0; bi < 3; bi = bi + 1) begin : g_boss_laser
            assign boss_laser_lo_s[bi] = {3'd0, boss_laser_left[bi*9 +: 9]} * 2;
            assign boss_laser_hi_s[bi] = {3'd0, boss_laser_right[bi*9 +: 9]} * 2;
            assign boss_laser_mid_s[bi] = (boss_laser_lo_s[bi] + boss_laser_hi_s[bi]) >> 1;
        end
    endgenerate

    // The expanded 128x128-canvas-pixel boss is drawn here, in screen space,
    // from the same 32x32 sprite ROM scaled 8x (4x the old 64x64 display size).
    localparam [9:0] BOSS_HUD_Y0 = 10'd80;   // canvas top   40 * 2
    wire [9:0] boss_hud_x0 = {boss_left, 1'b0};  // 2x canvas coordinate
    wire boss_in_sprite = boss_active &&
                          (screen_x >= boss_hud_x0) && (screen_x < boss_hud_x0 + 10'd256) &&
                          (screen_y >= BOSS_HUD_Y0) && (screen_y < BOSS_HUD_Y0 + 10'd256);
    wire [9:0] boss_dx = screen_x - boss_hud_x0;
    wire [9:0] boss_dy = screen_y - BOSS_HUD_Y0;
    wire [10:0] boss_hud_addr = {boss_sign, boss_dy[7:3], boss_dx[7:3]};
    wire [15:0] boss_hud_word;
    boss_hud_rom u_boss_hud_rom (
        .addr(boss_hud_addr),
        .dout(boss_hud_word)
    );

    // Player laser: 1..7 lanes, each only 5 screen pixels wide (down from 17)
    // and drawn as a short dash pattern. It is a light marker, not a wall of
    // colour, so canvas enemy bullets and boss attacks remain readable.
    wire [10:0] player_laser_base = {1'b0, laser_center, 1'b0} + 11'd180 -
                                    ({8'd0, laser_level} * 11'd20);
    wire [10:0] player_laser_b [0:6];
    wire [10:0] player_laser_l [0:6];
    wire [10:0] player_laser_r [0:6];
    genvar gi;
    generate
        for (gi = 0; gi < 7; gi = gi + 1) begin : g_player_laser
            assign player_laser_b[gi] = player_laser_base + gi * 11'd40;
            assign player_laser_l[gi] = (player_laser_b[gi] < 11'd162) ? 11'd0 :
                                        (player_laser_b[gi] - 11'd162);
            assign player_laser_r[gi] = (player_laser_b[gi] < 11'd158) ? 11'd0 :
                                        (player_laser_b[gi] > 11'd957) ? 11'd799 :
                                        (player_laser_b[gi] - 11'd158);
        end
    endgenerate

    // ---------------------------------------------------------------------
    // 5x7 font (bit 4 is the left-most column) and text ROM.
    // ---------------------------------------------------------------------
    function [4:0] glyph_row;
        input [7:0] ch;
        input [2:0] row;
        begin
            case (ch)
                8'h30: case (row)
                    3'd0: glyph_row = 5'b01110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10011;
                    3'd3: glyph_row = 5'b10101;
                    3'd4: glyph_row = 5'b11001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b01110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h31: case (row)
                    3'd0: glyph_row = 5'b00100;
                    3'd1: glyph_row = 5'b01100;
                    3'd2: glyph_row = 5'b00100;
                    3'd3: glyph_row = 5'b00100;
                    3'd4: glyph_row = 5'b00100;
                    3'd5: glyph_row = 5'b00100;
                    3'd6: glyph_row = 5'b01110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h32: case (row)
                    3'd0: glyph_row = 5'b01110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b00001;
                    3'd3: glyph_row = 5'b00010;
                    3'd4: glyph_row = 5'b00100;
                    3'd5: glyph_row = 5'b01000;
                    3'd6: glyph_row = 5'b11111;
                    default: glyph_row = 5'b00000;
                endcase
                8'h33: case (row)
                    3'd0: glyph_row = 5'b11110;
                    3'd1: glyph_row = 5'b00001;
                    3'd2: glyph_row = 5'b00001;
                    3'd3: glyph_row = 5'b01110;
                    3'd4: glyph_row = 5'b00001;
                    3'd5: glyph_row = 5'b00001;
                    3'd6: glyph_row = 5'b11110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h34: case (row)
                    3'd0: glyph_row = 5'b00010;
                    3'd1: glyph_row = 5'b00110;
                    3'd2: glyph_row = 5'b01010;
                    3'd3: glyph_row = 5'b10010;
                    3'd4: glyph_row = 5'b11111;
                    3'd5: glyph_row = 5'b00010;
                    3'd6: glyph_row = 5'b00010;
                    default: glyph_row = 5'b00000;
                endcase
                8'h35: case (row)
                    3'd0: glyph_row = 5'b11111;
                    3'd1: glyph_row = 5'b10000;
                    3'd2: glyph_row = 5'b11110;
                    3'd3: glyph_row = 5'b00001;
                    3'd4: glyph_row = 5'b00001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b01110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h36: case (row)
                    3'd0: glyph_row = 5'b00110;
                    3'd1: glyph_row = 5'b01000;
                    3'd2: glyph_row = 5'b10000;
                    3'd3: glyph_row = 5'b11110;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b01110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h37: case (row)
                    3'd0: glyph_row = 5'b11111;
                    3'd1: glyph_row = 5'b00001;
                    3'd2: glyph_row = 5'b00010;
                    3'd3: glyph_row = 5'b00100;
                    3'd4: glyph_row = 5'b01000;
                    3'd5: glyph_row = 5'b01000;
                    3'd6: glyph_row = 5'b01000;
                    default: glyph_row = 5'b00000;
                endcase
                8'h38: case (row)
                    3'd0: glyph_row = 5'b01110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b01110;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b01110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h39: case (row)
                    3'd0: glyph_row = 5'b01110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b01111;
                    3'd4: glyph_row = 5'b00001;
                    3'd5: glyph_row = 5'b00010;
                    3'd6: glyph_row = 5'b01100;
                    default: glyph_row = 5'b00000;
                endcase
                8'h41: case (row)
                    3'd0: glyph_row = 5'b01110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b11111;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b10001;
                    default: glyph_row = 5'b00000;
                endcase
                8'h42: case (row)
                    3'd0: glyph_row = 5'b11110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b11110;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b11110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h43: case (row)
                    3'd0: glyph_row = 5'b01110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10000;
                    3'd3: glyph_row = 5'b10000;
                    3'd4: glyph_row = 5'b10000;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b01110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h44: case (row)
                    3'd0: glyph_row = 5'b11110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b10001;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b11110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h45: case (row)
                    3'd0: glyph_row = 5'b11111;
                    3'd1: glyph_row = 5'b10000;
                    3'd2: glyph_row = 5'b10000;
                    3'd3: glyph_row = 5'b11110;
                    3'd4: glyph_row = 5'b10000;
                    3'd5: glyph_row = 5'b10000;
                    3'd6: glyph_row = 5'b11111;
                    default: glyph_row = 5'b00000;
                endcase
                8'h47: case (row)
                    3'd0: glyph_row = 5'b01110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10000;
                    3'd3: glyph_row = 5'b10111;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b01111;
                    default: glyph_row = 5'b00000;
                endcase
                8'h48: case (row)
                    3'd0: glyph_row = 5'b10001;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b11111;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b10001;
                    default: glyph_row = 5'b00000;
                endcase
                8'h49: case (row) // I (needed by INV / VICTORY!)
                    3'd0: glyph_row = 5'b01110;
                    3'd1: glyph_row = 5'b00100;
                    3'd2: glyph_row = 5'b00100;
                    3'd3: glyph_row = 5'b00100;
                    3'd4: glyph_row = 5'b00100;
                    3'd5: glyph_row = 5'b00100;
                    3'd6: glyph_row = 5'b01110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h21: case (row) // !
                    3'd0: glyph_row = 5'b00100;
                    3'd1: glyph_row = 5'b00100;
                    3'd2: glyph_row = 5'b00100;
                    3'd3: glyph_row = 5'b00100;
                    3'd4: glyph_row = 5'b00100;
                    3'd5: glyph_row = 5'b00000;
                    3'd6: glyph_row = 5'b00100;
                    default: glyph_row = 5'b00000;
                endcase
                8'h4C: case (row)
                    3'd0: glyph_row = 5'b10000;
                    3'd1: glyph_row = 5'b10000;
                    3'd2: glyph_row = 5'b10000;
                    3'd3: glyph_row = 5'b10000;
                    3'd4: glyph_row = 5'b10000;
                    3'd5: glyph_row = 5'b10000;
                    3'd6: glyph_row = 5'b11111;
                    default: glyph_row = 5'b00000;
                endcase
                8'h4D: case (row)
                    3'd0: glyph_row = 5'b10001;
                    3'd1: glyph_row = 5'b11011;
                    3'd2: glyph_row = 5'b10101;
                    3'd3: glyph_row = 5'b10101;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b10001;
                    default: glyph_row = 5'b00000;
                endcase
                8'h4E: case (row)
                    3'd0: glyph_row = 5'b10001;
                    3'd1: glyph_row = 5'b11001;
                    3'd2: glyph_row = 5'b10101;
                    3'd3: glyph_row = 5'b10011;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b10001;
                    default: glyph_row = 5'b00000;
                endcase
                8'h4F: case (row)
                    3'd0: glyph_row = 5'b01110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b10001;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b01110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h50: case (row)
                    3'd0: glyph_row = 5'b11110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b11110;
                    3'd4: glyph_row = 5'b10000;
                    3'd5: glyph_row = 5'b10000;
                    3'd6: glyph_row = 5'b10000;
                    default: glyph_row = 5'b00000;
                endcase
                8'h52: case (row)
                    3'd0: glyph_row = 5'b11110;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b11110;
                    3'd4: glyph_row = 5'b10100;
                    3'd5: glyph_row = 5'b10010;
                    3'd6: glyph_row = 5'b10001;
                    default: glyph_row = 5'b00000;
                endcase
                8'h53: case (row)
                    3'd0: glyph_row = 5'b01111;
                    3'd1: glyph_row = 5'b10000;
                    3'd2: glyph_row = 5'b10000;
                    3'd3: glyph_row = 5'b01110;
                    3'd4: glyph_row = 5'b00001;
                    3'd5: glyph_row = 5'b00001;
                    3'd6: glyph_row = 5'b11110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h54: case (row)
                    3'd0: glyph_row = 5'b11111;
                    3'd1: glyph_row = 5'b00100;
                    3'd2: glyph_row = 5'b00100;
                    3'd3: glyph_row = 5'b00100;
                    3'd4: glyph_row = 5'b00100;
                    3'd5: glyph_row = 5'b00100;
                    3'd6: glyph_row = 5'b00100;
                    default: glyph_row = 5'b00000;
                endcase
                8'h55: case (row)
                    3'd0: glyph_row = 5'b10001;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b10001;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b10001;
                    3'd6: glyph_row = 5'b01110;
                    default: glyph_row = 5'b00000;
                endcase
                8'h56: case (row)
                    3'd0: glyph_row = 5'b10001;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b10001;
                    3'd3: glyph_row = 5'b10001;
                    3'd4: glyph_row = 5'b10001;
                    3'd5: glyph_row = 5'b01010;
                    3'd6: glyph_row = 5'b00100;
                    default: glyph_row = 5'b00000;
                endcase
                8'h59: case (row)
                    3'd0: glyph_row = 5'b10001;
                    3'd1: glyph_row = 5'b10001;
                    3'd2: glyph_row = 5'b01010;
                    3'd3: glyph_row = 5'b00100;
                    3'd4: glyph_row = 5'b00100;
                    3'd5: glyph_row = 5'b00100;
                    3'd6: glyph_row = 5'b00100;
                    default: glyph_row = 5'b00000;
                endcase
                default: glyph_row = 5'b00000;
            endcase
        end
    endfunction
    function [7:0] text_char;
        input [2:0] text_id;
        input [4:0] index;
        begin
            text_char = 8'h20;
            case (text_id)
                3'd1: case (index)
                    5'd0: text_char = 8'h54;
                    5'd1: text_char = 8'h48;
                    5'd2: text_char = 8'h55;
                    5'd3: text_char = 8'h4E;
                    5'd4: text_char = 8'h44;
                    5'd5: text_char = 8'h45;
                    5'd6: text_char = 8'h52;
                    5'd7: text_char = 8'h20;
                    5'd8: text_char = 8'h46;
                    5'd9: text_char = 8'h49;
                    5'd10: text_char = 8'h47;
                    5'd11: text_char = 8'h48;
                    5'd12: text_char = 8'h54;
                    5'd13: text_char = 8'h45;
                    5'd14: text_char = 8'h52;
                    default: text_char = 8'h20;
                endcase
                3'd2: case (index)
                    5'd0: text_char = 8'h50;
                    5'd1: text_char = 8'h52;
                    5'd2: text_char = 8'h45;
                    5'd3: text_char = 8'h53;
                    5'd4: text_char = 8'h53;
                    5'd5: text_char = 8'h20;
                    5'd6: text_char = 8'h42;
                    5'd7: text_char = 8'h54;
                    5'd8: text_char = 8'h4E;
                    5'd9: text_char = 8'h55;
                    5'd10: text_char = 8'h20;
                    5'd11: text_char = 8'h4F;
                    5'd12: text_char = 8'h52;
                    5'd13: text_char = 8'h20;
                    5'd14: text_char = 8'h45;
                    5'd15: text_char = 8'h4E;
                    5'd16: text_char = 8'h54;
                    5'd17: text_char = 8'h45;
                    5'd18: text_char = 8'h52;
                    default: text_char = 8'h20;
                endcase
                3'd3: case (index)
                    5'd0: text_char = 8'h47;
                    5'd1: text_char = 8'h41;
                    5'd2: text_char = 8'h4D;
                    5'd3: text_char = 8'h45;
                    5'd4: text_char = 8'h20;
                    5'd5: text_char = 8'h4F;
                    5'd6: text_char = 8'h56;
                    5'd7: text_char = 8'h45;
                    5'd8: text_char = 8'h52;
                    default: text_char = 8'h20;
                endcase
                3'd4: case (index) // PAUSED  BTNC RESUME
                    5'd0: text_char = 8'h50;
                    5'd1: text_char = 8'h41;
                    5'd2: text_char = 8'h55;
                    5'd3: text_char = 8'h53;
                    5'd4: text_char = 8'h45;
                    5'd5: text_char = 8'h44;
                    5'd6: text_char = 8'h20;
                    5'd7: text_char = 8'h20;
                    5'd8: text_char = 8'h42;
                    5'd9: text_char = 8'h54;
                    5'd10: text_char = 8'h4E;
                    5'd11: text_char = 8'h43;
                    5'd12: text_char = 8'h20;
                    5'd13: text_char = 8'h52;
                    5'd14: text_char = 8'h45;
                    5'd15: text_char = 8'h53;
                    5'd16: text_char = 8'h55;
                    5'd17: text_char = 8'h4D;
                    5'd18: text_char = 8'h45;
                    default: text_char = 8'h20;
                endcase
                3'd5: case (index) // ENTER TO MENU
                    5'd0: text_char = 8'h45;
                    5'd1: text_char = 8'h4E;
                    5'd2: text_char = 8'h54;
                    5'd3: text_char = 8'h45;
                    5'd4: text_char = 8'h52;
                    5'd5: text_char = 8'h20;
                    5'd6: text_char = 8'h54;
                    5'd7: text_char = 8'h4F;
                    5'd8: text_char = 8'h20;
                    5'd9: text_char = 8'h4D;
                    5'd10: text_char = 8'h45;
                    5'd11: text_char = 8'h4E;
                    5'd12: text_char = 8'h55;
                    default: text_char = 8'h20;
                endcase
                3'd6: case (index) // VICTORY!
                    5'd0: text_char = 8'h56;
                    5'd1: text_char = 8'h49;
                    5'd2: text_char = 8'h43;
                    5'd3: text_char = 8'h54;
                    5'd4: text_char = 8'h4F;
                    5'd5: text_char = 8'h52;
                    5'd6: text_char = 8'h59;
                    5'd7: text_char = 8'h21;
                    default: text_char = 8'h20;
                endcase
                3'd7: case (index) // ENTER TO MENU
                    5'd0: text_char = 8'h45;
                    5'd1: text_char = 8'h4E;
                    5'd2: text_char = 8'h54;
                    5'd3: text_char = 8'h45;
                    5'd4: text_char = 8'h52;
                    5'd5: text_char = 8'h20;
                    5'd6: text_char = 8'h54;
                    5'd7: text_char = 8'h4F;
                    5'd8: text_char = 8'h20;
                    5'd9: text_char = 8'h4D;
                    5'd10: text_char = 8'h45;
                    5'd11: text_char = 8'h4E;
                    5'd12: text_char = 8'h55;
                    default: text_char = 8'h20;
                endcase
                default: text_char = 8'h20;
            endcase
        end
    endfunction
    function [7:0] hp_char;
        input [4:0] index;
        begin
            case (index)
                5'd0: hp_char = 8'h48;  // H
                5'd1: hp_char = 8'h50;  // P
                5'd2: hp_char = 8'h20;  // space
                5'd3: hp_char = 8'h30 + {4'd0, health};
                default: hp_char = 8'h20;
            endcase
        end
    endfunction
    function [7:0] shield_char;
        input [4:0] index;
        begin
            case (index)
                5'd0: shield_char = 8'h53;  // S
                5'd1: shield_char = 8'h48;  // H
                5'd2: shield_char = 8'h20;  // space
                5'd3: shield_char = 8'h30 + ((shield_count > 4'd9) ? 4'd9 : shield_count);
                default: shield_char = 8'h20;
            endcase
        end
    endfunction
    function [7:0] mode_char;
        input [4:0] index;
        begin
            case (index)
                5'd0: mode_char = 8'h4D;  // M
                5'd1: mode_char = 8'h4F;  // O
                5'd2: mode_char = 8'h44;  // D
                5'd3: mode_char = 8'h45;  // E
                5'd4: mode_char = 8'h20;  // space
                5'd5: mode_char = hard_mode ? 8'h48 : 8'h45;  // H / E
                5'd6: mode_char = hard_mode ? 8'h41 : 8'h41;  // A / A
                5'd7: mode_char = hard_mode ? 8'h52 : 8'h53;  // R / S
                5'd8: mode_char = hard_mode ? 8'h44 : 8'h59;  // D / Y
                default: mode_char = 8'h20;
            endcase
        end
    endfunction
    function [7:0] invincible_char;
        input [4:0] index;
        begin
            case (index)
                5'd0: invincible_char = 8'h49; // I
                5'd1: invincible_char = 8'h4E; // N
                5'd2: invincible_char = 8'h56; // V
                5'd3: invincible_char = 8'h20; // space
                5'd4: invincible_char = 8'h30 + {1'b0, invincible_secs};
                default: invincible_char = 8'h20;
            endcase
        end
    endfunction

    // 32x32 Chinese title glyphs rendered from Microsoft YaHei Bold, stored as
    // 32-bit row masks (bit 31 = leftmost pixel).  HUD scales them 2x.
    function [31:0] title_row;
        input [1:0] ci;
        input [4:0] row;
        begin
            case ({ci, row})
            7'h00: title_row = 32'h00000000;
            7'h01: title_row = 32'h00000000;
            7'h02: title_row = 32'h0FFFFFF0;
            7'h03: title_row = 32'h0FFFFFF0;
            7'h04: title_row = 32'h0FFFFFF0;
            7'h05: title_row = 32'h0003C000;
            7'h06: title_row = 32'h3FFFFFFC;
            7'h07: title_row = 32'h3FFFFFFC;
            7'h08: title_row = 32'h3FFFFFFC;
            7'h09: title_row = 32'h3C03C03C;
            7'h0A: title_row = 32'h3FFBDFFC;
            7'h0B: title_row = 32'h3FFBDFFC;
            7'h0C: title_row = 32'h3C03C03C;
            7'h0D: title_row = 32'h0003C000;
            7'h0E: title_row = 32'h07FBDFE0;
            7'h0F: title_row = 32'h07FBDFE0;
            7'h10: title_row = 32'h00000000;
            7'h11: title_row = 32'h00000000;
            7'h12: title_row = 32'h0FFFFFF0;
            7'h13: title_row = 32'h0FFFFFF0;
            7'h14: title_row = 32'h0FFFFFF0;
            7'h15: title_row = 32'h0F03C0F0;
            7'h16: title_row = 32'h0FFFFFF0;
            7'h17: title_row = 32'h0FFFFFF0;
            7'h18: title_row = 32'h0FFFFFF0;
            7'h19: title_row = 32'h0F03C0F0;
            7'h1A: title_row = 32'h0FFFFFF0;
            7'h1B: title_row = 32'h0FFFFFF0;
            7'h1C: title_row = 32'h0FFFFFF0;
            7'h1D: title_row = 32'h0F0000F0;
            7'h1E: title_row = 32'h00000000;
            7'h1F: title_row = 32'h00000000;
            7'h20: title_row = 32'h00000000;
            7'h21: title_row = 32'h00000000;
            7'h22: title_row = 32'h0FFFFFF0;
            7'h23: title_row = 32'h0FFFFFF0;
            7'h24: title_row = 32'h0FFFFFF0;
            7'h25: title_row = 32'h0003C000;
            7'h26: title_row = 32'h3FFFFFFC;
            7'h27: title_row = 32'h3FFFFFFC;
            7'h28: title_row = 32'h3FFFFFFC;
            7'h29: title_row = 32'h39FBDF9C;
            7'h2A: title_row = 32'h3BFBDFDC;
            7'h2B: title_row = 32'h07FBDFE0;
            7'h2C: title_row = 32'h07FBDFE0;
            7'h2D: title_row = 32'h0003C000;
            7'h2E: title_row = 32'h1FE7FFF8;
            7'h2F: title_row = 32'h1FE7FFF8;
            7'h30: title_row = 32'h1FE7FFF8;
            7'h31: title_row = 32'h07801E00;
            7'h32: title_row = 32'h0F03FFF0;
            7'h33: title_row = 32'h1FF3FFF0;
            7'h34: title_row = 32'h1FF3FFF0;
            7'h35: title_row = 32'h1FF01E00;
            7'h36: title_row = 32'h08EFFFF8;
            7'h37: title_row = 32'h1DEFFFF8;
            7'h38: title_row = 32'h1FCFFFF8;
            7'h39: title_row = 32'h0FC00000;
            7'h3A: title_row = 32'h0FFFFFFC;
            7'h3B: title_row = 32'h3FFFFFFC;
            7'h3C: title_row = 32'h1C3FFFFC;
            7'h3D: title_row = 32'h18000000;
            7'h3E: title_row = 32'h00000000;
            7'h3F: title_row = 32'h00000000;
            7'h40: title_row = 32'h00000000;
            7'h41: title_row = 32'h00000000;
            7'h42: title_row = 32'h03C03C80;
            7'h43: title_row = 32'h03C03DE0;
            7'h44: title_row = 32'h03C03DF0;
            7'h45: title_row = 32'h03C03CF8;
            7'h46: title_row = 32'h03FF3C70;
            7'h47: title_row = 32'h03FF3C20;
            7'h48: title_row = 32'h03FF3C1C;
            7'h49: title_row = 32'h03C03FFC;
            7'h4A: title_row = 32'h03C3FFFC;
            7'h4B: title_row = 32'h03C3FFFC;
            7'h4C: title_row = 32'h03C3FF00;
            7'h4D: title_row = 32'h03C3FC00;
            7'h4E: title_row = 32'h03C03C30;
            7'h4F: title_row = 32'h1FFE3C38;
            7'h50: title_row = 32'h1FFE3C7C;
            7'h51: title_row = 32'h1FFE1EF8;
            7'h52: title_row = 32'h1E1E1FF0;
            7'h53: title_row = 32'h1C1E1FE0;
            7'h54: title_row = 32'h1C1E1FD0;
            7'h55: title_row = 32'h1C1E1F9C;
            7'h56: title_row = 32'h1C1E3F1E;
            7'h57: title_row = 32'h1C1EFF1C;
            7'h58: title_row = 32'h1C1FFFBC;
            7'h59: title_row = 32'h1FFFFFFC;
            7'h5A: title_row = 32'h1FFFE7FC;
            7'h5B: title_row = 32'h1FFE83F8;
            7'h5C: title_row = 32'h1E1E01F8;
            7'h5D: title_row = 32'h1C1E0000;
            7'h5E: title_row = 32'h00000000;
            7'h5F: title_row = 32'h00000000;
            7'h60: title_row = 32'h00000000;
            7'h61: title_row = 32'h00000000;
            7'h62: title_row = 32'h07800000;
            7'h63: title_row = 32'h0783FFC0;
            7'h64: title_row = 32'h0783FFC0;
            7'h65: title_row = 32'h0783FFC0;
            7'h66: title_row = 32'h0783FFC0;
            7'h67: title_row = 32'h3FF3C3C0;
            7'h68: title_row = 32'h3FF3C3C0;
            7'h69: title_row = 32'h3FF3C3C0;
            7'h6A: title_row = 32'h3FF3C3C0;
            7'h6B: title_row = 32'h0783C3C0;
            7'h6C: title_row = 32'h0F83C3C0;
            7'h6D: title_row = 32'h0FC3C3C0;
            7'h6E: title_row = 32'h0FF3C3C0;
            7'h6F: title_row = 32'h1FFBC3C0;
            7'h70: title_row = 32'h1FF3C3C0;
            7'h71: title_row = 32'h3FA7C3C0;
            7'h72: title_row = 32'h7F8783C8;
            7'h73: title_row = 32'h3F8783CE;
            7'h74: title_row = 32'h378783CC;
            7'h75: title_row = 32'h378783CC;
            7'h76: title_row = 32'h078F83CC;
            7'h77: title_row = 32'h078F83DC;
            7'h78: title_row = 32'h079F03DC;
            7'h79: title_row = 32'h07BF03FC;
            7'h7A: title_row = 32'h079E03FC;
            7'h7B: title_row = 32'h079C03FC;
            7'h7C: title_row = 32'h078800F0;
            7'h7D: title_row = 32'h00000000;
            7'h7E: title_row = 32'h00000000;
            7'h7F: title_row = 32'h00000000;
                default: title_row = 32'h0;
            endcase
        end
    endfunction

    function title_pixel;
        input [9:0] px;
        input [9:0] py;
        reg [1:0] tci;
        reg [4:0] trow;
        reg [4:0] tsx;
        reg [31:0] rowbits;
        begin
            title_pixel = 1'b0;
            if (px >= TITLE_X0 && px < TITLE_X0 + 10'd256 &&
                py >= TITLE_Y0 && py < TITLE_Y0 + 10'd64) begin
                tci = (px - TITLE_X0) >> 6;
                tsx = ((px - TITLE_X0) & 10'd63) >> 1;
                trow = (py - TITLE_Y0) >> 1;
                rowbits = title_row(tci, trow);
                title_pixel = rowbits[5'd31 - tsx];
            end
        end
    endfunction

    function [7:0] score_char;
        input [4:0] index;
        begin
            case (index)
                5'd0: score_char = 8'h53;  // S
                5'd1: score_char = 8'h43;  // C
                5'd2: score_char = 8'h4F;  // O
                5'd3: score_char = 8'h52;  // R
                5'd4: score_char = 8'h45;  // E
                5'd5: score_char = 8'h20;  // space
                5'd6: score_char = 8'h30 + {4'd0, hundreds};
                5'd7: score_char = 8'h30 + {4'd0, tens};
                5'd8: score_char = 8'h30 + {4'd0, ones};
                default: score_char = 8'h20;
            endcase
        end
    endfunction

    // ---------------------------------------------------------------------
    // Combinational screen-space overlay generator.
    // Character cells are 16 screen pixels wide and 16 pixels tall: a 5x7
    // glyph scaled by 2 with 6 pixels of horizontal gap.
    // ---------------------------------------------------------------------
    reg [9:0]  xoff;
    reg [4:0]  idx;
    reg [2:0]  row;
    reg [2:0]  col;
    reg [7:0]  ch;
    reg [4:0]  g;
    reg [9:0]  base_x;
    reg [2:0]  text_id;
    reg [5:0]  text_len;
    integer    li;

    always @(*) begin
        hud_active = 1'b0;
        hud_rgb    = 12'h000;
        xoff       = 10'd0;
        idx        = 5'd0;
        row        = 3'd0;
        col        = 3'd0;
        ch         = 8'h20;
        g          = 5'd0;
        base_x     = 10'd0;
        text_id    = 3'd0;
        text_len   = 6'd0;

        // ---- top bar: SCORE nnn at x=16..159, y=9..22 --------------------
        if (screen_y < 10'd32) begin
            hud_active = 1'b1;
            hud_rgb    = HUD_BG;
            if (screen_y >= 10'd9 && screen_y < 10'd23 &&
                screen_x >= 10'd16 && screen_x < 10'd160) begin
                xoff = screen_x - 10'd16;
                idx  = {1'b0, xoff[8:4]};
                col  = xoff[3:1];
                row  = (screen_y - 10'd9) >> 1;
                ch   = score_char(idx);
                g    = glyph_row(ch, row);
                if (col < 3'd5 && row < 3'd7 && g[4-col]) begin
                    hud_rgb = (idx < 5'd5) ? HUD_ACCENT : HUD_TEXT;
                end
            end
            // MODE HARD / MODE EASY at x=624..767, y=9..22.
            if (screen_y >= 10'd9 && screen_y < 10'd23 &&
                screen_x >= 10'd624 && screen_x < 10'd768) begin
                xoff = screen_x - 10'd624;
                idx  = {1'b0, xoff[8:4]};
                col  = xoff[3:1];
                row  = (screen_y - 10'd9) >> 1;
                ch   = mode_char(idx);
                g    = glyph_row(ch, row);
                if (col < 3'd5 && row < 3'd7 && g[4-col]) begin
                    hud_rgb = (idx < 5'd4) ? HUD_ACCENT : HUD_TEXT;
                end
            end
            // HP n at x=224..287, y=9..22 (HARD mode only).
            if (hard_mode && screen_y >= 10'd9 && screen_y < 10'd23 &&
                screen_x >= 10'd224 && screen_x < 10'd288) begin
                xoff = screen_x - 10'd224;
                idx  = {1'b0, xoff[8:4]};
                col  = xoff[3:1];
                row  = (screen_y - 10'd9) >> 1;
                ch   = hp_char(idx);
                g    = glyph_row(ch, row);
                if (col < 3'd5 && row < 3'd7 && g[4-col]) begin
                    hud_rgb = (idx < 5'd2) ? HUD_ACCENT : HUD_TEXT;
                end
            end
            // SH n at x=320..383, y=9..22 (HARD mode, only when shielded).
            if (hard_mode && (shield_count != 4'd0) &&
                screen_y >= 10'd9 && screen_y < 10'd23 &&
                screen_x >= 10'd320 && screen_x < 10'd384) begin
                xoff = screen_x - 10'd320;
                idx  = {1'b0, xoff[8:4]};
                col  = xoff[3:1];
                row  = (screen_y - 10'd9) >> 1;
                ch   = shield_char(idx);
                g    = glyph_row(ch, row);
                if (col < 3'd5 && row < 3'd7 && g[4-col]) begin
                    hud_rgb = (idx < 5'd2) ? HUD_ACCENT : HUD_TEXT;
                end
            end
            // INV n at x=432..511, y=9..22: 5-second invincible countdown.
            if (invincible_active &&
                screen_y >= 10'd9 && screen_y < 10'd23 &&
                screen_x >= 10'd432 && screen_x < 10'd512) begin
                xoff = screen_x - 10'd432;
                idx  = {1'b0, xoff[8:4]};
                col  = xoff[3:1];
                row  = (screen_y - 10'd9) >> 1;
                ch   = invincible_char(idx);
                g    = glyph_row(ch, row);
                if (col < 3'd5 && row < 3'd7 && g[4-col]) begin
                    hud_rgb = (idx < 5'd3) ? 12'hFF0 : HUD_TEXT;
                end
            end
        end

        // ---- boss health bar: x=240..559, y=36..45 ----------------------
        if (boss_active && screen_y >= 10'd36 && screen_y < 10'd46 &&
            screen_x >= 10'd240 && screen_x < 10'd560) begin
            hud_active = 1'b1;
            hud_rgb    = 12'h311;
            if (screen_x < 10'd242 || screen_x >= 10'd558 ||
                screen_y < 10'd38 || screen_y >= 10'd44)
                hud_rgb = 12'hFCC;
            else if ({1'b0, screen_x} < boss_bar_fill)
                hud_rgb = 12'hF44;
        end

        // ---- player laser markers: 5 px wide, dashed (3 rows on / 5 off).
        // Drawn before enemy attacks so telegraphs/beams/sprite win overlaps.
        if (laser_active && screen_y >= 10'd64 && screen_y < 10'd536 &&
            (screen_y[2:0] < 3'd3)) begin
            for (li = 0; li < 7; li = li + 1) begin
                if ((li < laser_level) &&
                    ({1'b0, screen_x} >= player_laser_l[li]) &&
                    ({1'b0, screen_x} <= player_laser_r[li])) begin
                    hud_active = 1'b1;
                    hud_rgb    = 12'h3CF;
                    if ({1'b0, screen_x} + 11'd160 == player_laser_b[li])
                        hud_rgb = 12'hAFF;
                end
            end
        end

        // ---- boss laser telegraph / firing beam -------------------------
        if (boss_active && (boss_laser_state != 2'd0) &&
            screen_y >= 10'd336 && screen_y < 10'd600) begin
            for (li = 0; li < 3; li = li + 1) begin
                if (boss_laser_state == 2'd2) begin
                    if (({1'b0, screen_x} >= boss_laser_lo_s[li]) &&
                        ({1'b0, screen_x} <= boss_laser_hi_s[li])) begin
                        hud_active = 1'b1;
                        hud_rgb    = 12'hF22;
                        if (({1'b0, screen_x} >= boss_laser_mid_s[li] - 11'd3) &&
                            ({1'b0, screen_x} <= boss_laser_mid_s[li] + 11'd3))
                            hud_rgb = 12'hFFF;
                    end
                end else begin
                    // Charging telegraph: thin amber centre line.
                    if (({1'b0, screen_x} >= boss_laser_mid_s[li] - 11'd3) &&
                        ({1'b0, screen_x} <= boss_laser_mid_s[li] + 11'd3)) begin
                        hud_active = 1'b1;
                        hud_rgb    = 12'hF80;
                    end
                end
            end
        end

        // ---- expanded boss sprite (drawn over the canvas/player laser) ---
        if (boss_in_sprite && boss_hud_word[15]) begin
            hud_active = 1'b1;
            hud_rgb    = boss_hud_word[14:3];
        end

        // ---- main-menu title: 雷霆战机 -----------------------------------
        if (game_state == ST_START && !paused &&
            screen_x >= TITLE_X0 - 10'd3 && screen_x < TITLE_X0 + 10'd259 &&
            screen_y >= TITLE_Y0 && screen_y < TITLE_Y0 + 10'd67) begin
            if (title_pixel(screen_x, screen_y)) begin
                hud_active = 1'b1;
                hud_rgb    = 12'hFF4;
            end else if (title_pixel(screen_x - 10'd3, screen_y + 10'd3)) begin
                hud_active = 1'b1;
                hud_rgb    = 12'h112;
            end
        end

        // ---- centered prompt banner --------------------------------------
        if (banner_mode != 2'd0 &&
            screen_x >= 10'd208 && screen_x < 10'd592 &&
            screen_y >= 10'd242 && screen_y < 10'd338) begin
            hud_active = 1'b1;
            hud_rgb    = HUD_BG;
            // 2-pixel cyan outline
            if (screen_x < 10'd210 || screen_x >= 10'd590 ||
                screen_y < 10'd244 || screen_y >= 10'd336)
                hud_rgb = HUD_ACCENT;

            // line 1 (white), y = 254..267
            if (screen_y >= 10'd254 && screen_y < 10'd268) begin
                case (banner_mode)
                    2'd1: begin base_x = 10'd280; text_id = 3'd1; text_len = 6'd15; end
                    2'd2: begin base_x = 10'd328; text_id = 3'd3; text_len = 6'd9;  end
                    2'd3: begin base_x = 10'd248; text_id = 3'd4; text_len = 6'd19; end
                    3'd4: begin base_x = 10'd336; text_id = 3'd6; text_len = 6'd8;  end
                    default: begin base_x = 10'd0; text_id = 3'd0; text_len = 6'd0; end
                endcase
                if (screen_x >= base_x && screen_x < base_x + {4'd0, text_len, 4'b0000}) begin
                    xoff = screen_x - base_x;
                    idx  = {1'b0, xoff[8:4]};
                    col  = xoff[3:1];
                    row  = (screen_y - 10'd254) >> 1;
                    ch   = text_char(text_id, idx);
                    g    = glyph_row(ch, row);
                    if (col < 3'd5 && row < 3'd7 && g[4-col])
                        hud_rgb = HUD_TEXT;
                end
            end

            // line 2 (cyan), y = 286..299
            if (screen_y >= 10'd286 && screen_y < 10'd300) begin
                case (banner_mode)
                    2'd1, 2'd2: begin base_x = 10'd248; text_id = 3'd2; text_len = 6'd19; end
                    2'd3: begin base_x = 10'd296; text_id = 3'd5; text_len = 6'd13; end
                    3'd4: begin base_x = 10'd296; text_id = 3'd7; text_len = 6'd13; end
                    default: begin base_x = 10'd0; text_id = 3'd0; text_len = 6'd0; end
                endcase
                if (screen_x >= base_x && screen_x < base_x + {4'd0, text_len, 4'b0000}) begin
                    xoff = screen_x - base_x;
                    idx  = {1'b0, xoff[8:4]};
                    col  = xoff[3:1];
                    row  = (screen_y - 10'd286) >> 1;
                    ch   = text_char(text_id, idx);
                    g    = glyph_row(ch, row);
                    if (col < 3'd5 && row < 3'd7 && g[4-col])
                        hud_rgb = HUD_ACCENT;
                end
            end
        end
    end

endmodule
