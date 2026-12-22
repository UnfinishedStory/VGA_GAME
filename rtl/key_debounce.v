`timescale 1ns / 1ps
// =============================================================================
// key_debounce.v
// -----------------------------------------------------------------------------
// 2-FF synchronizer + counter debounce + one-clock press/release pulses.
// This module's raw-pin interface expects active-low (released = 1, pressed = 0).
// NOTE: the physical Nexys A7 BTN* pins are active-high; game_top inverts them
// before this block.  The inversion keeps this reusable debouncer and its
// standalone simulation contract unchanged.
//
//   level   : debounced, active-high button state (use for continuous steering)
//   press   : one-clock pulse after a clean released -> pressed transition
//   release_pulse : one-clock pulse after a clean pressed -> released transition
//
// DEBOUNCE_CYCLES is the number of identical synchronized samples required:
//   1_000_000 -> 10 ms at 100 MHz (default, used on hardware)
//   4         -> fast simulation
// The counter is 20 bits, so DEBOUNCE_CYCLES must be in 1..1,048,576.
// =============================================================================
module key_debounce #(
    parameter integer DEBOUNCE_CYCLES = 1_000_000
) (
    input  wire clk,        // 100 MHz system clock
    input  wire rst,        // synchronous, active-high
    input  wire key_n,      // raw active-low pushbutton pin (asynchronous)
    output wire level,      // debounced active-high level
    output wire press,         // single-cycle rising-edge pulse
    output wire release_pulse  // single-cycle falling-edge pulse
);

    localparam [19:0] COUNT_LAST = DEBOUNCE_CYCLES - 1;

    // 异步按键先打两拍，降低亚稳态传播概率。
    (* ASYNC_REG = "TRUE" *) reg [1:0] key_sync;
    reg [19:0] count;
    reg        stable_level;
    reg        stable_level_d;

    // 原始按键为低有效，同步后转成高有效。
    wire pressed_sample = ~key_sync[1];

    always @(posedge clk) begin
        if (rst) begin
            key_sync       <= 2'b11;   // 复位后视为“未按下”，避免误触发起始键
            count          <= 20'd0;
            stable_level   <= 1'b0;
            stable_level_d <= 1'b0;
        end else begin
            key_sync       <= {key_sync[0], key_n};
            stable_level_d <= stable_level;

            // 只有同步后的电平持续保持 DEBOUNCE_CYCLES 拍，才更新稳定输出。
            if (pressed_sample == stable_level) begin
                count <= 20'd0;
            end else if (count >= COUNT_LAST) begin
                count        <= 20'd0;
                stable_level <= pressed_sample;
            end else begin
                count <= count + 20'd1;
            end
        end
    end

    assign level         = stable_level;
    assign press         =  stable_level & ~stable_level_d;
    assign release_pulse = ~stable_level &  stable_level_d;

endmodule
