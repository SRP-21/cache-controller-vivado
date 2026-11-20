`timescale 1ns / 1ps
// ============================================================================
// Module Name:   cache_controller
// Description:   Parameterized 2-Way Set-Associative Cache Controller
//                - Write-Back, Write-Allocate policy
//                - 1-bit LRU replacement policy per set
//                - FSM: IDLE -> COMPARE_TAG -> (WRITEBACK) -> ALLOCATE -> IDLE
//                - Fast-turnaround response handshaking (Hit: 2 cyc, Miss: 22/43 cyc)
//                - Exposes hit_pulse, miss_pulse, wb_pulse for debug & metrics
// ============================================================================

module cache_controller #(
    parameter ADDR_WIDTH  = 32,
    parameter DATA_WIDTH  = 32,
    parameter LINE_WORDS  = 4,
    parameter NUM_SETS    = 16,
    parameter WAYS        = 2
)(
    input  wire                               clk,
    input  wire                               rst_n,

    // CPU Request Interface
    input  wire                               req_valid,
    input  wire                               req_we,
    input  wire [ADDR_WIDTH-1:0]              req_addr,
    input  wire [DATA_WIDTH-1:0]              req_wdata,
    output wire                               resp_valid,
    output wire [DATA_WIDTH-1:0]              resp_rdata,
    output wire                               stall,

    // Main Memory Interface
    output reg                                mem_req_valid,
    output reg                                mem_req_we,
    output reg  [ADDR_WIDTH-1:0]              mem_req_addr,
    output reg  [(LINE_WORDS*DATA_WIDTH)-1:0] mem_req_wdata,
    input  wire                               mem_resp_valid,
    input  wire [(LINE_WORDS*DATA_WIDTH)-1:0] mem_resp_rdata,

    // Performance & Verification Debug Pulses
    output wire                               hit_pulse,
    output wire                               miss_pulse,
    output wire                               wb_pulse
);

    // ------------------------------------------------------------------------
    // Geometric / Derived Parameters
    // ------------------------------------------------------------------------
    localparam BYTES_PER_WORD   = DATA_WIDTH / 8;
    localparam BYTE_OFFSET_BITS = $clog2(BYTES_PER_WORD);              // 2 bits for 32-bit words
    localparam WORD_OFFSET_BITS = $clog2(LINE_WORDS);                  // 2 bits for 4-word line
    localparam OFFSET_BITS      = BYTE_OFFSET_BITS + WORD_OFFSET_BITS; // 4 bits (16-byte line)
    localparam SET_BITS         = $clog2(NUM_SETS);                    // 4 bits for 16 sets
    localparam TAG_BITS         = ADDR_WIDTH - SET_BITS - OFFSET_BITS; // 32 - 4 - 4 = 24 bits
    localparam LINE_WIDTH       = LINE_WORDS * DATA_WIDTH;             // 128 bits

    // ------------------------------------------------------------------------
    // FSM State Encoding
    // ------------------------------------------------------------------------
    localparam [1:0]
        IDLE        = 2'b00,
        COMPARE_TAG = 2'b01,
        WRITEBACK   = 2'b10,
        ALLOCATE    = 2'b11;

    reg [1:0] state;

    // ------------------------------------------------------------------------
    // Cache Storage Arrays
    // ------------------------------------------------------------------------
    reg [TAG_BITS-1:0]   tag_array   [0:NUM_SETS-1][0:WAYS-1];
    reg [LINE_WIDTH-1:0] data_array  [0:NUM_SETS-1][0:WAYS-1];
    reg                  valid_array [0:NUM_SETS-1][0:WAYS-1];
    reg                  dirty_array [0:NUM_SETS-1][0:WAYS-1];
    reg                  lru_array   [0:NUM_SETS-1]; // 0: Way 0 is LRU (victim), 1: Way 1 is LRU

    // ------------------------------------------------------------------------
    // Request Latches & Internal Registers
    // ------------------------------------------------------------------------
    reg [ADDR_WIDTH-1:0] req_addr_reg;
    reg [DATA_WIDTH-1:0] req_wdata_reg;
    reg                  req_we_reg;
    reg                  victim_way_reg;

    // Address Breakdown of Latched Request
    wire [TAG_BITS-1:0]         req_tag      = req_addr_reg[ADDR_WIDTH-1 : OFFSET_BITS + SET_BITS];
    wire [SET_BITS-1:0]         req_set      = req_addr_reg[OFFSET_BITS + SET_BITS - 1 : OFFSET_BITS];
    wire [WORD_OFFSET_BITS-1:0] req_word_off = req_addr_reg[OFFSET_BITS - 1 : BYTE_OFFSET_BITS];

    // Stall CPU whenever cache is actively handling a request
    assign stall = (state != IDLE);

    // Hit Detection in COMPARE_TAG
    wire way0_hit  = valid_array[req_set][0] && (tag_array[req_set][0] == req_tag);
    wire way1_hit  = valid_array[req_set][1] && (tag_array[req_set][1] == req_tag);
    wire cache_hit = way0_hit | way1_hit;
    wire hit_way   = way1_hit ? 1'b1 : 1'b0;

    // Fast-turnaround response handshaking
    wire hit_resp_valid   = (state == COMPARE_TAG) && cache_hit;
    wire alloc_resp_valid = (state == ALLOCATE) && mem_resp_valid;

    assign resp_valid = hit_resp_valid | alloc_resp_valid;

    // Select read data based on state (COMPARE_TAG hit vs ALLOCATE miss return)
    assign resp_rdata = (state == COMPARE_TAG) ?
                        data_array[req_set][hit_way][req_word_off * DATA_WIDTH +: DATA_WIDTH] :
                        mem_resp_rdata[req_word_off * DATA_WIDTH +: DATA_WIDTH];

    // Performance Pulses
    assign hit_pulse  = (state == COMPARE_TAG) && cache_hit;
    assign miss_pulse = (state == COMPARE_TAG) && !cache_hit;
    assign wb_pulse   = (state == WRITEBACK) && mem_resp_valid;

    // Victim Selection for 2-Way Set-Associative Cache:
    // 1. Prefer an invalid way (cold line) if one exists.
    // 2. Otherwise, evict the LRU way.
    wire victim_select = (!valid_array[req_set][0]) ? 1'b0 :
                         (!valid_array[req_set][1]) ? 1'b1 :
                         lru_array[req_set];

    wire victim_dirty = valid_array[req_set][victim_select] && dirty_array[req_set][victim_select];

    // Helper variable for modifying a single word in a full cache line
    reg [LINE_WIDTH-1:0] modified_line;
    integer s;

    // ------------------------------------------------------------------------
    // Cache FSM and Data Path
    // ------------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state          <= IDLE;
            mem_req_valid  <= 1'b0;
            mem_req_we     <= 1'b0;
            mem_req_addr   <= {ADDR_WIDTH{1'b0}};
            mem_req_wdata  <= {LINE_WIDTH{1'b0}};
            req_addr_reg   <= {ADDR_WIDTH{1'b0}};
            req_wdata_reg  <= {DATA_WIDTH{1'b0}};
            req_we_reg     <= 1'b0;
            victim_way_reg <= 1'b0;

            for (s = 0; s < NUM_SETS; s = s + 1) begin
                valid_array[s][0] <= 1'b0;
                valid_array[s][1] <= 1'b0;
                dirty_array[s][0] <= 1'b0;
                dirty_array[s][1] <= 1'b0;
                tag_array[s][0]   <= {TAG_BITS{1'b0}};
                tag_array[s][1]   <= {TAG_BITS{1'b0}};
                data_array[s][0]  <= {LINE_WIDTH{1'b0}};
                data_array[s][1]  <= {LINE_WIDTH{1'b0}};
                lru_array[s]      <= 1'b0;
            end
        end else begin
            case (state)
                // ------------------------------------------------------------
                // IDLE: Wait for new CPU request
                // ------------------------------------------------------------
                IDLE: begin
                    mem_req_valid <= 1'b0;
                    if (req_valid && !stall) begin
                        req_addr_reg  <= req_addr;
                        req_wdata_reg <= req_wdata;
                        req_we_reg    <= req_we;
                        state         <= COMPARE_TAG;
                    end
                end

                // ------------------------------------------------------------
                // COMPARE_TAG: Check tag match and valid bits
                // ------------------------------------------------------------
                COMPARE_TAG: begin
                    if (cache_hit) begin
                        // Update LRU: hit way becomes MRU, other way becomes LRU
                        lru_array[req_set] <= (hit_way == 1'b0) ? 1'b1 : 1'b0;

                        if (req_we_reg) begin
                            // Write Hit: update targeted word and mark dirty
                            data_array[req_set][hit_way][req_word_off * DATA_WIDTH +: DATA_WIDTH] <= req_wdata_reg;
                            dirty_array[req_set][hit_way] <= 1'b1;
                        end

                        state <= IDLE;
                    end else begin
                        // Cache Miss: select victim line
                        victim_way_reg <= victim_select;

                        if (victim_dirty) begin
                            // Dirty victim: writeback to DRAM first
                            mem_req_valid <= 1'b1;
                            mem_req_we    <= 1'b1;
                            mem_req_addr  <= {tag_array[req_set][victim_select], req_set, {OFFSET_BITS{1'b0}}};
                            mem_req_wdata <= data_array[req_set][victim_select];
                            state         <= WRITEBACK;
                        end else begin
                            // Clean victim: directly allocate from DRAM
                            mem_req_valid <= 1'b1;
                            mem_req_we    <= 1'b0;
                            mem_req_addr  <= {req_tag, req_set, {OFFSET_BITS{1'b0}}};
                            state         <= ALLOCATE;
                        end
                    end
                end

                // ------------------------------------------------------------
                // WRITEBACK: Write dirty cache line back to Main Memory
                // ------------------------------------------------------------
                WRITEBACK: begin
                    // Deassert write request pulse after first cycle
                    mem_req_valid <= 1'b0;

                    if (mem_resp_valid) begin
                        dirty_array[req_set][victim_way_reg] <= 1'b0;

                        // Immediately initiate DRAM read for the missing line
                        mem_req_valid <= 1'b1;
                        mem_req_we    <= 1'b0;
                        mem_req_addr  <= {req_tag, req_set, {OFFSET_BITS{1'b0}}};
                        state         <= ALLOCATE;
                    end
                end

                // ------------------------------------------------------------
                // ALLOCATE: Fetch missing cache line from Main Memory
                // ------------------------------------------------------------
                ALLOCATE: begin
                    // Deassert read request pulse after first cycle
                    mem_req_valid <= 1'b0;

                    if (mem_resp_valid) begin
                        // Install new tag, valid bit, and update LRU
                        tag_array[req_set][victim_way_reg]   <= req_tag;
                        valid_array[req_set][victim_way_reg] <= 1'b1;
                        lru_array[req_set]                   <= (victim_way_reg == 1'b0) ? 1'b1 : 1'b0;

                        if (req_we_reg) begin
                            // Write-Allocate: merge write data into fetched line and mark dirty
                            modified_line = mem_resp_rdata;
                            modified_line[req_word_off * DATA_WIDTH +: DATA_WIDTH] = req_wdata_reg;
                            data_array[req_set][victim_way_reg]  <= modified_line;
                            dirty_array[req_set][victim_way_reg] <= 1'b1;
                        end else begin
                            // Read Allocate: install clean line into data array
                            data_array[req_set][victim_way_reg]  <= mem_resp_rdata;
                            dirty_array[req_set][victim_way_reg] <= 1'b0;
                        end

                        state <= IDLE;
                    end
                end

                default: state <= IDLE;
            endcase
        end
    end

endmodule
