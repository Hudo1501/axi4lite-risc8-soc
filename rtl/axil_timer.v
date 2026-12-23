`timescale 1ns/1ps
// ============================================================================
// axil_timer.v  -  AXI4-Lite slave: the P3 timer behind the bus adapter
// ----------------------------------------------------------------------------
//   AXI4-Lite --> axil2reg8 (NREGS = 11) --> gp_timer (unchanged P3 core)
// Base address 0x30 (set by the interconnect), registers 0x30 - 0x3A.
// Offsets 0xB - 0xF do not exist: they answer SLVERR.
// ============================================================================
module axil_timer (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [31:0] s_awaddr,  input wire s_awvalid, output wire s_awready,
    input  wire [31:0] s_wdata,   input wire [3:0] s_wstrb, input wire s_wvalid, output wire s_wready,
    output wire [1:0]  s_bresp,   output wire s_bvalid,  input wire s_bready,
    input  wire [31:0] s_araddr,  input wire s_arvalid, output wire s_arready,
    output wire [31:0] s_rdata,   output wire [1:0] s_rresp, output wire s_rvalid, input wire s_rready,
    input  wire        cap_in,
    output wire        pwm_out,
    output wire        irq
);

    wire       reg_wr, reg_rd;
    wire [3:0] reg_addr;
    wire [7:0] reg_wdata, reg_rdata;

    axil2reg8 #(.NREGS(11)) u_if (
        .clk (clk), .rst_n (rst_n),
        .s_awaddr (s_awaddr), .s_awvalid (s_awvalid), .s_awready (s_awready),
        .s_wdata  (s_wdata),  .s_wstrb (s_wstrb), .s_wvalid (s_wvalid), .s_wready (s_wready),
        .s_bresp  (s_bresp),  .s_bvalid (s_bvalid), .s_bready (s_bready),
        .s_araddr (s_araddr), .s_arvalid (s_arvalid), .s_arready (s_arready),
        .s_rdata  (s_rdata),  .s_rresp (s_rresp), .s_rvalid (s_rvalid), .s_rready (s_rready),
        .reg_wr (reg_wr), .reg_rd (reg_rd), .reg_addr (reg_addr),
        .reg_wdata (reg_wdata), .reg_rdata (reg_rdata)
    );

    gp_timer u_timer (
        .clk (clk), .rst_n (rst_n),
        .wr (reg_wr), .rd (reg_rd), .addr (reg_addr), .wdata (reg_wdata), .rdata (reg_rdata),
        .cap_in (cap_in), .pwm_out (pwm_out), .irq (irq)
    );

endmodule
