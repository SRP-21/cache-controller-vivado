`timescale 1ns / 1ps
// ============================================================================
// Testbench:   tb_zedboard_top
// Description: Checks the ZedBoard top level before building a bitstream:
//              - every stride pattern (SW[1:0]) completes 2 loops with no
//                read-back mismatch (FAIL LED stays off, PASS LED turns on)
//              - pause switch (SW[2]) stops traffic
//              - error injection (SW[3]) sets the sticky FAIL LED
// ============================================================================

module tb_zedboard_top;

    reg        GCLK = 1'b0;
    reg        BTNC = 1'b1;
    reg  [7:0] SW   = 8'h00;
    wire [7:0] LD;

    always #5 GCLK = ~GCLK;   // 100 MHz

    zedboard_top dut (.GCLK(GCLK), .BTNC(BTNC), .SW(SW), .LD(LD));

    wire [15:0] pass_count = dut.u_tgen.pass_count;
    wire        error      = dut.u_tgen.error;

    integer hits = 0, misses = 0, wbs = 0, failures = 0;
    always @(posedge GCLK) begin
        if (dut.hit_pulse)  hits   = hits   + 1;
        if (dut.miss_pulse) misses = misses + 1;
        if (dut.wb_pulse)   wbs    = wbs    + 1;
    end

    task do_reset;
        begin
            BTNC = 1'b1;
            repeat (10) @(posedge GCLK);
            BTNC = 1'b0;
            repeat (10) @(posedge GCLK);
        end
    endtask

    // Wait until 'loops' more loops finish (with timeout)
    task wait_loops(input integer loops);
        reg [15:0] target;
        integer    t;
        begin
            target = pass_count + loops;
            t = 0;
            while (pass_count != target && t < 200000) begin
                @(posedge GCLK);
                t = t + 1;
            end
            if (pass_count != target) begin
                $display("  [FAIL] timeout waiting for loops (pass_count=%0d)", pass_count);
                failures = failures + 1;
            end
        end
    endtask

    integer p, h0, m0, w0;
    reg [15:0] pc_before;

    initial begin
        $display("==== tb_zedboard_top ====");
        do_reset;

        for (p = 0; p < 4; p = p + 1) begin
            SW[1:0] = p;
            // first loop after a switch change still runs the old pattern
            wait_loops(1);
            h0 = hits; m0 = misses; w0 = wbs;
            wait_loops(2);
            repeat (5) @(posedge GCLK);
            $display("  pattern %0d (stride %0d B): active=%0d hits=%0d misses=%0d writebacks=%0d error=%0d LD=%b",
                     p, 4 << (2*p), dut.u_tgen.active_pattern, hits-h0, misses-m0, wbs-w0, error, LD);
            if (error)                                 begin $display("  [FAIL] mismatch on pattern %0d", p); failures = failures + 1; end
            if (dut.u_tgen.active_pattern != p)        begin $display("  [FAIL] pattern not applied");        failures = failures + 1; end
            if (!LD[1] || LD[2])                       begin $display("  [FAIL] PASS/FAIL LEDs wrong");      failures = failures + 1; end
        end

        // Pause
        SW[2] = 1'b1;
        repeat (200) @(posedge GCLK);
        pc_before = pass_count;
        h0 = hits + misses;
        repeat (20000) @(posedge GCLK);
        if (hits + misses != h0) begin $display("  [FAIL] traffic did not pause"); failures = failures + 1; end
        else                           $display("  pause: OK (no traffic while SW[2]=1)");
        SW[2] = 1'b0;

        // Error injection
        SW[3] = 1'b1;
        wait_loops(1);
        repeat (5) @(posedge GCLK);
        if (!error || !LD[2] || LD[1]) begin $display("  [FAIL] error injection not detected"); failures = failures + 1; end
        else                                 $display("  error injection: OK (FAIL LED on, PASS LED off)");
        SW[3] = 1'b0;

        // Reset clears FAIL
        do_reset;
        if (error) begin $display("  [FAIL] reset did not clear error"); failures = failures + 1; end

        if (failures == 0) $display("==== tb_zedboard_top: ALL CHECKS PASSED ====");
        else               $display("==== tb_zedboard_top: %0d CHECK(S) FAILED ====", failures);
        $finish;
    end

endmodule
