`timescale 1ns / 1ps
// Self-checking testbench for key_debounce.
// Uses DEBOUNCE_CYCLES=4 so the test finishes in a few hundred clocks.
module tb_key_debounce;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst = 1'b1;
    reg key_n = 1'b1;
    wire level, press, release_pulse;
    integer errors = 0;
    integer press_count = 0;
    integer release_count = 0;

    key_debounce #(.DEBOUNCE_CYCLES(4)) dut (
        .clk(clk), .rst(rst), .key_n(key_n),
        .level(level), .press(press), .release_pulse(release_pulse)
    );

    always @(posedge clk) begin
        if (!rst) begin
            if (press) press_count = press_count + 1;
            if (release_pulse) release_count = release_count + 1;
        end
    end

    task check;
        input condition;
        input [8*80-1:0] message;
        begin
            if (!condition) begin
                errors = errors + 1;
                $display("FAIL @ %0t: %0s", $time, message);
            end
        end
    endtask

    task wait_clocks;
        input integer n;
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) @(posedge clk);
            #1;
        end
    endtask

    initial begin
        $display("tb_key_debounce: start");
        wait_clocks(4);
        rst = 1'b0;
        wait_clocks(2);
        check(level === 1'b0, "reset releases to level 0");
        check(press_count == 0 && release_count == 0, "no pulses after reset");

        // Short bouncing low pulses must not produce a stable press.
        key_n = 1'b0; wait_clocks(2);
        key_n = 1'b1; wait_clocks(5);
        key_n = 1'b0; wait_clocks(3);
        key_n = 1'b1; wait_clocks(6);
        key_n = 1'b0; wait_clocks(1);
        key_n = 1'b1; wait_clocks(6);
        check(level === 1'b0, "bounces shorter than 4 samples ignored");
        check(press_count == 0, "bounce does not emit press pulse");

        // Clean press: synchronizer (2) + debounce (4) + margin.
        key_n = 1'b0;
        wait_clocks(10);
        check(level === 1'b1, "clean active-low press becomes active-high level");
        check(press_count == 1, "exactly one press pulse per clean press");
        check(release_count == 0, "no release pulse while held");
        check(press === 1'b0, "press pulse is one clock wide");

        // Release cleanly.
        key_n = 1'b1;
        wait_clocks(10);
        check(level === 1'b0, "clean release returns level to 0");
        check(release_count == 1, "exactly one release pulse per clean release");
        check(press_count == 1, "release does not create another press pulse");

        // A second clean press proves the state machine re-arms.
        key_n = 1'b0;
        wait_clocks(10);
        check(level === 1'b1 && press_count == 2, "second clean press works");
        key_n = 1'b1;
        wait_clocks(10);
        check(level === 1'b0 && release_count == 2, "second clean release works");

        // Reset while pressed must not leave a stale press.
        key_n = 1'b0;
        wait_clocks(10);
        rst = 1'b1;
        wait_clocks(2);
        check(level === 1'b0, "reset clears debounced level");
        key_n = 1'b1;
        rst = 1'b0;
        wait_clocks(6);
        check(level === 1'b0, "key released during reset stays released");

        if (errors == 0)
            $display("PASS: tb_key_debounce (press pulses=%0d, release pulses=%0d)", press_count, release_count);
        else
            $display("FAIL: tb_key_debounce errors=%0d", errors);
        $finish;
    end
endmodule
