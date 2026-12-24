`timescale 1ns / 1ps
// =============================================================================
// vga_driver.v
// -----------------------------------------------------------------------------
// 800x600 @ 72 Hz VGA timing for the Nexys A7-100T (VGA DAC is 12 bit).
//
//   Pixel clock : 50 MHz pixel tick, produced by game_top's 100 MHz / 2 CE.
//   Horizontal  : sync 120, back porch 64, active 800, front porch 56 (total 1040)
//   Vertical    : sync   6, back porch 23, active 600, front porch 37 (total  666)
//   Sync polarity: positive (HIGH during sync) for both HS and VS.
//
// The canvas is 400x300 RGB444 and is shown magnified 2x:
//     canvas_x = (screen_x >> 1), canvas_y = (screen_y >> 1).
//
// Timing alignment (important):
//   * h_cnt/v_cnt describe the pixel currently being timed.
//   * canvas_raddr is combinational from those counters, so the BRAM samples it
//     on the same pixel tick (pix_ce) that advances the counters.
//   * hsync/vsync/active_video are registered on that same tick.
//   * canvas_rdata is the BRAM output register updated on that tick.
// Therefore active_video, hsync, vsync and canvas_rdata are aligned pixel-for-pixel
// after the clock edge.  There is no extra one-pixel shift to compensate for.
// =============================================================================
module vga_driver #(
    parameter integer H_TOTAL  = 1040,
    parameter integer H_SYNC   = 120,
    parameter integer H_BACK   = 64,
    parameter integer H_ACTIVE = 800,
    parameter integer V_TOTAL  = 666,
    parameter integer V_SYNC   = 6,
    parameter integer V_BACK   = 23,
    parameter integer V_ACTIVE = 600
) (
    input  wire        clk,            // 100 MHz system clock (pixel ticks are enabled by pix_ce)
    input  wire        rst,            // synchronous, active-high
    input  wire        pix_ce,         // one-cycle enable at 50 MHz (every other 100 MHz clock)
    input  wire        video_enable,   // 0 until the first complete canvas has been drawn
    output reg         hsync,          // VGA HS, positive polarity
    output reg         vsync,          // VGA VS, positive polarity
    output reg         active_video,   // 1 only while presenting a visible pixel (not h/v blanking)
    output reg         field_active,   // 1 from start of line 29 until end of the last active line
    output wire [11:0] rgb,            // 12-bit RGB444, zero during blanking / video off
    output wire [16:0] canvas_raddr,   // BRAM read address for the pixel being timed
    input  wire [11:0] canvas_rdata,   // BRAM output corresponding to canvas_raddr
    // Registered screen-space coordinates aligned with active_video/rgb.
    // They are used only by the optional HUD overlay and do not affect timing.
    output reg  [9:0]  screen_x,       // 0..799 while active (h_offset >> 0)
    output reg  [9:0]  screen_y        // 0..599 while active (v_offset)
);

    localparam [10:0] H_SYNC_START   = 11'd0;
    localparam [10:0] H_SYNC_END     = H_SYNC[10:0];
    localparam [10:0] H_ACTIVE_START = H_SYNC + H_BACK;
    localparam [10:0] H_ACTIVE_END   = H_SYNC + H_BACK + H_ACTIVE;
    localparam [10:0] H_LAST         = H_TOTAL - 1;

    localparam [9:0] V_SYNC_END      = V_SYNC[9:0];
    localparam [9:0] V_ACTIVE_START  = V_SYNC + V_BACK;
    localparam [9:0] V_ACTIVE_END    = V_SYNC + V_BACK + V_ACTIVE;
    localparam [9:0] V_LAST          = V_TOTAL - 1;

    // 11-bit horizontal counter (0..1039) and 10-bit vertical counter (0..665).
    reg [10:0] h_cnt;
    reg [9:0]  v_cnt;

    // -------------------------------------------------------------------------
    // 组合逻辑：当前扫描计数是否位于有效显示区，以及画布坐标（2 倍放大）。
    // -------------------------------------------------------------------------
    wire h_active_now = (h_cnt >= H_ACTIVE_START) && (h_cnt < H_ACTIVE_END);
    wire v_active_now = (v_cnt >= V_ACTIVE_START) && (v_cnt < V_ACTIVE_END);

    wire [10:0] h_offset = h_cnt - H_ACTIVE_START;      // 0..799 while active
    wire [9:0]  v_offset = v_cnt - V_ACTIVE_START;      // 0..599 while active
    wire [9:0]  canvas_x = h_offset[10:1];              // x >> 1 -> 0..399
    wire [8:0]  canvas_y = v_offset[9:1];               // y >> 1 -> 0..299

    // Frame scheduler helper.  active_video drops at every horizontal blanking
    // interval, so it cannot mark the long vertical-blanking window.  field_active
    // stays high through horizontal blanking inside the active field, and drops
    // only after the LAST visible pixel of the frame (line 628, x = 983).
    // It rises at the start of line 29 (including the 184-pixel back porch).
    wire last_active_line = (v_cnt == V_ACTIVE_END - 10'd1);
    wire field_active_now = v_active_now && !(last_active_line && (h_cnt >= H_ACTIVE_END));

    // y * 400 = y * 256 + y * 128 + y * 16, kept at 17 bits (max 119999).
    function [16:0] canvas_row_base;
        input [8:0] y;
        reg [16:0] y_ext;
        begin
            y_ext = {8'd0, y};
            canvas_row_base = (y_ext << 8) + (y_ext << 7) + (y_ext << 4);
        end
    endfunction

    assign canvas_raddr = (h_active_now && v_active_now)
                        ? (canvas_row_base(canvas_y) + {8'd0, canvas_x})
                        : 17'd0;

    // 组合逻辑：消隐期间输出黑色；首个完整画面出现前也保持黑屏，避免 BRAM 上电内容闪现。
    assign rgb = (active_video && video_enable) ? canvas_rdata : 12'd0;

    // -------------------------------------------------------------------------
    // 时序逻辑：每个像素使能沿输出当前计数的同步/有效标志，然后计数器前进。
    // -------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            h_cnt        <= 11'd0;
            v_cnt        <= 10'd0;
            hsync        <= 1'b0;
            vsync        <= 1'b0;
            active_video <= 1'b0;
            field_active <= 1'b0;
            screen_x     <= 10'd0;
            screen_y     <= 10'd0;
        end else if (pix_ce) begin
            // Positive polarity: HS/VS are HIGH during their sync intervals.
            hsync        <= (h_cnt >= H_SYNC_START) && (h_cnt < H_SYNC_END);
            vsync        <= (v_cnt < V_SYNC_END);
            active_video <= h_active_now && v_active_now;
            field_active <= field_active_now;
            screen_x     <= h_offset[9:0];
            screen_y     <= v_offset;

            if (h_cnt == H_LAST) begin
                h_cnt <= 11'd0;
                if (v_cnt == V_LAST)
                    v_cnt <= 10'd0;
                else
                    v_cnt <= v_cnt + 10'd1;
            end else begin
                h_cnt <= h_cnt + 11'd1;
            end
        end
    end

endmodule
