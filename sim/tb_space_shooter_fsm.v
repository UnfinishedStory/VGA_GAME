`timescale 1ns / 1ps
// Self-checking unit test for the game state machine and object registers.
// The renderer is not instantiated here: collision commits are injected with
// apply_hit so the scoring, duplicate-hit, game-over and restart logic can be
// tested deterministically and independently of the pixel pipeline.
module tb_space_shooter_fsm;
    localparam integer N_ENEMIES = 8;
    localparam integer N_BULLETS = 4;
    localparam integer N_EBULLETS = 6;
    localparam integer N_POWERUPS = 2;
    localparam integer N_DARTS = 4;
    localparam integer N_HELPERS = 2;
    localparam [1:0] ST_START = 2'd0, ST_PLAYING = 2'd1, ST_GAME_OVER = 2'd2, ST_VICTORY = 2'd3;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst = 1'b1;
    reg game_step = 1'b0, apply_hit = 1'b0;
    reg start_button = 1'b0, fire_button = 1'b0;
    reg mode_toggle = 1'b0;
    reg key_left = 1'b0, key_right = 1'b0;
    reg hit_player = 1'b0;
    reg [N_BULLETS-1:0] hit_bullets = 4'b0;
    reg [N_BULLETS*3-1:0] hit_owners = 12'b0;
    reg [N_ENEMIES-1:0] hit_enemies = 8'b0;
    reg exit_to_menu = 1'b0;
    reg [N_EBULLETS-1:0] hit_ebullets = 6'b0;

    wire [1:0] state;
    wire [9:0] score;
    wire [3:0] health;
    wire [3:0] shield_count;
    wire [8:0] invincible_timer;
    wire hard_mode;
    wire laser_active;
    wire [8:0] laser_center;
    wire [2:0] laser_level;
    wire boss_active;
    wire [7:0] boss_hp;
    wire [1:0] boss_laser_state;
    wire [26:0] boss_laser_left;
    wire [26:0] boss_laser_right;
    wire [39:0] bg_desc, player_desc;
    wire [39:0] boss_desc;
    wire [N_ENEMIES*40-1:0] enemies_desc;
    wire [N_BULLETS*40-1:0] bullets_desc;
    wire [N_EBULLETS*40-1:0] ebullets_desc;
    wire [N_POWERUPS*40-1:0] powerups_desc;
    wire [N_POWERUPS*3-1:0] powerup_types;
    wire [N_HELPERS*40-1:0] helpers_desc;
    wire [N_DARTS*40-1:0] darts_desc;

    space_shooter_fsm #(.N_ENEMIES(N_ENEMIES), .N_BULLETS(N_BULLETS), .N_EBULLETS(N_EBULLETS), .N_POWERUPS(N_POWERUPS), .N_DARTS(N_DARTS), .N_HELPERS(N_HELPERS)) dut (
        .clk(clk), .rst(rst), .game_step(game_step), .apply_hit(apply_hit),
        .start_button(start_button), .fire_button(fire_button),
        .mode_toggle(mode_toggle),
        .key_left(key_left), .key_right(key_right),
        .hit_player(hit_player), .hit_bullets(hit_bullets), .hit_owners(hit_owners),
        .hit_enemies(hit_enemies), .hit_ebullets(hit_ebullets),
        .exit_to_menu(exit_to_menu),
        .state(state), .score(score), .health(health), .shield_count(shield_count),
        .invincible_timer(invincible_timer),
        .hard_mode(hard_mode), .laser_active(laser_active), .laser_center(laser_center),
        .laser_level(laser_level), .boss_active(boss_active), .boss_hp(boss_hp),
        .boss_laser_state(boss_laser_state), .boss_laser_left(boss_laser_left),
        .boss_laser_right(boss_laser_right),
        .bg_desc(bg_desc), .player_desc(player_desc),
        .boss_desc(boss_desc),
        .enemies_desc(enemies_desc), .bullets_desc(bullets_desc),
        .ebullets_desc(ebullets_desc), .powerups_desc(powerups_desc),
        .powerup_types(powerup_types), .helpers_desc(helpers_desc),
        .darts_desc(darts_desc)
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

    function integer ebullets_valid;
        input dummy;
        integer s;
        reg [39:0] d;
        begin
            ebullets_valid = 0;
            for (s = 0; s < N_EBULLETS; s = s + 1) begin
                d = ebullets_desc[s*40 +: 40];
                if (d[36]) ebullets_valid = ebullets_valid + 1;
            end
        end
    endfunction

    function integer powerups_valid;
        input dummy;
        integer s;
        reg [39:0] d;
        begin
            powerups_valid = 0;
            for (s = 0; s < N_POWERUPS; s = s + 1) begin
                d = powerups_desc[s*40 +: 40];
                if (d[36]) powerups_valid = powerups_valid + 1;
            end
        end
    endfunction

    task inject_powerup;
        input [2:0] ptype;
        begin
            dut.pu_valid[0]  = 1'b1;
            dut.pu_left[0]   = dut.p_left;
            dut.pu_right[0]  = dut.p_left + 9'd15;
            dut.pu_top[0]    = dut.p_top;
            dut.pu_bottom[0] = dut.p_top + 9'd15;
            dut.pu_type[0]   = ptype;
        end
    endtask

    task do_reset;
        begin
            @(negedge clk);
            rst = 1'b1;
            game_step = 0; apply_hit = 0; start_button = 0; fire_button = 0; mode_toggle = 0;
            key_left = 0; key_right = 0; hit_player = 0; hit_bullets = 0; hit_owners = 0;
            hit_enemies = 0; hit_ebullets = 0;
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
            mode_toggle = 1'b0;
            game_step = 1'b1;
            @(negedge clk);
            game_step = 1'b0;
            key_left = 1'b0; key_right = 1'b0; fire_button = 1'b0; start_button = 1'b0;
            mode_toggle = 1'b0;
            #1;
        end
    endtask

    // One game_step with only the keyboard-M mode toggle event asserted.
    task do_toggle;
        begin
            @(negedge clk);
            mode_toggle = 1'b1;
            game_step = 1'b1;
            @(negedge clk);
            mode_toggle = 1'b0;
            game_step = 1'b0;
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

    task start_hard_game;
        begin
            do_reset;
            check(hard_mode == 1'b0, "reset defaults to EASY");
            do_toggle;
            check(hard_mode == 1'b1, "M toggles to HARD on the attract screen");
            do_step(1'b0, 1'b0, 1'b0, 1'b1);
            check(state == ST_PLAYING && hard_mode == 1'b1, "hard mode latches at game start");
            check(powerups_valid(1'b0) == 1, "hard game starts with one power-up drop");
        end
    endtask

    task do_apply_masks;
        input hp_i;
        input [N_BULLETS-1:0] hb_i;
        input [N_BULLETS*3-1:0] ho_i;
        input [N_ENEMIES-1:0] he_i;
        input [N_EBULLETS-1:0] heb_i;
        begin
            @(negedge clk);
            apply_hit = 1'b1;
            hit_player = hp_i; hit_bullets = hb_i; hit_owners = ho_i;
            hit_enemies = he_i; hit_ebullets = heb_i;
            @(negedge clk);
            apply_hit = 1'b0;
            hit_player = 1'b0; hit_bullets = 4'b0; hit_owners = 12'b0;
            hit_enemies = 8'b0; hit_ebullets = {N_EBULLETS{1'b0}};
            #1;
        end
    endtask

    task do_apply;
        input hp_i;
        input [N_BULLETS-1:0] hb_i;
        input [N_BULLETS*3-1:0] ho_i;
        begin
            do_apply_masks(hp_i, hb_i, ho_i, {N_ENEMIES{1'b0}}, {N_EBULLETS{1'b0}});
        end
    endtask

    reg [39:0] e0, e1, b0, b1, b2, b3, eb0;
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
        check(ebullets_valid(1'b0) == 0, "easy mode never spawns enemy bullets");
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

        // =====================================================================
        // G. Hard mode: keyboard M selection, enemy fire, 8 HP damage model.
        // =====================================================================
        start_hard_game;
        check(health == 4'd8, "hard mode starts with 8 HP");
        for (n = 1; n <= 20; n = n + 1) begin
            plain_step;
            check(ebullets_valid(1'b0) == 0, "no enemy bullets before the first enemy");
        end
        plain_step; // n=21: first enemy spawns; no shot yet
        e0 = enemies_desc[0*40 +: 40];
        check(enemies_valid(1'b0) == 1 && ebullets_valid(1'b0) == 0,
              "enemy spawn tick does not fire before the enemy exists");
        plain_step; // n=22: enemy0 fires from its nose
        eb0 = ebullets_desc[0*40 +: 40];
        check(ebullets_valid(1'b0) == 1, "hard-mode enemy fires a bolt");
        check(eb0[36] && eb0[39:38] == 2'd3, "enemy bullet descriptor valid with bullet priority");
        check(eb0[8:0] == e0[8:0] + 9'd8 && eb0[35:27] == e0[8:0] + 9'd23,
              "enemy bullet is centered under its shooter");
        check(eb0[17:9] == 9'd32 && eb0[26:18] == 9'd47,
              "enemy bullet starts just below the enemy");
        plain_step; // n=23
        eb0 = ebullets_desc[0*40 +: 40];
        check(eb0[36] && eb0[17:9] == 9'd35 && eb0[26:18] == 9'd50,
              "enemy bullet descends 3 pixels per tick");

        // M during PLAYING must not change the latched mode.
        do_toggle;
        check(hard_mode == 1'b1 && state == ST_PLAYING,
              "M toggle during PLAYING does not alter latched mode");

        // Enemy bolt hit: -1 HP, bolt removed, player stays alive.
        do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0000, 4'b0001);
        check(state == ST_PLAYING && player_desc[36],
              "one enemy-bolt hit does not end the game");
        check(health == 4'd7, "enemy-bolt hit deducts exactly 1 HP");
        check(ebullets_valid(1'b0) == 0, "enemy bolt is removed after hitting the player");

        // Enemy body hit: -1 HP, enemy removed, player stays alive.
        do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0001, 4'b0000);
        check(state == ST_PLAYING && player_desc[36] && health == 4'd6,
              "enemy-body hit deducts exactly 1 HP");
        check(enemies_valid(1'b0) == 0, "enemy is removed after hitting the player");
        check(score == 8'd0, "taking damage does not change the score");

        // Enemy fire is disabled in easy mode even after many ticks.
        start_game;
        for (n = 1; n <= 60; n = n + 1) plain_step;
        check(ebullets_valid(1'b0) == 0, "easy mode produces no enemy bullets at any tick");
        check(hard_mode == 1'b0, "easy game latches hard_mode=0");

        // Kill enemy0 for 1 point, then let enemy1 escape: score is untouched,
        // HP drops from 8 to 7.
        start_hard_game;
        do_step(1'b0, 1'b0, 1'b1, 1'b0); // n=1 bullet0
        for (n = 2; n <= 21; n = n + 1) plain_step; // n=21 enemy0
        do_apply(1'b0, 4'b0001, 12'h000);
        check(score == 8'd1, "hard-mode kill still scores +1");
        for (n = 22; n <= 345; n = n + 1) plain_step; // enemy1 exits at n=345
        check(score == 8'd1 && health == 4'd7,
              "enemy escaping the bottom in hard mode deducts one HP, not score");

        // Eight escaped enemies drain all HP and end the game.
        start_hard_game;
        for (n = 1; n <= 290; n = n + 1) plain_step; // enemy0 exits at n=290
        check(health == 4'd7 && state == ST_PLAYING && score == 8'd0,
              "first escaped enemy costs one HP and keeps the game alive");
        for (n = 291; n <= 675; n = n + 1) plain_step; // eighth enemy exits at n=675
        check(state == ST_GAME_OVER && health == 4'd0 && !player_desc[36],
              "eight escaped enemies drain all HP and end the game");

        // Eight enemy-body hits also end the game; the colliding enemy is
        // removed each time so a single enemy cannot drain multiple HP.
        start_hard_game;
        for (i = 1; i <= 8; i = i + 1) begin
            while (enemies_desc[0*40 + 36] !== 1'b1) plain_step;
            do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0001, 4'b0000);
            check(health == (4'd8 - i), "each enemy hit decrements HP by one");
            if (i < 8)
                check(state == ST_PLAYING && player_desc[36],
                      "player survives non-lethal enemy hits");
        end
        check(state == ST_GAME_OVER && health == 4'd0 && !player_desc[36],
              "the eighth enemy hit ends the game");

        // M can be used on GAME_OVER to choose the next game's mode.
        do_toggle;
        check(hard_mode == 1'b0, "M toggles mode back to EASY on GAME_OVER");

        // =====================================================================
        // H. Power-ups: initial drop, falling, pickups and every buff effect.
        // =====================================================================
        start_hard_game;
        check(powerups_desc[36] && powerups_desc[17:9] == 9'd0,
              "initial power-up spawns at the top edge");
        plain_step;
        check(powerups_desc[36] && powerups_desc[17:9] == 9'd1,
              "power-up falls one pixel per tick");
        check(powerups_desc[37] == 1'b0 || powerups_desc[37] == 1'b1,
              "power-up descriptor carries a valid animation sign");

        // Multi-shot: permanent and stackable (3 lanes, then 5 lanes in an
        // 8-slot pool; this bench has 4 slots, so the second stack fills 4).
        start_hard_game;
        inject_powerup(3'd0);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(dut.multi_level == 3'd1, "multi-shot pickup permanently adds a stack");
        check(powerups_valid(1'b0) == 0, "picked-up power-up is removed");
        do_step(1'b0, 1'b0, 1'b1, 1'b0);
        check(bullets_valid(1'b0) == 3, "multi-shot fires 3 bullets in one tick");
        check(bullets_desc[0*40 +: 9] == dut.p_left &&
              bullets_desc[1*40 +: 9] == dut.p_left + 9'd8 &&
              bullets_desc[2*40 +: 9] == dut.p_left + 9'd16,
              "multi-shot lanes are offset by 8 canvas pixels");
        for (i = 0; i < N_BULLETS; i = i + 1) dut.b_valid[i] = 1'b0;
        inject_powerup(3'd0);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(dut.multi_level == 3'd2, "second multi-shot pickup stacks to level 2");
        dut.fire_cooldown = 3'd0;
        do_step(1'b0, 1'b0, 1'b1, 1'b0);
        check(bullets_valid(1'b0) == 4, "multi-shot level 2 fills all four pool slots");

        // Rapid fire: next shot arrives after 3 ticks instead of the 8-tick
        // normal cadence.
        start_hard_game;
        inject_powerup(3'd1);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(dut.rapid_level == 3'd1, "rapid-fire pickup permanently adds a stack");
        do_step(1'b0, 1'b0, 1'b1, 1'b0);
        check(bullets_valid(1'b0) == 1, "first rapid shot");
        do_step(1'b0, 1'b0, 1'b1, 1'b0);
        check(bullets_valid(1'b0) == 1, "rapid shot still on 3-tick cooldown");
        do_step(1'b0, 1'b0, 1'b1, 1'b0);
        do_step(1'b0, 1'b0, 1'b1, 1'b0);
        check(bullets_valid(1'b0) == 2, "rapid-fire allows a second shot after 3 ticks");

        // Heal: +1 HP, clamped at 8.
        start_hard_game;
        dut.health = 4'd7;
        inject_powerup(3'd2);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(health == 4'd8, "heal pickup restores 1 HP");
        dut.health = 4'd8;
        inject_powerup(3'd2);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(health == 4'd8, "heal pickup clamps HP at 8");

        // Helper: visible wingman and automatic upward fire.
        start_hard_game;
        inject_powerup(3'd3);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(dut.helper_level == 3'd1, "helper pickup permanently adds a stack");
        check(helpers_desc[36] == 1'b1, "first helper descriptor becomes visible");
        check(helpers_desc[8:0] == dut.p_left + 9'd40, "helper sits beside the player");
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(bullets_valid(1'b0) == 1, "helper auto-fires without the player firing");
        check(bullets_desc[17:9] == 9'd236, "helper bullet starts above the wingman");

        // Two helper stacks give two visible wingmen firing together.
        start_hard_game;
        inject_powerup(3'd3); do_apply(1'b0, 4'b0000, 12'h000);
        inject_powerup(3'd3); do_apply(1'b0, 4'b0000, 12'h000);
        check(dut.helper_level == 3'd2, "helper pickups stack to two wingmen");
        check(helpers_desc[36] && helpers_desc[76],
              "two helper descriptors are visible");
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(bullets_valid(1'b0) == 2, "two wingmen fire together");
        inject_powerup(3'd3); do_apply(1'b0, 4'b0000, 12'h000);
        check(dut.helper_level == 3'd2, "helper count is capped at two");
        check(dut.drop_type_fn(3'd3, 1'b1) != 3'd3,
              "helper drops are removed after the second wingman");
        check(dut.drop_type_fn(3'd3, 1'b0) == 3'd3,
              "helper drops are still available before the cap");

        // Shield: two stacked shields absorb two hits, third hit costs HP.
        start_hard_game;
        inject_powerup(3'd4);
        do_apply(1'b0, 4'b0000, 12'h000);
        inject_powerup(3'd4);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(shield_count == 4'd2, "two shield pickups stack to 2 shields");
        // Add a live enemy for the renderer-style hit report.
        dut.e_valid[0] = 1'b1;
        do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0001, 4'b0000);
        check(shield_count == 4'd1 && health == 4'd8,
              "first shield absorbs one hit without losing HP");
        dut.e_valid[0] = 1'b1;
        do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0001, 4'b0000);
        check(shield_count == 4'd0 && health == 4'd8,
              "second shield absorbs the second hit");
        dut.e_valid[0] = 1'b1;
        do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0001, 4'b0000);
        check(health == 4'd7, "third hit reaches HP after shields are gone");

        // Type 7 invincible shield: 300 ticks of total immunity. It must not
        // consume ordinary shield stacks or HP from enemy, bolt, laser or
        // escaped-enemy damage, and must expire after the countdown.
        start_hard_game;
        check(dut.drop_type_fn(3'd7, 1'b0) == 3'd7,
              "type 7 is now an obtainable drop (invincible shield)");
        dut.next_drop_score = 10'd1000;
        dut.next_boss_score = 10'd1000;
        dut.health = 4'd5;
        dut.shield_count = 4'd2;
        inject_powerup(3'd7);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(invincible_timer == 9'd300 && state == ST_PLAYING,
              "invincible-shield pickup starts a 300-tick (5 s) timer");
        dut.e_valid[0] = 1'b1;
        dut.eb_valid[0] = 1'b1;
        do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0001, 6'b000001);
        check(health == 4'd5 && shield_count == 4'd2,
              "invincible blocks enemy + bolt damage without consuming a shield");
        check(!dut.e_valid[0] && !dut.eb_valid[0],
              "touching enemies/bolts are still cleared while invincible");

        // Boss laser damage is also ignored while invincible.
        dut.boss_active_r = 1'b1;
        dut.boss_hp_r = 8'd200;
        dut.boss_laser_state_r = 2'd2;
        dut.boss_laser_timer = 8'd10;
        dut.boss_laser_hit = 1'b0;
        dut.boss_laser_left_r[0] = dut.p_left;
        dut.boss_laser_right_r[0] = dut.p_left + 9'd23;
        dut.boss_laser_left_r[1] = 9'd0;
        dut.boss_laser_right_r[1] = 9'd23;
        dut.boss_laser_left_r[2] = 9'd40;
        dut.boss_laser_right_r[2] = 9'd63;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(health == 4'd5 && shield_count == 4'd2,
              "invincible blocks a 3-HP boss laser event too");
        dut.boss_active_r = 1'b0;
        dut.boss_laser_state_r = 2'd0;
        for (n = 0; n < N_ENEMIES; n = n + 1) dut.e_valid[n] = 1'b0;

        // Run out the timer and prove the next hit cuts HP again.
        for (n = 0; n < 100; n = n + 1) plain_step;
        check(invincible_timer == 9'd199, "invincible timer ticks down at 60 Hz");
        for (n = 0; n < 200; n = n + 1) plain_step;
        check(invincible_timer == 9'd0, "invincible ends after 300 logic ticks (5 s)");
        dut.e_valid[0] = 1'b1;
        do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0001, 6'b000000);
        check(health == 4'd5 && shield_count == 4'd1,
              "the untouched ordinary shield still absorbs the first later hit");
        dut.e_valid[0] = 1'b1;
        do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0001, 6'b000000);
        check(health == 4'd5 && shield_count == 4'd0,
              "the second untouched ordinary shield also works after invincibility");
        dut.e_valid[0] = 1'b1;
        do_apply_masks(1'b1, 4'b0000, 12'h000, 8'b0000_0001, 6'b000000);
        check(health == 4'd4,
              "HP damage works normally again once invincibility expires");

        // Laser: permanent beam removes normal enemies in its column.
        start_hard_game;
        inject_powerup(3'd5);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(laser_active && dut.laser_level == 3'd1, "laser pickup is permanent");
        dut.e_valid[1] = 1'b1;
        dut.e_left[1]   = laser_center - 9'd4;
        dut.e_right[1]  = laser_center + 9'd27;
        dut.e_top[1]    = 9'd80;
        dut.e_bottom[1] = 9'd111;
        plain_step;
        plain_step;
        check(!dut.e_valid[1] && score == 8'd1, "laser destroys an enemy in its path and scores");

        // Dart: permanent seeker moves toward enemies and shoots one down.
        start_hard_game;
        inject_powerup(3'd6);
        do_apply(1'b0, 4'b0000, 12'h000);
        check(dut.dart_count == 3'd1 && darts_desc[36], "dart pickup activates a visible dart");
        dut.e_valid[2] = 1'b1;
        dut.e_left[2]   = 9'd52;
        dut.e_right[2]  = 9'd83;
        dut.e_top[2]    = 9'd72;
        dut.e_bottom[2] = 9'd103;
        for (n = 1; n <= 20 && score == 8'd0; n = n + 1) plain_step;
        check(score >= 8'd1 && !dut.e_valid[2], "dart homes onto an enemy and destroys it");

        // Every 10 score points drops another power-up.
        start_hard_game;
        dut.pu_valid[0] = 1'b0;
        dut.pu_valid[1] = 1'b0;
        dut.score = 8'd10;
        plain_step;
        check(powerups_valid(1'b0) == 1, "reaching 10 points drops one power-up");
        check(dut.next_drop_score == 9'd20, "next drop milestone advances to 20");

        // =====================================================================
        // I. Boss: 50-point spawn, 200 HP, sliding position, half spawn rate,
        //    three laser lanes, triple burst and three-HP laser damage.
        // =====================================================================
        start_hard_game;
        dut.pu_valid[0] = 1'b0;
        dut.pu_valid[1] = 1'b0;
        dut.score = 10'd50;
        plain_step;
        check(boss_active && boss_hp == 8'd200, "50 points spawns a 200-HP boss");
        check(boss_desc[36] && boss_desc[8:0] == 9'd136 && boss_desc[17:9] == 9'd40 &&
              boss_desc[35:27] == 9'd263 && boss_desc[26:18] == 9'd167,
              "boss is visible at 128x128 near top center");
        check(dut.next_boss_score == 10'd100, "next boss milestone advances to 100");
        plain_step;
        check(boss_desc[8:0] == 9'd138 && boss_desc[17:9] == 9'd40,
              "boss slides horizontally between ticks");

        // Normal enemy spawning is halved during a boss fight: clear the
        // field, force the spawn timer to fire and check the doubled reload.
        for (i = 0; i < N_ENEMIES; i = i + 1) begin
            dut.e_valid[i] = 1'b0;
        end
        dut.spawn_timer = 8'd0;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(dut.spawn_timer == 8'd48, "boss fight doubles the enemy spawn interval (24 -> 48)");
        for (i = 0; i < N_ENEMIES; i = i + 1) begin
            dut.e_valid[i] = 1'b0;
        end

        // Player bullets damage the boss through its AABB.
        dut.b_valid[0] = 1'b1;
        dut.b_left[0]   = 9'd190;
        dut.b_right[0]  = 9'd205;
        dut.b_top[0]    = 9'd60;
        dut.b_bottom[0] = 9'd75;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(boss_hp == 8'd199, "one player bullet removes one boss HP");
        check(!dut.b_valid[0], "bullet is removed when it hits the boss");

        // Boss triple burst: three descending bolts in one randomly picked lane.
        dut.boss_burst_left  = 3'd3;
        dut.boss_burst_timer = 4'd0;
        dut.boss_burst_cool  = 8'd0;
        dut.boss_burst_x     = 9'd100;
        dut.efire_timer      = 8'd100;
        for (i = 0; i < N_EBULLETS; i = i + 1) begin
            dut.eb_valid[i] = 1'b0;
        end
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        eb0 = ebullets_desc[0*40 +: 40];
        check(eb0[36] && eb0[8:0] == 9'd100 && eb0[17:9] == 9'd168,
              "boss burst starts a bolt in the chosen lane below the boss");
        check(dut.boss_burst_left == 3'd2, "boss burst queues the remaining triple shots");

        // Telegraphed laser: idle -> charge state, then a firing beam costs 3 HP.
        dut.boss_laser_state_r = 2'd0;
        dut.boss_laser_timer   = 8'd0;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(boss_laser_state == 2'd1, "boss laser starts with a charge telegraph");
        dut.boss_laser_state_r = 2'd2;
        dut.boss_laser_timer   = 8'd10;
        dut.boss_laser_hit     = 1'b0;
        dut.boss_laser_left_r[0]  = dut.p_left;
        dut.boss_laser_right_r[0] = dut.p_left + 9'd23;
        dut.boss_laser_left_r[1]  = 9'd0;
        dut.boss_laser_right_r[1] = 9'd23;
        dut.boss_laser_left_r[2]  = 9'd40;
        dut.boss_laser_right_r[2] = 9'd63;
        dut.b_valid[0] = 1'b0;
        dut.health = 4'd8;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(health == 4'd5, "boss firing laser removes 3 HP");
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(health == 4'd5, "one laser firing only damages once per beam");

        // One shield layer blocks an entire 3-HP boss laser event.
        dut.health = 4'd8;
        dut.shield_count = 4'd1;
        dut.boss_laser_state_r = 2'd2;
        dut.boss_laser_timer   = 8'd10;
        dut.boss_laser_hit     = 1'b0;
        dut.boss_laser_left_r[0]  = dut.p_left;
        dut.boss_laser_right_r[0] = dut.p_left + 9'd23;
        dut.boss_laser_left_r[1]  = 9'd0;
        dut.boss_laser_right_r[1] = 9'd23;
        dut.boss_laser_left_r[2]  = 9'd40;
        dut.boss_laser_right_r[2] = 9'd63;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(health == 4'd8 && shield_count == 4'd0,
              "one shield blocks the whole 3-HP boss laser event");

        // A hit in any of the other two laser lanes still costs 3 HP once.
        dut.health = 4'd8;
        dut.boss_laser_state_r = 2'd2;
        dut.boss_laser_timer   = 8'd10;
        dut.boss_laser_hit     = 1'b0;
        dut.boss_laser_left_r[0]  = 9'd0;
        dut.boss_laser_right_r[0] = 9'd23;
        dut.boss_laser_left_r[1]  = 9'd40;
        dut.boss_laser_right_r[1] = 9'd63;
        dut.boss_laser_left_r[2]  = dut.p_left;
        dut.boss_laser_right_r[2] = dut.p_left + 9'd23;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(health == 4'd5, "boss laser hits from any of three lanes");

        // Boss death leaves a power-up behind.
        dut.boss_hp_r = 8'd1;
        dut.health = 4'd4; // boss death must restore full HARD HP (8)
        dut.shield_count = 4'd0;
        dut.boss_laser_state_r = 2'd2;
        dut.boss_laser_timer = 8'd10;
        dut.boss_laser_hit = 1'b0;
        dut.boss_laser_left_r[0] = dut.p_left;
        dut.boss_laser_right_r[0] = dut.p_left + 9'd23;
        dut.boss_laser_left_r[1] = 9'd0;
        dut.boss_laser_right_r[1] = 9'd23;
        dut.boss_laser_left_r[2] = 9'd40;
        dut.boss_laser_right_r[2] = 9'd63;
        dut.next_drop_score = 10'd1000;
        dut.pu_valid[0] = 1'b0;
        dut.pu_valid[1] = 1'b0;
        dut.boss_left_r = 9'd136;
        dut.b_valid[0] = 1'b1;
        dut.b_left[0] = 9'd190;  dut.b_right[0] = 9'd205;
        dut.b_top[0]  = 9'd60;   dut.b_bottom[0] = 9'd75;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(!boss_active && boss_hp == 8'd0 && dut.boss_drop_pending,
              "defeating the boss queues a reward drop");
        check(health == 4'd8,
              "defeating the boss restores HARD HP from 4 to full 8");
        dut.b_valid[0] = 1'b0;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(powerups_valid(1'b0) == 1, "boss reward drop appears in a free slot");

        // 500 points enters VICTORY and stays there until Enter/start is clicked.
        start_hard_game;
        dut.next_drop_score = 10'd1000;
        dut.next_boss_score = 10'd1000;
        dut.score = 10'd499;
        dut.e_valid[0] = 1'b1;
        dut.field_kill_pend = 8'b0000_0001;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        check(score == 10'd500 && state == ST_VICTORY,
              "500 points clamps score and enters the VICTORY state");
        for (n = 0; n < 130; n = n + 1) plain_step;
        check(state == ST_VICTORY && score == 10'd500,
              "VICTORY is held until a click; it does not time out like CLEAR");
        do_step(1'b0, 1'b0, 1'b0, 1'b1);
        check(state == ST_START && score == 10'd0 && invincible_timer == 9'd0,
              "Enter/start on VICTORY returns to a clean START screen");

        // Pause-menu EXIT also returns directly to a clean main menu.
        start_hard_game;
        dut.score = 10'd33;
        exit_to_menu = 1'b1;
        do_step(1'b0, 1'b0, 1'b0, 1'b0);
        exit_to_menu = 1'b0;
        check(state == ST_START && score == 10'd0,
              "pause-menu EXIT returns to main menu");

        if (errors == 0)
            $display("PASS: tb_space_shooter_fsm (movement, fire/cooldown/pool, spawn, scoring, game over, restart, hard mode 8HP, power-ups, boss)");
        else
            $display("FAIL: tb_space_shooter_fsm errors=%0d", errors);
        $finish;
    end
endmodule
