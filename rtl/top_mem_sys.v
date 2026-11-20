`timescale 1ns / 1ps
// ============================================================================
// Module Name:   top_mem_sys
// Description:   Top-Level Memory System Wrapper connecting:
//                1. CPU Request Interface
//                2. Parameterized 2-Way Cache Controller (cache_controller)
//                3. Configurable Multi-Cycle Main Memory Model (main_memory)
// ============================================================================

module top_mem_sys #(
    parameter ADDR_WIDTH  = 32,
    parameter DATA_WIDTH  = 32,
    parameter LINE_WORDS  = 4,
    parameter NUM_SETS    = 16,
    parameter WAYS        = 2,
    parameter MEM_LATENCY = 20,
    parameter MEM_SIZE_KB = 64
)(
    input  wire                  clk,
    input  wire                  rst_n,

    // CPU Interface
    input  wire                  req_valid,
    input  wire                  req_we,
    input  wire [ADDR_WIDTH-1:0] req_addr,
    input  wire [DATA_WIDTH-1:0] req_wdata,
    output wire                  resp_valid,
    output wire [DATA_WIDTH-1:0] resp_rdata,
    output wire                  stall,

    // Performance / Debug Signals
    output wire                  hit_pulse,
    output wire                  miss_pulse,
    output wire                  wb_pulse
);

    localparam LINE_WIDTH = LINE_WORDS * DATA_WIDTH;

    // Internal wires connecting Cache Controller and Main Memory
    wire                  mem_req_valid;
    wire                  mem_req_we;
    wire [ADDR_WIDTH-1:0] mem_req_addr;
    wire [LINE_WIDTH-1:0] mem_req_wdata;
    wire                  mem_resp_valid;
    wire [LINE_WIDTH-1:0] mem_resp_rdata;
    wire                  mem_busy;

    // Cache Controller Instance
    cache_controller #(
        .ADDR_WIDTH (ADDR_WIDTH),
        .DATA_WIDTH (DATA_WIDTH),
        .LINE_WORDS (LINE_WORDS),
        .NUM_SETS   (NUM_SETS),
        .WAYS       (WAYS)
    ) u_cache_ctrl (
        .clk            (clk),
        .rst_n          (rst_n),
        .req_valid      (req_valid),
        .req_we         (req_we),
        .req_addr       (req_addr),
        .req_wdata      (req_wdata),
        .resp_valid     (resp_valid),
        .resp_rdata     (resp_rdata),
        .stall          (stall),
        .mem_req_valid  (mem_req_valid),
        .mem_req_we     (mem_req_we),
        .mem_req_addr   (mem_req_addr),
        .mem_req_wdata  (mem_req_wdata),
        .mem_resp_valid (mem_resp_valid),
        .mem_resp_rdata (mem_resp_rdata),
        .hit_pulse      (hit_pulse),
        .miss_pulse     (miss_pulse),
        .wb_pulse       (wb_pulse)
    );

    // Main Memory Model Instance
    main_memory #(
        .ADDR_WIDTH  (ADDR_WIDTH),
        .DATA_WIDTH  (DATA_WIDTH),
        .LINE_WORDS  (LINE_WORDS),
        .MEM_LATENCY (MEM_LATENCY),
        .MEM_SIZE_KB (MEM_SIZE_KB)
    ) u_main_mem (
        .clk            (clk),
        .rst_n          (rst_n),
        .mem_req_valid  (mem_req_valid),
        .mem_req_we     (mem_req_we),
        .mem_req_addr   (mem_req_addr),
        .mem_req_wdata  (mem_req_wdata),
        .mem_resp_valid (mem_resp_valid),
        .mem_resp_rdata (mem_resp_rdata),
        .mem_busy       (mem_busy)
    );

endmodule
