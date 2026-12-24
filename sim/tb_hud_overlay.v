`timescale 1ns / 1ps
// Combinational HUD checks: 8-HP digit, shield counter, boss health bar,
// telegraphed boss laser and the permanent player laser beam.
module tb_hud_overlay;
    reg  [9:0]  sx = 10'd0, sy = 10'd0;
    reg  [1:0]  game_state = 2'd1;
    reg         paused = 1'b0;
    reg  [7:0]  score = 8'd0;
    reg  [3:0]  health = 4'd8;
    reg  [3:0]  shield_count = 4'd0;
    reg         laser_active = 1'b0;
    reg  [8:0]  laser_center = 9'd0;
    reg  [5:0]  laser_halfw = 6'd0;
    reg         boss_active = 1'b0;
    reg  [5:0]  boss_hp = 6'd0;
    reg  [1:0]  boss_laser_state = 2'd0;
    reg  [8:0]  boss_laser_left = 9'd0, boss_laser_right = 9'd23;
    reg         hard_mode = 1'b1;
    wire        hud_active;
    wire [11:0] hud_rgb;

    hud_overlay dut (
        .screen_x(sx), .screen_y(sy), .game_state(game_state), .paused(paused),
        .score(score), .health(health), .shield_count(shield_count),
        .laser_active(laser_active), .laser_center(laser_center),
        .laser_halfw(laser_halfw), .boss_active(boss_active), .boss_hp(boss_hp),
        .boss_laser_state(boss_laser_state), .boss_laser_left(boss_laser_left),
        .boss_laser_right(boss_laser_right), .hard_mode(hard_mode),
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
        boss_active = 1'b1; boss_hp = 6'd50;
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
        boss_hp = 6'd10;
        sx = 10'd400; sy = 10'd40; #1;
        if (!hud_active || hud_rgb === 12'hF44) begin
            errors = errors + 1;
            $display("FAIL: boss HP bar did not shrink to 10/50");
        end

        // Boss laser: charge telegraph is thin amber, firing is a wide red beam.
        boss_laser_state = 2'd1; boss_laser_left = 9'd188; boss_laser_right = 9'd211;
        sx = 10'd399; sy = 10'd200; #1;
        if (!hud_active || hud_rgb !== 12'hF80) begin
            errors = errors + 1;
            $display("FAIL: boss charge telegraph missing at beam centre");
        end
        sx = 10'd380; sy = 10'd200; #1;
        if (hud_active) begin
            errors = errors + 1;
            $display("FAIL: boss charge telegraph must be thin");
        end
        boss_laser_state = 2'd2;
        sx = 10'd380; sy = 10'd200; #1;
        if (!hud_active || hud_rgb !== 12'hF22) begin
            errors = errors + 1;
            $display("FAIL: boss firing beam missing at lane edge");
        end
        sx = 10'd399; sy = 10'd200; #1;
        if (!hud_active || hud_rgb !== 12'hFFF) begin
            errors = errors + 1;
            $display("FAIL: boss firing beam core is not white");
        end
        boss_active = 1'b0; boss_laser_state = 2'd0;

        // Permanent player laser beam.
        laser_active = 1'b1; laser_center = 9'd200; laser_halfw = 6'd12;
        sx = 10'd400; sy = 10'd100; #1;
        if (!hud_active || hud_rgb !== 12'hFFF) begin
            errors = errors + 1;
            $display("FAIL: player laser core missing");
        end
        sx = 10'd380; sy = 10'd100; #1;
        if (!hud_active || hud_rgb !== 12'h3FF) begin
            errors = errors + 1;
            $display("FAIL: player laser edge colour wrong");
        end
        sx = 10'd300; sy = 10'd100; #1;
        if (hud_active) begin
            errors = errors + 1;
            $display("FAIL: player laser wider than its half width");
        end

        if (errors == 0)
            $display("PASS: tb_hud_overlay (8 HP, shield counter, boss bar, boss laser telegraph, player laser)");
        else
            $display("FAIL: tb_hud_overlay errors=%0d", errors);
        $finish;
    end
endmodule
