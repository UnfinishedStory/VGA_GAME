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
    reg key_left_n = 1'b1, key_right_n = 1'b1, key_fire_n = 1'b1, key_start_n = 1'b1;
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
            @(negedge clk); key_start_n = 1'b0;
            wait_clocks(30);
            key_start_n = 1'b1;
            wait_clocks(15);
        end
    endtask

    task press_fire;
        begin
            @(negedge clk); key_fire_n = 1'b0;
            wait_clocks(30);
            key_fire_n = 1'b1;
            wait_clocks(15);
        end
    endtask

    // Watchdog: an uninterrupted top-level simulation should finish well inside
    // this window; a failure of the scheduler would otherwise hang forever.
    initial begin
        #200_000_000;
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

        // Press KEY3 again during GAME_OVER: next game_step must restart cleanly.
        wait (dut.sched_state == 2'd0 && dut.writer_busy === 1'b0);
        @(negedge clk); #1;
        press_start;
        wait (dut.game_state == ST_PLAYING);
        @(negedge clk); #1;
        check(dut.score == 8'd0 && led[7:0] == 8'd0, "restart clears score");
        check(led[14] === 1'b1 && led[15] === 1'b0 && led[13] === 1'b0,
              "LEDs back to PLAYING after restart");
        check(dut.u_fsm.p_valid === 1'b1 && dut.u_fsm.p_left == 9'd184 &&
              dut.u_fsm.p_top == 9'd268, "restart re-centers player");
        for (i = 0; i < 8; i = i + 1)
            check(dut.u_fsm.e_valid[i] === 1'b0, "restart clears enemies");
        for (i = 0; i < 4; i = i + 1)
            check(dut.u_fsm.b_valid[i] === 1'b0, "restart clears bullets");
        check(dut.render_overrun === 1'b0 && led[12] === 1'b0,
              "no render overrun occurred during the whole test");

        if (errors == 0)
            $display("PASS: tb_game_top (reset/black, KEY3 start, KEY2 fire, real pixel hit/score, real player hit/game over, KEY3 restart)");
        else
            $display("FAIL: tb_game_top errors=%0d", errors);
        $finish;
    end
endmodule
