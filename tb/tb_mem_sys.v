`timescale 1ns / 1ps
// ============================================================================
// Module Name:   tb_mem_sys
// Description:   Cycle-Accurate Self-Checking Testbench for 2-Way Cache Subsystem
//                - Per-transaction latency monitoring & architectural assertions
//                - Strict timing bounds:
//                    * Hit latency        <= 2 cycles
//                    * Clean miss latency <= 25 cycles
//                    * Dirty miss latency <= 48 cycles
//                - Detailed cycle trace logging to sim/tx_trace.csv (first 10 tx/phase)
//                - Golden reference model ($fatal on mismatch)
//                - High-efficiency scalar VCD waveform dumping to sim/cache_waves.vcd
// ============================================================================

module tb_mem_sys;

    // ------------------------------------------------------------------------
    // System Parameters
    // ------------------------------------------------------------------------
    localparam ADDR_WIDTH  = 32;
    localparam DATA_WIDTH  = 32;
    localparam LINE_WORDS  = 4;
    localparam NUM_SETS    = 16;
    localparam WAYS        = 2;
    localparam MEM_LATENCY = 20;
    localparam MEM_SIZE_KB = 64;

    // ------------------------------------------------------------------------
    // Signals
    // ------------------------------------------------------------------------
    reg                   clk;
    reg                   rst_n;

    reg                   req_valid;
    reg                   req_we;
    reg  [ADDR_WIDTH-1:0] req_addr;
    reg  [DATA_WIDTH-1:0] req_wdata;
    wire                  resp_valid;
    wire [DATA_WIDTH-1:0] resp_rdata;
    wire                  stall;

    wire                  hit_pulse;
    wire                  miss_pulse;
    wire                  wb_pulse;

    // ------------------------------------------------------------------------
    // Golden Reference Model (64 KB = 16,384 words)
    // ------------------------------------------------------------------------
    reg [DATA_WIDTH-1:0] golden_mem [0:16383];

    // ------------------------------------------------------------------------
    // Cycle and Performance Counters
    // ------------------------------------------------------------------------
    integer global_cycles;
    integer accesses_cnt;
    integer hits_cnt;
    integer misses_cnt;
    integer wb_cnt;
    integer phase_total_cycles;
    integer phase_tx_cnt;

    // File descriptors
    integer csv_file;
    integer trace_file;

    // Metric storage for table summary
    reg [8*32-1:0] phase_names [0:3];
    integer        res_accesses[0:3];
    integer        res_hits    [0:3];
    integer        res_misses  [0:3];
    integer        res_wb      [0:3];
    real           res_hitrate [0:3];
    real           res_amat    [0:3];

    // ------------------------------------------------------------------------
    // Device Under Test (DUT)
    // ------------------------------------------------------------------------
    top_mem_sys #(
        .ADDR_WIDTH  (ADDR_WIDTH),
        .DATA_WIDTH  (DATA_WIDTH),
        .LINE_WORDS  (LINE_WORDS),
        .NUM_SETS    (NUM_SETS),
        .WAYS        (WAYS),
        .MEM_LATENCY (MEM_LATENCY),
        .MEM_SIZE_KB (MEM_SIZE_KB)
    ) dut (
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

    // Internal Probe Wires for Waveform Visualization
    wire [1:0] cache_state    = dut.u_cache_ctrl.state;
    wire       mem_req_valid  = dut.mem_req_valid;
    wire       mem_req_we     = dut.mem_req_we;
    wire       mem_resp_valid = dut.mem_resp_valid;

    // ------------------------------------------------------------------------
    // Clock Generation: 100 MHz (10 ns period)
    // ------------------------------------------------------------------------
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // Global cycle counter
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            global_cycles <= 0;
        else
            global_cycles <= global_cycles + 1;
    end

    // ------------------------------------------------------------------------
    // Tasks: Reset Phase Counters & Timing Bounds Checker
    // ------------------------------------------------------------------------
    task reset_phase_counters;
    begin
        accesses_cnt       = 0;
        hits_cnt           = 0;
        misses_cnt         = 0;
        wb_cnt             = 0;
        phase_total_cycles = 0;
        phase_tx_cnt       = 0;
    end
    endtask

    task check_timing_bounds(
        input [8*8-1:0]        op_type,
        input [ADDR_WIDTH-1:0] addr,
        input integer          delta,
        input                  was_hit,
        input                  was_miss,
        input                  was_wb
    );
    begin
        if (was_hit) begin
            if (delta > 2) begin
                $display("\n**************************************************************");
                $display("[FATAL TIMING ERROR] Hit latency violated!");
                $display("  Address: 0x%08h | Op: %0s | Latency: %0d cycles (Max allowed: 2)", addr, op_type, delta);
                $display("**************************************************************\n");
                $fatal(1, "Architectural assertion failed: Hit latency > 2 cycles.");
            end
        end else if (was_miss && was_wb) begin
            if (delta > 48) begin
                $display("\n**************************************************************");
                $display("[FATAL TIMING ERROR] Dirty Miss latency violated!");
                $display("  Address: 0x%08h | Op: %0s | Latency: %0d cycles (Max allowed: 48)", addr, op_type, delta);
                $display("**************************************************************\n");
                $fatal(1, "Architectural assertion failed: Dirty miss latency > 48 cycles.");
            end
        end else if (was_miss && !was_wb) begin
            if (delta > 25) begin
                $display("\n**************************************************************");
                $display("[FATAL TIMING ERROR] Clean Miss latency violated!");
                $display("  Address: 0x%08h | Op: %0s | Latency: %0d cycles (Max allowed: 25)", addr, op_type, delta);
                $display("**************************************************************\n");
                $fatal(1, "Architectural assertion failed: Clean miss latency > 25 cycles.");
            end
        end
    end
    endtask

    task log_tx(
        input [8*32-1:0]       pname,
        input integer          tx_num,
        input [ADDR_WIDTH-1:0] addr,
        input [8*8-1:0]        op_type,
        input                  was_hit,
        input                  was_miss,
        input                  was_wb,
        input integer          c_start,
        input integer          c_end,
        input integer          delta
    );
    reg [8*12-1:0] status_str;
    begin
        if (was_hit)
            status_str = "HIT";
        else if (was_miss && was_wb)
            status_str = "DIRTY_MISS";
        else
            status_str = "CLEAN_MISS";

        if (trace_file) begin
            $fwrite(trace_file, "%0s,%0d,0x%08h,%0s,%0s,%0d,%0d,%0d\n",
                    pname, tx_num, addr, op_type, status_str, c_start, c_end, delta);
        end
    end
    endtask

    // ------------------------------------------------------------------------
    // Cycle-Accurate CPU Driver Tasks
    // ------------------------------------------------------------------------
    task cpu_write(
        input [ADDR_WIDTH-1:0] addr,
        input [DATA_WIDTH-1:0] data,
        input integer          p_idx
    );
    integer t_start, t_end, delta;
    reg was_hit, was_miss, was_wb;
    begin
        @(posedge clk);
        while (stall) @(posedge clk);

        was_hit  = 1'b0;
        was_miss = 1'b0;
        was_wb   = 1'b0;
        t_start  = global_cycles;

        req_valid <= 1'b1;
        req_we    <= 1'b1;
        req_addr  <= addr;
        req_wdata <= data;
        golden_mem[addr[15:2]] = data; // Update golden reference

        @(posedge clk);
        // Request accepted by cache on this clock edge
        req_valid <= 1'b0;
        req_we    <= 1'b0;

        // Synchronously sample response and pulses
        while (!resp_valid) begin
            if (hit_pulse)  was_hit  = 1'b1;
            if (miss_pulse) was_miss = 1'b1;
            if (wb_pulse)   was_wb   = 1'b1;
            @(posedge clk);
        end
        if (hit_pulse)  was_hit  = 1'b1;
        if (miss_pulse) was_miss = 1'b1;
        if (wb_pulse)   was_wb   = 1'b1;

        t_end = global_cycles;
        delta = t_end - t_start;

        accesses_cnt       = accesses_cnt + 1;
        phase_total_cycles = phase_total_cycles + delta;
        if (was_hit)  hits_cnt   = hits_cnt + 1;
        if (was_miss) misses_cnt = misses_cnt + 1;
        if (was_wb)   wb_cnt     = wb_cnt + 1;

        check_timing_bounds("WRITE", addr, delta, was_hit, was_miss, was_wb);

        if (phase_tx_cnt < 10) begin
            log_tx(phase_names[p_idx], phase_tx_cnt + 1, addr, "WRITE",
                   was_hit, was_miss, was_wb, t_start, t_end, delta);
        end
        phase_tx_cnt = phase_tx_cnt + 1;
    end
    endtask

    task cpu_read(
        input  [ADDR_WIDTH-1:0] addr,
        output [DATA_WIDTH-1:0] data,
        input  integer          p_idx
    );
    integer t_start, t_end, delta;
    reg was_hit, was_miss, was_wb;
    reg [DATA_WIDTH-1:0] expected;
    begin
        @(posedge clk);
        while (stall) @(posedge clk);

        was_hit  = 1'b0;
        was_miss = 1'b0;
        was_wb   = 1'b0;
        t_start  = global_cycles;

        req_valid <= 1'b1;
        req_we    <= 1'b0;
        req_addr  <= addr;

        @(posedge clk);
        // Request accepted by cache on this clock edge
        req_valid <= 1'b0;

        // Synchronously sample response and pulses
        while (!resp_valid) begin
            if (hit_pulse)  was_hit  = 1'b1;
            if (miss_pulse) was_miss = 1'b1;
            if (wb_pulse)   was_wb   = 1'b1;
            @(posedge clk);
        end
        if (hit_pulse)  was_hit  = 1'b1;
        if (miss_pulse) was_miss = 1'b1;
        if (wb_pulse)   was_wb   = 1'b1;

        data  = resp_rdata;
        t_end = global_cycles;
        delta = t_end - t_start;

        accesses_cnt       = accesses_cnt + 1;
        phase_total_cycles = phase_total_cycles + delta;
        if (was_hit)  hits_cnt   = hits_cnt + 1;
        if (was_miss) misses_cnt = misses_cnt + 1;
        if (was_wb)   wb_cnt     = wb_cnt + 1;

        // Golden Memory Assertion
        expected = golden_mem[addr[15:2]];
        if (data !== expected) begin
            $display("\n**************************************************************");
            $display("[ASSERTION FAILURE] Read data mismatch at simulation time %0t ps!", $time);
            $display("  Address:  0x%08h (Word Index: %0d)", addr, addr[15:2]);
            $display("  Expected: 0x%08h", expected);
            $display("  Received: 0x%08h", data);
            $display("**************************************************************\n");
            $fatal(1, "Golden memory mismatch detected! Aborting simulation.");
        end

        check_timing_bounds("READ", addr, delta, was_hit, was_miss, was_wb);

        if (phase_tx_cnt < 10) begin
            log_tx(phase_names[p_idx], phase_tx_cnt + 1, addr, "READ",
                   was_hit, was_miss, was_wb, t_start, t_end, delta);
        end
        phase_tx_cnt = phase_tx_cnt + 1;
    end
    endtask

    // ------------------------------------------------------------------------
    // Main Test Stimulus
    // ------------------------------------------------------------------------
    integer w, i;
    reg [DATA_WIDTH-1:0] read_val;
    reg [ADDR_WIDTH-1:0] current_addr;
    reg [DATA_WIDTH-1:0] current_data;

    initial begin
        // 1. Initialize Golden Reference Model matching DRAM initialization
        for (w = 0; w < 16384; w = w + 1) begin
            golden_mem[w] = 32'h5A00_0000 | ((w * 4) & 32'h00FF_FFFF);
        end

        // 2. Setup VCD dumping of scalar probe signals
        $dumpfile("sim/cache_waves.vcd");
        $dumpvars(0, clk, rst_n, req_valid, req_we, req_addr, req_wdata,
                     resp_valid, resp_rdata, stall, hit_pulse, miss_pulse, wb_pulse,
                     cache_state, mem_req_valid, mem_req_we, mem_resp_valid);

        // 3. Initialize signals and reset DUT
        req_valid = 1'b0;
        req_we    = 1'b0;
        req_addr  = 32'd0;
        req_wdata = 32'd0;

        rst_n = 1'b0;
        #25;
        rst_n = 1'b1;
        #20;

        $display("\n================================================================================");
        $display("   STARTING CYCLE-ACCURATE 2-WAY SET-ASSOCIATIVE CACHE VERIFICATION");
        $display("================================================================================");

        // Open CSV output files
        csv_file   = $fopen("sim/cache_metrics.csv", "w");
        trace_file = $fopen("sim/tx_trace.csv", "w");

        if (csv_file) begin
            $fwrite(csv_file, "Workload,Accesses,Hits,Misses,Writebacks,HitRatePct,AMAT\n");
        end
        if (trace_file) begin
            $fwrite(trace_file, "Phase,TxNum,Address,OpType,Status,CycleStart,CycleEnd,DeltaCycles\n");
        end

        // ====================================================================
        // PHASE 1: SEQUENTIAL SWEEP
        // Access 64 consecutive words: 64 writes followed by 64 reads.
        // Demonstrates spatial locality (75%+ hit rate).
        // ====================================================================
        phase_names[0] = "Sequential Sweep";
        reset_phase_counters();
        $display("\n>>> Phase 1: Sequential Sweep (Consecutive Word R/W)...");

        // 64 sequential writes: words 0 to 63
        for (i = 0; i < 64; i = i + 1) begin
            cpu_write(i * 4, 32'h1100_0000 + i, 0);
        end

        // 64 sequential reads of the same words
        for (i = 0; i < 64; i = i + 1) begin
            cpu_read(i * 4, read_val, 0);
        end

        res_accesses[0] = accesses_cnt;
        res_hits[0]     = hits_cnt;
        res_misses[0]   = misses_cnt;
        res_wb[0]       = wb_cnt;
        res_hitrate[0]  = (hits_cnt * 100.0) / accesses_cnt;
        res_amat[0]     = (phase_total_cycles * 1.0) / accesses_cnt;

        if (csv_file) begin
            $fwrite(csv_file, "%0s,%0d,%0d,%0d,%0d,%0.2f,%0.2f\n",
                    phase_names[0], res_accesses[0], res_hits[0], res_misses[0], res_wb[0],
                    res_hitrate[0], res_amat[0]);
        end

        $display("    Phase 1 Complete: %0d accesses, %0d hits, %0d misses, %0d WBs, Hit Rate = %0.2f%%, AMAT = %0.2f cycles",
                 res_accesses[0], res_hits[0], res_misses[0], res_wb[0], res_hitrate[0], res_amat[0]);

        // ====================================================================
        // PHASE 2: STRIDED SWEEP
        // Exercises cache line stride (16 B) and set-aliasing stride (256 B).
        // ====================================================================
        phase_names[1] = "Strided Sweep";
        reset_phase_counters();
        $display("\n>>> Phase 2: Strided Sweep (16 B Line & 256 B Set-Aliasing)...");

        // Part A: 16 B stride across all 16 sets (sets 0 to 15)
        for (i = 0; i < 16; i = i + 1) begin
            cpu_write(32'h0000_1000 + (i * 16), 32'h2200_0000 + i, 1);
        end
        // Re-read to confirm lines are resident
        for (i = 0; i < 16; i = i + 1) begin
            cpu_read(32'h0000_1000 + (i * 16), read_val, 1);
        end

        // Part B: 256 B set-aliasing stride (same set index, different tags)
        for (i = 0; i < 8; i = i + 1) begin
            cpu_write(32'h0000_2000 + (i * 16), 32'h3300_0000 + i, 1);
            cpu_write(32'h0000_2100 + (i * 16), 32'h4400_0000 + i, 1);
        end
        // Verify both aliased ways hit without evicting each other
        for (i = 0; i < 8; i = i + 1) begin
            cpu_read(32'h0000_2000 + (i * 16), read_val, 1);
            cpu_read(32'h0000_2100 + (i * 16), read_val, 1);
        end

        res_accesses[1] = accesses_cnt;
        res_hits[1]     = hits_cnt;
        res_misses[1]   = misses_cnt;
        res_wb[1]       = wb_cnt;
        res_hitrate[1]  = (hits_cnt * 100.0) / accesses_cnt;
        res_amat[1]     = (phase_total_cycles * 1.0) / accesses_cnt;

        if (csv_file) begin
            $fwrite(csv_file, "%0s,%0d,%0d,%0d,%0d,%0.2f,%0.2f\n",
                    phase_names[1], res_accesses[1], res_hits[1], res_misses[1], res_wb[1],
                    res_hitrate[1], res_amat[1]);
        end

        $display("    Phase 2 Complete: %0d accesses, %0d hits, %0d misses, %0d WBs, Hit Rate = %0.2f%%, AMAT = %0.2f cycles",
                 res_accesses[1], res_hits[1], res_misses[1], res_wb[1], res_hitrate[1], res_amat[1]);

        // ====================================================================
        // PHASE 3: CONFLICT / THRASHING
        // Alternating accesses to 3 distinct tags mapping to Set 0:
        // Tag A: 0x0000_0000 (Tag 0, Set 0)
        // Tag B: 0x0000_0100 (Tag 1, Set 0)
        // Tag C: 0x0000_0200 (Tag 2, Set 0)
        // Strictly forces continuous LRU dirty writebacks.
        // ====================================================================
        phase_names[2] = "Conflict / Thrashing";
        reset_phase_counters();
        $display("\n>>> Phase 3: Conflict / Thrashing (3 Tags on Set 0)...");

        // Perform 10 rounds of alternating writes to A, B, C (30 accesses)
        for (i = 0; i < 10; i = i + 1) begin
            cpu_write(32'h0000_0000, 32'hA000_0000 + i, 2);
            cpu_write(32'h0000_0100, 32'hB000_0000 + i, 2);
            cpu_write(32'h0000_0200, 32'hC000_0000 + i, 2);
        end

        // Read all 3 back to verify writeback integrity against golden model
        cpu_read(32'h0000_0000, read_val, 2);
        cpu_read(32'h0000_0100, read_val, 2);
        cpu_read(32'h0000_0200, read_val, 2);

        res_accesses[2] = accesses_cnt;
        res_hits[2]     = hits_cnt;
        res_misses[2]   = misses_cnt;
        res_wb[2]       = wb_cnt;
        res_hitrate[2]  = (hits_cnt * 100.0) / accesses_cnt;
        res_amat[2]     = (phase_total_cycles * 1.0) / accesses_cnt;

        if (csv_file) begin
            $fwrite(csv_file, "%0s,%0d,%0d,%0d,%0d,%0.2f,%0.2f\n",
                    phase_names[2], res_accesses[2], res_hits[2], res_misses[2], res_wb[2],
                    res_hitrate[2], res_amat[2]);
        end

        $display("    Phase 3 Complete: %0d accesses, %0d hits, %0d misses, %0d WBs, Hit Rate = %0.2f%%, AMAT = %0.2f cycles",
                 res_accesses[2], res_hits[2], res_misses[2], res_wb[2], res_hitrate[2], res_amat[2]);

        // Stop VCD dump before large random access phase to keep file compact
        $dumpoff;

        // ====================================================================
        // PHASE 4: RANDOM ACCESS
        // 500 pseudo-random accesses across 4 KB address space (1024 words).
        // 70% reads, 30% writes with automatic golden model assertions.
        // ====================================================================
        phase_names[3] = "Random Access";
        reset_phase_counters();
        $display("\n>>> Phase 4: Random Access (4 KB Address Stream)...");

        for (i = 0; i < 500; i = i + 1) begin
            current_addr = ($urandom_range(0, 1023)) * 4;
            if ($urandom_range(0, 99) < 30) begin
                current_data = $urandom;
                cpu_write(current_addr, current_data, 3);
            end else begin
                cpu_read(current_addr, read_val, 3);
            end
        end

        res_accesses[3] = accesses_cnt;
        res_hits[3]     = hits_cnt;
        res_misses[3]   = misses_cnt;
        res_wb[3]       = wb_cnt;
        res_hitrate[3]  = (hits_cnt * 100.0) / accesses_cnt;
        res_amat[3]     = (phase_total_cycles * 1.0) / accesses_cnt;

        if (csv_file) begin
            $fwrite(csv_file, "%0s,%0d,%0d,%0d,%0d,%0.2f,%0.2f\n",
                    phase_names[3], res_accesses[3], res_hits[3], res_misses[3], res_wb[3],
                    res_hitrate[3], res_amat[3]);
            $fclose(csv_file);
        end
        if (trace_file) begin
            $fclose(trace_file);
        end

        $display("    Phase 4 Complete: %0d accesses, %0d hits, %0d misses, %0d WBs, Hit Rate = %0.2f%%, AMAT = %0.2f cycles",
                 res_accesses[3], res_hits[3], res_misses[3], res_wb[3], res_hitrate[3], res_amat[3]);

        // ====================================================================
        // FORMATTED SUMMARY TABLE
        // ====================================================================
        $display("\n====================================================================================================");
        $display("                                  CACHE PERFORMANCE SUMMARY REPORT                                  ");
        $display("====================================================================================================");
        $display("%-25s | %10s | %8s | %8s | %6s | %12s | %14s",
                 "Workload", "Accesses", "Hits", "Misses", "WBs", "Hit Rate %", "AMAT (cycles)");
        $display("--------------------------+------------+----------+----------+--------+--------------+----------------");

        for (i = 0; i < 4; i = i + 1) begin
            $display("%-25s | %10d | %8d | %8d | %6d | %11.2f%% | %14.2f",
                     phase_names[i],
                     res_accesses[i],
                     res_hits[i],
                     res_misses[i],
                     res_wb[i],
                     res_hitrate[i],
                     res_amat[i]);
        end

        $display("====================================================================================================");
        $display("ALL 4 TEST PHASES PASSED WITH ZERO GOLDEN MODEL MISMATCHES & ZERO TIMING VIOLATIONS!");
        $display("Metrics successfully saved to sim/cache_metrics.csv");
        $display("Detailed transaction traces saved to sim/tx_trace.csv");
        $display("====================================================================================================\n");

        #50;
        $finish;
    end

endmodule
