`timescale 1ns/1ps
module tb_jtag_apb;
    reg tck = 0, tms = 1, tdi = 0, trst_n = 0;
    reg pclk = 0, presetn = 0;
    wire tdo;
    always #50   tck  = ~tck;     // 10 MHz
    reg pclk_stop = 0, stall_arm = 0, stall_hit = 0;
    always #6.3  if (!pclk_stop) pclk = ~pclk;    // ~79 MHz, async to TCK, can be frozen

    jtag_apb_top dut (.tck(tck), .trst_n(trst_n), .tms(tms), .tdi(tdi), .tdo(tdo),
                      .pclk(pclk), .presetn(presetn));

    localparam [3:0] IR_IDCODE = 4'h1, IR_REGACC = 4'h2, IR_BYPASS = 4'hF;
    localparam [31:0] EXP_IDCODE = 32'h0A511C01;
    integer errors = 0, checks = 0;
    reg last_tdo;
    integer apb_starts = 0;
    integer starts_before_reset;

    // An APB setup cycle marks a new transfer, even if it never completes.
    always @(posedge pclk) begin
        if (presetn && dut.psel && !dut.penable)
            apb_starts <= apb_starts + 1;
    end

    // APB protocol monitor: once ACCESS starts, psel/penable and the request
    // must be held until pready (a system reset may legitimately abort it).
    integer apb_viol = 0;
    reg       mon_wait = 0;
    reg [7:0] mon_addr; reg mon_wr; reg [31:0] mon_wd;
    always @(posedge pclk) begin
        if (presetn) begin
            if (mon_wait && !(dut.psel && dut.penable && dut.paddr == mon_addr &&
                              dut.pwrite == mon_wr && dut.pwdata == mon_wd)) begin
                apb_viol = apb_viol + 1;
                $display("FAIL  APB protocol violation at %0t", $time);
            end
            mon_wait = dut.psel && dut.penable && !dut.pready;
            mon_addr = dut.paddr; mon_wr = dut.pwrite; mon_wd = dut.pwdata;
        end else mon_wait = 0;
    end

    // Freeze PCLK the moment the next transfer reaches ACCESS (when armed)
    always @(posedge dut.penable)
        if (stall_arm) begin stall_arm = 0; pclk_stop = 1; stall_hit = 1; end

    task tick(input t, input d);
        begin
            @(negedge tck); tms = t; tdi = d;
            @(posedge tck); last_tdo = tdo;
        end
    endtask

    task check(input [63:0] got, input [63:0] exp, input [255:0] name);
        begin
            checks = checks + 1;
            if (got !== exp) begin
                errors = errors + 1;
                $display("FAIL  %0s: got %h expected %h", name, got, exp);
            end else $display("PASS  %0s: %h", name, got);
        end
    endtask

    task tap_reset;
        integer i;
        begin for (i = 0; i < 5; i = i + 1) tick(1, 0); tick(0, 0); end  // -> RTI
    endtask

    task shift_ir(input [3:0] instr);
        integer i;
        begin
            tick(1,0); tick(1,0); tick(0,0); tick(0,0);          // SELDR,SELIR,CAPIR,SHIR
            for (i = 0; i < 4; i = i + 1) tick(i == 3, instr[i]);
            tick(1,0); tick(0,0);                                // UPDIR, RTI
        end
    endtask

    task shift_dr(input integer n, input [63:0] din, output [63:0] dout);
        integer i;
        begin
            dout = 0;
            tick(1,0); tick(0,0); tick(0,0);                     // SELDR,CAPDR,SHDR
            for (i = 0; i < n; i = i + 1) begin
                tick(i == n-1, din[i]);
                dout[i] = last_tdo;
            end
            tick(1,0); tick(0,0);                                // UPDDR, RTI
        end
    endtask

    // Issue request, poll until not busy, return {err, rdata}
    task reg_access(input rw, input [7:0] addr, input [31:0] data,
                    output [31:0] rdata, output err);
        reg [63:0] o; reg [41:0] cmd; integer guard;
        begin
            cmd = {1'b1, rw, addr, data};
            shift_dr(42, cmd, o);
            guard = 0; o = 64'h1 << 40;
            while (o[40] && guard < 50) begin   // poll with go=0 (no new request)
                shift_dr(42, 42'd0, o); guard = guard + 1;
            end
            if (guard >= 50) begin errors = errors + 1; $display("FAIL  busy timeout"); end
            rdata = o[31:0]; err = o[39];
        end
    endtask

    reg [63:0] o; reg [31:0] rd; reg e; integer k;
    reg [31:0] pat [0:6];
    reg [3:0] cap; integer j; integer g;

    initial begin
        $dumpfile("jtag_apb.vcd"); $dumpvars(0, tb_jtag_apb);
        #200 trst_n = 1; presetn = 1;
        tap_reset;

        check(tdo === 1'bz, 1, "TDO tri-stated outside shift");

        // 1. IDCODE is the default instruction after reset
        shift_dr(32, 64'd0, o);
        check(o[31:0], EXP_IDCODE, "IDCODE (default after reset)");

        // 2. IR capture pattern (shift in 0001 = IDCODE, keeps IR unchanged)
        tick(1,0); tick(1,0); tick(0,0); tick(0,0);
        for (j = 0; j < 4; j = j + 1) begin tick(j==3, (j==0)?1'b1:1'b0); cap[j] = last_tdo; end
        tick(1,0); tick(0,0);
        check(cap, 4'b0001, "IR capture pattern");

        // 3. BYPASS: 1-bit delay
        shift_ir(IR_BYPASS);
        shift_dr(16, 64'hA5C3, o);
        check(o[15:1], 15'h25C3, "BYPASS 1-bit delay");

        // 4. Register writes / readbacks via REGACC
        shift_ir(IR_REGACC);
        pat[0]=32'hDEADBEEF; pat[1]=32'h12345678; pat[2]=32'hFFFFFFFF; pat[3]=32'h00000000;
        pat[4]=32'hA5A5A5A5; pat[5]=32'h5A5A5A5A; pat[6]=32'h0F0FF0F0;
        for (k = 1; k < 8; k = k + 1) begin
            reg_access(1, k*4, pat[k-1], rd, e);
            check(e, 0, "write err flag");
        end
        for (k = 1; k < 8; k = k + 1) begin
            reg_access(0, k*4, 32'd0, rd, e);
            check(rd, pat[k-1], "readback");
            check(e, 0, "read err flag");
        end

        // 5. Read-only ID register
        reg_access(0, 8'h00, 0, rd, e);
        check(rd, 32'hC0DE0001, "APB ID reg");
        // Invalid read right after a nonzero read: must not return stale data
        reg_access(0, 8'h80, 0, rd, e);      check(e, 1, "PSLVERR on out-of-range");
        check(rd, 0, "error read returns 0 (no stale data)");

        // 6. Error responses
        reg_access(1, 8'h00, 32'h1, rd, e);  check(e, 1, "PSLVERR on write to RO");
        reg_access(0, 8'h05, 0, rd, e);      check(e, 1, "PSLVERR on unaligned");
        reg_access(0, 8'h08, 0, rd, e);      check(rd, pat[1], "recovers after error");
        check(e, 0, "err flag cleared");

        // 7. Switch instruction away and back: state preserved
        shift_ir(IR_IDCODE); shift_dr(32, 0, o); check(o[31:0], EXP_IDCODE, "IDCODE after REGACC use");
        shift_ir(IR_REGACC); reg_access(0, 8'h04, 0, rd, e); check(rd, pat[0], "regs retained");

        // A TAP-only reset must not start a transfer or clear the APB register file.
        // The preceding request leaves the handshake toggles high.
        // Exercise TRST with both completed handshake toggles high.
        if (dut.req_toggle === 1'b0)
            reg_access(0, 8'h00, 32'd0, rd, e);
        starts_before_reset = apb_starts;
        #37 trst_n = 0; #100 trst_n = 1; tap_reset;
        shift_dr(32, 0, o);
        check(o[31:0], EXP_IDCODE, "IDCODE after TRST");
        check(apb_starts - starts_before_reset, 0, "No APB start on TAP reset");

        shift_ir(IR_REGACC);
        reg_access(0, 8'h04, 32'd0, rd, e);
        check(rd, pat[0], "APB data retained after TRST");
        check(e, 0, "APB read succeeds after TRST");


        // 8. Request presented while busy is dropped and flagged
        pclk_stop = 1;                                   // APB side frozen -> stays busy
        shift_dr(42, {2'b11, 8'h04, 32'h11110001}, o);   // accepted, pending
        shift_dr(42, {2'b11, 8'h04, 32'hBAD0BAD0}, o);   // presented while busy
        check(o[40], 1, "busy while PCLK frozen");
        pclk_stop = 0;
        shift_dr(42, 42'd0, o);
        check(o[38], 1, "dropped flag set");
        g = 0; while (o[40] && g < 50) begin shift_dr(42, 42'd0, o); g = g + 1; end
        shift_dr(42, 42'd0, o);
        check(o[38], 0, "dropped flag cleared after read");
        reg_access(0, 8'h04, 0, rd, e);
        check(rd, 32'h11110001, "dropped request had no effect");

        // 9. TRST in the middle of an APB transfer: transfer must complete
        starts_before_reset = apb_starts;
        stall_arm = 1;
        shift_dr(42, {2'b11, 8'h14, 32'hCAFEF00D}, o);   // write reg5; PCLK freezes in ACCESS
        wait (stall_hit);
        check(dut.psel && dut.penable && !dut.pready, 1, "frozen mid-ACCESS");
        #37 trst_n = 0; #100 trst_n = 1; tap_reset;
        check(dut.psel && dut.penable, 1, "transfer survives TRST");
        pclk_stop = 0; stall_hit = 0;
        shift_ir(IR_REGACC);
        o = 64'h1 << 40; g = 0;
        while (o[40] && g < 50) begin shift_dr(42, 42'd0, o); g = g + 1; end
        check(apb_starts - starts_before_reset, 1, "exactly one APB transfer");
        reg_access(0, 8'h14, 0, rd, e);
        check(rd, 32'hCAFEF00D, "write completed despite TRST");

        // 10. System reset: clears regfile, no phantom transfer, TAP/IR untouched
        if (!dut.req_toggle) reg_access(0, 8'h00, 0, rd, e);   // make toggles non-zero
        starts_before_reset = apb_starts;
        #23 presetn = 0; #100 presetn = 1; #400;
        check(apb_starts - starts_before_reset, 0, "No APB start on system reset");
        reg_access(0, 8'h14, 0, rd, e);                  // IR still REGACC, no re-shift
        check(rd, 0, "regfile cleared by presetn");
        check(e, 0, "access ok after system reset");
        reg_access(0, 8'h00, 0, rd, e);
        check(rd, 32'hC0DE0001, "APB ID after system reset");

        check(apb_viol, 0, "APB protocol violations");

        $display("\n==== %0d checks, %0d errors ====", checks, errors);
        if (errors == 0) $display("ALL TESTS PASSED"); else $fatal(1, "TESTS FAILED");
        $finish;
    end
    initial begin #50_000_000 $fatal(1, "TIMEOUT"); end
endmodule
