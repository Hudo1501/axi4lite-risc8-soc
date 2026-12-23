`timescale 1ns/1ps
// ============================================================================
// axil2reg8.v  -  AXI4-Lite slave  ->  P3-style 8-bit register port
// ----------------------------------------------------------------------------
// The P3 peripherals (timer, ADC) were built for an 8-bit IN/OUT port:
//     wr, rd, addr[3:0], wdata[7:0]  ->  peripheral  ->  rdata[7:0]
// This block lets them sit on the AXI4-Lite bus without changing them.
//
// Write: waits until AW and W are both valid, takes them in the same cycle
//        and stores address and byte in flip-flops. The next cycle it pulses
//        reg_wr and answers on B. (Writing from flip-flops keeps the path
//        from the bus to the peripheral registers short.)
//        The byte is taken from lane AWADDR[1:0] (the CPU's master copies
//        the byte to all 4 lanes and sets only that WSTRB bit).
// Read : takes AR, pulses reg_rd for one cycle (so the peripheral can do
//        "read side effects", e.g. clear a flag), answers on R one cycle
//        later. The byte is copied to all 4 lanes, so whichever lane the
//        master picks is correct.
// Responses:
//        OKAY   (2'b00) normal
//        SLVERR (2'b10) register offset >= NREGS (the slave is there, but
//                       that register is not), or WSTRB misses the lane
// If a write and a read arrive in the same cycle, the write goes first.
// Experiment switch: `define AXI_WAIT holds AWREADY / ARREADY low
// for 2 cycles on every transfer (address wait states).
// ============================================================================
module axil2reg8 #(
    parameter NREGS = 16                    // registers 0 .. NREGS-1 exist
) (
    input  wire        clk,
    input  wire        rst_n,
    // AXI4-Lite slave
    input  wire [31:0] s_awaddr,  input wire s_awvalid, output wire s_awready,
    input  wire [31:0] s_wdata,   input wire [3:0] s_wstrb, input wire s_wvalid, output wire s_wready,
    output reg  [1:0]  s_bresp,   output reg  s_bvalid,  input wire s_bready,
    input  wire [31:0] s_araddr,  input wire s_arvalid, output wire s_arready,
    output reg  [31:0] s_rdata,   output reg  [1:0] s_rresp, output reg s_rvalid, input wire s_rready,
    // 8-bit register port (to the P3 peripheral)
    output wire        reg_wr,
    output wire        reg_rd,
    output wire [3:0]  reg_addr,
    output wire [7:0]  reg_wdata,
    input  wire [7:0]  reg_rdata
);

    localparam OKAY = 2'b00, SLVERR = 2'b10;

`ifdef AXI_WAIT
    localparam WAIT = 2;
`else
    localparam WAIT = 0;
`endif

    // ---------------- requests waiting for this slave ----------------
    wire wr_req = s_awvalid && s_wvalid && !s_bvalid;
    wire rd_req = s_arvalid && !s_rvalid;

    // ---------------- wait-state counter (only counts when WAIT > 0) ----------------
    reg  [1:0] wcnt;
    wire       wait_done = (wcnt == WAIT);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)                                   wcnt <= 2'd0;
        else if ((wr_req || rd_req) && !wait_done)    wcnt <= wcnt + 2'd1;
        else                                          wcnt <= 2'd0;
    end

    // ---------------- handshakes ----------------
    reg        wr_q;                                // a write to do this cycle
    reg  [3:0] wr_addr_q;
    reg  [7:0] wr_data_q;
    wire wr_go = wr_req && wait_done;               // AW + W accepted now
    wire rd_go = rd_req && wait_done && !wr_go && !wr_q;   // AR accepted now
    assign s_awready = wr_go;
    assign s_wready  = wr_go;
    assign s_arready = rd_go;

    // ---------------- checks on the incoming transfer ----------------
    wire [1:0] lane    = s_awaddr[1:0];
    wire       lane_on = s_wstrb[lane];
    wire       w_bad   = (s_awaddr[3:0] >= NREGS) || !lane_on;
    wire       r_bad   = (s_araddr[3:0] >= NREGS);

    // ---------------- register port ----------------
    assign reg_wr    = wr_q;
    assign reg_rd    = rd_go && !r_bad;
    assign reg_addr  = wr_q ? wr_addr_q : s_araddr[3:0];
    assign reg_wdata = wr_data_q;

    // ---------------- responses ----------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_q <= 1'b0;  wr_addr_q <= 4'h0;  wr_data_q <= 8'h00;
            s_bvalid <= 1'b0;  s_bresp <= OKAY;
            s_rvalid <= 1'b0;  s_rresp <= OKAY;  s_rdata <= 32'h0;
        end else begin
            // write: remember it now, do it next cycle (if the offset is valid)
            wr_q      <= wr_go && !w_bad;
            wr_addr_q <= s_awaddr[3:0];
            wr_data_q <= s_wdata[{lane, 3'b000} +: 8];

            if (wr_go) begin
                s_bvalid <= 1'b1;
                s_bresp  <= w_bad ? SLVERR : OKAY;
            end else if (s_bvalid && s_bready) begin
                s_bvalid <= 1'b0;
            end

            if (rd_go) begin
                s_rvalid <= 1'b1;
                s_rresp  <= r_bad ? SLVERR : OKAY;
                s_rdata  <= r_bad ? 32'h0 : {4{reg_rdata}};
            end else if (s_rvalid && s_rready) begin
                s_rvalid <= 1'b0;
            end
        end
    end

endmodule
