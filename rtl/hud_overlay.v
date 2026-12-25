`timescale 1ns / 1ps
// =============================================================================
// hud_overlay.v -- combinational, screen-space HUD for VGA_GAME
// -----------------------------------------------------------------------------
// The HUD sits on the OUTPUT side of the VGA path.  It does not write the
// canvas, so the 130,248-cycle blanking write budget is unchanged.
//
// Visual layout (800x600 RGB444 output, 2x-scaled 5x7 font):
//   * top status bar:  SCORE nnn, HP n, SH n, MODE EASY / MODE HARD
//   * boss health bar under the status bar, boss laser telegraph/beam and
//     the player's permanent laser beam
//   * centered prompt banner:
//       START      : STELLAR PATROL / PRESS BTNU OR ENTER
//       GAME_OVER  : GAME OVER      / PRESS BTNU OR ENTER
//       PAUSED     : PAUSED         / PRESS BTNC OR P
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
    input  wire [7:0]  score,        // 0..255, shown as zero-padded decimal
    input  wire [3:0]  health,       // 0..8 HP, shown in HARD mode
    input  wire [3:0]  shield_count, // stacked shields
    input  wire        laser_active,
    input  wire [8:0]  laser_center, // player laser center, canvas pixels
    input  wire [5:0]  laser_halfw,  // player laser half width, canvas pixels
    input  wire        boss_active,
    input  wire [5:0]  boss_hp,
    input  wire [1:0]  boss_laser_state,
    input  wire [8:0]  boss_laser_left,
    input  wire [8:0]  boss_laser_right,
    input  wire        hard_mode,    // 0 = EASY, 1 = HARD
    output reg         hud_active,   // 1 => use hud_rgb instead of canvas RGB
    output reg  [11:0] hud_rgb       // RGB444 overlay colour
);

    localparam [1:0] ST_START     = 2'd0;
    localparam [1:0] ST_PLAYING   = 2'd1;
    localparam [1:0] ST_GAME_OVER = 2'd2;

    // Dark navy HUD plate, white primary text, cyan accents.
    localparam [11:0] HUD_BG     = 12'h112;
    localparam [11:0] HUD_TEXT   = 12'hFFF;
    localparam [11:0] HUD_ACCENT = 12'h3DF;

    // ---------------------------------------------------------------------
    // Binary score -> three decimal digits (score is 0..255).
    // ---------------------------------------------------------------------
    wire [3:0] hundreds = (score >= 8'd200) ? 4'd2 :
                          (score >= 8'd100) ? 4'd1 : 4'd0;
    wire [7:0] rem100   = score - (hundreds * 8'd100);
    wire [3:0] tens     = rem100 / 8'd10;
    wire [3:0] ones     = rem100 - (tens * 4'd10);

    // Banner mode: 1 START, 2 GAME_OVER, 3 PAUSED, 0 normal PLAYING.
    wire [1:0] banner_mode = paused ? 2'd3 :
                             (game_state == ST_START)     ? 2'd1 :
                             (game_state == ST_GAME_OVER) ? 2'd2 : 2'd0;

    // Boss health bar geometry: 300 px fill area, HP 0..50 -> 0..300 px.
    wire [10:0] boss_bar_fill = 11'd250 + {5'd0, boss_hp} * 11'd6;
    wire [10:0] player_laser_cx_s = {2'b0, laser_center} * 2;
    wire [10:0] player_laser_hw_s = {5'b0, laser_halfw} * 2;
    wire [10:0] player_laser_lo = (player_laser_cx_s > player_laser_hw_s) ?
                                  (player_laser_cx_s - player_laser_hw_s) : 11'd0;
    wire [10:0] player_laser_hi = ((player_laser_cx_s + player_laser_hw_s) > 11'd799) ?
                                  11'd799 : (player_laser_cx_s + player_laser_hw_s);
    wire [10:0] boss_laser_lo_s = {2'b0, boss_laser_left} * 2;
    wire [10:0] boss_laser_hi_s = {2'b0, boss_laser_right} * 2;
    wire [10:0] boss_laser_mid_s = (boss_laser_lo_s + boss_laser_hi_s) >> 1;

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
                    5'd0: text_char = 8'h53;
                    5'd1: text_char = 8'h54;
                    5'd2: text_char = 8'h45;
                    5'd3: text_char = 8'h4C;
                    5'd4: text_char = 8'h4C;
                    5'd5: text_char = 8'h41;
                    5'd6: text_char = 8'h52;
                    5'd7: text_char = 8'h20;
                    5'd8: text_char = 8'h50;
                    5'd9: text_char = 8'h41;
                    5'd10: text_char = 8'h54;
                    5'd11: text_char = 8'h52;
                    5'd12: text_char = 8'h4F;
                    5'd13: text_char = 8'h4C;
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
                3'd4: case (index)
                    5'd0: text_char = 8'h50;
                    5'd1: text_char = 8'h41;
                    5'd2: text_char = 8'h55;
                    5'd3: text_char = 8'h53;
                    5'd4: text_char = 8'h45;
                    5'd5: text_char = 8'h44;
                    default: text_char = 8'h20;
                endcase
                3'd5: case (index)
                    5'd0: text_char = 8'h50;
                    5'd1: text_char = 8'h52;
                    5'd2: text_char = 8'h45;
                    5'd3: text_char = 8'h53;
                    5'd4: text_char = 8'h53;
                    5'd5: text_char = 8'h20;
                    5'd6: text_char = 8'h42;
                    5'd7: text_char = 8'h54;
                    5'd8: text_char = 8'h4E;
                    5'd9: text_char = 8'h43;
                    5'd10: text_char = 8'h20;
                    5'd11: text_char = 8'h4F;
                    5'd12: text_char = 8'h52;
                    5'd13: text_char = 8'h20;
                    5'd14: text_char = 8'h50;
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

        // ---- boss laser telegraph / firing beam -------------------------
        if (boss_active && (boss_laser_state != 2'd0) &&
            screen_y >= 10'd176 && screen_y < 10'd600) begin
            if (boss_laser_state == 2'd2) begin
                if (({1'b0, screen_x} >= boss_laser_lo_s) &&
                    ({1'b0, screen_x} <= boss_laser_hi_s)) begin
                    hud_active = 1'b1;
                    hud_rgb    = 12'hF22;
                    if (({1'b0, screen_x} >= boss_laser_mid_s - 11'd3) &&
                        ({1'b0, screen_x} <= boss_laser_mid_s + 11'd3))
                        hud_rgb = 12'hFFF;
                end
            end else begin
                // Charging telegraph: thin amber centre line.
                if (({1'b0, screen_x} >= boss_laser_mid_s - 11'd3) &&
                    ({1'b0, screen_x} <= boss_laser_mid_s + 11'd3)) begin
                    hud_active = 1'b1;
                    hud_rgb    = 12'hF80;
                end
            end
        end

        // ---- permanent player laser beam --------------------------------
        if (laser_active && screen_y >= 10'd64 && screen_y < 10'd536 &&
            ({1'b0, screen_x} >= player_laser_lo) &&
            ({1'b0, screen_x} <= player_laser_hi)) begin
            hud_active = 1'b1;
            hud_rgb    = 12'h3FF;
            if (({1'b0, screen_x} >= player_laser_cx_s - 11'd3) &&
                ({1'b0, screen_x} <= player_laser_cx_s + 11'd3))
                hud_rgb = 12'hFFF;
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
                    2'd1: begin base_x = 10'd288; text_id = 3'd1; text_len = 6'd14; end
                    2'd2: begin base_x = 10'd328; text_id = 3'd3; text_len = 6'd9;  end
                    2'd3: begin base_x = 10'd352; text_id = 3'd4; text_len = 6'd6;  end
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
                    2'd3: begin base_x = 10'd280; text_id = 3'd5; text_len = 6'd15; end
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
