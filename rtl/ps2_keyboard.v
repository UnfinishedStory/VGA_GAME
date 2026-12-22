`timescale 1ns / 1ps
// =============================================================================
// ps2_keyboard.v -- synchronous PS/2 receive + Set-2 scan-code decoder
// -----------------------------------------------------------------------------
// On the Nexys A7-100T the on-board USB HID host (J5, "USB HOST") converts a
// USB keyboard into PS/2 Scan Code Set 2 on the PS2_CLK / PS2_DATA pins
// (F4 / B2).  This module:
//   * synchronizes PS2_CLK and PS2_DATA to the 100 MHz clock;
//   * detects PS/2 clock falling edges and samples 11-bit frames
//     (start, 8 data bits LSB first, odd parity, stop);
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
    output reg  pause_press   // 1-cycle pulse on P or Esc make
);

    // -------------------------------------------------------------------------
    // Two-flop synchronizers plus one history stage for edge detection.
    // The PS/2 clock is a few tens of kHz; sampling it at 100 MHz is ample.
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [2:0] clk_sync;
    (* ASYNC_REG = "TRUE" *) reg [1:0] data_sync;
    always @(posedge clk) begin
        if (rst) begin
            clk_sync  <= 3'b111;
            data_sync <= 2'b11;
        end else begin
            clk_sync  <= {clk_sync[1:0], ps2_clk};
            data_sync <= {data_sync[0], ps2_data};
        end
    end
    wire clk_fall = clk_sync[2] && !clk_sync[1];

    // -------------------------------------------------------------------------
    // Frame receiver: start + 8 data bits + odd parity + stop = 11 clocks.
    // PS/2 data is sampled while PS2_CLK is LOW (on the falling edge).
    // -------------------------------------------------------------------------
    reg [7:0] shift;
    reg [3:0] bit_count;
    reg       parity_ok;
    reg       rx_valid;
    reg [7:0] rx_data;

    always @(posedge clk) begin
        if (rst) begin
            shift     <= 8'd0;
            bit_count <= 4'd0;
            parity_ok <= 1'b0;
            rx_valid  <= 1'b0;
            rx_data   <= 8'd0;
        end else begin
            rx_valid <= 1'b0;
            if (clk_fall) begin
                case (bit_count)
                    4'd0: begin
                        // Start bit must be 0; otherwise ignore and wait for the next frame.
                        if (data_sync[1] == 1'b0)
                            bit_count <= 4'd1;
                    end
                    4'd1, 4'd2, 4'd3, 4'd4,
                    4'd5, 4'd6, 4'd7, 4'd8: begin
                        shift[bit_count - 4'd1] <= data_sync[1];
                        bit_count <= bit_count + 4'd1;
                    end
                    4'd9: begin
                        // Odd parity: data bits + parity bit must have odd weight.
                        parity_ok <= data_sync[1] ^ (^shift);
                        bit_count <= 4'd10;
                    end
                    4'd10: begin
                        // Stop bit must be 1; a good frame becomes a one-cycle strobe.
                        if (data_sync[1] && parity_ok) begin
                            rx_data  <= shift;
                            rx_valid <= 1'b1;
                        end
                        bit_count <= 4'd0;
                    end
                    default: bit_count <= 4'd0;
                endcase
            end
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
        end else begin
            // Action pulses default low and last exactly one 100 MHz cycle.
            fire_press  <= 1'b0;
            start_press <= 1'b0;
            pause_press <= 1'b0;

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
