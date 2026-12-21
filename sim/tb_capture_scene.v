`timescale 1ns / 1ps
// Optional documentation helper (not part of the regression pass/fail gate).
// It composites one attractive mid-game snapshot with the REAL canvas_writer
// and REAL COE-generated ROMs, then writes the resulting 400x300 canvas as
// plain hex to build/sim/captured_canvas.hex.  tools/canvas_to_png.py expands
// that to the 800x600 docs/images/gameplay_screenshot.png.
module tb_capture_scene;
    localparam integer N_ENEMIES = 8, N_BULLETS = 4, CANVAS_PIXELS = 120000;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst = 1'b1, start = 1'b0;
    reg [39:0] bg_desc_t, player_desc_t;
    reg [N_ENEMIES*40-1:0] enemies_desc_t;
    reg [N_BULLETS*40-1:0] bullets_desc_t;
    wire [12:0] bg_rom_addr;
    wire [10:0] enemy_rom_addr, player_rom_addr;
    wire [8:0] bullet_rom_addr;
    wire [15:0] bg_rom_data, enemy_rom_data, player_rom_data, bullet_rom_data;
    wire canvas_we, mask_re, mask_we;
    wire [16:0] canvas_waddr, mask_raddr, mask_waddr;
    wire [11:0] canvas_wdata;
    wire [3:0] mask_wdata;
    reg [3:0] mask_rdata;
    wire busy, done, hit_player;
    wire [N_BULLETS-1:0] hit_bullets;
    wire [N_BULLETS*3-1:0] hit_owners;
    reg [11:0] canvas_mem [0:CANVAS_PIXELS-1];
    reg [3:0] mask_mem [0:CANVAS_PIXELS-1];

    obj_rom_background u_rom_bg    (.clk(clk), .addr(bg_rom_addr),     .dout(bg_rom_data));
    obj_rom_enemy      u_rom_enemy (.clk(clk), .addr(enemy_rom_addr),  .dout(enemy_rom_data));
    obj_rom_player     u_rom_player(.clk(clk), .addr(player_rom_addr), .dout(player_rom_data));
    obj_rom_bullet     u_rom_bullet(.clk(clk), .addr(bullet_rom_addr), .dout(bullet_rom_data));
    canvas_writer #(.N_ENEMIES(N_ENEMIES), .N_BULLETS(N_BULLETS)) dut (
        .clk(clk), .rst(rst), .start(start),
        .bg_desc(bg_desc_t), .player_desc(player_desc_t),
        .enemies_desc(enemies_desc_t), .bullets_desc(bullets_desc_t),
        .bg_rom_addr(bg_rom_addr), .bg_rom_data(bg_rom_data),
        .enemy_rom_addr(enemy_rom_addr), .enemy_rom_data(enemy_rom_data),
        .player_rom_addr(player_rom_addr), .player_rom_data(player_rom_data),
        .bullet_rom_addr(bullet_rom_addr), .bullet_rom_data(bullet_rom_data),
        .canvas_we(canvas_we), .canvas_waddr(canvas_waddr), .canvas_wdata(canvas_wdata),
        .mask_re(mask_re), .mask_raddr(mask_raddr), .mask_rdata(mask_rdata),
        .mask_we(mask_we), .mask_waddr(mask_waddr), .mask_wdata(mask_wdata),
        .busy(busy), .done(done), .hit_player(hit_player),
        .hit_bullets(hit_bullets), .hit_owners(hit_owners)
    );
    always @(posedge clk) if (canvas_we) canvas_mem[canvas_waddr] <= canvas_wdata;
    always @(posedge clk) if (mask_we)   mask_mem[mask_waddr]     <= mask_wdata;
    always @(posedge clk) if (mask_re)   mask_rdata               <= mask_mem[mask_raddr];

    function [39:0] make_desc;
        input [1:0] prio; input sign, valid;
        input [8:0] left, top, right, bottom;
        begin make_desc = {prio, sign, valid, right, bottom, top, left}; end
    endfunction

    task set_enemy;
        input integer slot;
        input integer left, top, sign;
        begin
            enemies_desc_t[slot*40 +: 40] = make_desc(
                2'd1, sign[0], 1'b1, left[8:0], top[8:0], left + 31, top + 31
            );
        end
    endtask
    task set_bullet;
        input integer slot;
        input integer left, top, sign;
        begin
            bullets_desc_t[slot*40 +: 40] = make_desc(
                2'd3, sign[0], 1'b1, left[8:0], top[8:0], left + 15, top + 15
            );
        end
    endtask

    integer fd, y, x;
    initial begin
        bg_desc_t = 40'd0; player_desc_t = 40'd0;
        enemies_desc_t = 0; bullets_desc_t = 0;
        // One background frame selected for a bright star field.
        bg_desc_t = make_desc(2'd0, 1'b1, 1'b1, 9'd0, 9'd0, 9'd399, 9'd299);
        // Player near bottom center, two active bullets climbing from it.
        player_desc_t = make_desc(2'd2, 1'b0, 1'b1, 9'd184, 9'd268, 9'd215, 9'd299);
        set_bullet(0, 192, 120, 0);   // hitting / passing through enemy 0
        set_bullet(1, 192, 208, 1);   // just launched, pulse frame
        set_enemy(0, 184, 112, 1);
        set_enemy(1, 52, 58, 0);
        set_enemy(2, 308, 46, 1);
        set_enemy(3, 76, 164, 1);
        set_enemy(4, 324, 156, 0);
        set_enemy(5, 268, 22, 1);
        set_enemy(6, 16, 18, 0);
        repeat (4) @(posedge clk);
        @(negedge clk); rst = 0;
        @(negedge clk); start = 1;
        @(negedge clk); start = 0;
        @(posedge done); #1;
        if (!done || busy) begin
            $display("FAIL: capture writer did not finish cleanly");
            $finish;
        end
        fd = $fopen("build/sim/captured_canvas.hex", "w");
        if (fd == 0) begin
            $display("FAIL: could not open build/sim/captured_canvas.hex");
            $finish;
        end
        for (y = 0; y < 300; y = y + 1)
            for (x = 0; x < 400; x = x + 1)
                $fwrite(fd, "%03x\n", canvas_mem[y*400 + x]);
        $fclose(fd);
        $display("CAPTURE: wrote 120000 RGB444 pixels; hits bullet=%b owner=0x%03x player=%b",
                 hit_bullets, hit_owners, hit_player);
        $finish;
    end
endmodule
