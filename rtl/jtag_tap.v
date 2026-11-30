// IEEE 1149.1 TAP controller + IR + IDCODE / BYPASS / REGACC data registers.
// TCK domain only. Request/ack toggles cross to the PCLK domain.
//
// Two independent resets (both must be glitch-free, de-assertion synchronised
// to TCK by the parent):
//   trst_n   : resets the TAP itself (FSM, IR, TDO, sticky flags). Does NOT
//              touch the request/ack handshake, so an in-flight APB transfer
//              is never disturbed by a debugger TRST.
//   hs_rst_n : resets the CDC handshake (req_toggle, req_*). Driven by the
//              system reset together with the PCLK-side endpoint.
module jtag_tap #(
    parameter [31:0] IDCODE_VAL = 32'h0A511C01   // bit0 must be 1
)(
    input  wire        tck,
    input  wire        trst_n,
    input  wire        hs_rst_n,
    input  wire        tms,
    input  wire        tdi,
    output reg         tdo,
    output reg         tdo_en,       // TDO driven only in Shift-IR / Shift-DR

    // request side (TCK domain, stable until next accepted Update-DR)
    output reg         req_toggle,
    output reg         req_rw,       // 1 = write
    output reg  [7:0]  req_addr,
    output reg  [31:0] req_wdata,
    // response side (sampled only after ack_sync toggles)
    input  wire        ack_sync,     // already synchronised to TCK
    input  wire [31:0] rsp_rdata,
    input  wire        rsp_err
);
    // ---------------- TAP FSM ----------------
    localparam TLR=4'd0, RTI=4'd1, SELDR=4'd2, CAPDR=4'd3, SHDR=4'd4, EX1DR=4'd5,
               PAUDR=4'd6, EX2DR=4'd7, UPDDR=4'd8, SELIR=4'd9, CAPIR=4'd10,
               SHIR=4'd11, EX1IR=4'd12, PAUIR=4'd13, EX2IR=4'd14, UPDIR=4'd15;
    reg [3:0] state, nstate;

    always @* begin
        case (state)
            TLR  : nstate = tms ? TLR   : RTI;
            RTI  : nstate = tms ? SELDR : RTI;
            SELDR: nstate = tms ? SELIR : CAPDR;
            CAPDR: nstate = tms ? EX1DR : SHDR;
            SHDR : nstate = tms ? EX1DR : SHDR;
            EX1DR: nstate = tms ? UPDDR : PAUDR;
            PAUDR: nstate = tms ? EX2DR : PAUDR;
            EX2DR: nstate = tms ? UPDDR : SHDR;
            UPDDR: nstate = tms ? SELDR : RTI;
            SELIR: nstate = tms ? TLR   : CAPIR;
            CAPIR: nstate = tms ? EX1IR : SHIR;
            SHIR : nstate = tms ? EX1IR : SHIR;
            EX1IR: nstate = tms ? UPDIR : PAUIR;
            PAUIR: nstate = tms ? EX2IR : PAUIR;
            EX2IR: nstate = tms ? UPDIR : SHIR;
            UPDIR: nstate = tms ? SELDR : RTI;
            default: nstate = TLR;
        endcase
    end

    always @(posedge tck or negedge trst_n)
        if (!trst_n) state <= TLR;
        else         state <= nstate;

    // ---------------- Instructions ----------------
    localparam [3:0] IR_IDCODE = 4'h1, IR_REGACC = 4'h2, IR_BYPASS = 4'hF;
    reg [3:0] ir_shift, ir;

    // ---------------- Data registers ----------------
    // REGACC DR (42 bits):
    //  shift-in : [41]=go  [40]=rw(1=write)  [39:32]=addr  [31:0]=wdata
    //  capture  : [41]=0   [40]=busy  [39]=err  [38]=dropped  [37:32]=0
    //             [31:0]=last rdata (0 after an error)
    //  dropped  : sticky; set when a go=1 request is presented while busy
    //             (and therefore ignored). Cleared once it has been read.
    localparam DRW = 42;
    reg [31:0]    id_sr;
    reg           byp_sr;
    reg [DRW-1:0] acc_sr;
    reg           drop;

    // busy = a request has been issued that the PCLK side has not acked yet
    wire busy = (req_toggle != ack_sync);

    // shift/capture on rising TCK
    always @(posedge tck) begin
        case (state)
            CAPIR: ir_shift <= 4'b0001;               // required 01 pattern
            SHIR : ir_shift <= {tdi, ir_shift[3:1]};
            CAPDR: begin
                id_sr  <= IDCODE_VAL;
                byp_sr <= 1'b0;
                acc_sr <= {1'b0, busy, rsp_err, drop, 6'd0, rsp_rdata};
            end
            SHDR : begin
                case (ir)
                    IR_IDCODE: id_sr  <= {tdi, id_sr[31:1]};
                    IR_REGACC: acc_sr <= {tdi, acc_sr[DRW-1:1]};
                    default  : byp_sr <= tdi;
                endcase
            end
            default: ;
        endcase
    end

    wire req_go = (state == UPDDR) && (ir == IR_REGACC) && acc_sr[41];

    // TAP-side update + TDO on falling TCK (per 1149.1). Reset: TRST only.
    always @(negedge tck or negedge trst_n) begin
        if (!trst_n) begin
            ir     <= IR_IDCODE;
            tdo    <= 1'b0;
            tdo_en <= 1'b0;
            drop   <= 1'b0;
        end else begin
            if (state == TLR)   ir <= IR_IDCODE;
            if (state == UPDIR) ir <= ir_shift;

            // flag a request that cannot be accepted; clear once it was captured
            if (req_go && busy)                         drop <= 1'b1;
            else if (state == SHDR && ir == IR_REGACC)  drop <= 1'b0;

            tdo_en <= (state == SHIR) || (state == SHDR);

            if      (state == SHIR) tdo <= ir_shift[0];
            else if (state == SHDR) begin
                case (ir)
                    IR_IDCODE: tdo <= id_sr[0];
                    IR_REGACC: tdo <= acc_sr[0];
                    default  : tdo <= byp_sr;
                endcase
            end else tdo <= 1'b0;
        end
    end

    // Request launch on falling TCK. Reset: system handshake reset only, so a
    // TRST never creates or cancels a request.
    always @(negedge tck or negedge hs_rst_n) begin
        if (!hs_rst_n) begin
            req_toggle <= 1'b0;
            req_rw     <= 1'b0;
            req_addr   <= 8'd0;
            req_wdata  <= 32'd0;
        end else if (req_go && !busy) begin
            req_rw     <= acc_sr[40];
            req_addr   <= acc_sr[39:32];
            req_wdata  <= acc_sr[31:0];
            req_toggle <= ~req_toggle;
        end
    end
endmodule
