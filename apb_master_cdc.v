// PCLK-domain side: 2-flop synchroniser on the request toggle, APB master FSM,
// and ack toggle back to TCK domain (synchronised there by a 2-flop chain).
// presetn must be the (synchronously de-asserted) system reset. The master is
// NOT reset by TRST, so an APB transfer always runs to completion (pready)
// unless the whole APB subsystem is reset.
module apb_master_cdc (
    input  wire        pclk,
    input  wire        presetn,
    // from TCK domain
    input  wire        req_toggle,
    input  wire        req_rw,
    input  wire [7:0]  req_addr,
    input  wire [31:0] req_wdata,
    // to TCK domain
    output reg         ack_toggle,
    output reg  [31:0] rsp_rdata,
    output reg         rsp_err,
    // APB master
    output reg         psel,
    output reg         penable,
    output reg         pwrite,
    output reg  [7:0]  paddr,
    output reg  [31:0] pwdata,
    input  wire [31:0] prdata,
    input  wire        pready,
    input  wire        pslverr
);
    // 2-flop synchroniser (req_toggle -> PCLK)
    (* ASYNC_REG = "TRUE" *) reg s1, s2;
    reg seen;
    always @(posedge pclk or negedge presetn)
        if (!presetn) begin s1 <= 0; s2 <= 0; end
        else          begin s1 <= req_toggle; s2 <= s1; end

    localparam IDLE=2'd0, SETUP=2'd1, ACCESS=2'd2;
    reg [1:0] st;

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            st <= IDLE; psel <= 0; penable <= 0; pwrite <= 0; paddr <= 0; pwdata <= 0;
            ack_toggle <= 0; seen <= 0; rsp_rdata <= 0; rsp_err <= 0;
        end else begin
            case (st)
                IDLE: if (s2 != seen) begin
                    seen   <= s2;
                    pwrite <= req_rw;      // req_* stable: TCK side won't change them while busy
                    paddr  <= req_addr;
                    pwdata <= req_wdata;
                    psel   <= 1'b1;
                    st     <= SETUP;
                end
                SETUP: begin
                    penable <= 1'b1;
                    st      <= ACCESS;
                end
                ACCESS: if (pready) begin
                    if (pslverr)      rsp_rdata <= 32'd0;   // no stale data on error
                    else if (!pwrite) rsp_rdata <= prdata;  // writes keep last read data
                    rsp_err    <= pslverr;
                    psel       <= 1'b0;
                    penable    <= 1'b0;
                    ack_toggle <= seen;
                    st         <= IDLE;
                end
                default: st <= IDLE;
            endcase
        end
    end
endmodule
