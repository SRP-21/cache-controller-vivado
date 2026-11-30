`timescale 1ns / 1ps
// ============================================================================
// Module Name:   zedboard_top
// Description:   ZedBoard (xc7z020clg484-1) PL-only demo top level.
//                Runs the cache memory system (top_mem_sys) with an on-board
//                benchmark / memory-test engine (cache_bench) and shows the
//                measured results on the on-board 128x32 OLED.
//
//   GCLK (Y9)   100 MHz PL oscillator
//   BTNC        reset (hold to reset; clears error history)
//
//   SW[2:0]  OLED screen:  0 summary         1 sequential read (STREAM)
//                          2 stride sweep    3 working-set sweep (lmbench)
//                          4 associativity   5 March C- memory test
//                          6,7 summary
//   SW[3]    inject error into the read-back checker (forces FAIL)
//   SW[5:4]  unused
//   SW[6]    OLED mirror left/right   SW[7]  OLED rotate 180 degrees
//
//   LD0      heartbeat
//   LD1-LD5  test 1-5 status: solid = PASS, fast blink = FAIL
//   LD6      cache miss activity      LD7  cache hit activity
// ============================================================================

module zedboard_top #(
    parameter OLED_MS_CYCLES = 100000,  // 1 ms at 100 MHz
    parameter OLED_HALF_DIV  = 16,      // OLED SCLK = 100 MHz / 32
    parameter GAP_BITS       = 20       // ~10 ms idle between benchmark loops
)(
    input  wire       GCLK,
    input  wire       BTNC,
    input  wire [7:0] SW,
    output wire [7:0] LD,

    output wire       OLED_DC,
    output wire       OLED_RES,
    output wire       OLED_SCLK,
    output wire       OLED_SDIN,
    output wire       OLED_VBAT,
    output wire       OLED_VDD
);

    wire clk = GCLK;

    // ------------------------------------------------------------------------
    // Reset: asynchronous assert, synchronous release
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
    // Cache memory system + benchmark engine
    // ------------------------------------------------------------------------
    wire        req_valid, req_we, resp_valid, stall;
    wire [31:0] req_addr, req_wdata, resp_rdata;
    wire        hit_pulse, miss_pulse, wb_pulse;

    wire [14*7-1:0]  pct_flat;
    wire [14*13-1:0] lat100_flat;
    wire [14*6-1:0]  latint_flat;
    wire [5*14-1:0]  err_flat;
    wire [13:0]      march_ops, march_wb, loop_count;
    wire             results_valid;

    cache_bench #(
        .GAP_BITS (GAP_BITS)
    ) u_bench (
        .clk           (clk),
        .rst_n         (rst_n),
        .inject_err    (sw_sync[3]),
        .req_valid     (req_valid),
        .req_we        (req_we),
        .req_addr      (req_addr),
        .req_wdata     (req_wdata),
        .resp_valid    (resp_valid),
        .resp_rdata    (resp_rdata),
        .stall         (stall),
        .hit_pulse     (hit_pulse),
        .wb_pulse      (wb_pulse),
        .pct_flat      (pct_flat),
        .lat100_flat   (lat100_flat),
        .latint_flat   (latint_flat),
        .err_flat      (err_flat),
        .march_ops     (march_ops),
        .march_wb      (march_wb),
        .loop_count    (loop_count),
        .results_valid (results_valid)
    );

    // 16 KB memory model: covers the bench memory map, maps to block RAM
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
    // Result selection per OLED screen
    // ------------------------------------------------------------------------
    function [13:0] pct;    input integer s; pct    = {7'd0, pct_flat[s*7 +: 7]};     endfunction
    function [13:0] lat100; input integer s; lat100 = {1'b0, lat100_flat[s*13 +: 13]}; endfunction
    function [13:0] latint; input integer s; latint = {8'd0, latint_flat[s*6 +: 6]};  endfunction
    function [13:0] errs;   input integer t; errs   = err_flat[(t-1)*14 +: 14];       endfunction

    reg  [4:0]  test_pass;
    reg  [2:0]  npass;
    reg  [15:0] err_total;
    integer t;
    // (signals indexed directly, not via functions, so always @(*) sees them)
    always @(*) begin
        npass     = 3'd0;
        err_total = 16'd0;
        for (t = 0; t < 5; t = t + 1) begin
            test_pass[t] = results_valid && (err_flat[t*14 +: 14] == 14'd0);
            npass        = npass + test_pass[t];
            err_total    = err_total + err_flat[t*14 +: 14];
        end
    end

    wire [2:0] screen = (sw_sync[2:0] > 3'd5) ? 3'd0 : sw_sync[2:0];

    reg [83:0] vals;
    reg [5:0]  fx;
    reg        scr_pass;
    always @(posedge clk) begin
        vals     <= 84'd0;
        fx       <= 6'd0;
        scr_pass <= 1'b0;
        case (screen)
            3'd1: begin
                vals[0*14 +: 14] <= pct(0);
                vals[1*14 +: 14] <= lat100(0);
                vals[2*14 +: 14] <= errs(1);
                fx               <= 6'b000010;
                scr_pass         <= test_pass[0];
            end
            3'd2: begin
                vals[0*14 +: 14] <= pct(1);
                vals[1*14 +: 14] <= pct(2);
                vals[2*14 +: 14] <= pct(3);
                vals[3*14 +: 14] <= pct(4);
                vals[4*14 +: 14] <= lat100(3);
                fx               <= 6'b010000;
                scr_pass         <= test_pass[1];
            end
            3'd3: begin
                vals[0*14 +: 14] <= latint(5);
                vals[1*14 +: 14] <= latint(6);
                vals[2*14 +: 14] <= latint(7);
                vals[3*14 +: 14] <= latint(8);
                vals[4*14 +: 14] <= latint(9);
                vals[5*14 +: 14] <= latint(10);
                scr_pass         <= test_pass[2];
            end
            3'd4: begin
                vals[0*14 +: 14] <= pct(11);
                vals[1*14 +: 14] <= pct(12);
                vals[2*14 +: 14] <= pct(13);
                scr_pass         <= test_pass[3];
            end
            3'd5: begin
                vals[0*14 +: 14] <= march_ops;
                vals[1*14 +: 14] <= errs(5);
                vals[2*14 +: 14] <= march_wb;
                scr_pass         <= test_pass[4];
            end
            default: begin
                vals[0*14 +: 14] <= {11'd0, npass};
                vals[1*14 +: 14] <= loop_count;
                vals[2*14 +: 14] <= (err_total > 16'd999) ? 14'd999 : err_total[13:0];
                scr_pass         <= (npass == 3'd5);
            end
        endcase
    end

    // ------------------------------------------------------------------------
    // OLED
    // ------------------------------------------------------------------------
    wire [8:0] pix_idx;
    wire [7:0] pix_byte;

    oled_text u_text (
        .clk      (clk),
        .screen   (screen),
        .vals     (vals),
        .fx       (fx),
        .pass     (scr_pass),
        .pix_idx  (pix_idx),
        .pix_byte (pix_byte)
    );

    oled_ctrl #(
        .MS_CYCLES (OLED_MS_CYCLES),
        .HALF_DIV  (OLED_HALF_DIV)
    ) u_oled (
        .clk       (clk),
        .rst_n     (rst_n),
        .rot180    (sw_sync[7]),
        .mirror    (sw_sync[6]),
        .pix_idx   (pix_idx),
        .pix_byte  (pix_byte),
        .oled_sclk (OLED_SCLK),
        .oled_sdin (OLED_SDIN),
        .oled_dc   (OLED_DC),
        .oled_res  (OLED_RES),
        .oled_vbat (OLED_VBAT),
        .oled_vdd  (OLED_VDD)
    );

    // ------------------------------------------------------------------------
    // LEDs
    // ------------------------------------------------------------------------
    reg [26:0] hb_cnt = 27'd0;
    always @(posedge clk) hb_cnt <= hb_cnt + 1'b1;

    localparam STRETCH_BITS = 22;       // ~42 ms so single-cycle events are visible
    reg [STRETCH_BITS-1:0] hit_led_cnt, miss_led_cnt;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            hit_led_cnt  <= 0;
            miss_led_cnt <= 0;
        end else begin
            hit_led_cnt  <= hit_pulse  ? {STRETCH_BITS{1'b1}} : (hit_led_cnt  != 0 ? hit_led_cnt  - 1'b1 : 0);
            miss_led_cnt <= miss_pulse ? {STRETCH_BITS{1'b1}} : (miss_led_cnt != 0 ? miss_led_cnt - 1'b1 : 0);
        end
    end

    reg [7:0] led_reg = 8'h00;
    integer k;
    always @(posedge clk) begin
        led_reg[0] <= hb_cnt[26];
        for (k = 0; k < 5; k = k + 1)
            led_reg[k+1] <= results_valid && (test_pass[k] ? 1'b1 : hb_cnt[23]);
        led_reg[6] <= (miss_led_cnt != 0);
        led_reg[7] <= (hit_led_cnt  != 0);
    end
    assign LD = led_reg;

endmodule
