`timescale 1ns / 1ps
// Integration test for the complete top level using the real VGA timing and the
// real 400x300 canvas.  To keep Icarus simulation short, the test instance uses
// a faster frame-tick divider and debounce parameter; this stresses the pending
// tick counter (it saturates) while the renderer still runs only once per VGA
// frame.  The real 60 Hz value is the default parameter in game_top.v.
//
// Covered end-to-end:
//   reset -> black VGA before first complete canvas -> press KEY3 -> PLAYING
//   -> press KEY2 -> bullet in FSM -> real writer/ROM/renderer detects a bullet/
//   enemy pixel hit -> score LED + object removal -> real player/enemy pixel hit
//   -> GAME_OVER LED -> press KEY3 -> fresh PLAYING game with score 0.
module tb_game_top;
    localparam [1:0] ST_START = 2'd0, ST_PLAYING = 2'd1, ST_GAME_OVER = 2'd2;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
    // Nexys A7 BTN* pins are active-high: released = 0, pressed = 1.
    // Register names keep the legacy _n suffix used by the top-level ports.
    reg key_left_n = 1'b0, key_right_n = 1'b0, key_fire_n = 1'b0, key_start_n = 1'b0;
    reg key_pause_n = 1'b0;
    reg ps2_clk = 1'b1, ps2_data = 1'b1;
    wire [3:0] vga_r, vga_g, vga_b;
    wire vga_hs, vga_vs;
    wire [15:0] led;

    game_top #(
        .DEBOUNCE_CYCLES(8),
        .FRAME_TICK_CYCLES(500_000)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .key_left_n(key_left_n), .key_right_n(key_right_n),
        .key_fire_n(key_fire_n), .key_start_n(key_start_n),
        .key_pause_n(key_pause_n), .ps2_clk(ps2_clk), .ps2_data(ps2_data),
        .sd_dat0(1'b1),
        .vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b),
        .vga_hs(vga_hs), .vga_vs(vga_vs), .led(led)
    );

    integer errors = 0;
    integer i;
    task fail;
        input [8*120-1:0] message;
        begin
            errors = errors + 1;
            if (errors <= 20) $display("FAIL @ %0t: %0s", $time, message);
        end
    endtask
    task check;
        input condition;
        input [8*120-1:0] message;
        begin
            if (!condition) fail(message);
        end
    endtask

    task wait_clocks;
        input integer n;
        begin
            repeat (n) @(posedge clk);
            @(negedge clk); #1;
        end
    endtask

    task press_start;
        begin
            @(negedge clk); key_start_n = 1'b1;
            wait_clocks(30);
            key_start_n = 1'b0;
            wait_clocks(15);
        end
    endtask

    task press_fire;
        begin
            @(negedge clk); key_fire_n = 1'b1;
            wait_clocks(30);
            key_fire_n = 1'b0;
            wait_clocks(15);
        end
    endtask

    task press_pause;
        begin
            @(negedge clk); key_pause_n = 1'b1;
            wait_clocks(30);
            key_pause_n = 1'b0;
            wait_clocks(15);
        end
    endtask

    // Bit-bang one PS/2 frame bit at a 1 MHz PS/2-like clock rate.  Data is
    // changed while clock is high and held stable through the falling edge;
    // the DUT synchronizes both lines to the 100 MHz clock internally.
    task ps2_bit;
        input value;
        begin
            ps2_data = value;
            #250;
            ps2_clk = 1'b0;
            #500;
            ps2_clk = 1'b1;
            #250;
        end
    endtask

    task ps2_byte;
        input [7:0] b;
        reg p;
        integer k;
        begin
            p = ~^b;                 // odd parity
            ps2_bit(1'b0);           // start
            for (k = 0; k < 8; k = k + 1)
                ps2_bit(b[k]);       // LSB first
            ps2_bit(p);              // parity
            ps2_bit(1'b1);           // stop
            #1000;
        end
    endtask

    reg [8:0] pause_left;
    reg [4:0] pause_anim;

    // Watchdog: an uninterrupted top-level simulation should finish well inside
    // this window; a failure of the scheduler would otherwise hang forever.
    initial begin
        #500_000_000;
        $display("FAIL: tb_game_top watchdog timeout (state=%0d sched=%0d score=%0d)",
                 dut.game_state, dut.sched_state, dut.score);
        $finish;
    end

    initial begin
        $display("tb_game_top: start");
        // Hold reset, then release on a falling edge.
        repeat (12) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;

        // Before the first render finishes, visible RGB must be forced black even
        // though BRAM is uninitialized (first active video begins before blank).
        wait (dut.vga_active === 1'b1);
        @(negedge clk); #1;
        check(dut.display_ready === 1'b0, "display_ready is still 0 during first active frame");
        check(dut.vga_rgb === 12'h000, "VGA RGB black before first complete canvas");
        // Physical BTN* pins are active-high: released buttons must decode to
        // level 0.  Both directions high would cancel movement in the FSM.
        wait_clocks(20);
        check(dut.key_left_level === 1'b0 && dut.key_right_level === 1'b0,
              "released active-high BTNL/BTNR decode to level 0");
        check(dut.left_level === 1'b0 && dut.right_level === 1'b0,
              "no phantom left/right pressure after reset");

        // Press KEY3 while the first frame is still in progress.
        press_start;

        // First render must launch on the trailing edge of active video, finish
        // inside vertical blanking, and not trip the sticky overrun fault.
        wait (dut.game_state == ST_PLAYING);
        @(negedge clk); #1;
        check(dut.display_ready === 1'b1, "first render completed before active video returns");
        check(dut.render_overrun === 1'b0 && led[12] === 1'b0, "initial render fits in blanking");
        check(led[14] === 1'b1 && led[13] === 1'b0 && led[15] === 1'b0,
              "LEDs show PLAYING after KEY3 start");
        check(dut.score == 8'd0, "new game starts with score 0");
        check(dut.u_fsm.p_valid === 1'b1 && dut.u_fsm.b_valid[0] === 1'b0,
              "new game has player and no bullets");

        // HUD overlay is active on the top status bar and bypasses canvas RGB.
        wait (dut.vga_active === 1'b1 && dut.vga_screen_x == 10'd16 && dut.vga_screen_y == 10'd20);
        @(negedge clk); #1;
        check(dut.hud_active === 1'b1 && dut.vga_rgb_out == dut.hud_rgb,
              "HUD score bar overlays the visible image");

        // KEY2 fires a real bullet. It is spawned by a real 60 Hz-style game_step
        // after the next render; the faster tick makes pending_ticks stay saturated.
        press_fire;
        wait (dut.u_fsm.b_valid[0] === 1'b1);
        @(negedge clk); #1;
        check(dut.u_fsm.b_top[0] == 9'd252 && dut.u_fsm.b_left[0] == 9'd192,
              "KEY2 created bullet 0 at (192,252)");
        check(dut.sched_state == 2'd0 && dut.writer_busy === 1'b0,
              "FSM idle while active video is running");

        // Inject one enemy into the real FSM object registers while the scheduler
        // is idle. It is part of the next real render snapshot. At top=230 the
        // golden alpha maps give 52 bullet/enemy pixel overlaps and 0 player hits.
        dut.u_fsm.e_valid[0] = 1'b1;
        dut.u_fsm.e_left[0]  = 9'd184;
        dut.u_fsm.e_right[0] = 9'd215;
        dut.u_fsm.e_top[0]   = 9'd230;
        dut.u_fsm.e_bottom[0]= 9'd261;

        // Let the real canvas_writer detect the collision; game_top must capture
        // it and the FSM must remove both objects and add exactly one point.
        wait (dut.score == 8'd1);
        @(negedge clk); #1;
        check(dut.game_state == ST_PLAYING, "bullet hit does not end the game");
        check(dut.u_fsm.b_valid[0] === 1'b0 && dut.u_fsm.e_valid[0] === 1'b0,
              "real pixel collision removes bullet 0 and enemy 0");
        check(led[7:0] == 8'd1 && led[14] == 1'b1, "score LED shows 1 and state LED is PLAYING");
        check(dut.render_overrun === 1'b0, "collision render also fits in blanking");
        // The just-rendered canvas contains bullet0 at local (7,2): RGB 0xBFF.
        check(dut.canvas_mem[254*400 + 199] === 12'hBFF,
              "canvas pixel at bullet0 core is 0xBFF after render");

        // -----------------------------------------------------------------
        // Pause via BTNC, remain frozen for > one accelerated tick period,
        // check no tick/write occurs, then resume through keyboard P.
        // -----------------------------------------------------------------
        wait (dut.sched_state == 2'd0 && dut.writer_busy === 1'b0);
        @(negedge clk); #1;
        press_pause;
        wait (dut.paused === 1'b1);
        @(negedge clk); #1;
        check(dut.game_state == ST_PLAYING && led[14] === 1'b1,
              "pause keeps the game in PLAYING");
        check(led[11] === 1'b1, "LED11 indicates paused");
        check(dut.u_hud.banner_mode == 2'd3, "HUD selects the PAUSED banner");
        pause_left = dut.u_fsm.p_left;
        pause_anim = dut.u_fsm.anim_tick;
        wait_clocks(650_000);
        check(dut.paused === 1'b1 && dut.sched_state == 2'd0 && dut.writer_busy === 1'b0,
              "paused scheduler remains idle and does not write");
        check(dut.u_fsm.p_left == pause_left && dut.u_fsm.anim_tick == pause_anim,
              "paused game consumes no game_step");
        check(dut.pending_ticks == 2'd0,
              "frame_tick does not accumulate while paused");
        // Keyboard P make/break resumes the game.
        ps2_byte(8'h4D);
        ps2_byte(8'hF0);
        ps2_byte(8'h4D);
        wait (dut.paused === 1'b0);
        @(negedge clk); #1;
        check(led[11] === 1'b0 && led[14] === 1'b1,
              "keyboard P resumes PLAYING and clears the pause LED");

        // Inject an enemy that truly overlaps the player (enemy top=250). Let the
        // real renderer detect it and the FSM declare GAME_OVER.
        wait (dut.sched_state == 2'd0 && dut.writer_busy === 1'b0);
        @(negedge clk); #1;
        dut.u_fsm.e_valid[0] = 1'b1;
        dut.u_fsm.e_left[0]  = 9'd184;
        dut.u_fsm.e_right[0] = 9'd215;
        dut.u_fsm.e_top[0]   = 9'd250;
        dut.u_fsm.e_bottom[0]= 9'd281;
        wait (dut.game_state == ST_GAME_OVER);
        @(negedge clk); #1;
        check(led[15] === 1'b1 && led[14] === 1'b0, "LED15 shows GAME_OVER");
        check(dut.u_fsm.p_valid === 1'b0, "player sprite invalid after real player collision");
        check(dut.score == 8'd1, "game over preserves the score");
        check(dut.render_overrun === 1'b0, "game-over render fits in blanking");

        // Press Enter on the USB keyboard during GAME_OVER: next game_step
        // must restart cleanly through the external-keyboard path.
        wait (dut.sched_state == 2'd0 && dut.writer_busy === 1'b0);
        @(negedge clk); #1;
        ps2_byte(8'h5A);
        ps2_byte(8'hF0);
        ps2_byte(8'h5A);
        wait (dut.game_state == ST_PLAYING);
        @(negedge clk); #1;
        check(dut.score == 8'd0 && led[7:0] == 8'd0, "restart clears score");
        check(led[14] === 1'b1 && led[15] === 1'b0 && led[13] === 1'b0,
              "LEDs back to PLAYING after restart");
        check(dut.u_fsm.p_valid === 1'b1 && dut.u_fsm.p_left == 9'd184 &&
              dut.u_fsm.p_top == 9'd268, "restart re-centers player");
        for (i = 0; i < 8; i = i + 1)
            check(dut.u_fsm.e_valid[i] === 1'b0, "restart clears enemies");
        for (i = 0; i < 8; i = i + 1)
            check(dut.u_fsm.b_valid[i] === 1'b0, "restart clears bullets");

        // -----------------------------------------------------------------
        // External USB keyboard (through the PS/2 host bridge):
        // extended Right arrow level, A movement, and Space fire.
        // -----------------------------------------------------------------
        wait (dut.sched_state == 2'd0 && dut.writer_busy === 1'b0);
        ps2_byte(8'hE0);
        ps2_byte(8'h74);
        wait_clocks(10);
        check(dut.u_keyboard.right_level === 1'b1,
              "extended Right arrow make sets right_level");
        check(led[9] === 1'b1 && led[10] === 1'b1,
              "LED9/10 show keyboard Right arrow and activity");
        ps2_byte(8'hE0);
        ps2_byte(8'hF0);
        ps2_byte(8'h74);
        wait_clocks(10);
        check(dut.u_keyboard.right_level === 1'b0,
              "extended Right arrow break clears right_level");
        ps2_byte(8'h1C);  // A make
        wait (dut.u_fsm.p_left < 9'd184);
        @(negedge clk); #1;
        check(dut.u_keyboard.left_level === 1'b1,
              "keyboard A make holds left_level");
        check(led[8] === 1'b1, "LED8 shows keyboard A level");
        ps2_byte(8'hF0);
        ps2_byte(8'h1C);
        wait_clocks(10);
        check(dut.u_keyboard.left_level === 1'b0,
              "keyboard A break clears left_level");
        check(led[8] === 1'b0, "LED8 clears after keyboard A release");
        ps2_byte(8'h29);
        ps2_byte(8'hF0);
        ps2_byte(8'h29);
        wait (dut.u_fsm.b_valid[0] === 1'b1);
        @(negedge clk); #1;
        check(dut.u_fsm.b_valid[0] === 1'b1,
              "keyboard Space fires a bullet");

        // -----------------------------------------------------------------
        // HARD mode end-to-end: keyboard M selects HARD on START, the enemy
        // fires a real bullet, a real enemy-bullet pixel hit costs 1 HP, and
        // the player only dies when HP reaches zero.
        // -----------------------------------------------------------------
        @(negedge clk);
        rst_n   = 1'b0;
        wait_clocks(20);
        rst_n = 1'b1;
        wait_clocks(20);
        // M make/break on the USB keyboard toggles the mode on START.
        ps2_byte(8'h3A);
        ps2_byte(8'hF0);
        ps2_byte(8'h3A);
        wait (dut.hard_mode === 1'b1);
        press_start;
        wait (dut.game_state == ST_PLAYING);
        @(negedge clk); #1;
        check(dut.hard_mode === 1'b1, "keyboard M selects HARD mode before start");
        check(dut.u_hud.mode_char(5'd5) == 8'h48 &&
              dut.u_hud.mode_char(5'd8) == 8'h44,
              "HUD reports MODE HARD");
        check(dut.health === 4'd8, "hard mode starts with 8 HP");
        check(dut.u_fsm.pu_valid[0] === 1'b1,
              "hard game starts with one power-up drop");
        wait (dut.display_ready === 1'b1 &&
              dut.sched_state == 2'd0 && dut.writer_busy === 1'b0);
        @(negedge clk);
        dut.u_fsm.e_valid[0] = 1'b1;
        dut.u_fsm.e_left[0]  = 9'd184;
        dut.u_fsm.e_right[0] = 9'd215;
        dut.u_fsm.e_top[0]   = 9'd20;
        dut.u_fsm.e_bottom[0]= 9'd51;
        wait (dut.u_fsm.eb_valid[0] === 1'b1);
        @(negedge clk); #1;
        check(dut.u_fsm.eb_left[0] == 9'd192 && dut.u_fsm.eb_right[0] == 9'd207,
              "hard-mode enemy spawns a centered enemy bullet");
        wait (dut.sched_state == 2'd0 && dut.writer_busy === 1'b0);
        @(negedge clk);
        dut.u_fsm.e_valid[0] = 1'b0;
        dut.u_fsm.eb_valid[0] = 1'b1;
        dut.u_fsm.eb_left[0]  = 9'd196;
        dut.u_fsm.eb_right[0] = 9'd211;
        dut.u_fsm.eb_top[0]   = 9'd284;
        dut.u_fsm.eb_bottom[0]= 9'd299;
        wait (dut.health === 4'd7);
        @(negedge clk); #1;
        check(dut.game_state == ST_PLAYING && dut.u_fsm.p_valid === 1'b1,
              "one enemy-bullet hit does not end the game in hard mode");
        check(dut.u_fsm.eb_valid[0] === 1'b0,
              "enemy bullet is removed after costing 1 HP");

        // Drain the remaining HP with one more real enemy-bullet hit: the
        // game must enter GAME_OVER exactly when HP reaches zero.
        wait (dut.sched_state == 2'd0 && dut.writer_busy === 1'b0);
        @(negedge clk);
        dut.u_fsm.health      = 4'd1;
        dut.u_fsm.eb_valid[0] = 1'b1;
        dut.u_fsm.eb_left[0]  = 9'd196;
        dut.u_fsm.eb_right[0] = 9'd211;
        dut.u_fsm.eb_top[0]   = 9'd284;
        dut.u_fsm.eb_bottom[0]= 9'd299;
        wait (dut.game_state == ST_GAME_OVER);
        @(negedge clk); #1;
        check(dut.health === 4'd0, "HP reaches zero when the last hit lands");
        check(dut.u_fsm.p_valid === 1'b0, "player is removed at zero HP");
        check(led[15] === 1'b1, "LED15 shows GAME_OVER at zero HP");

        // Restart, pause, then use the pause-menu EXIT option (BTNU) to
        // return directly to the main menu with the score cleared.
        press_start;
        wait (dut.game_state == ST_PLAYING);
        press_pause;
        wait (dut.paused === 1'b1);
        press_start;
        wait (dut.game_state == ST_START);
        @(negedge clk); #1;
        check(dut.paused === 1'b0 && dut.score == 10'd0,
              "pause-menu EXIT returns to the main menu and clears the score");

        check(dut.render_overrun === 1'b0 && led[12] === 1'b0,
              "no render overrun occurred during the whole test");

        if (errors == 0)
            $display("PASS: tb_game_top (BTNU start, BTND fire, real hit/score, BTNC pause + keyboard P resume, Enter restart, HUD, A/Right-arrow/Space keyboard controls, keyboard-M hard mode 8HP)");
        else
            $display("FAIL: tb_game_top errors=%0d", errors);
        $finish;
    end
endmodule
