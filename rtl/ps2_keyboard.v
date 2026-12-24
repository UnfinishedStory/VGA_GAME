`timescale 1ns / 1ps
// =============================================================================
// ps2_keyboard.v -- synchronous PS/2 receive + Set-2 scan-code decoder
// -----------------------------------------------------------------------------
// On the Nexys A7-100T the on-board USB HID host (J5, "USB HOST") converts a
// USB keyboard into PS/2 Scan Code Set 2 on the PS2_CLK / PS2_DATA pins
// (F4 / B2).  This module:
//   * synchronizes PS2_CLK and PS2_DATA to the 100 MHz clock and applies a
//     ~320 ns digital glitch filter (the official Digilent demo also filters
//     these lines before using them);
//   * detects PS/2 clock falling edges and samples 11-bit frames
//     (start, 8 data bits LSB first, parity, stop).  Like the official digilent
//     PS2Receiver, it ignores the parity/stop values instead of rejecting the
//     whole frame; this keeps compatibility with the on-board USB-HID bridge;
//   * decodes Set-2 make/break sequences, including the E0 extended prefix;
//   * exposes debounced-free key levels for steering and one-cycle key-press
//     pulses for actions.  A PS/2 keyboard is already much slower than the
//     system clock, so it needs no 10 ms counter debounce.
//
// Keyboard map:
//   A / D or Left / Right arrow : left / right level
//   Space or J                  : fire press
//   Enter                       : start / restart press
//   P or Esc                    : pause / resume press
//   M                           : toggle EASY / HARD mode on START or GAME_OVER
//
// The keyboard is an optional enhancement: the on-board buttons still work,
// and game_top ORs both sources together.
// =============================================================================
module ps2_keyboard (
    input  wire clk,          // 100 MHz system clock
    input  wire rst,          // synchronous active-high reset
    input  wire ps2_clk,      // PS2_CLK from the USB-HID host bridge, F4
    input  wire ps2_data,     // PS2_DATA from the USB-HID host bridge, B2
    output reg  left_level,   // 1 while A or Left arrow is held
    output reg  right_level,  // 1 while D or Right arrow is held
    output reg  fire_press,   // 1-cycle pulse on Space or J make
    output reg  start_press,  // 1-cycle pulse on Enter make
    output reg  pause_press,  // 1-cycle pulse on P or Esc make
    output reg  mode_press,   // 1-cycle pulse on M make (toggle difficulty)
    output reg  activity_led  // stretched ~150 ms activity indicator for LED10
);

    // -------------------------------------------------------------------------
    // Two-flop synchronizers, then a 32-sample stability filter on each line.
    // A real PS/2 edge is far slower than 320 ns, while contact/line ringing
    // is much shorter.  The official Digilent demo uses an equivalent
    // debouncer; this avoids counting the same edge two or three times.
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] clk_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] data_sync;
    reg [5:0] clk_filter_cnt, data_filter_cnt;
    reg clk_filtered, data_filtered, clk_filtered_d;
    always @(posedge clk) begin
        if (rst) begin
            clk_sync       <= 2'b11;
            data_sync      <= 2'b11;
            clk_filter_cnt <= 6'd0;
            data_filter_cnt<= 6'd0;
            clk_filtered   <= 1'b1;
            data_filtered  <= 1'b1;
            clk_filtered_d <= 1'b1;
        end else begin
            clk_sync  <= {clk_sync[0], ps2_clk};
            data_sync <= {data_sync[0], ps2_data};

            // Accept a new level only after it has been stable for 32 clocks.
            if (clk_sync[1] == clk_filtered) begin
                clk_filter_cnt <= 6'd0;
            end else if (clk_filter_cnt == 6'd31) begin
                clk_filtered   <= clk_sync[1];
                clk_filter_cnt <= 6'd0;
            end else begin
                clk_filter_cnt <= clk_filter_cnt + 6'd1;
            end
            if (data_sync[1] == data_filtered) begin
                data_filter_cnt <= 6'd0;
            end else if (data_filter_cnt == 6'd31) begin
                data_filtered   <= data_sync[1];
                data_filter_cnt <= 6'd0;
            end else begin
                data_filter_cnt <= data_filter_cnt + 6'd1;
            end
            clk_filtered_d <= clk_filtered;
        end
    end
    wire clk_fall = clk_filtered_d && !clk_filtered;

    // -------------------------------------------------------------------------
    // Frame receiver: start + 8 data bits + parity + stop = 11 clocks.
    // PS/2 data is sampled while PS2_CLK is LOW (on the falling edge).
    // The parity/stop bits are clocked but intentionally not used to reject a
    // frame (matching Digilent's reference receiver).
    // -------------------------------------------------------------------------
    reg [7:0] shift;
    reg [3:0] bit_count;
    reg       rx_valid;
    reg [7:0] rx_data;

    always @(posedge clk) begin
        if (rst) begin
            shift     <= 8'd0;
            bit_count <= 4'd0;
            rx_valid  <= 1'b0;
            rx_data   <= 8'd0;
        end else begin
            rx_valid <= 1'b0;
            if (clk_fall) begin
                case (bit_count)
                    4'd0: begin
                        // Start bit must be 0; otherwise ignore and wait for the next frame.
                        if (data_filtered == 1'b0)
                            bit_count <= 4'd1;
                    end
                    4'd1, 4'd2, 4'd3, 4'd4,
                    4'd5, 4'd6, 4'd7, 4'd8: begin
                        shift[bit_count - 4'd1] <= data_filtered;
                        bit_count <= bit_count + 4'd1;
                    end
                    4'd9: begin
                        // Parity is consumed but not checked, as in the Digilent demo.
                        bit_count <= 4'd10;
                    end
                    4'd10: begin
                        // 11th clock: the eight data bits form one scan code.
                        // Accept regardless of parity/stop to match the reference
                        // receiver and tolerate the USB-HID bridge's framing.
                        rx_data  <= shift;
                        rx_valid <= 1'b1;
                        bit_count <= 4'd0;
                    end
                    default: bit_count <= 4'd0;
                endcase
            end
        end
    end

    // -------------------------------------------------------------------------
    // LED10 activity indicator: on for about 150 ms after any received frame.
    // If pressing a keyboard key never lights LED10, the problem is upstream of
    // the scan-code decoder (cable/port or bitstream), not the A/D mapping.
    // -------------------------------------------------------------------------
    reg [23:0] activity_cnt;
    always @(posedge clk) begin
        if (rst) begin
            activity_led <= 1'b0;
            activity_cnt <= 24'd0;
        end else if (rx_valid) begin
            activity_led <= 1'b1;
            activity_cnt <= 24'd0;
        end else if (activity_led) begin
            if (activity_cnt == 24'd14_999_999)
                activity_led <= 1'b0;
            else
                activity_cnt <= activity_cnt + 24'd1;
        end
    end

    // -------------------------------------------------------------------------
    // Scan Code Set 2 decode.  Prefixes: E0 extended, F0 break.
    // Only the keys needed by the game are decoded; other scan codes are
    // consumed normally and do not disturb the key state.
    // -------------------------------------------------------------------------
    reg ext_prefix;
    reg break_prefix;
    always @(posedge clk) begin
        if (rst) begin
            ext_prefix   <= 1'b0;
            break_prefix <= 1'b0;
            left_level   <= 1'b0;
            right_level  <= 1'b0;
            fire_press   <= 1'b0;
            start_press  <= 1'b0;
            pause_press  <= 1'b0;
            mode_press   <= 1'b0;
        end else begin
            // Action pulses default low and last exactly one 100 MHz cycle.
            fire_press  <= 1'b0;
            start_press <= 1'b0;
            pause_press <= 1'b0;
            mode_press  <= 1'b0;

            if (rx_valid) begin
                if (rx_data == 8'hE0) begin
                    ext_prefix <= 1'b1;
                end else if (rx_data == 8'hF0) begin
                    break_prefix <= 1'b1;
                end else begin
                    if (!break_prefix) begin
                        // ---------------- make codes ----------------
                        if (!ext_prefix) begin
                            case (rx_data)
                                8'h1C: left_level  <= 1'b1;  // A
                                8'h23: right_level <= 1'b1;  // D
                                8'h29: fire_press  <= 1'b1;  // Space
                                8'h3B: fire_press  <= 1'b1;  // J
                                8'h5A: start_press <= 1'b1;  // Enter
                                8'h4D: pause_press <= 1'b1;  // P
                                8'h76: pause_press <= 1'b1;  // Esc
                                8'h3A: mode_press  <= 1'b1;  // M
                                default: ;
                            endcase
                        end else begin
                            case (rx_data)
                                8'h6B: left_level  <= 1'b1;  // Left arrow (E0 6B)
                                8'h74: right_level <= 1'b1;  // Right arrow (E0 74)
                                default: ;
                            endcase
                        end
                    end else begin
                        // ---------------- break codes ---------------
                        if (!ext_prefix) begin
                            case (rx_data)
                                8'h1C: left_level  <= 1'b0;  // A released
                                8'h23: right_level <= 1'b0;  // D released
                                default: ;
                            endcase
                        end else begin
                            case (rx_data)
                                8'h6B: left_level  <= 1'b0;  // Left arrow released
                                8'h74: right_level <= 1'b0;  // Right arrow released
                                default: ;
                            endcase
                        end
                    end
                    // A key code consumes both prefix states.
                    ext_prefix   <= 1'b0;
                    break_prefix <= 1'b0;
                end
            end
        end
    end

endmodule
