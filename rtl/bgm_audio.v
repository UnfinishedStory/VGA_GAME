`timescale 1ns / 1ps
// =============================================================================
// bgm_audio.v -- self-contained microSD -> PWM background-music player
// -----------------------------------------------------------------------------
// Source: assets/audio/boss_bgm_90s.img (raw sectors, no filesystem):
//   22.05 kHz, mono, signed 16-bit little-endian PCM, exactly 90.000 s,
//   3,969,024 bytes = 7,752 x 512-byte sectors.  Sector 0 is sample 0.
//
// The Nexys A7 microSD slot is used in SPI mode:
//   SD_SCK=clock, SD_CMD=MOSI, SD_DAT0=MISO, SD_DAT3=CS, SD_RESET=0 (power on).
// Initialization is CMD0 -> CMD8 -> CMD55/ACMD41 loop -> CMD58 (CCS/OCR).
// Audio blocks are fetched with CMD17 into two 256-sample ping-pong buffers.
// After 7,752 sectors the read address wraps to sector 0, giving a continuous
// 90-second loop from reset, independent of the game/pause/victory state.
//
// Output: first-order sigma-delta at 100 MHz on AUD_PWM (A11); AUD_SD (D12)
// enables the board's 3.5 mm mono audio amplifier.  Use amplified speakers.
// =============================================================================

// Small SPI byte PHY.  sck idles low; MOSI changes on falling edges; MISO is
// sampled on rising edges.  Start with a one-clock pulse, then wait for done.
module sd_spi_phy (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] half_period, // 125 -> 400 kHz init, 8 -> 6.25 MHz data
    input  wire       start,
    input  wire [7:0] tx_data,
    input  wire       miso,
    output reg        sck,
    output reg        mosi,
    output reg  [7:0] rx_data,
    output reg        busy,
    output reg        done
);
    reg [7:0] div_cnt;
    reg [7:0] tx_shift;
    reg [7:0] rx_shift;
    reg [2:0] bitpos;

    always @(posedge clk) begin
        if (rst) begin
            sck      <= 1'b0;
            mosi     <= 1'b1;
            rx_data  <= 8'h00;
            busy     <= 1'b0;
            done     <= 1'b0;
            div_cnt  <= 8'd0;
            tx_shift <= 8'h00;
            rx_shift <= 8'h00;
            bitpos   <= 3'd0;
        end else begin
            done <= 1'b0;
            if (!busy) begin
                sck     <= 1'b0;
                mosi    <= 1'b1;
                div_cnt <= 8'd0;
                if (start) begin
                    busy     <= 1'b1;
                    tx_shift <= tx_data;
                    rx_shift <= 8'h00;
                    bitpos   <= 3'd0;
                    mosi     <= tx_data[7];
                    sck      <= 1'b0;
                end
            end else if (div_cnt == 8'd0) begin
                div_cnt <= half_period - 8'd1;
                if (!sck) begin
                    // rising edge: sample MISO
                    sck      <= 1'b1;
                    rx_shift <= {rx_shift[6:0], miso};
                    if (bitpos == 3'd7)
                        rx_data <= {rx_shift[6:0], miso};
                end else begin
                    // falling edge: present the next MOSI bit
                    sck <= 1'b0;
                    if (bitpos == 3'd7) begin
                        busy <= 1'b0;
                        done <= 1'b1;
                        mosi <= 1'b1;
                    end else begin
                        bitpos   <= bitpos + 3'd1;
                        tx_shift <= {tx_shift[6:0], 1'b0};
                        mosi     <= tx_shift[6];
                    end
                end
            end else begin
                div_cnt <= div_cnt - 8'd1;
            end
        end
    end
endmodule

module bgm_audio #(
    parameter integer SAMPLE_CLKS   = 4535, // 100 MHz / 22050.7 Hz
    parameter integer TOTAL_SECTORS = 7752, // 90 s image, must be even
    parameter integer POWER_WAIT    = 2000000,
    parameter integer RETRY_WAIT    = 1000000
) (
    input  wire clk,
    input  wire rst,
    input  wire sd_miso,
    output wire sd_sck,
    output wire sd_mosi,
    output wire sd_cs_n,
    output wire aud_pwm,
    output wire aud_sd
);
    // SD protocol states.
    localparam [7:0] S_POWER     = 8'd0;
    localparam [7:0] S_PRE       = 8'd1;
    localparam [7:0] S_CMD_TX    = 8'd2;
    localparam [7:0] S_POLL_R1   = 8'd3;
    localparam [7:0] S_C0_RSP    = 8'd4;
    localparam [7:0] S_C8_R3     = 8'd5;
    localparam [7:0] S_C8_RSP    = 8'd6;
    localparam [7:0] S_C55_RSP   = 8'd7;
    localparam [7:0] S_C41_RSP   = 8'd8;
    localparam [7:0] S_C58_R3    = 8'd9;
    localparam [7:0] S_C58_RSP   = 8'd10;
    localparam [7:0] S_READ_RSP  = 8'd11;
    localparam [7:0] S_READ_TOKEN= 8'd12;
    localparam [7:0] S_READ_DATA = 8'd13;
    localparam [7:0] S_READ_CRC  = 8'd14;
    localparam [7:0] S_BLOCK_GAP = 8'd15;
    localparam [7:0] S_WAIT_BUF  = 8'd16;
    localparam [7:0] S_RETRY     = 8'd17;

    localparam [47:0] FRAME_CMD0   = 48'h400000000095;
    localparam [47:0] FRAME_CMD8   = 48'h48000001AA87;
    localparam [47:0] FRAME_CMD55  = 48'h770000000001;
    localparam [47:0] FRAME_ACMD41 = 48'h694000000001;
    localparam [47:0] FRAME_CMD58  = 48'h7A0000000001;

    // PHY wires/registers.
    wire       phy_sck, phy_mosi, phy_busy, phy_done;
    wire [7:0] phy_rx;
    reg  [7:0] spi_half;
    reg        spi_start;
    reg  [7:0] state;
    reg        cs_n;
    reg [47:0] cmd_shift;
    reg  [7:0] cmd_left;
    reg  [7:0] ff_left;
    reg  [7:0] poll_left;
    reg  [7:0] r1;
    reg  [7:0] r1_next;
    reg  [3:0] extra_left;
    reg [31:0] ocr_shift;
    reg [15:0] acmd_tries;
    reg [15:0] token_tries;
    reg [21:0] wait_cnt;
    reg        sdhc;
    reg [12:0] block_addr;

    wire [31:0] block_arg = sdhc ? {19'd0, block_addr}
                                 : {10'd0, block_addr, 9'd0};
    wire [47:0] frame_cmd17 = {2'b01, 6'h11, block_arg, 8'h01};
    wire  [7:0] phy_tx = (state == S_CMD_TX) ? cmd_shift[47:40] : 8'hFF;

    sd_spi_phy u_phy (
        .clk(clk), .rst(rst), .half_period(spi_half),
        .start(spi_start), .tx_data(phy_tx), .miso(sd_miso),
        .sck(phy_sck), .mosi(phy_mosi), .rx_data(phy_rx),
        .busy(phy_busy), .done(phy_done)
    );

    assign sd_sck  = phy_sck;
    assign sd_mosi = phy_mosi;
    assign sd_cs_n = cs_n;
    // Ping-pong PCM buffers: 512 x 16 bits = 2 buffers x 256 samples.
    // Written only when a full 512-byte SD sector has arrived.
    (* ram_style = "block" *) reg [15:0] pcm_mem [0:511];
    reg        buf_sel;       // buffer being filled by the SD reader
    reg  [1:0] buf_full;      // ready-to-play flags
    // Keep the amplifier muted until the first audio sector is buffered, then
    // leave it enabled continuously (including pause / victory screens).
    assign aud_sd = ~rst && (buf_full != 2'b00);
    reg  [8:0] byte_idx;      // 0..511 within a sector
    reg  [7:0] low_hold;
    reg  [3:0] crc_left;

    // Audio playback side.
    reg        play_sel;
    reg  [7:0] sample_idx;    // 0..255 within the current buffer
    reg  [15:0] sample_data;  // synchronous RAM read data
    reg  [15:0] sample_play;  // current signed sample (two's complement)
    reg  [12:0] sample_cnt;
    reg        need_block;
    reg signed [25:0] sd_acc;
    reg        aud_pwm_r;

    wire sample_tick = (sample_cnt == SAMPLE_CLKS - 1);
    wire [15:0] sample_u = sample_play ^ 16'h8000;
    wire signed [25:0] sd_sum = sd_acc + $signed({10'd0, sample_u});

    assign aud_pwm = aud_pwm_r;

    // First-order sigma-delta: average duty = unsigned sample / 65536.
    // Silence is signed zero -> sample_u=0x8000 -> 50% duty (AC-coupled zero).
    always @(posedge clk) begin
        if (rst) begin
            sd_acc    <= 26'sd0;
            aud_pwm_r <= 1'b0;
        end else if (sd_sum >= 26'sd0) begin
            aud_pwm_r <= 1'b1;
            sd_acc    <= sd_sum - 26'sd65535;
        end else begin
            aud_pwm_r <= 1'b0;
            sd_acc    <= sd_sum;
        end
    end

    // SD reader FSM + ping-pong sample player.
    always @(posedge clk) begin
        if (rst) begin
            state         <= S_POWER;
            cs_n          <= 1'b1;
            spi_start     <= 1'b0;
            spi_half      <= 8'd125;
            cmd_shift     <= 48'd0;
            cmd_left      <= 8'd0;
            ff_left       <= 8'd0;
            poll_left     <= 8'd0;
            r1            <= 8'd0;
            r1_next       <= 8'd0;
            extra_left    <= 4'd0;
            ocr_shift     <= 32'd0;
            acmd_tries    <= 16'd0;
            token_tries   <= 16'd0;
            wait_cnt      <= 22'd0;
            sdhc          <= 1'b0;
            block_addr    <= 13'd0;
            buf_sel       <= 1'b0;
            buf_full      <= 2'b00;
            byte_idx      <= 9'd0;
            low_hold      <= 8'd0;
            crc_left      <= 4'd0;
            play_sel      <= 1'b0;
            sample_idx    <= 8'd0;
            sample_data   <= 16'd0;
            sample_play   <= 16'd0;
            sample_cnt    <= 13'd0;
            need_block    <= 1'b1;
        end else begin
            spi_start <= 1'b0; // default; states below pulse it for one clock

            // Synchronous RAM read for playback. The address is stable for
            // thousands of clocks between samples.
            sample_data <= pcm_mem[{play_sel, sample_idx}];

            if (sample_cnt == SAMPLE_CLKS - 1)
                sample_cnt <= 13'd0;
            else
                sample_cnt <= sample_cnt + 13'd1;

            // ---- PCM playback, independent of game state -----------------
            if (sample_tick) begin
                if (need_block) begin
                    if (buf_full[play_sel]) begin
                        sample_play <= sample_data; // sample 0 of the block
                        sample_idx  <= 8'd1;
                        need_block  <= 1'b0;
                    end else begin
                        sample_play <= 16'd0; // signed zero: silence
                    end
                end else begin
                    sample_play <= sample_data;
                    if (sample_idx == 8'd255) begin
                        buf_full[play_sel] <= 1'b0; // release block for refill
                        play_sel  <= ~play_sel;
                        sample_idx<= 8'd0;
                        need_block<= 1'b1;
                    end else begin
                        sample_idx <= sample_idx + 8'd1;
                    end
                end
            end

            // ---- microSD SPI initialization and block reader --------------
            case (state)
                S_POWER: begin
                    cs_n <= 1'b1;
                    if (wait_cnt == POWER_WAIT - 1) begin
                        wait_cnt   <= 22'd0;
                        spi_half   <= 8'd125;   // 400 kHz init clocks
                        cs_n       <= 1'b1;
                        ff_left    <= 8'd12;    // >=74 dummy clocks
                        acmd_tries <= 16'd0;
                        spi_start  <= 1'b1;
                        state      <= S_PRE;
                    end else begin
                        wait_cnt <= wait_cnt + 22'd1;
                    end
                end

                S_PRE: begin
                    if (phy_done) begin
                        if (ff_left > 8'd1) begin
                            ff_left   <= ff_left - 8'd1;
                            spi_start <= 1'b1;
                        end else begin
                            ff_left   <= 8'd0;
                            cs_n      <= 1'b0;
                            cmd_shift <= FRAME_CMD0;
                            cmd_left  <= 8'd6;
                            r1_next   <= S_C0_RSP;
                            spi_start <= 1'b1;
                            state     <= S_CMD_TX;
                        end
                    end
                end

                S_CMD_TX: begin
                    if (phy_done) begin
                        if (cmd_left > 8'd1) begin
                            cmd_shift <= {cmd_shift[39:0], 8'hFF};
                            cmd_left  <= cmd_left - 8'd1;
                            spi_start <= 1'b1;
                        end else begin
                            cmd_left  <= 8'd0;
                            poll_left <= 8'd96;
                            spi_start <= 1'b1; // first 0xFF while polling R1
                            state     <= S_POLL_R1;
                        end
                    end
                end

                S_POLL_R1: begin
                    if (phy_done) begin
                        if (phy_rx != 8'hFF) begin
                            r1       <= phy_rx;
                            state    <= r1_next;
                            if (r1_next == S_C8_R3 || r1_next == S_C58_R3) begin
                                extra_left <= 4'd4;
                                ocr_shift  <= 32'd0;
                                spi_start  <= 1'b1;
                            end
                        end else if (poll_left == 8'd0) begin
                            cs_n     <= 1'b1;
                            wait_cnt <= 22'd0;
                            state    <= S_RETRY;
                        end else begin
                            poll_left <= poll_left - 8'd1;
                            spi_start <= 1'b1;
                        end
                    end
                end

                S_C0_RSP: begin
                    if (!r1[7]) begin
                        cmd_shift <= FRAME_CMD8;
                        cmd_left  <= 8'd6;
                        r1_next   <= S_C8_R3;
                        spi_start <= 1'b1;
                        state     <= S_CMD_TX;
                    end else begin
                        cs_n <= 1'b1; wait_cnt <= 22'd0; state <= S_RETRY;
                    end
                end

                S_C8_R3: begin
                    if (phy_done) begin
                        if (extra_left > 4'd1) begin
                            extra_left <= extra_left - 4'd1;
                            spi_start  <= 1'b1;
                        end else begin
                            extra_left <= 4'd0;
                            state      <= S_C8_RSP;
                        end
                    end
                end

                S_C8_RSP: begin
                    if (r1 == 8'h01) begin
                        cmd_shift <= FRAME_CMD55;
                        cmd_left  <= 8'd6;
                        r1_next   <= S_C55_RSP;
                        spi_start <= 1'b1;
                        state     <= S_CMD_TX;
                    end else begin
                        cs_n <= 1'b1; wait_cnt <= 22'd0; state <= S_RETRY;
                    end
                end

                S_C55_RSP: begin
                    if (!r1[7]) begin
                        cmd_shift <= FRAME_ACMD41;
                        cmd_left  <= 8'd6;
                        r1_next   <= S_C41_RSP;
                        spi_start <= 1'b1;
                        state     <= S_CMD_TX;
                    end else begin
                        cs_n <= 1'b1; wait_cnt <= 22'd0; state <= S_RETRY;
                    end
                end

                S_C41_RSP: begin
                    if (r1 == 8'h00) begin
                        cmd_shift <= FRAME_CMD58;
                        cmd_left  <= 8'd6;
                        r1_next   <= S_C58_R3;
                        spi_start <= 1'b1;
                        state     <= S_CMD_TX;
                    end else if ((r1 == 8'h01) && (acmd_tries != 16'h07FF)) begin
                        acmd_tries <= acmd_tries + 16'd1;
                        cmd_shift  <= FRAME_CMD55;
                        cmd_left   <= 8'd6;
                        r1_next    <= S_C55_RSP;
                        spi_start  <= 1'b1;
                        state      <= S_CMD_TX;
                    end else begin
                        cs_n <= 1'b1; wait_cnt <= 22'd0; state <= S_RETRY;
                    end
                end

                S_C58_R3: begin
                    if (phy_done) begin
                        ocr_shift <= {ocr_shift[23:0], phy_rx};
                        if (extra_left > 4'd1) begin
                            extra_left <= extra_left - 4'd1;
                            spi_start  <= 1'b1;
                        end else begin
                            extra_left <= 4'd0;
                            state      <= S_C58_RSP;
                        end
                    end
                end

                S_C58_RSP: begin
                    sdhc        <= ocr_shift[31];
                    spi_half    <= 8'd8; // 6.25 MHz data transfer
                    cs_n        <= 1'b0;
                    cmd_shift   <= frame_cmd17; // sector 0, argument 0 in both modes
                    cmd_left    <= 8'd6;
                    r1_next     <= S_READ_RSP;
                    spi_start   <= 1'b1;
                    state       <= S_CMD_TX;
                    block_addr  <= 13'd0;
                    buf_sel     <= 1'b0;
                    buf_full    <= 2'b00;
                    byte_idx    <= 9'd0;
                    need_block  <= 1'b1;
                    play_sel    <= 1'b0;
                    sample_idx  <= 8'd0;
                    sample_play <= 16'd0;
                end

                S_READ_RSP: begin
                    if (r1 == 8'h00) begin
                        token_tries <= 16'hFFFF;
                        spi_start   <= 1'b1;
                        state       <= S_READ_TOKEN;
                    end else begin
                        cs_n <= 1'b1; wait_cnt <= 22'd0; state <= S_RETRY;
                    end
                end

                S_READ_TOKEN: begin
                    if (phy_done) begin
                        if (phy_rx == 8'hFE) begin
                            byte_idx  <= 9'd0;
                            low_hold  <= 8'd0;
                            spi_start <= 1'b1;
                            state     <= S_READ_DATA;
                        end else if (token_tries == 16'd0) begin
                            cs_n <= 1'b1; wait_cnt <= 22'd0; state <= S_RETRY;
                        end else begin
                            token_tries <= token_tries - 16'd1;
                            spi_start   <= 1'b1;
                        end
                    end
                end

                S_READ_DATA: begin
                    if (phy_done) begin
                        if (!byte_idx[0])
                            low_hold <= phy_rx;
                        else
                            pcm_mem[{buf_sel, byte_idx[8:1]}] <= {phy_rx, low_hold};

                        if (byte_idx == 9'd511) begin
                            byte_idx  <= 9'd0;
                            crc_left  <= 4'd2;
                            spi_start <= 1'b1;
                            state     <= S_READ_CRC;
                        end else begin
                            byte_idx  <= byte_idx + 9'd1;
                            spi_start <= 1'b1;
                        end
                    end
                end

                S_READ_CRC: begin
                    if (phy_done) begin
                        if (crc_left > 4'd1) begin
                            crc_left  <= crc_left - 4'd1;
                            spi_start <= 1'b1;
                        end else begin
                            crc_left   <= 4'd0;
                            cs_n       <= 1'b1;
                            buf_full[buf_sel] <= 1'b1;
                            spi_start  <= 1'b1; // 8 clocks after CS rises
                            state      <= S_BLOCK_GAP;
                        end
                    end
                end

                S_BLOCK_GAP: begin
                    if (phy_done) begin
                        buf_sel <= ~buf_sel;
                        if (block_addr == TOTAL_SECTORS - 1)
                            block_addr <= 13'd0;
                        else
                            block_addr <= block_addr + 13'd1;
                        state <= S_WAIT_BUF;
                    end
                end

                S_WAIT_BUF: begin
                    cs_n <= 1'b1;
                    // Start the next sector only when its ping-pong buffer has
                    // been released by playback. This applies natural backpressure.
                    if (!buf_full[buf_sel]) begin
                        cs_n      <= 1'b0;
                        cmd_shift <= frame_cmd17;
                        cmd_left  <= 8'd6;
                        r1_next   <= S_READ_RSP;
                        spi_start <= 1'b1;
                        state     <= S_CMD_TX;
                    end
                end

                S_RETRY: begin
                    cs_n         <= 1'b1;
                    buf_full     <= 2'b00;
                    need_block   <= 1'b1;
                    play_sel     <= 1'b0;
                    sample_idx   <= 8'd0;
                    sample_play  <= 16'd0;
                    block_addr   <= 13'd0;
                    buf_sel      <= 1'b0;
                    byte_idx     <= 9'd0;
                    acmd_tries   <= 16'd0;
                    if (wait_cnt == RETRY_WAIT - 1) begin
                        wait_cnt <= 22'd0;
                        state    <= S_POWER;
                    end else begin
                        wait_cnt <= wait_cnt + 22'd1;
                    end
                end

                default: begin
                    cs_n  <= 1'b1;
                    state <= S_POWER;
                end
            endcase
        end
    end
endmodule
