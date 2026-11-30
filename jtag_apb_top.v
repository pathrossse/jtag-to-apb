// Async-assert / sync-deassert reset synchroniser (2 flops).
module rst_sync (
    input  wire clk,
    input  wire arst_n,
    output wire rst_n
);
    (* ASYNC_REG = "TRUE" *) reg [1:0] q;
    always @(posedge clk or negedge arst_n)
        if (!arst_n) q <= 2'b00;
        else         q <= {q[0], 1'b1};
    assign rst_n = q[1];
endmodule

module jtag_apb_top (
    input  wire tck, trst_n, tms, tdi,
    output wire tdo,
    input  wire pclk, presetn
);
    // ---- Resets -------------------------------------------------------
    // TRST            -> TAP only (FSM, IR). Never touches the handshake.
    // presetn (system)-> APB master + regfile (PCLK) and the TCK-side
    //                    handshake endpoint. Does NOT reset the TAP/IR, so a
    //                    debugger keeps its state across a system reset.
    // Each reset is de-asserted synchronously in the domain that uses it.
    wire trst_tck_n, hs_rst_tck_n, rst_pclk_n;
    rst_sync u_rs_trst (.clk(tck),  .arst_n(trst_n),  .rst_n(trst_tck_n));
    rst_sync u_rs_hs   (.clk(tck),  .arst_n(presetn), .rst_n(hs_rst_tck_n));
    rst_sync u_rs_pclk (.clk(pclk), .arst_n(presetn), .rst_n(rst_pclk_n));

    wire        req_toggle, req_rw, ack_toggle, rsp_err, tdo_o, tdo_en;
    wire [7:0]  req_addr;
    wire [31:0] req_wdata, rsp_rdata;

    // 2-flop synchroniser (ack_toggle -> TCK), reset with the handshake
    (* ASYNC_REG = "TRUE" *) reg a1, a2;
    always @(posedge tck or negedge hs_rst_tck_n)
        if (!hs_rst_tck_n) begin a1 <= 0; a2 <= 0; end
        else               begin a1 <= ack_toggle; a2 <= a1; end

    wire        psel, penable, pwrite, pready, pslverr;
    wire [7:0]  paddr;
    wire [31:0] pwdata, prdata;

    jtag_tap u_tap (.tck(tck), .trst_n(trst_tck_n), .hs_rst_n(hs_rst_tck_n),
        .tms(tms), .tdi(tdi), .tdo(tdo_o), .tdo_en(tdo_en),
        .req_toggle(req_toggle), .req_rw(req_rw), .req_addr(req_addr), .req_wdata(req_wdata),
        .ack_sync(a2), .rsp_rdata(rsp_rdata), .rsp_err(rsp_err));

    // TDO is only driven while shifting (1149.1)
    assign tdo = tdo_en ? tdo_o : 1'bz;

    apb_master_cdc u_mst (.pclk(pclk), .presetn(rst_pclk_n),
        .req_toggle(req_toggle), .req_rw(req_rw), .req_addr(req_addr), .req_wdata(req_wdata),
        .ack_toggle(ack_toggle), .rsp_rdata(rsp_rdata), .rsp_err(rsp_err),
        .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata),
        .prdata(prdata), .pready(pready), .pslverr(pslverr));

    apb_regfile u_regs (.pclk(pclk), .presetn(rst_pclk_n), .psel(psel), .penable(penable),
        .pwrite(pwrite), .paddr(paddr), .pwdata(pwdata), .prdata(prdata),
        .pready(pready), .pslverr(pslverr));
endmodule
