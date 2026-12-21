`timescale 1ns / 1ps
// Self-checking testbench for canvas_writer + the four generated COE ROMs.
//
// The golden model independently composites every one of the 120,000 canvas
// pixels from the same ROM contents, respecting alpha and priority.  It checks:
//   1. background-only fill clears the whole canvas and owner mask;
//   2. full scene: opaque enemies/player/bullets, transparent pixels, 2-frame
//      sign selection, all four priority layers, per-bullet collision owner,
//      duplicate bullets on one enemy, and pixel-exact player collision;
//   3. a bullet whose bounding box overlaps an enemy but whose opaque pixels do
//      not touch an opaque enemy pixel -> NO hit (pixel-level, not AABB);
//   4. worst-case render fits inside the 137,760-clock vertical blanking window.
module tb_canvas_writer;
    localparam integer N_ENEMIES = 8;
    localparam integer N_BULLETS = 4;
    localparam integer CANVAS_PIXELS = 120000;
    localparam integer BLANK_BUDGET = 137760;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst = 1'b1;
    reg start = 1'b0;

    reg [39:0] bg_desc_t;
    reg [39:0] player_desc_t;
    reg [N_ENEMIES*40-1:0] enemies_desc_t;
    reg [N_BULLETS*40-1:0] bullets_desc_t;

    wire [12:0] bg_rom_addr;
    wire [10:0] enemy_rom_addr, player_rom_addr;
    wire [8:0]  bullet_rom_addr;
    wire [15:0] bg_rom_data, enemy_rom_data, player_rom_data, bullet_rom_data;

    wire canvas_we, mask_re, mask_we;
    wire [16:0] canvas_waddr, mask_raddr, mask_waddr;
    wire [11:0] canvas_wdata;
    wire [3:0] mask_wdata;
    reg  [3:0] mask_rdata;
    wire busy, done, hit_player;
    wire [N_BULLETS-1:0] hit_bullets;
    wire [N_BULLETS*3-1:0] hit_owners;

    reg [11:0] canvas_mem [0:CANVAS_PIXELS-1];
    reg [3:0]  mask_mem   [0:CANVAS_PIXELS-1];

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

    // Synchronous BRAM write/read models, identical to game_top.v.
    always @(posedge clk) if (canvas_we) canvas_mem[canvas_waddr] <= canvas_wdata;
    always @(posedge clk) if (mask_we)   mask_mem[mask_waddr]     <= mask_wdata;
    always @(posedge clk) if (mask_re)   mask_rdata               <= mask_mem[mask_raddr];

    integer errors = 0;
    integer render_edges = 0;
    integer worst_edges = 0;
    integer last_edges = 0;

    // Count from the start-accept clock through the done clock inclusive.
    always @(posedge clk) begin
        if (rst)
            render_edges <= 0;
        else if (start && !busy)
            render_edges <= 0;
        else if (busy)
            render_edges <= render_edges + 1;
    end

    function [39:0] make_desc;
        input [1:0] prio;
        input sign;
        input valid;
        input [8:0] left, top, right, bottom;
        begin
            make_desc = {prio, sign, valid, right, bottom, top, left};
        end
    endfunction

    // Golden expectation registers, filled by compute_expected.
    reg         exp_hit_player;
    reg [N_BULLETS-1:0] exp_hit_bullets;
    reg [N_BULLETS*3-1:0] exp_hit_owners;
    integer     expected_canvas_errors;

    task fail;
        input [8*120-1:0] message;
        begin
            errors = errors + 1;
            if (errors <= 20)
                $display("FAIL @ %0t: %0s", $time, message);
        end
    endtask

    // Full-frame software model.  Uses the ROM contents from the four generated
    // modules but implements its own coordinate/alpha/priority/collision logic.
    task compute_expected;
        integer x, y, s, addr;
        integer left, top, right, bottom, sign, ox, oy, slot;
        reg [39:0] desc;
        reg [15:0] word;
        reg [11:0] color;
        reg [3:0] mask;
        begin
            exp_hit_player = 1'b0;
            exp_hit_bullets = {N_BULLETS{1'b0}};
            exp_hit_owners = {(N_BULLETS*3){1'b0}};
            expected_canvas_errors = 0;

            for (y = 0; y < 300; y = y + 1) begin
                for (x = 0; x < 400; x = x + 1) begin
                    // 1. Background tile, always opaque.
                    addr = (bg_desc_t[37] << 12) | ((y & 63) << 6) | (x & 63);
                    word = u_rom_bg.rom[addr];
                    color = word[14:3];
                    mask = 4'b0000;

                    // 2. Enemies in ascending slot order (later opaque enemy owns mask pixel).
                    for (s = 0; s < N_ENEMIES; s = s + 1) begin
                        desc = enemies_desc_t[s*40 +: 40];
                        if (desc[36]) begin
                            left = desc[8:0]; top = desc[17:9];
                            right = desc[35:27]; bottom = desc[26:18];
                            sign = desc[37];
                            if (x >= left && x <= right && y >= top && y <= bottom) begin
                                ox = x - left;
                                oy = y - top;
                                word = u_rom_enemy.rom[(sign << 10) | (oy << 5) | ox];
                                if (word[15]) begin
                                    color = word[14:3];
                                    mask = {1'b1, s[2:0]};
                                end
                            end
                        end
                    end

                    // 3. Player.
                    desc = player_desc_t;
                    if (desc[36]) begin
                        left = desc[8:0]; top = desc[17:9];
                        right = desc[35:27]; bottom = desc[26:18];
                        sign = desc[37];
                        if (x >= left && x <= right && y >= top && y <= bottom) begin
                            ox = x - left;
                            oy = y - top;
                            word = u_rom_player.rom[(sign << 10) | (oy << 5) | ox];
                            if (word[15]) begin
                                color = word[14:3];
                                if (mask[3]) exp_hit_player = 1'b1;
                            end
                        end
                    end

                    // 4. Bullets.
                    for (s = 0; s < N_BULLETS; s = s + 1) begin
                        desc = bullets_desc_t[s*40 +: 40];
                        if (desc[36]) begin
                            left = desc[8:0]; top = desc[17:9];
                            right = desc[35:27]; bottom = desc[26:18];
                            sign = desc[37];
                            if (x >= left && x <= right && y >= top && y <= bottom) begin
                                ox = x - left;
                                oy = y - top;
                                word = u_rom_bullet.rom[(sign << 8) | (oy << 4) | ox];
                                if (word[15]) begin
                                    color = word[14:3];
                                    if (mask[3] && !exp_hit_bullets[s]) begin
                                        exp_hit_bullets[s] = 1'b1;
                                        slot = s;
                                        exp_hit_owners[slot*3 +: 3] = mask[2:0];
                                    end
                                end
                            end
                        end
                    end

                    if (canvas_mem[y*400 + x] !== color) begin
                        expected_canvas_errors = expected_canvas_errors + 1;
                        if (expected_canvas_errors <= 8)
                            fail("canvas pixel differs from golden composite");
                    end
                    if (mask_mem[y*400 + x] !== mask) begin
                        expected_canvas_errors = expected_canvas_errors + 1;
                        if (expected_canvas_errors <= 8)
                            fail("enemy owner mask differs from golden composite");
                    end
                end
            end
        end
    endtask

    task run_render;
        begin
            if (busy !== 1'b0) fail("writer not idle before start");
            @(negedge clk); start = 1'b1;
            @(negedge clk); start = 1'b0;
            @(posedge done); #1;
            last_edges = render_edges;
            if (last_edges > worst_edges) worst_edges = last_edges;
            if (last_edges >= BLANK_BUDGET)
                fail("render did not beat the vertical blanking budget");
            if (busy !== 1'b0) fail("busy should be low on done pulse");
        end
    endtask

    task clear_descs;
        begin
            bg_desc_t = 40'd0;
            player_desc_t = 40'd0;
            enemies_desc_t = {(N_ENEMIES*40){1'b0}};
            bullets_desc_t = {(N_BULLETS*40){1'b0}};
        end
    endtask

    integer px, py;
    integer s;
    reg [15:0] pword, bword, eword;
    initial begin
        $display("tb_canvas_writer: start");
        clear_descs;
        repeat (4) @(posedge clk);
        @(negedge clk); rst = 1'b0;

        // ---------------------------------------------------------------------
        // 1. Background-only fill
        // ---------------------------------------------------------------------
        bg_desc_t = make_desc(2'd0, 1'b0, 1'b1, 9'd0, 9'd0, 9'd399, 9'd299);
        run_render;
        for (py = 0; py < 300; py = py + 1)
            for (px = 0; px < 400; px = px + 1)
                if (mask_mem[py*400 + px] !== 4'b0000) fail("background pass left mask set");
        compute_expected;
        if (hit_player !== 1'b0 || hit_bullets !== 4'b0000) fail("background-only render reported a hit");
        $display("  background-only frame: %0d clocks", last_edges);

        // ---------------------------------------------------------------------
        // 2. Full priority/collision scene
        // ---------------------------------------------------------------------
        clear_descs;
        bg_desc_t = make_desc(2'd0, 1'b0, 1'b1, 9'd0, 9'd0, 9'd399, 9'd299);
        player_desc_t = make_desc(2'd2, 1'b0, 1'b1, 9'd184, 9'd268, 9'd215, 9'd299);
        enemies_desc_t[0*40 +: 40] = make_desc(2'd1, 1'b0, 1'b1, 9'd184, 9'd250, 9'd215, 9'd281);
        enemies_desc_t[1*40 +: 40] = make_desc(2'd1, 1'b0, 1'b1, 9'd100, 9'd100, 9'd131, 9'd131);
        enemies_desc_t[2*40 +: 40] = make_desc(2'd1, 1'b1, 1'b1, 9'd260, 9'd80,  9'd291, 9'd111);
        enemies_desc_t[3*40 +: 40] = make_desc(2'd1, 1'b0, 1'b0, 9'd0,   9'd0,   9'd31,  9'd31);
        bullets_desc_t[0*40 +: 40] = make_desc(2'd3, 1'b0, 1'b1, 9'd108, 9'd104, 9'd123, 9'd119);
        bullets_desc_t[1*40 +: 40] = make_desc(2'd3, 1'b0, 1'b1, 9'd108, 9'd104, 9'd123, 9'd119);
        bullets_desc_t[2*40 +: 40] = make_desc(2'd3, 1'b0, 1'b1, 9'd192, 9'd268, 9'd207, 9'd283);
        bullets_desc_t[3*40 +: 40] = make_desc(2'd3, 1'b0, 1'b1, 9'd100, 9'd94,  9'd115, 9'd109);

        run_render;
        compute_expected;
        if (hit_player !== exp_hit_player) fail("hit_player mismatch");
        if (hit_bullets !== exp_hit_bullets) fail("hit_bullets mismatch");
        if (hit_owners !== exp_hit_owners) fail("hit_owners mismatch");
        if (hit_player !== 1'b1) fail("golden scene must detect player/enemy collision");
        if (hit_bullets !== 4'b0111) fail("golden scene expected hit_bullets=0111");
        if (hit_owners !== 12'h009) fail("golden scene expected owners [0]=1,[1]=1,[2]=0");
        if (expected_canvas_errors != 0) fail("full scene canvas/mask mismatch");

        // Explicit spot checks for the four priority layers.
        pword = u_rom_player.rom[0*1024 + (276-268)*32 + (196-184)];
        eword = u_rom_enemy.rom [0*1024 + (252-250)*32 + (199-184)];
        bword = u_rom_bullet.rom[0*256  + (270-268)*16 + (199-192)];
        if (canvas_mem[276*400 + 196] !== pword[14:3]) fail("player-over-enemy-over-bg pixel wrong");
        if (canvas_mem[252*400 + 199] !== eword[14:3]) fail("enemy-over-bg pixel wrong");
        if (canvas_mem[270*400 + 199] !== bword[14:3]) fail("bullet-over-player-over-enemy pixel wrong");
        if (canvas_mem[270*400 + 199] === pword[14:3]) fail("bullet did not take top priority");
        if (mask_mem[270*400 + 199] !== 4'b1000) fail("owner mask should remain enemy 0 under player/bullet");
        $display("  full scene: %0d clocks, hit_player=%b hit_bullets=%b owners=0x%03x",
                 last_edges, hit_player, hit_bullets, hit_owners);

        // ---------------------------------------------------------------------
        // 3. Deep bounding-box overlap with zero opaque overlap => miss.
        // ---------------------------------------------------------------------
        clear_descs;
        bg_desc_t = make_desc(2'd0, 1'b1, 1'b1, 9'd0, 9'd0, 9'd399, 9'd299);
        enemies_desc_t[1*40 +: 40] = make_desc(2'd1, 1'b0, 1'b1, 9'd100, 9'd100, 9'd131, 9'd131);
        bullets_desc_t[0*40 +: 40] = make_desc(2'd3, 1'b0, 1'b1, 9'd100, 9'd94,  9'd115, 9'd109);
        run_render;
        compute_expected;
        if (hit_player !== 1'b0) fail("transparent-only overlap produced player hit");
        if (hit_bullets !== 4'b0000 || hit_owners !== 12'h000)
            fail("transparent-only overlap produced bullet hit (AABB bug)");
        if (expected_canvas_errors != 0) fail("transparent-only scene canvas/mask mismatch");
        $display("  transparent-overlap scene: %0d clocks, no false hit", last_edges);

        // ---------------------------------------------------------------------
        // 4. Worst-case occupancy: all 8 enemies, player and all 4 bullets valid.
        //    This is the maximum 130,240 pixel issues the canvas can produce.
        // ---------------------------------------------------------------------
        clear_descs;
        bg_desc_t = make_desc(2'd0, 1'b0, 1'b1, 9'd0, 9'd0, 9'd399, 9'd299);
        player_desc_t = make_desc(2'd2, 1'b0, 1'b1, 9'd184, 9'd268, 9'd215, 9'd299);
        for (s = 0; s < N_ENEMIES; s = s + 1)
            enemies_desc_t[s*40 +: 40] = make_desc(
                2'd1, s[0], 1'b1,
                10 + s*42, 20 + s*22, 10 + s*42 + 31, 20 + s*22 + 31
            );
        for (s = 0; s < N_BULLETS; s = s + 1)
            bullets_desc_t[s*40 +: 40] = make_desc(
                2'd3, s[0], 1'b1,
                30 + s*64, 180 + s*8, 30 + s*64 + 15, 180 + s*8 + 15
            );
        run_render;
        compute_expected;
        if (hit_player !== exp_hit_player || hit_bullets !== exp_hit_bullets ||
            hit_owners !== exp_hit_owners)
            fail("dense-scene collision outputs differ from golden model");
        if (expected_canvas_errors != 0) fail("dense-scene canvas/mask mismatch");
        $display("  dense worst-case scene: %0d clocks (8 enemies + player + 4 bullets)", last_edges);

        // ---------------------------------------------------------------------
        // 5. Invalid sprite slots must be skipped, black bg fallback still clears.
        // ---------------------------------------------------------------------
        clear_descs;
        bg_desc_t = make_desc(2'd0, 1'b0, 1'b0, 9'd0, 9'd0, 9'd399, 9'd299);
        run_render;
        for (py = 0; py < 300; py = py + 1)
            for (px = 0; px < 400; px = px + 1) begin
                if (canvas_mem[py*400 + px] !== 12'h000) fail("invalid bg fallback must fill black");
                if (mask_mem[py*400 + px] !== 4'b0000) fail("invalid bg fallback must clear mask");
            end
        $display("  invalid-background fallback: %0d clocks", last_edges);

        if (worst_edges >= BLANK_BUDGET)
            fail("worst render exceeds blanking budget");
        if (errors == 0)
            $display("PASS: tb_canvas_writer: worst render=%0d clocks, blank budget=%0d, margin=%0d clocks",
                     worst_edges, BLANK_BUDGET, BLANK_BUDGET - worst_edges);
        else
            $display("FAIL: tb_canvas_writer errors=%0d", errors);
        $finish;
    end
endmodule
