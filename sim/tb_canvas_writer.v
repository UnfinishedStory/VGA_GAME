`timescale 1ns / 1ps
// Self-checking testbench for canvas_writer + the generated COE ROMs.
//
// The golden model independently composites every one of the 120,000 canvas
// pixels from the same ROM contents, respecting alpha and priority.  It checks:
//   1. background-only fill clears the whole canvas and owner mask;
//   2. full scene: opaque enemies/power-ups/player/helper/bullets/enemy-bullets,
//      transparent pixels, 2-frame sign selection, all render layers, per-bullet
//      collision owner, duplicate bullets on one enemy, and pixel-exact player
//      collision from both enemies and enemy bullets;
//   3. a bullet whose bounding box overlaps an enemy but whose opaque pixels do
//      not touch an opaque enemy pixel -> NO hit (pixel-level, not AABB);
//   4. worst-case render fits inside the 137,760-clock vertical blanking window.
module tb_canvas_writer;
    localparam integer N_ENEMIES = 8;
    localparam integer N_BULLETS = 8;
    localparam integer N_EBULLETS = 6;
    localparam integer N_POWERUPS = 2;
    localparam integer N_DARTS = 4;
    localparam integer N_HELPERS = 2;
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
    reg [N_EBULLETS*40-1:0] ebullets_desc_t;
    reg [N_POWERUPS*40-1:0] powerups_desc_t;
    reg [N_POWERUPS*3-1:0] powerup_types_t;
    reg [N_HELPERS*40-1:0] helper_desc_t;
    reg [39:0] boss_desc_t;
    reg [N_DARTS*40-1:0] darts_desc_t;

    wire [12:0] bg_rom_addr;
    wire [10:0] enemy_rom_addr, player_rom_addr;
    wire [8:0]  bullet_rom_addr;
    wire [8:0]  ebullet_rom_addr;
    wire [11:0] powerup_rom_addr;
    wire [10:0] boss_rom_addr;
    wire [8:0]  dart_rom_addr;
    wire [15:0] bg_rom_data, enemy_rom_data, player_rom_data, bullet_rom_data, ebullet_rom_data, powerup_rom_data;
    wire [15:0] boss_rom_data, dart_rom_data;

    wire canvas_we, mask_re, mask_we;
    wire pmask_re, pmask_we;
    wire [16:0] canvas_waddr, mask_raddr, mask_waddr, pmask_raddr, pmask_waddr;
    wire [11:0] canvas_wdata;
    wire [3:0] mask_wdata;
    wire pmask_wdata;
    reg  [3:0] mask_rdata;
    reg  pmask_rdata;
    wire busy, done, hit_player;
    wire [N_BULLETS-1:0] hit_bullets;
    wire [N_BULLETS*3-1:0] hit_owners;
    wire [N_ENEMIES-1:0] hit_enemies;
    wire [N_EBULLETS-1:0] hit_ebullets;

    reg [11:0] canvas_mem [0:CANVAS_PIXELS-1];
    reg [3:0]  mask_mem   [0:CANVAS_PIXELS-1];
    reg        pmask_mem  [0:CANVAS_PIXELS-1];

    obj_rom_background u_rom_bg    (.clk(clk), .addr(bg_rom_addr),     .dout(bg_rom_data));
    obj_rom_enemy      u_rom_enemy (.clk(clk), .addr(enemy_rom_addr),  .dout(enemy_rom_data));
    obj_rom_player     u_rom_player(.clk(clk), .addr(player_rom_addr), .dout(player_rom_data));
    obj_rom_bullet     u_rom_bullet(.clk(clk), .addr(bullet_rom_addr), .dout(bullet_rom_data));
    obj_rom_ebullet    u_rom_ebullet(.clk(clk), .addr(ebullet_rom_addr), .dout(ebullet_rom_data));
    obj_rom_powerup    u_rom_powerup(.clk(clk), .addr(powerup_rom_addr), .dout(powerup_rom_data));
    obj_rom_boss       u_rom_boss   (.clk(clk), .addr(boss_rom_addr),    .dout(boss_rom_data));
    obj_rom_dart       u_rom_dart   (.clk(clk), .addr(dart_rom_addr),    .dout(dart_rom_data));

    canvas_writer #(.N_ENEMIES(N_ENEMIES), .N_BULLETS(N_BULLETS), .N_EBULLETS(N_EBULLETS), .N_POWERUPS(N_POWERUPS), .N_DARTS(N_DARTS), .N_HELPERS(N_HELPERS)) dut (
        .clk(clk), .rst(rst), .start(start),
        .bg_desc(bg_desc_t), .player_desc(player_desc_t),
        .enemies_desc(enemies_desc_t), .bullets_desc(bullets_desc_t),
        .ebullets_desc(ebullets_desc_t),
        .powerups_desc(powerups_desc_t), .powerup_types(powerup_types_t),
        .helpers_desc(helper_desc_t), .boss_desc(boss_desc_t), .darts_desc(darts_desc_t),
        .bg_rom_addr(bg_rom_addr), .bg_rom_data(bg_rom_data),
        .enemy_rom_addr(enemy_rom_addr), .enemy_rom_data(enemy_rom_data),
        .player_rom_addr(player_rom_addr), .player_rom_data(player_rom_data),
        .bullet_rom_addr(bullet_rom_addr), .bullet_rom_data(bullet_rom_data),
        .ebullet_rom_addr(ebullet_rom_addr), .ebullet_rom_data(ebullet_rom_data),
        .powerup_rom_addr(powerup_rom_addr), .powerup_rom_data(powerup_rom_data),
        .boss_rom_addr(boss_rom_addr), .boss_rom_data(boss_rom_data),
        .dart_rom_addr(dart_rom_addr), .dart_rom_data(dart_rom_data),
        .canvas_we(canvas_we), .canvas_waddr(canvas_waddr), .canvas_wdata(canvas_wdata),
        .mask_re(mask_re), .mask_raddr(mask_raddr), .mask_rdata(mask_rdata),
        .mask_we(mask_we), .mask_waddr(mask_waddr), .mask_wdata(mask_wdata),
        .pmask_re(pmask_re), .pmask_raddr(pmask_raddr), .pmask_rdata(pmask_rdata),
        .pmask_we(pmask_we), .pmask_waddr(pmask_waddr), .pmask_wdata(pmask_wdata),
        .busy(busy), .done(done), .hit_player(hit_player),
        .hit_bullets(hit_bullets), .hit_owners(hit_owners),
        .hit_enemies(hit_enemies), .hit_ebullets(hit_ebullets)
    );

    // Synchronous BRAM write/read models, identical to game_top.v.
    always @(posedge clk) if (canvas_we) canvas_mem[canvas_waddr] <= canvas_wdata;
    always @(posedge clk) if (mask_we)   mask_mem[mask_waddr]     <= mask_wdata;
    always @(posedge clk) if (mask_re)   mask_rdata               <= mask_mem[mask_raddr];
    always @(posedge clk) if (pmask_we)  pmask_mem[pmask_waddr]   <= pmask_wdata;
    always @(posedge clk) if (pmask_re)  pmask_rdata              <= pmask_mem[pmask_raddr];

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
    reg [N_ENEMIES-1:0] exp_hit_enemies;
    reg [N_EBULLETS-1:0] exp_hit_ebullets;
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
        reg        pmask;
        reg [2:0]  putype;
        begin
            exp_hit_player = 1'b0;
            exp_hit_bullets = {N_BULLETS{1'b0}};
            exp_hit_owners = {(N_BULLETS*3){1'b0}};
            exp_hit_enemies = {N_ENEMIES{1'b0}};
            exp_hit_ebullets = {N_EBULLETS{1'b0}};
            expected_canvas_errors = 0;

            for (y = 0; y < 300; y = y + 1) begin
                for (x = 0; x < 400; x = x + 1) begin
                    // 1. Background tile, always opaque.
                    addr = (bg_desc_t[37] << 12) | ((y & 63) << 6) | (x & 63);
                    word = u_rom_bg.rom[addr];
                    color = word[14:3];
                    mask = 4'b0000;
                    pmask = 1'b0;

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

                    // 3. Power-up badges.
                    // 2b. Boss (one 32x32 sprite above enemies).
                    desc = boss_desc_t;
                    if (desc[36]) begin
                        left = desc[8:0]; top = desc[17:9];
                        right = desc[35:27]; bottom = desc[26:18];
                        sign = desc[37];
                        if (x >= left && x <= right && y >= top && y <= bottom) begin
                            ox = x - left;
                            oy = y - top;
                            word = u_rom_boss.rom[(sign << 10) | (oy << 5) | ox];
                            if (word[15])
                                color = word[14:3];
                        end
                    end

                    // 3. Power-up badges.
                    for (s = 0; s < N_POWERUPS; s = s + 1) begin
                        desc = powerups_desc_t[s*40 +: 40];
                        if (desc[36]) begin
                            left = desc[8:0]; top = desc[17:9];
                            right = desc[35:27]; bottom = desc[26:18];
                            sign = desc[37];
                            putype = powerup_types_t[s*3 +: 3];
                            if (x >= left && x <= right && y >= top && y <= bottom) begin
                                ox = x - left;
                                oy = y - top;
                                word = u_rom_powerup.rom[(putype << 9) | (sign << 8) | (oy << 4) | ox];
                                if (word[15])
                                    color = word[14:3];
                            end
                        end
                    end

                    // 4. Player.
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
                                if (mask[3]) begin
                                    exp_hit_player = 1'b1;
                                    exp_hit_enemies[mask[2:0]] = 1'b1;
                                end
                                pmask = 1'b1;
                            end
                        end
                    end

                    // 5. Helpers (reuse the player ROM, no mask/collision).
                    for (s = 0; s < N_HELPERS; s = s + 1) begin
                        desc = helper_desc_t[s*40 +: 40];
                        if (desc[36]) begin
                            left = desc[8:0]; top = desc[17:9];
                            right = desc[35:27]; bottom = desc[26:18];
                            sign = desc[37];
                            if (x >= left && x <= right && y >= top && y <= bottom) begin
                                ox = x - left;
                                oy = y - top;
                                word = u_rom_player.rom[(sign << 10) | (oy << 5) | ox];
                                if (word[15])
                                    color = word[14:3];
                            end
                        end
                    end

                    // 6. Bullets.
                    // 5b. Darts (seeker sprites).
                    for (s = 0; s < N_DARTS; s = s + 1) begin
                        desc = darts_desc_t[s*40 +: 40];
                        if (desc[36]) begin
                            left = desc[8:0]; top = desc[17:9];
                            right = desc[35:27]; bottom = desc[26:18];
                            sign = desc[37];
                            if (x >= left && x <= right && y >= top && y <= bottom) begin
                                ox = x - left;
                                oy = y - top;
                                word = u_rom_dart.rom[(sign << 8) | (oy << 4) | ox];
                                if (word[15])
                                    color = word[14:3];
                            end
                        end
                    end

                    // 6. Bullets.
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

                    // 7. Enemy bullets (highest layer; pixel-exact player hit).
                    for (s = 0; s < N_EBULLETS; s = s + 1) begin
                        desc = ebullets_desc_t[s*40 +: 40];
                        if (desc[36]) begin
                            left = desc[8:0]; top = desc[17:9];
                            right = desc[35:27]; bottom = desc[26:18];
                            sign = desc[37];
                            if (x >= left && x <= right && y >= top && y <= bottom) begin
                                ox = x - left;
                                oy = y - top;
                                word = u_rom_ebullet.rom[(sign << 8) | (oy << 4) | ox];
                                if (word[15]) begin
                                    color = word[14:3];
                                    if (pmask) begin
                                        exp_hit_player = 1'b1;
                                        exp_hit_ebullets[s] = 1'b1;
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
                    if (pmask_mem[y*400 + x] !== pmask) begin
                        expected_canvas_errors = expected_canvas_errors + 1;
                        if (expected_canvas_errors <= 8)
                            fail("player mask differs from golden composite");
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
            ebullets_desc_t = {(N_EBULLETS*40){1'b0}};
            powerups_desc_t = {(N_POWERUPS*40){1'b0}};
            powerup_types_t = {(N_POWERUPS*3){1'b0}};
        helper_desc_t = {(N_HELPERS*40){1'b0}};
            boss_desc_t = 40'd0;
            darts_desc_t = {(N_DARTS*40){1'b0}};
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
        for (py = 0; py < 300; py = py + 1)
            for (px = 0; px < 400; px = px + 1)
                if (pmask_mem[py*400 + px] !== 1'b0) fail("background pass left player mask set");
        compute_expected;
        if (hit_player !== 1'b0 || hit_bullets !== 8'b0000_0000 ||
            hit_enemies !== 8'b0000_0000 || hit_ebullets !== 4'b0000)
            fail("background-only render reported a hit");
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
        ebullets_desc_t[0*40 +: 40] = make_desc(2'd3, 1'b0, 1'b1, 9'd100, 9'd262, 9'd115, 9'd277);
        ebullets_desc_t[1*40 +: 40] = make_desc(2'd3, 1'b1, 1'b1, 9'd196, 9'd284, 9'd211, 9'd299);
        powerups_desc_t[0*40 +: 40] = make_desc(2'd2, 1'b0, 1'b1, 9'd80, 9'd180, 9'd95, 9'd195);
        powerups_desc_t[1*40 +: 40] = make_desc(2'd2, 1'b1, 1'b1, 9'd300, 9'd120, 9'd315, 9'd135);
        powerup_types_t[2:0] = 3'd0;
        powerup_types_t[5:3] = 3'd1;
        helper_desc_t[39:0] = make_desc(2'd2, 1'b0, 1'b1, 9'd240, 9'd252, 9'd271, 9'd283);
        boss_desc_t = make_desc(2'd1, 1'b1, 1'b1, 9'd40, 9'd40, 9'd71, 9'd71);
        darts_desc_t[0*40 +: 40] = make_desc(2'd3, 1'b0, 1'b1, 9'd300, 9'd200, 9'd315, 9'd215);
        darts_desc_t[1*40 +: 40] = make_desc(2'd3, 1'b1, 1'b1, 9'd60, 9'd60, 9'd75, 9'd75);

        run_render;
        compute_expected;
        if (hit_player !== exp_hit_player) fail("hit_player mismatch");
        if (hit_bullets !== exp_hit_bullets) fail("hit_bullets mismatch");
        if (hit_owners !== exp_hit_owners) fail("hit_owners mismatch");
        if (hit_enemies !== exp_hit_enemies) fail("hit_enemies mismatch");
        if (hit_ebullets !== exp_hit_ebullets) fail("hit_ebullets mismatch");
        if (hit_player !== 1'b1) fail("golden scene must detect player/enemy collision");
        if (hit_bullets !== 8'b0000_0111) fail("golden scene expected hit_bullets=00000111");
        if (hit_owners !== 24'h000009) fail("golden scene expected owners [0]=1,[1]=1,[2]=0");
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
        $display("  full scene: %0d clocks, hit_player=%b hit_bullets=%b owners=0x%03x enemies=%b ebullets=%b",
                 last_edges, hit_player, hit_bullets, hit_owners, hit_enemies, hit_ebullets);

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
        if (hit_bullets !== 8'b0000_0000 || hit_owners !== 24'h000000)
            fail("transparent-only overlap produced bullet hit (AABB bug)");
        if (hit_enemies !== 8'b0000_0000 || hit_ebullets !== 4'b0000)
            fail("transparent-only overlap produced enemy/ebullet hit mask");
        if (expected_canvas_errors != 0) fail("transparent-only scene canvas/mask mismatch");
        $display("  transparent-overlap scene: %0d clocks, no false hit", last_edges);

        // ---------------------------------------------------------------------
        // 3b. Enemy-bullet-only player hit: no enemy overlap, only the enemy
        //     bullet's opaque pixels touch opaque player pixels.
        // ---------------------------------------------------------------------
        clear_descs;
        bg_desc_t = make_desc(2'd0, 1'b0, 1'b1, 9'd0, 9'd0, 9'd399, 9'd299);
        player_desc_t = make_desc(2'd2, 1'b0, 1'b1, 9'd184, 9'd268, 9'd215, 9'd299);
        ebullets_desc_t[0*40 +: 40] = make_desc(2'd3, 1'b0, 1'b1, 9'd196, 9'd284, 9'd211, 9'd299);
        run_render;
        compute_expected;
        if (hit_player !== 1'b1) fail("enemy bullet overlapping player must set hit_player");
        if (hit_bullets !== 8'b0000_0000) fail("enemy bullet must not be treated as a player bullet");
        if (hit_enemies !== 8'b0000_0000) fail("enemy bullet must not set the enemy hit mask");
        if (hit_ebullets !== 4'b0001) fail("enemy bullet hit mask should flag slot 0");
        if (expected_canvas_errors != 0) fail("enemy-bullet scene canvas/mask mismatch");
        $display("  enemy-bullet player hit: %0d clocks, hit_player=%b", last_edges, hit_player);

        // ---------------------------------------------------------------------
        // 4. Worst-case occupancy: all 8 enemies, both power-ups, player, helper,
        //    all 8 bullets and all 4 enemy bullets valid (133,824 pixel issues).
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
                20 + (s % 4)*90, 150 + (s / 4)*80,
                20 + (s % 4)*90 + 15, 150 + (s / 4)*80 + 15
            );
        for (s = 0; s < N_EBULLETS; s = s + 1)
            ebullets_desc_t[s*40 +: 40] = make_desc(
                2'd3, s[0], 1'b1,
                20 + s*70, 200 + s*8, 20 + s*70 + 15, 200 + s*8 + 15
            );
        powerups_desc_t[0*40 +: 40] = make_desc(2'd2, 1'b0, 1'b1, 9'd50, 9'd50, 9'd65, 9'd65);
        powerups_desc_t[1*40 +: 40] = make_desc(2'd2, 1'b1, 1'b1, 9'd200, 9'd140, 9'd215, 9'd155);
        powerup_types_t[2:0] = 3'd2;
        powerup_types_t[5:3] = 3'd3;
        helper_desc_t[0*40 +: 40] = make_desc(2'd2, 1'b0, 1'b1, 9'd300, 9'd252, 9'd331, 9'd283);
        helper_desc_t[1*40 +: 40] = make_desc(2'd2, 1'b0, 1'b1, 9'd260, 9'd220, 9'd291, 9'd251);
        // game_top draws the expanded boss in the HUD, so the writer's boss
        // descriptor is inactive in the real worst-case frame.
        boss_desc_t = 40'd0;
        for (s = 0; s < N_DARTS; s = s + 1)
            darts_desc_t[s*40 +: 40] = make_desc(
                2'd3, s[0], 1'b1,
                40 + s*80, 60 + s*40, 40 + s*80 + 15, 60 + s*40 + 15
            );
        run_render;
        compute_expected;
        if (hit_player !== exp_hit_player || hit_bullets !== exp_hit_bullets ||
            hit_owners !== exp_hit_owners || hit_enemies !== exp_hit_enemies ||
            hit_ebullets !== exp_hit_ebullets)
            fail("dense-scene collision outputs differ from golden model");
        if (expected_canvas_errors != 0) fail("dense-scene canvas/mask mismatch");
        $display("  dense worst-case scene: %0d clocks (8 enemies + 2 power-ups + player + 2 helpers + 4 darts + 8 + 6 bullets; boss in HUD)", last_edges);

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
                if (pmask_mem[py*400 + px] !== 1'b0) fail("invalid bg fallback must clear player mask");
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
