`timescale 1ns / 1ps
// ============================================================================
// Module Name:   cache_traffic_gen
// Description:   On-board self-checking traffic generator for the cache system.
//                Each loop:
//                  1. WRITE phase: N_ACCESSES writes, addr = idx * stride,
//                     data = {seed, addr[23:0]}
//                  2. READ  phase: reads the same addresses back and compares
//                     against the expected data.
//                Stride is 4 << (2*pattern) bytes:
//                  pattern 0 -> 4 B   (sequential words, 256 B span, fits cache)
//                  pattern 1 -> 16 B  (one word per line, 1 KB span, capacity misses)
//                  pattern 2 -> 64 B  (4 KB span, misses + write-backs)
//                  pattern 3 -> 256 B (16 KB span, every access maps to one set:
//                                      conflict thrashing)
//                The pattern is latched at the start of each loop so changing
//                switches mid-loop never corrupts the check.
//                Request handshake matches tb_mem_sys: one-cycle req_valid pulse
//                while stall is low, then wait for resp_valid.
// ============================================================================

module cache_traffic_gen #(
    parameter ADDR_WIDTH = 32,
    parameter DATA_WIDTH = 32,
    parameter IDX_BITS   = 6                      // N_ACCESSES = 2**IDX_BITS
)(
    input  wire                  clk,
    input  wire                  rst_n,

    input  wire                  enable,          // 0 = pause between requests
    input  wire [1:0]            pattern,         // stride select (see header)
    input  wire                  inject_err,      // corrupt expected data on reads

    // CPU-side request interface towards the cache
    output reg                   req_valid,
    output reg                   req_we,
    output reg  [ADDR_WIDTH-1:0] req_addr,
    output reg  [DATA_WIDTH-1:0] req_wdata,
    input  wire                  resp_valid,
    input  wire [DATA_WIDTH-1:0] resp_rdata,
    input  wire                  stall,

    // Status
    output reg                   error,           // sticky: a read-back mismatch occurred
    output reg  [15:0]           pass_count,      // completed write+read loops
    output reg  [1:0]            active_pattern
);

    localparam S_ISSUE = 1'b0,
               S_WAIT  = 1'b1;

    reg                state;
    reg                write_phase;
    reg [IDX_BITS-1:0] idx;
    reg [7:0]          seed;

    reg                  chk_valid;
    reg [DATA_WIDTH-1:0] chk_data;
    reg [DATA_WIDTH-1:0] chk_exp;

    wire [ADDR_WIDTH-1:0] cur_addr = {{(ADDR_WIDTH-IDX_BITS){1'b0}}, idx} << (2 + 2 * active_pattern);
    wire [DATA_WIDTH-1:0] exp_data = {seed, cur_addr[23:0]};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state          <= S_ISSUE;
            write_phase    <= 1'b1;
            idx            <= {IDX_BITS{1'b0}};
            seed           <= 8'hA5;
            req_valid      <= 1'b0;
            req_we         <= 1'b0;
            req_addr       <= {ADDR_WIDTH{1'b0}};
            req_wdata      <= {DATA_WIDTH{1'b0}};
            error          <= 1'b0;
            pass_count     <= 16'd0;
            active_pattern <= 2'd0;
            chk_valid      <= 1'b0;
            chk_data       <= {DATA_WIDTH{1'b0}};
            chk_exp        <= {DATA_WIDTH{1'b0}};
        end else begin
            req_valid <= 1'b0;

            case (state)
                S_ISSUE: begin
                    if (enable && !stall) begin
                        req_valid <= 1'b1;
                        req_we    <= write_phase;
                        req_addr  <= cur_addr;
                        req_wdata <= exp_data;
                        state     <= S_WAIT;
                    end
                end

                S_WAIT: begin
                    if (resp_valid) begin
                        state <= S_ISSUE;
                        idx   <= idx + 1'b1;

                        if (&idx) begin
                            if (write_phase) begin
                                write_phase <= 1'b0;
                            end else begin
                                // Loop complete: new data seed, re-sample pattern
                                write_phase    <= 1'b1;
                                pass_count     <= pass_count + 1'b1;
                                seed           <= seed + 8'd1;
                                active_pattern <= pattern;
                            end
                        end
                    end
                end
            endcase

            // Registered read-back check (one cycle after resp_valid) keeps
            // the cache's tag-compare -> resp_rdata path out of the compare.
            chk_valid <= resp_valid && (state == S_WAIT) && !write_phase;
            chk_data  <= resp_rdata;
            chk_exp   <= exp_data ^ {{(DATA_WIDTH-1){1'b0}}, inject_err};
            if (chk_valid && (chk_data != chk_exp))
                error <= 1'b1;
        end
    end

endmodule
