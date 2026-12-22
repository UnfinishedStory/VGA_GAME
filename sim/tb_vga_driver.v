`timescale 1ns / 1ps
// Self-checking full-frame VGA testbench (800x600@72 timing, 2x canvas zoom).
// Checks every one of the 692,640 pixel slots of one complete frame:
//   * positive HS/VS polarity and exact sync widths
//   * 1040x666 counters and 800x600 active window
//   * RGB = 0 during blanking
//   * RGB equals the correct 400x300 canvas word at every active pixel
//     (this verifies the 2x zoom and the synchronous-BRAM pipeline alignment).
module tb_vga_driver;
    localparam integer H_TOTAL = 1040, H_SYNC = 120, H_BACK = 64, H_ACTIVE = 800;
    localparam integer V_TOTAL = 666,  V_SYNC = 6,   V_BACK = 23, V_ACTIVE = 600;
    localparam integer FRAME_PIXELS = H_TOTAL * V_TOTAL;

    reg clk = 1'b0;
    always #5 clk = ~clk;              // 100 MHz
    reg rst = 1'b1;
    reg pix_ce = 1'b0;
    // Change pix_ce on the falling edge, equivalently to game_top's registered
    // divider, so the testbench sees a stable value at the active clock edge.
    always @(negedge clk) begin
        if (rst) pix_ce <= 1'b0;
        else     pix_ce <= ~pix_ce;
    end

    wire hsync, vsync, active_video, field_active;
    wire [11:0] rgb;
    wire [16:0] canvas_raddr;
    wire [9:0] screen_x, screen_y;
    reg  [11:0] canvas_rdata;
    reg  [11:0] mem [0:119999];

    vga_driver dut (
        .clk(clk), .rst(rst), .pix_ce(pix_ce), .video_enable(1'b1),
        .hsync(hsync), .vsync(vsync), .active_video(active_video),
        .field_active(field_active), .rgb(rgb),
        .canvas_raddr(canvas_raddr), .canvas_rdata(canvas_rdata),
        .screen_x(screen_x), .screen_y(screen_y)
    );

    // Same one-clock synchronous read behaviour as game_top.v.
    always @(posedge clk) begin
        if (pix_ce) canvas_rdata <= mem[canvas_raddr];
    end

    integer errors = 0;
    integer i;
    integer h_ref, v_ref;
    integer ticks, active_ticks, active_expected;
    integer hsync_ticks, hsync_expected;
    integer vsync_ticks, vsync_expected;
    integer field_active_ticks, field_active_expected, field_falls;
    integer cyc_h, cyc_v;
    reg exp_hs, exp_vs, exp_active, exp_field, prev_field;
    reg [11:0] exp_rgb;

    task fail;
        input [8*100-1:0] message;
        begin
            errors = errors + 1;
            if (errors <= 12)
                $display("FAIL @ %0t pixel (%0d,%0d): %0s", $time, h_ref, v_ref, message);
        end
    endtask

    initial begin
        for (i = 0; i < 120000; i = i + 1)
            mem[i] = (i * 13 + (i >> 8) * 7) & 12'hFFF;

        h_ref = 0; v_ref = 0;
        ticks = 0; active_ticks = 0; hsync_ticks = 0; vsync_ticks = 0;
        field_active_ticks = 0; field_falls = 0; prev_field = 1'b0;
        active_expected = H_ACTIVE * V_ACTIVE;
        hsync_expected = H_SYNC * V_TOTAL;
        vsync_expected = V_SYNC * H_TOTAL;
        // field_active spans lines 29..627 plus x=0..983 of line 628.
        field_active_expected = 599 * H_TOTAL + 984;

        repeat (4) @(posedge clk);
        @(negedge clk); rst = 1'b0;

        while (ticks < FRAME_PIXELS) begin
            @(posedge clk); #1;
            if (pix_ce) begin
                exp_hs = (h_ref < H_SYNC);
                exp_vs = (v_ref < V_SYNC);
                exp_active = (h_ref >= H_SYNC + H_BACK) && (h_ref < H_SYNC + H_BACK + H_ACTIVE) &&
                             (v_ref >= V_SYNC + V_BACK) && (v_ref < V_SYNC + V_BACK + V_ACTIVE);
                exp_field = (v_ref >= V_SYNC + V_BACK) &&
                            (v_ref < V_SYNC + V_BACK + V_ACTIVE) &&
                            !((v_ref == V_SYNC + V_BACK + V_ACTIVE - 1) &&
                              (h_ref >= H_SYNC + H_BACK + H_ACTIVE));
                if (exp_active)
                    exp_rgb = mem[((v_ref - V_SYNC - V_BACK) >> 1) * 400 +
                                  ((h_ref - H_SYNC - H_BACK) >> 1)];
                else
                    exp_rgb = 12'd0;

                if (hsync !== exp_hs) fail("hsync polarity/position mismatch");
                if (vsync !== exp_vs) fail("vsync polarity/position mismatch");
                if (active_video !== exp_active) fail("active_video window mismatch");
                if (field_active !== exp_field) fail("field_active blank-window marker mismatch");
                if (rgb !== exp_rgb) fail("RGB mismatch (zoom/address/pipeline)");
                if (exp_active && (screen_x !== (h_ref - H_SYNC - H_BACK) ||
                                   screen_y !== (v_ref - V_SYNC - V_BACK)))
                    fail("screen_x/screen_y not aligned with active video pixel");
                if (prev_field && !exp_field) field_falls = field_falls + 1;
                prev_field = exp_field;
                if (exp_hs) hsync_ticks = hsync_ticks + 1;
                if (exp_vs) vsync_ticks = vsync_ticks + 1;
                if (exp_active) active_ticks = active_ticks + 1;
                if (exp_field) field_active_ticks = field_active_ticks + 1;

                if (h_ref == H_TOTAL - 1) begin
                    h_ref = 0;
                    if (v_ref == V_TOTAL - 1) v_ref = 0;
                    else v_ref = v_ref + 1;
                end else begin
                    h_ref = h_ref + 1;
                end
                ticks = ticks + 1;
            end
        end

        if (active_ticks != active_expected) fail("active pixel count != 480000");
        if (hsync_ticks != hsync_expected) fail("hsync high pixel count mismatch");
        if (vsync_ticks != vsync_expected) fail("vsync high pixel count mismatch");
        if (field_active_ticks != field_active_expected) fail("field_active tick count mismatch");
        if (field_falls != 1) fail("field_active must fall exactly once per frame");
        if (h_ref != 0 || v_ref != 0) fail("frame did not wrap back to (0,0)");

        // Explicit timing figures in 100 MHz clock cycles, for the log.
        cyc_h = 2 * H_TOTAL;           // 2080 clk100 cycles per line
        cyc_v = 2 * H_TOTAL * V_TOTAL; // 1,385,280 clk100 cycles per frame
        if (ticks != FRAME_PIXELS) fail("pixel tick count mismatch");
        if (errors == 0)
            $display("PASS: tb_vga_driver: ticks=%0d active=%0d hsync_high=%0d vsync_high=%0d field_falls=%0d; line=%0d clk100, frame=%0d clk100",
                     ticks, active_ticks, hsync_ticks, vsync_ticks, field_falls, cyc_h, cyc_v);
        else
            $display("FAIL: tb_vga_driver errors=%0d", errors);
        $finish;
    end
endmodule
