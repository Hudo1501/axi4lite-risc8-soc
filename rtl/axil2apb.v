`timescale 1ns/1ps
// ============================================================================
// axil2apb.v  -  AXI4-Lite slave  ->  APB master (bridge) + APB decoder
// ----------------------------------------------------------------------------
// APB moves one transfer at a time in two phases:
//   SETUP  : PSEL = 1, PENABLE = 0   (address, direction and data are set up)
//   ACCESS : PSEL = 1, PENABLE = 1   (the slave answers; it may hold PREADY
//                                     low to add wait states)
// Bridge sequence:  IDLE -> SETUP -> ACCESS (-> ACCESS while !PREADY) -> RESP
//   write: take AW + W together, then answer on B
//   read : take AR, then answer on R with PRDATA
// APB address map (inside the 0xE0 - 0xFF window):
//   0xE0 - 0xEF  GPIO   (PSEL_GPIO)
//   0xF0 - 0xFF  UART   (PSEL_UART)
// PSLVERR from the slave becomes SLVERR (2'b10) on B or R.
// ============================================================================
module axil2apb (
    input  wire        clk,
    input  wire        rst_n,
    // AXI4-Lite slave side
    input  wire [31:0] s_awaddr,  input wire s_awvalid, output wire s_awready,
    input  wire [31:0] s_wdata,   input wire [3:0] s_wstrb, input wire s_wvalid, output wire s_wready,
    output reg  [1:0]  s_bresp,   output reg  s_bvalid,  input wire s_bready,
    input  wire [31:0] s_araddr,  input wire s_arvalid, output wire s_arready,
    output reg  [31:0] s_rdata,   output reg  [1:0] s_rresp, output reg s_rvalid, input wire s_rready,
    // APB master side (shared by all APB slaves)
    output reg  [31:0] paddr,
    output reg         pwrite,
    output reg  [31:0] pwdata,
    output reg  [3:0]  pstrb,
    output reg         penable,
    output wire        psel_uart,
    output wire        psel_gpio,
    input  wire [31:0] prdata_uart,  input wire pready_uart, input wire pslverr_uart,
    input  wire [31:0] prdata_gpio,  input wire pready_gpio, input wire pslverr_gpio
);

    localparam S_IDLE = 2'd0, S_SETUP = 2'd1, S_ACCESS = 2'd2, S_RESP = 2'd3;
    reg [1:0] state;
    reg       psel;

    // ---------------- APB decoder ----------------
    wire hit_uart = (paddr[7:4] == 4'hF);
    wire hit_gpio = (paddr[7:4] == 4'hE);
    assign psel_uart = psel && hit_uart;
    assign psel_gpio = psel && hit_gpio;
    wire        pready  = hit_uart ? pready_uart  : hit_gpio ? pready_gpio  : 1'b1;
    wire        pslverr = hit_uart ? pslverr_uart : hit_gpio ? pslverr_gpio : 1'b1;
    wire [31:0] prdata  = hit_uart ? prdata_uart  : hit_gpio ? prdata_gpio  : 32'h0;

    // ---------------- AXI side handshakes (only in IDLE) ----------------
    wire take_wr = (state == S_IDLE) && s_awvalid && s_wvalid;      // writes first
    wire take_rd = (state == S_IDLE) && !take_wr && s_arvalid;
    assign s_awready = take_wr;
    assign s_wready  = take_wr;
    assign s_arready = take_rd;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state   <= S_IDLE;
            psel    <= 1'b0;  penable <= 1'b0;  pwrite <= 1'b0;
            paddr   <= 32'h0; pwdata  <= 32'h0; pstrb  <= 4'h0;
            s_bvalid <= 1'b0; s_bresp <= 2'b00;
            s_rvalid <= 1'b0; s_rresp <= 2'b00; s_rdata <= 32'h0;
        end else begin
            case (state)
                S_IDLE: begin
                    if (take_wr) begin
                        paddr  <= s_awaddr;  pwdata <= s_wdata;  pstrb <= s_wstrb;
                        pwrite <= 1'b1;      psel   <= 1'b1;     state <= S_SETUP;
                    end else if (take_rd) begin
                        paddr  <= s_araddr;  pstrb  <= 4'h0;
                        pwrite <= 1'b0;      psel   <= 1'b1;     state <= S_SETUP;
                    end
                end
                S_SETUP: begin                       // one cycle, PENABLE = 0
                    penable <= 1'b1;
                    state   <= S_ACCESS;
                end
                S_ACCESS: if (pready) begin           // slave finished
                    psel    <= 1'b0;
                    penable <= 1'b0;
                    if (pwrite) begin
                        s_bvalid <= 1'b1;
                        s_bresp  <= pslverr ? 2'b10 : 2'b00;
                    end else begin
                        s_rvalid <= 1'b1;
                        s_rdata  <= prdata;
                        s_rresp  <= pslverr ? 2'b10 : 2'b00;
                    end
                    state <= S_RESP;
                end
                S_RESP: begin
                    if (s_bvalid && s_bready) begin s_bvalid <= 1'b0; state <= S_IDLE; end
                    if (s_rvalid && s_rready) begin s_rvalid <= 1'b0; state <= S_IDLE; end
                end
                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
