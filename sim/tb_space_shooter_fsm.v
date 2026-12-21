`timescale 1ns / 1ps
// Self-checking unit test for the game state machine and object registers.
// The renderer is not instantiated here: collision commits are injected with
// apply_hit so the scoring, duplicate-hit, game-over and restart logic can be
// tested deterministically and independently of the pixel pipeline.
module tb_space_shooter_fsm;
    localparam integer N_ENEMIES = 8;
    localparam integer N_BULLETS = 4;
    localparam [1:0] ST_START = 2'd0, ST_PLAYING = 2'd1, ST_GAME_OVER = 2'd2;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst = 1'b1;
    reg game_step = 1'b0, apply_hit = 1'b0;
    reg start_button = 1'b0, fire_button = 1'b0;
    reg key_left = 1'b0, key_right = 1'b0;
    reg hit_player = 1'b0;
    reg [N_BULLETS-1:0] hit_bullets = 4'b0;
    reg [N_BULLETS*3-1:0] hit_owners = 12'b0;

    wire [1:0] state;
    wire [7:0] score;
    wire [39:0] bg_desc, player_desc;
    wire [N_ENEMIES*40-1:0] enemies_desc;
    wire [N_BULLETS*40-1:0] bullets_desc;

    space_shooter_fsm #(.N_ENEMIES(N_ENEMIES), .N_BULLETS(N_BULLETS)) dut (
        .clk(clk), .rst(rst), .game_step(game_step), .apply_hit(apply_hit),
        .start_button(start_button), .fire_button(fire_button),
        .key_left(key_left), .key_right(key_right),
        .hit_player(hit_player), .hit_bullets(hit_bullets), .hit_owners(hit_owners),
        .state(state), .score(score), .bg_desc(bg_desc), .player_desc(player_desc),
        .enemies_desc(enemies_desc), .bullets_desc(bullets_desc)
    );

    integer errors = 0;
    integer i, n;

    task fail;
        input [8*120-1:0] message;
        begin
            errors = errors + 1;
            if (errors <= 25)
                $display("FAIL @ %0t: %0s", $time, message);
        end
    endtask

    task check;
        input condition;
        input [8*120-1:0] message;
        begin
            if (!condition) fail(message);
        end
    endtask

    function integer enemies_valid;
        input dummy;
        integer s;
        reg [39:0] d;
        begin
            enemies_valid = 0;
            for (s = 0; s < N_ENEMIES; s = s + 1) begin
                d = enemies_desc[s*40 +: 40];
                if (d[36]) enemies_valid = enemies_valid + 1;
            end
        end
    endfunction

    function integer bullets_valid;
        input dummy;
        integer s;
        reg [39:0] d;
        begin
            bullets_valid = 0;
            for (s = 0; s < N_BULLETS; s = s + 1) begin
                d = bullets_desc[s*40 +: 40];
                if (d[36]) bullets_valid = bullets_valid + 1;
            end
        end
    endfunction

    task do_reset;
        begin
            @(negedge clk);
            rst = 1'b1;
            game_step = 0; apply_hit = 0; start_button = 0; fire_button = 0;
            key_left = 0; key_right = 0; hit_player = 0; hit_bullets = 0; hit_owners = 0;
            @(negedge clk); @(negedge clk);
            rst = 1'b0;
            @(negedge clk); #1;
        end
    endtask

    // One 60 Hz logic tick with the supplied latched event/button inputs.
    task do_step;
        input left_i, right_i, fire_i, start_i;
        begin
            @(negedge clk);
            key_left = left_i; key_right = right_i;
            fire_button = fire_i; start_button = start_i;
            game_step = 1'b1;
            @(negedge clk);
            game_step = 1'b0;
            key_left = 1'b0; key_right = 1'b0; fire_button = 1'b0; start_button = 1'b0;
            #1;
        end
    endtask

    task plain_step;
        begin
            do_step(1'b0, 1'b0, 1'b0, 1'b0);
        end
    endtask

    task start_game;
        begin
            do_reset;
            do_step(1'b0, 1'b0, 1'b0, 1'b1);
            check(state == ST_PLAYING, "start button enters PLAYING");
        end
    endtask

    task do_apply;
        input hp_i;
        input [N_BULLETS-1:0] hb_i;
        input [N_BULLETS*3-1:0] ho_i;
        begin
            @(negedge clk);
            apply_hit = 1'b1;
            hit_player = hp_i; hit_bullets = hb_i; hit_owners = ho_i;
            @(negedge clk);
            apply_hit = 1'b0;
            hit_player = 1'b0; hit_bullets = 4'b0; hit_owners = 12'b0;
            #1;
        end
    endtask

    reg [39:0] e0, e1, b0, b1, b2, b3;
    reg [8:0] rand_left_0, rand_left_1;

    initial begin
        $display("tb_space_shooter_fsm: start");

        // =====================================================================
        // A. Reset / attract state, start, movement, clamping, priorities.
        // =====================================================================
        do_reset;
        check(state == ST_START, "reset enters START");
        check(score == 8'd0, "reset score is 0");
        check(player_desc[36] && player_desc[8:0] == 9'd184 && player_desc[17:9] == 9'd268 &&
              player_desc[35:27] == 9'd215 && player_desc[26:18] == 9'd299,
              "reset player bounds: left=184 top=268 right=215 bottom=299");
        check(bg_desc[36] && bg_desc[8:0] == 9'd0 && bg_desc[17:9] == 9'd0 &&
              bg_desc[35:27] == 9'd399 && bg_desc[26:18] == 9'd299, "background object bounds");
        check(enemies_valid(1'b0) == 0 && bullets_valid(1'b0) == 0, "no active sprites on attract screen");
        check(bg_desc[39:38] == 2'd0 && player_desc[39:38] == 2'd2, "background/player priorities");
        // A tick in START only animates; it must not move the ship.
        plain_step;
        check(state == ST_START && player_desc[8:0] == 9'd184, "START tick must not move player");

        do_step(1'b0, 1'b0, 1'b0, 1'b1);
        check(state == ST_PLAYING, "START + start event -> PLAYING");
        check(player_desc[37] == 1'b0 && bg_desc[37] == 1'b0, "new game resets animation phase");

        // Start a fresh game for deterministic movement checks.
        start_game;
        do_step(1'b1, 1'b0, 1'b0, 1'b0);
        check(player_desc[8:0] == 9'd180 && player_desc[35:27] == 9'd211 &&
              player_desc[17:9] == 9'd268 && player_desc[26:18] == 9'd299 && player_desc[36],
              "left move: bounds 180..211 / 268..299");
        do_step(1'b1, 1'b0, 1'b0, 1'b0);
        check(player_desc[8:0] == 9'd176 && player_desc[35:27] == 9'd207, "second left move -=4");
        do_step(1'b0, 1'b1, 1'b0, 1'b0);
        check(player_desc[8:0] == 9'd180 && player_desc[35:27] == 9'd211, "right move +=4");
        do_step(1'b1, 1'b1, 1'b0, 1'b0);
        check(player_desc[8:0] == 9'd180 && player_desc[35:27] == 9'd211, "both directions cancel");

        for (i = 0; i < 50; i = i + 1) do_step(1'b1, 1'b0, 1'b0, 1'b0);
        check(player_desc[8:0] == 9'd0 && player_desc[35:27] == 9'd31, "left clamp at x=0");
        for (i = 0; i < 100; i = i + 1) do_step(1'b0, 1'b1, 1'b0, 1'b0);
        check(player_desc[8:0] == 9'd368 && player_desc[35:27] == 9'd399, "right clamp at x=368..399");

        // =====================================================================
        // B. Animation sign fields at known tick counts (no enemy yet).
        // =====================================================================
        start_game;
        for (i = 1; i <= 4; i = i + 1) plain_step;
        check(player_desc[37] == 1'b1 && bg_desc[37] == 1'b0 &&
              bullets_desc[37] == 1'b0, "anim=4: player sign=1, others 0");
        for (i = 5; i <= 8; i = i + 1) plain_step;
        check(player_desc[37] == 1'b0 && enemies_desc[37] == 1'b1 &&
              bullets_desc[37] == 1'b0 && bg_desc[37] == 1'b0, "anim=8: enemy sign=1");
        for (i = 9; i <= 16; i = i + 1) plain_step;
        check(bg_desc[37] == 1'b1 && player_desc[37] == 1'b0 &&
              enemies_desc[37] == 1'b0, "anim=16: background sign=1");

        // =====================================================================
        // C. Fire rate limit, bullet movement, 4-slot pool, expiry.
        // =====================================================================
        start_game;
        // n = 1: spawn bullet 0.
        do_step(1'b0, 1'b0, 1'b1, 1'b0);
        b0 = bullets_desc[0*40 +: 40];
        check(b0[36] && b0[8:0] == 9'd192 && b0[35:27] == 9'd207 &&
              b0[17:9] == 9'd252 && b0[26:18] == 9'd267, "bullet0 spawned centered above player");
        check(b0[39:38] == 2'd3, "bullet priority=3");
        check(bullets_valid(1'b0) == 1, "one bullet after first fire");
        // n = 2..8: cooldown active, even with fire held at every tick.
        for (n = 2; n <= 8; n = n + 1) begin
            do_step(1'b0, 1'b0, 1'b1, 1'b0);
            check(bullets_valid(1'b0) == 1, "cooldown blocks fire for 7 ticks");
        end
        b0 = bullets_desc[0*40 +: 40];
        check(b0[36] && b0[17:9] == 9'd210 && b0[26:18] == 9'd225,
              "bullet0 moved up 7*6=42 pixels before the n=9 tick");
        // n = 9: cooldown zero -> second bullet in next free slot.
        do_step(1'b0, 1'b0, 1'b1, 1'b0);
        b1 = bullets_desc[1*40 +: 40];
        check(bullets_valid(1'b0) == 2 && b1[36] && b1[17:9] == 9'd252 && b1[8:0] == 9'd192,
              "second bullet spawns at n=9 in slot 1");
        // Continue firing every tick; slots 2 and 3 should fill at n=17 and n=25.
        n = 9;
        while (bullets_valid(1'b0) < 4 && n < 40) begin
            do_step(1'b0, 1'b0, 1'b1, 1'b0);
            n = n + 1;
        end
        check(n == 25 && bullets_valid(1'b0) == 4, "all 4 bullet slots fill at n=25");
        b0 = bullets_desc[0*40 +: 40]; b3 = bullets_desc[3*40 +: 40];
        check(b0[36] && b0[17:9] == 9'd108, "bullet0 at top=108 when pool is full");
        check(b3[36] && b3[17:9] == 9'd252, "bullet3 newly spawned at top=252");
        // n=26..33: cooldown blocks until n=33; pool is still full at n=33.
        for (n = 26; n <= 33; n = n + 1) begin
            do_step(1'b0, 1'b0, 1'b1, 1'b0);
            check(bullets_valid(1'b0) == 4, "no new bullet when all four slots are busy");
        end
        b0 = bullets_desc[0*40 +: 40];
        check(b0[36] && b0[17:9] == 9'd60 && b0[26:18] == 9'd75,
              "bullet0 at top=60 bottom=75 at n=33");
        // n=34..44: stop firing; bullet0 reaches top=0 then expires on next tick.
        for (n = 34; n <= 44; n = n + 1) begin
            plain_step;
            b0 = bullets_desc[0*40 +: 40];
            if (n == 43) check(b0[36] && b0[17:9] == 9'd0, "bullet0 still valid at top=0 (n=43)");
        end
        b0 = bullets_desc[0*40 +: 40];
        check(!b0[36], "bullet0 expires when it would cross above the canvas (n=44)");
        check(bullets_valid(1'b0) == 3, "three bullets remain after slot0 expiry");

        // =====================================================================
        // D. Enemy spawn timing, motion, random x bounds, exit at bottom.
        // =====================================================================
        start_game;
        for (n = 1; n <= 20; n = n + 1) begin
            plain_step;
            check(enemies_valid(1'b0) == 0, "no enemy before tick 21");
        end
        plain_step; // n=21
        e0 = enemies_desc[0*40 +: 40];
        rand_left_0 = e0[8:0];
        check(enemies_valid(1'b0) == 1 && e0[36] && e0[39:38] == 2'd1, "first enemy spawns at n=21");
        check(e0[17:9] == 9'd0 && e0[26:18] == 9'd31, "enemy spawn top=0 bottom=31");
        check(e0[8:0] <= 9'd368 && e0[8:0] == rand_left_0 &&
              e0[35:27] == rand_left_0 + 9'd31, "enemy x in 0..368, right=left+31");
        plain_step; // n=22
        e0 = enemies_desc[0*40 +: 40];
        check(e0[36] && e0[17:9] == 9'd1 && e0[26:18] == 9'd32, "enemy descends one pixel per tick");
        for (n = 23; n <= 75; n = n + 1) plain_step;
        check(enemies_valid(1'b0) == 1, "second enemy not yet spawned at n=75");
        plain_step; // n=76
        e1 = enemies_desc[1*40 +: 40];
        rand_left_1 = e1[8:0];
        check(enemies_valid(1'b0) == 2 && e1[36] && e1[17:9] == 9'd0, "second enemy spawns at n=76");
        check(rand_left_1 <= 9'd368 && e1[35:27] == rand_left_1 + 9'd31 &&
              e1[26:18] == 9'd31, "second enemy bounds valid");
        e0 = enemies_desc[0*40 +: 40];
        check(e0[36] && e0[17:9] == 9'd55 && e0[26:18] == 9'd86, "first enemy at top=55 by n=76");

        // Fresh game: walk to the bottom boundary. Enemy0 hits bottom at n=289,
        // remains a valid full sprite, then expires on the next tick (n=290).
        start_game;
        for (n = 1; n <= 289; n = n + 1) plain_step;
        e0 = enemies_desc[0*40 +: 40];
        check(e0[36] && e0[17:9] == 9'd268 && e0[26:18] == 9'd299,
              "enemy0 at last visible row at n=289");
        plain_step; // n=290
        e0 = enemies_desc[0*40 +: 40];
        check(!e0[36], "enemy0 exits after last visible row at n=290");
        check(score == 8'd0, "enemies leaving the screen do not change the score");

        // =====================================================================
        // E. Collision commit, scoring, stale-hit protection, duplicate owners.
        // =====================================================================
        start_game;
        do_step(1'b0, 1'b0, 1'b1, 1'b0); // n=1 bullet0
        for (n = 2; n <= 21; n = n + 1) plain_step; // n=21 enemy0 appears
        check(bullets_valid(1'b0) == 1 && enemies_valid(1'b0) == 1, "single-hit setup ready");
        do_apply(1'b0, 4'b0001, 12'h000); // bullet0 -> enemy0
        check(score == 8'd1, "single hit increments score by 1");
        check(bullets_valid(1'b0) == 0 && enemies_valid(1'b0) == 0, "hit bullet and enemy both disappear");
        check(state == ST_PLAYING && player_desc[36], "hit does not hurt player");
        do_apply(1'b0, 4'b0001, 12'h000); // stale repeat of the same report
        check(score == 8'd1, "stale/duplicate collision report cannot double-score");

        // Two bullets on the same enemy -> enemy dies once, both bullets vanish.
        start_game;
        do_step(1'b0, 1'b0, 1'b1, 1'b0); // n=1 bullet0
        for (n = 2; n <= 9; n = n + 1) do_step(1'b0, 1'b0, 1'b1, 1'b0); // slot1 at n=9
        for (n = 10; n <= 21; n = n + 1) plain_step;
        check(bullets_valid(1'b0) == 2 && enemies_valid(1'b0) == 1, "duplicate-owner setup ready");
        do_apply(1'b0, 4'b0011, 12'h000); // both owners = enemy0
        check(score == 8'd1, "two bullets on same enemy score only once");
        check(bullets_valid(1'b0) == 0 && enemies_valid(1'b0) == 0, "both bullets and shared enemy removed");

        // Two bullets on two different enemies -> kill both, score +2.
        start_game;
        for (n = 1; n <= 69; n = n + 1) plain_step;
        do_step(1'b0, 1'b0, 1'b1, 1'b0); // n=70 bullet0
        for (n = 71; n <= 77; n = n + 1) plain_step; // n=76 enemy1 spawns, cooldown reaches 0
        do_step(1'b0, 1'b0, 1'b1, 1'b0); // n=78 bullet1
        plain_step; plain_step;          // n=80
        check(bullets_valid(1'b0) == 2 && enemies_valid(1'b0) == 2, "two-owner setup ready at n=80");
        do_apply(1'b0, 4'b0011, 12'h008); // bullet0->enemy0, bullet1->enemy1
        check(score == 8'd2, "two different enemies killed -> score +2");
        check(bullets_valid(1'b0) == 0 && enemies_valid(1'b0) == 0, "both bullets and both enemies removed");

        // =====================================================================
        // F. Player hit -> GAME_OVER, frozen scene, restart clears everything.
        // =====================================================================
        start_game;
        do_step(1'b0, 1'b0, 1'b1, 1'b0); // bullet0 n=1
        for (n = 2; n <= 21; n = n + 1) plain_step; // enemy0 appears
        do_apply(1'b1, 4'b0001, 12'h000); // player hit + bullet0 hits enemy0
        check(state == ST_GAME_OVER, "player collision ends the game");
        check(!player_desc[36], "player sprite invalid in GAME_OVER");
        check(score == 8'd1 && bullets_valid(1'b0) == 0 && enemies_valid(1'b0) == 0,
              "same commit still scores bullet hit and removes objects");
        do_step(1'b1, 1'b0, 1'b1, 1'b0); // inputs must be ignored while game over
        check(state == ST_GAME_OVER && !player_desc[36], "GAME_OVER ignores movement/fire");
        // Non-start ticks eventually spawn no new enemies because PLAYING logic is frozen.
        for (n = 1; n <= 5; n = n + 1) plain_step;
        check(enemies_valid(1'b0) == 0 && bullets_valid(1'b0) == 0, "GAME_OVER freezes gameplay objects");
        do_step(1'b0, 1'b0, 1'b0, 1'b1);
        check(state == ST_PLAYING, "start event restarts from GAME_OVER");
        check(score == 8'd0 && player_desc[36] && player_desc[8:0] == 9'd184 &&
              player_desc[17:9] == 9'd268, "restart resets score and player position");
        check(enemies_valid(1'b0) == 0 && bullets_valid(1'b0) == 0, "restart clears all enemies and bullets");
        check(player_desc[37] == 1'b0 && bg_desc[37] == 1'b0, "restart resets animation sign");

        if (errors == 0)
            $display("PASS: tb_space_shooter_fsm (movement, fire/cooldown/pool, spawn, scoring, game over, restart)");
        else
            $display("FAIL: tb_space_shooter_fsm errors=%0d", errors);
        $finish;
    end
endmodule
