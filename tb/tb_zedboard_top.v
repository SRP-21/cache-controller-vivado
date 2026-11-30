`timescale 1ns / 1ps
// ============================================================================
// Testbench:   tb_zedboard_top
// Description: Checks the ZedBoard demo top level before building a bitstream:
//   - benchmark results match the expected cache behaviour
//       T1 sequential 75% hits, T2 strides 75/50/0/0%, T3 latency jump
//       above 512 B, T4 1/2 lines 100% and 3 lines 0%, T5 March C- 5120 ops
//   - no read-back errors, all five test LEDs solid
//   - OLED power-up pins and SPI stream: decodes every frame and prints each
//     screen as ASCII art
//   - error injection (SW[3]) turns tests to FAIL
// ============================================================================

module tb_zedboard_top;

    reg        GCLK = 1'b0;
    reg        BTNC = 1'b1;
    reg  [7:0] SW   = 8'h00;
    wire [7:0] LD;
    wire       OLED_DC, OLED_RES, OLED_SCLK, OLED_SDIN, OLED_VBAT, OLED_VDD;

    always #5 GCLK = ~GCLK;   // 100 MHz

    // Fast settings for simulation (1 "ms" = 20 cycles, fast SCLK, short gap)
    zedboard_top #(
        .OLED_MS_CYCLES (20),
        .OLED_HALF_DIV  (2),
        .GAP_BITS       (8)
    ) dut (
        .GCLK(GCLK), .BTNC(BTNC), .SW(SW), .LD(LD),
        .OLED_DC(OLED_DC), .OLED_RES(OLED_RES), .OLED_SCLK(OLED_SCLK),
        .OLED_SDIN(OLED_SDIN), .OLED_VBAT(OLED_VBAT), .OLED_VDD(OLED_VDD)
    );

    integer failures = 0;

    // ------------------------------------------------------------------------
    // SPI decoder (mode 3: sample on rising SCLK)
    // ------------------------------------------------------------------------
    reg [7:0] frame [0:511];
    reg [7:0] sh = 8'd0;
    integer   nbit = 0, didx = 0, frames = 0;
    always @(posedge OLED_SCLK) if (OLED_RES === 1'b1) begin   // controller out of reset
        sh   = {sh[6:0], OLED_SDIN};
        nbit = nbit + 1;
        if (nbit == 8) begin
            nbit = 0;
            if (OLED_DC) begin
                frame[didx] = sh;
                didx = didx + 1;
                if (didx == 512) begin
                    didx   = 0;
                    frames = frames + 1;
                end
            end else begin
                didx = 0;
            end
        end
    end

    task wait_frames(input integer n);
        integer target;
        begin
            target = frames + n;
            while (frames < target) @(posedge GCLK);
        end
    endtask

    task show_screen(input [2:0] s);
        integer y, x;
        reg [8*128-1:0] l;
        begin
            SW[2:0] = s;
            wait_frames(2);   // one frame may have started before the switch
            $display("  ---- OLED screen SW[2:0]=%0d ----", s);
            for (y = 0; y < 32; y = y + 1) begin
                l = "";
                for (x = 0; x < 128; x = x + 1)
                    l = {l[8*127-1:0], frame[(y/8)*128 + x][y%8] ? "#" : " "};
                $display("  |%s|", l);
            end
        end
    endtask

    // ------------------------------------------------------------------------
    // Result accessors
    // ------------------------------------------------------------------------
    function integer pct;    input integer s; pct    = dut.pct_flat[s*7 +: 7];      endfunction
    function integer lat100; input integer s; lat100 = dut.lat100_flat[s*13 +: 13]; endfunction
    function integer latint; input integer s; latint = dut.latint_flat[s*6 +: 6];   endfunction
    function integer errs;   input integer t; errs   = dut.err_flat[(t-1)*14 +: 14]; endfunction

    task expect(input integer got, input integer exp_v, input [8*24-1:0] name);
        begin
            if (got !== exp_v) begin
                $display("  [FAIL] %0s = %0d, expected %0d", name, got, exp_v);
                failures = failures + 1;
            end
        end
    endtask

    task wait_loops(input integer n);
        integer target;
        begin
            target = dut.loop_count + n;
            while (dut.loop_count < target) @(posedge GCLK);
        end
    endtask

    integer i;

    initial begin
        $display("==== tb_zedboard_top ====");
        repeat (10) @(posedge GCLK);
        BTNC = 1'b0;

        wait_loops(2);
        repeat (10) @(posedge GCLK);

        $display("  T1 sequential 4KB : hit %0d%%  avg %0d.%02d cyc", pct(0), lat100(0)/100, lat100(0)%100);
        $display("  T2 stride 4/8/16/32: hit %0d/%0d/%0d/%0d %%  (lat@16B %0d.%02d cyc)",
                 pct(1), pct(2), pct(3), pct(4), lat100(3)/100, lat100(3)%100);
        $display("  T3 sweep 128B..4KB : %0d %0d %0d | %0d %0d %0d cycles/access",
                 latint(5), latint(6), latint(7), latint(8), latint(9), latint(10));
        $display("  T4 assoc 1/2/3 ln : hit %0d/%0d/%0d %%", pct(11), pct(12), pct(13));
        $display("  T5 March C-        : ops %0d  writebacks %0d  errors %0d",
                 dut.march_ops, dut.march_wb, errs(5));
        $display("  LEDs = %b", LD);

        expect(pct(0), 75,  "T1 hit%");
        expect(pct(1), 75,  "T2 stride4 hit%");
        expect(pct(2), 50,  "T2 stride8 hit%");
        expect(pct(3), 0,   "T2 stride16 hit%");
        expect(pct(4), 0,   "T2 stride32 hit%");
        for (i = 5; i <= 7; i = i + 1) expect(latint(i), 2, "T3 lat <=512B");
        for (i = 8; i <= 10; i = i + 1)
            if (latint(i) < 10) begin
                $display("  [FAIL] T3 slot %0d latency %0d, expected a jump (>=10)", i, latint(i));
                failures = failures + 1;
            end
        expect(pct(11), 100, "T4 1 line hit%");
        expect(pct(12), 100, "T4 2 lines hit%");
        expect(pct(13), 0,   "T4 3 lines hit%");
        expect(dut.march_ops, 5120, "T5 March ops");
        for (i = 1; i <= 5; i = i + 1) expect(errs(i), 0, "read-back errors");
        expect(LD[5:1], 5'b11111, "test LEDs");

        // OLED power state after init: VDD and VBAT on (active low), out of reset
        expect({OLED_VDD, OLED_VBAT, OLED_RES}, 3'b001, "OLED VDD/VBAT/RES");

        for (i = 0; i <= 5; i = i + 1) show_screen(i);

        // Error injection
        SW[3] = 1'b1;
        wait_loops(2);
        repeat (10) @(posedge GCLK);
        $display("  inject: loops=%0d errs=%0d/%0d/%0d/%0d/%0d inject=%b",
                 dut.loop_count, errs(1), errs(2), errs(3), errs(4), errs(5), dut.u_bench.inject_err);
        if (errs(1) == 0 || errs(5) == 0 || dut.test_pass != 5'b00000) begin
            $display("  [FAIL] error injection not detected (pass=%b)", dut.test_pass);
            failures = failures + 1;
        end else
            $display("  error injection: OK (T1 errors %0d, all tests FAIL)", errs(1));
        show_screen(0);
        SW[3] = 1'b0;

        if (failures == 0) $display("==== tb_zedboard_top: ALL CHECKS PASSED ====");
        else               $display("==== tb_zedboard_top: %0d CHECK(S) FAILED ====", failures);
        $finish;
    end

endmodule
