`timescale 1ns / 1ps
// Combinational HUD checks: 8-HP digit, shield counter, boss health bar,
// telegraphed boss laser and the permanent player laser beam.
module tb_hud_overlay;
    reg  [9:0]  sx = 10'd0, sy = 10'd0;
    reg  [1:0]  game_state = 2'd1;
    reg         paused = 1'b0;
    reg  [9:0]  score = 10'd0;
    reg  [3:0]  health = 4'd8;
    reg  [3:0]  shield_count = 4'd0;
    reg         laser_active = 1'b0;
    reg  [8:0]  laser_center = 9'd0;
    reg  [2:0]  laser_level = 3'd0;
    reg         boss_active = 1'b0;
    reg  [7:0]  boss_hp = 8'd0;
    reg  [1:0]  boss_laser_state = 2'd0;
    reg  [26:0] boss_laser_left = 27'd0, boss_laser_right = 27'd23;
    reg  [8:0]  boss_left = 9'd136;
    reg         boss_sign = 1'b0;
    reg         hard_mode = 1'b1;
    wire        hud_active;
    wire [11:0] hud_rgb;

    hud_overlay dut (
        .screen_x(sx), .screen_y(sy), .game_state(game_state), .paused(paused),
        .score(score), .health(health), .shield_count(shield_count),
        .laser_active(laser_active), .laser_center(laser_center),
        .laser_level(laser_level), .boss_active(boss_active), .boss_hp(boss_hp),
        .boss_laser_state(boss_laser_state), .boss_laser_left(boss_laser_left),
        .boss_laser_right(boss_laser_right), .boss_left(boss_left),
        .boss_sign(boss_sign), .hard_mode(hard_mode),
        .hud_active(hud_active), .hud_rgb(hud_rgb)
    );

    integer errors = 0;
    task check_pixel;
        input [9:0] x;
        input [9:0] y;
        input active;
        input [11:0] rgb;
        input [8*80-1:0] message;
        begin
            sx = x; sy = y; #1;
            if (hud_active !== active || (active && hud_rgb !== rgb)) begin
                errors = errors + 1;
                $display("FAIL @ (%0d,%0d) active=%b rgb=%03x : %0s", x, y, hud_active, hud_rgb, message);
            end
        end
    endtask

    initial begin
        $display("tb_hud_overlay: start");
        if (dut.hp_char(5'd3) !== 8'h38) begin
            errors = errors + 1;
            $display("FAIL: HP digit for 8 HP is not '8'");
        end
        // Shield label: SH 3 and top-bar pixels.
        shield_count = 4'd3;
        if (dut.shield_char(5'd3) !== 8'h33) begin
            errors = errors + 1;
            $display("FAIL: shield digit for 3 shields is not '3'");
        end
        shield_count = 4'd0;

        // Boss health bar.
        boss_active = 1'b1; boss_hp = 8'd200;
        sx = 10'd250; sy = 10'd40; #1;
        if (!hud_active || hud_rgb !== 12'hF44) begin
            errors = errors + 1;
            $display("FAIL: full boss HP bar is not red at x=250");
        end
        sx = 10'd240; sy = 10'd36; #1;
        if (!hud_active || hud_rgb !== 12'hFCC) begin
            errors = errors + 1;
            $display("FAIL: boss bar border missing");
        end
        boss_hp = 8'd100;
        sx = 10'd400; sy = 10'd40; #1;
        if (!hud_active || hud_rgb === 12'hF44) begin
            errors = errors + 1;
            $display("FAIL: boss HP bar did not shrink to 100/200");
        end

        // Expanded boss sprite: source pixel (16,16) at 8x screen scale.
        sx = 10'd400; sy = 10'd208; #1;
        if (!hud_active || hud_rgb !== 12'hF93) begin
            errors = errors + 1;
            $display("FAIL: 4x boss sprite pixel or scale is wrong");
        end

        // Boss laser: charge telegraph is thin amber, firing is a wide red beam.
        boss_laser_state = 2'd1;
        boss_laser_left = {9'd40, 9'd0, 9'd188};
        boss_laser_right = {9'd63, 9'd23, 9'd211};
        sx = 10'd399; sy = 10'd400; #1;
        if (!hud_active || hud_rgb !== 12'hF80) begin
            errors = errors + 1;
            $display("FAIL: boss charge telegraph missing at beam centre");
        end
        sx = 10'd380; sy = 10'd400; #1;
        if (hud_active) begin
            errors = errors + 1;
            $display("FAIL: boss charge telegraph must be thin");
        end
        boss_laser_state = 2'd2;
        sx = 10'd380; sy = 10'd400; #1;
        if (!hud_active || hud_rgb !== 12'hF22) begin
            errors = errors + 1;
            $display("FAIL: boss firing beam missing at lane edge");
        end
        sx = 10'd399; sy = 10'd400; #1;
        if (!hud_active || hud_rgb !== 12'hFFF) begin
            errors = errors + 1;
            $display("FAIL: boss firing beam core is not white");
        end
        boss_active = 1'b0; boss_laser_state = 2'd0;

        // Main-menu Chinese title (雷霆战机), first opaque 32x32 pixel.
        game_state = 2'd0;
        sx = 10'd280; sy = 10'd148; #1;
        if (!hud_active || hud_rgb !== 12'hFF4) begin
            errors = errors + 1;
            $display("FAIL: main-menu Chinese title pixel missing");
        end
        game_state = 2'd3;
        #1;
        if (dut.banner_mode !== 3'd4) begin
            errors = errors + 1;
            $display("FAIL: CLEAR state does not select the clear banner");
        end
        game_state = 2'd1;

        // Permanent player laser: level 1 is a thin 16-px screen beam.
        laser_active = 1'b1; laser_center = 9'd200; laser_level = 3'd1;
        sx = 10'd400; sy = 10'd100; #1;
        if (!hud_active || hud_rgb !== 12'hFFF) begin
            errors = errors + 1;
            $display("FAIL: player laser core missing");
        end
        sx = 10'd394; sy = 10'd100; #1;
        if (!hud_active || hud_rgb !== 12'h3FF) begin
            errors = errors + 1;
            $display("FAIL: player laser edge colour wrong");
        end
        sx = 10'd390; sy = 10'd100; #1;
        if (hud_active) begin
            errors = errors + 1;
            $display("FAIL: level-1 player laser is wider than 16 screen pixels");
        end

        // Stacking adds parallel thin beams instead of widening one beam.
        laser_level = 3'd2;
        sx = 10'd384; sy = 10'd100; #1;
        if (!hud_active || hud_rgb !== 12'h3FF) begin
            errors = errors + 1;
            $display("FAIL: second thin laser beam missing");
        end
        sx = 10'd400; sy = 10'd100; #1;
        if (hud_active) begin
            errors = errors + 1;
            $display("FAIL: stacked thin beams must leave a gap at the centre");
        end

        if (errors == 0)
            $display("PASS: tb_hud_overlay (8 HP, shield counter, boss bar, boss laser telegraph, player laser)");
        else
            $display("FAIL: tb_hud_overlay errors=%0d", errors);
        $finish;
    end
endmodule
