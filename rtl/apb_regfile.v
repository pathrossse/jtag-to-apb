// 8 x 32-bit APB slave. 0x00 = read-only ID, 0x04..0x1C = RW. One wait state.
// Out-of-range access or write to the RO register -> PSLVERR.
module apb_regfile (
    input  wire        pclk,
    input  wire        presetn,
    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [7:0]  paddr,
    input  wire [31:0] pwdata,
    output reg  [31:0] prdata,
    output reg         pready,
    output reg         pslverr
);
    localparam [31:0] ID_VAL = 32'hC0DE_0001;
    reg [31:0] regs [1:7];
    wire [5:0] idx   = paddr[7:2];
    wire       valid = (idx <= 6'd7) && (paddr[1:0] == 2'b00);
    integer i;

    always @(posedge pclk or negedge presetn) begin
        if (!presetn) begin
            for (i = 1; i < 8; i = i + 1) regs[i] <= 32'd0;
            prdata <= 0; pready <= 0; pslverr <= 0;
        end else begin
            pready  <= 1'b0;
            pslverr <= 1'b0;
            if (psel && penable && !pready) begin   // wait state, then respond
                pready <= 1'b1;
                if (!valid || (pwrite && idx == 0)) begin pslverr <= 1'b1; prdata <= 32'd0; end
                else if (pwrite) regs[idx[2:0]] <= pwdata;
                else prdata <= (idx == 0) ? ID_VAL : regs[idx[2:0]];
            end
        end
    end
endmodule
