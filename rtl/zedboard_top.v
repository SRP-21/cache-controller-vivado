`timescale 1ns / 1ps
// ============================================================================
// Module Name:   zedboard_top
// Description:   ZedBoard (xc7z020clg484-1) PL-only bitstream top level.
//                Runs the cache memory system (top_mem_sys) with an on-board
//                self-checking traffic generator so the design can be
//                exercised with only the board's clock, switches and LEDs.
//
//   GCLK (Y9)   100 MHz PL oscillator
//   BTNC        reset (active high, held -> reset)
//   SW[1:0]     access pattern / stride: 00=4B 01=16B 10=64B 11=256B (conflict)
//   SW[2]       pause traffic (1 = pause)
//   SW[3]       inject error into the read-back checker (proves FAIL LED works)
//   SW[7:4]     unused
//
//   LD0  heartbeat (design is clocked)
//   LD1  PASS  - at least one full write/read loop completed, no mismatches
//   LD2  FAIL  - sticky read-back mismatch (clear with BTNC)
//   LD3  cache hit activity       (pulse-stretched)
//   LD4  cache miss activity      (pulse-stretched)
//   LD5  dirty write-back activity (pulse-stretched)
//   LD7:LD6  pattern currently being run
// ============================================================================

module zedboard_top (
    input  wire       GCLK,
    input  wire       BTNC,
    input  wire [7:0] SW,
    output wire [7:0] LD
);

    wire clk = GCLK;

    // ------------------------------------------------------------------------
    // Reset: synchronize button, assert asynchronously, release synchronously
    // ------------------------------------------------------------------------
    reg [2:0] rst_sync = 3'b000;
    always @(posedge clk or posedge BTNC) begin
        if (BTNC) rst_sync <= 3'b000;
        else      rst_sync <= {rst_sync[1:0], 1'b1};
    end
    wire rst_n = rst_sync[2];

    // ------------------------------------------------------------------------
    // Switch synchronizers
    // ------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [7:0] sw_meta = 8'h00;
    (* ASYNC_REG = "TRUE" *) reg [7:0] sw_sync = 8'h00;
    always @(posedge clk) begin
        sw_meta <= SW;
        sw_sync <= sw_meta;
    end

    // ------------------------------------------------------------------------
    // Cache memory system + traffic generator
    // ------------------------------------------------------------------------
    wire        req_valid, req_we, resp_valid, stall;
    wire [31:0] req_addr, req_wdata, resp_rdata;
    wire        hit_pulse, miss_pulse, wb_pulse;
    wire        error;
    wire [15:0] pass_count;
    wire [1:0]  active_pattern;

    cache_traffic_gen #(
        .ADDR_WIDTH (32),
        .DATA_WIDTH (32),
        .IDX_BITS   (6)
    ) u_tgen (
        .clk            (clk),
        .rst_n          (rst_n),
        .enable         (~sw_sync[2]),
        .pattern        (sw_sync[1:0]),
        .inject_err     (sw_sync[3]),
        .req_valid      (req_valid),
        .req_we         (req_we),
        .req_addr       (req_addr),
        .req_wdata      (req_wdata),
        .resp_valid     (resp_valid),
        .resp_rdata     (resp_rdata),
        .stall          (stall),
        .error          (error),
        .pass_count     (pass_count),
        .active_pattern (active_pattern)
    );

    // 16 KB memory model: exactly covers the largest test span (64 x 256 B)
    // and maps to on-chip LUT/block RAM.
    top_mem_sys #(
        .ADDR_WIDTH  (32),
        .DATA_WIDTH  (32),
        .LINE_WORDS  (4),
        .NUM_SETS    (16),
        .WAYS        (2),
        .MEM_LATENCY (20),
        .MEM_SIZE_KB (16)
    ) u_mem_sys (
        .clk        (clk),
        .rst_n      (rst_n),
        .req_valid  (req_valid),
        .req_we     (req_we),
        .req_addr   (req_addr),
        .req_wdata  (req_wdata),
        .resp_valid (resp_valid),
        .resp_rdata (resp_rdata),
        .stall      (stall),
        .hit_pulse  (hit_pulse),
        .miss_pulse (miss_pulse),
        .wb_pulse   (wb_pulse)
    );

    // ------------------------------------------------------------------------
    // LED drivers
    // ------------------------------------------------------------------------
    reg [26:0] hb_cnt = 27'd0;
    always @(posedge clk) hb_cnt <= hb_cnt + 1'b1;

    // Pulse stretchers (~42 ms at 100 MHz) so single-cycle events are visible
    localparam STRETCH_BITS = 22;
    reg [STRETCH_BITS-1:0] hit_led_cnt, miss_led_cnt, wb_led_cnt;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            hit_led_cnt  <= 0;
            miss_led_cnt <= 0;
            wb_led_cnt   <= 0;
        end else begin
            hit_led_cnt  <= hit_pulse  ? {STRETCH_BITS{1'b1}} : (hit_led_cnt  != 0 ? hit_led_cnt  - 1'b1 : 0);
            miss_led_cnt <= miss_pulse ? {STRETCH_BITS{1'b1}} : (miss_led_cnt != 0 ? miss_led_cnt - 1'b1 : 0);
            wb_led_cnt   <= wb_pulse   ? {STRETCH_BITS{1'b1}} : (wb_led_cnt   != 0 ? wb_led_cnt   - 1'b1 : 0);
        end
    end

    reg [7:0] led_reg = 8'h00;
    always @(posedge clk) begin
        led_reg[0]   <= hb_cnt[26];
        led_reg[1]   <= (pass_count != 16'd0) && !error;
        led_reg[2]   <= error;
        led_reg[3]   <= (hit_led_cnt  != 0);
        led_reg[4]   <= (miss_led_cnt != 0);
        led_reg[5]   <= (wb_led_cnt   != 0);
        led_reg[7:6] <= active_pattern;
    end
    assign LD = led_reg;

endmodule
