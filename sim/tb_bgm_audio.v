`timescale 1ns / 1ps
// Unit test for bgm_audio: microSD SPI init, CMD17 sector reads into the
// ping-pong PCM buffer, PCM playback and wrap-around to sector 0.
module tb_bgm_audio;
    localparam integer SAMPLE_CLKS = 300;
    localparam integer TOTAL_SECTORS = 4;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst = 1'b1;

    wire sd_sck, sd_mosi, sd_cs_n, sd_miso;
    wire aud_pwm, aud_sd;
    integer errors = 0;
    integer i;
    integer high_count;

    bgm_audio #(
        .SAMPLE_CLKS(SAMPLE_CLKS),
        .TOTAL_SECTORS(TOTAL_SECTORS),
        .POWER_WAIT(200),
        .RETRY_WAIT(100)
    ) dut (
        .clk(clk), .rst(rst),
        .sd_miso(sd_miso), .sd_sck(sd_sck), .sd_mosi(sd_mosi),
        .sd_cs_n(sd_cs_n), .aud_pwm(aud_pwm), .aud_sd(aud_sd)
    );

    // The test card returns synthetic data: byte i of sector s = i ^ s.
    // Sector 0 therefore starts with 00 01 02 03 -> little-endian 16'h0100.
    sd_spi_model #(.SECTORS(TOTAL_SECTORS)) card (
        .sck(sd_sck), .mosi(sd_mosi), .cs_n(sd_cs_n), .miso(sd_miso)
    );

    task fail;
        input [8*100-1:0] msg;
        begin
            errors = errors + 1;
            if (errors <= 20) $display("FAIL @ %0t: %0s", $time, msg);
        end
    endtask
    task check;
        input cond;
        input [8*100-1:0] msg;
        begin
            if (!cond) fail(msg);
        end
    endtask

    initial begin
        repeat (8) @(posedge clk);
        @(negedge clk); rst = 1'b0;
        wait (aud_sd === 1'b1);

        // First sector must initialize the card and fill ping-pong buffer 0.
        i = 0;
        while ((dut.buf_full[0] !== 1'b1) && (i < 2000000)) begin
            @(posedge clk); i = i + 1;
        end
        check(i < 2000000, "timeout waiting for first 512-byte audio sector");
        check(dut.buf_full[0] === 1'b1, "first sector sets buf_full[0]");
        check(dut.pcm_mem[0] === 16'h0100, "first sample is little-endian 00 01");
        check(dut.pcm_mem[1] === 16'h0302, "second sample is 02 03");
        check(dut.pcm_mem[255] === 16'hFFFE, "last sample of first block is FE FF");
        check(dut.state != 8'd17, "initialization did not fall into retry");

        // Wait for the first sample to reach the sigma-delta stage and check
        // that it is producing pulse activity (not stuck low/high).
        wait (dut.sample_play === 16'h0100);
        high_count = 0;
        for (i = 0; i < 4000; i = i + 1) begin
            @(posedge clk);
            if (aud_pwm) high_count = high_count + 1;
        end
        check(high_count > 100 && high_count < 3900,
              "sigma-delta PWM toggles for the first non-silent sample");

        // Second sector fills buffer 1 while buffer 0 is playing.
        i = 0;
        while ((dut.buf_full[1] !== 1'b1) && (i < 1000000)) begin
            @(posedge clk); i = i + 1;
        end
        check(dut.buf_full[1] === 1'b1, "second sector fills ping-pong buffer 1");
        check(dut.pcm_mem[256] === 16'h0001, "sector 1 starts with byte 01 00");

        // After the 4-sector test image the reader wraps to sector 0.
        wait (dut.state == 8'd16 && dut.block_addr == 13'd0 && dut.buf_sel == 1'b0);
        check(dut.buf_full[1] === 1'b1, "playback buffer survives the wrap wait");
        // The reader must re-issue CMD17 for sector 0 after buffer 0 is freed.
        wait (dut.state == 8'd2 && dut.block_addr == 13'd0);
        wait (dut.state == 8'd15 && dut.block_addr == 13'd1);
        check(dut.buf_full[0] === 1'b1, "sector 0 is refilled after wrap (looped playback)");
        check(dut.pcm_mem[0] === 16'h0100, "wrapped sector 0 has the original first sample");

        if (errors == 0)
            $display("PASS: tb_bgm_audio (SPI init, CMD17, ping-pong PCM, sigma-delta, sector wrap)");
        else
            $display("FAIL: tb_bgm_audio errors=%0d", errors);
        $finish;
    end
endmodule

// Minimal SPI-mode SD card model used only by tb_bgm_audio.
// CMD0/CMD8/CMD55/ACMD41/CMD58/CMD17 responses match a modern SDHC card.
module sd_spi_model #(
    parameter integer SECTORS = 4
) (
    input wire sck, mosi, cs_n,
    output reg miso
);
    reg [7:0] q [0:519];
    reg [9:0] resp_q_len;
    reg [12:0] resp_bit_pos;
    reg [12:0] resp_consumed;
    reg [47:0] rx_shift;
    reg [47:0] cmd_now;
    reg [12:0] cmd_arg;
    reg [5:0] cmd_code;
    reg [5:0] bitcnt;
    reg phase;
    integer j;

    function [7:0] audio_byte;
        input [12:0] sect;
        input [9:0] idx;
        begin
            audio_byte = idx[7:0] ^ sect[7:0];
        end
    endfunction

    initial begin
        miso = 1'b1;
        phase = 1'b0;
        bitcnt = 6'd0;
        rx_shift = 48'd0;
        resp_q_len = 10'd0;
        resp_bit_pos = 13'd0;
        resp_consumed = 13'd0;
    end

    // Response bytes are shifted out on falling SCK edges.
    always @(negedge sck or posedge cs_n) begin
        if (cs_n) begin
            miso <= 1'b1;
        end else if (phase && (resp_bit_pos < (resp_q_len << 3))) begin
            miso <= q[resp_bit_pos[12:3]][3'd7 - resp_bit_pos[2:0]];
            resp_bit_pos <= resp_bit_pos + 13'd1;
        end else begin
            miso <= 1'b1;
        end
    end

    // Sample MOSI on rising edges. 48 bits make a command; then count the
    // response clocks until the queued reply has been completely consumed.
    always @(posedge sck or posedge cs_n) begin
        if (cs_n) begin
            phase <= 1'b0;
            bitcnt <= 6'd0;
            rx_shift <= 48'd0;
            resp_consumed <= 13'd0;
            resp_bit_pos <= 13'd0;
        end else if (!phase) begin
            if (bitcnt == 6'd47) begin
                cmd_now = {rx_shift[46:0], mosi};
                cmd_code = cmd_now[45:40];
                cmd_arg = cmd_now[39:8];
                bitcnt <= 6'd0;
                rx_shift <= 48'd0;
                phase <= 1'b1;
                resp_consumed <= 13'd0;
                resp_bit_pos <= 13'd0;
                case (cmd_code)
                    6'h00: begin // CMD0 GO_IDLE
                        q[0] <= 8'h01; resp_q_len <= 10'd1;
                    end
                    6'h08: begin // CMD8 SEND_IF_COND: R7
                        q[0] <= 8'h01; q[1] <= 8'h00; q[2] <= 8'h00;
                        q[3] <= 8'h01; q[4] <= 8'hAA;
                        resp_q_len <= 10'd5;
                    end
                    6'h37: begin // CMD55 APP_CMD
                        q[0] <= 8'h01; resp_q_len <= 10'd1;
                    end
                    6'h29: begin // ACMD41: ready immediately (SDHC)
                        q[0] <= 8'h00; resp_q_len <= 10'd1;
                    end
                    6'h3A: begin // CMD58 READ_OCR: CCS=1
                        q[0] <= 8'h00; q[1] <= 8'hC0; q[2] <= 8'hFF;
                        q[3] <= 8'h80; q[4] <= 8'h00;
                        resp_q_len <= 10'd5;
                    end
                    6'h11: begin // CMD17 READ_SINGLE_BLOCK
                        q[0] <= 8'h00;
                        q[1] <= 8'hFE;
                        for (j = 0; j < 512; j = j + 1)
                            q[2+j] <= audio_byte({1'b0, cmd_arg[11:0]}, j[9:0]);
                        q[514] <= 8'h00;
                        q[515] <= 8'h00;
                        resp_q_len <= 10'd516;
                    end
                    default: begin
                        q[0] <= 8'h04; resp_q_len <= 10'd1;
                    end
                endcase
            end else begin
                rx_shift <= {rx_shift[46:0], mosi};
                bitcnt <= bitcnt + 6'd1;
            end
        end else begin
            if (resp_consumed == ((resp_q_len << 3) - 1)) begin
                phase <= 1'b0;
                bitcnt <= 6'd0;
                rx_shift <= 48'd0;
                resp_consumed <= 13'd0;
            end else begin
                resp_consumed <= resp_consumed + 13'd1;
            end
        end
    end
endmodule
