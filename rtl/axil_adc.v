`timescale 1ns/1ps
// ============================================================================
// axil_adc.v  -  AXI4-Lite slave: the P3 ADC registers + the SAR controller
// ----------------------------------------------------------------------------
//   AXI4-Lite --> axil2reg8 (NREGS = 4) --> adc_periph <-- adc_sar <--> pins
// Base address 0x10 (set by the interconnect), registers 0x10 - 0x13.
// Offsets 0x4 - 0xF do not exist: they answer SLVERR.
// ============================================================================
module axil_adc (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [31:0] s_awaddr,  input wire s_awvalid, output wire s_awready,
    input  wire [31:0] s_wdata,   input wire [3:0] s_wstrb, input wire s_wvalid, output wire s_wready,
    output wire [1:0]  s_bresp,   output wire s_bvalid,  input wire s_bready,
    input  wire [31:0] s_araddr,  input wire s_arvalid, output wire s_arready,
    output wire [31:0] s_rdata,   output wire [1:0] s_rresp, output wire s_rvalid, input wire s_rready,
    // to / from the analog part (outside the chip)
    output wire [7:0]  adc_dac,
    output wire        adc_sample,
    input  wire        adc_cmp
);

    wire       reg_wr, reg_rd;
    wire [3:0] reg_addr;
    wire [7:0] reg_wdata, reg_rdata;
    wire       conv_done;
    wire [7:0] conv_result;

    axil2reg8 #(.NREGS(4)) u_if (
        .clk (clk), .rst_n (rst_n),
        .s_awaddr (s_awaddr), .s_awvalid (s_awvalid), .s_awready (s_awready),
        .s_wdata  (s_wdata),  .s_wstrb (s_wstrb), .s_wvalid (s_wvalid), .s_wready (s_wready),
        .s_bresp  (s_bresp),  .s_bvalid (s_bvalid), .s_bready (s_bready),
        .s_araddr (s_araddr), .s_arvalid (s_arvalid), .s_arready (s_arready),
        .s_rdata  (s_rdata),  .s_rresp (s_rresp), .s_rvalid (s_rvalid), .s_rready (s_rready),
        .reg_wr (reg_wr), .reg_rd (reg_rd), .reg_addr (reg_addr),
        .reg_wdata (reg_wdata), .reg_rdata (reg_rdata)
    );

    adc_periph u_regs (
        .clk (clk), .rst_n (rst_n),
        .wr (reg_wr), .rd (reg_rd), .addr (reg_addr), .wdata (reg_wdata), .rdata (reg_rdata),
        .conv_done (conv_done), .conv_result (conv_result)
    );

    adc_sar u_sar (
        .clk (clk), .rst_n (rst_n),
        .dac (adc_dac), .sample (adc_sample), .cmp (adc_cmp),
        .done (conv_done), .result (conv_result)
    );

endmodule
