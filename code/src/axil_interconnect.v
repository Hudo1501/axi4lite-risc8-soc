`timescale 1ns/1ps
// ============================================================================
// axil_interconnect.v  -  AXI4-Lite, 1 master -> 4 slaves + default slave
// ----------------------------------------------------------------------------
// Address map (8-bit CPU address, zero-extended to 32 bits):
//   0x00 - 0x0F  slave 0 : data RAM               (axil_ram)
//   0x10 - 0x1F  slave 1 : ADC                    (axil_adc,   P3 base 0x10)
//   0x30 - 0x3F  slave 2 : timer                  (axil_timer, P3 base 0x30)
//   0xE0 - 0xFF  slave 3 : AXI-Lite to APB bridge (axil2apb -> GPIO, UART)
//   anything else         : default slave, answers DECERR (decode error)
// The write path and the read path are independent. Each one remembers
// which slave it is talking to, from the address handshake (AW or AR) until
// the response handshake (B or R), so the response comes from the right slave.
// AWPROT / ARPROT come in from the master but none of our slaves uses them.
// ============================================================================
module axil_interconnect (
    input  wire        clk,
    input  wire        rst_n,
    // ---------------- from the master ----------------
    input  wire [31:0] s_awaddr,  input wire [2:0] s_awprot, input wire s_awvalid, output reg  s_awready,
    input  wire [31:0] s_wdata,   input wire [3:0] s_wstrb,  input wire s_wvalid,  output reg  s_wready,
    output reg  [1:0]  s_bresp,   output reg  s_bvalid,      input  wire s_bready,
    input  wire [31:0] s_araddr,  input wire [2:0] s_arprot, input wire s_arvalid, output reg  s_arready,
    output reg  [31:0] s_rdata,   output reg  [1:0] s_rresp, output reg  s_rvalid, input  wire s_rready,
    // ---------------- shared by all slaves (address, write data) ----------------
    output wire [31:0] m_awaddr,  output wire [31:0] m_wdata, output wire [3:0] m_wstrb,
    output wire [31:0] m_araddr,
    // ---------------- per slave: x = 0 RAM, 1 ADC, 2 timer, 3 APB bridge ----------------
    output wire [3:0]  m_awvalid, input wire [3:0] m_awready,
    output wire [3:0]  m_wvalid,  input wire [3:0] m_wready,
    input  wire [3:0]  m_bvalid,  output wire [3:0] m_bready,
    input  wire [7:0]  m_bresp,                 // {bresp3, bresp2, bresp1, bresp0}
    output wire [3:0]  m_arvalid, input wire [3:0] m_arready,
    input  wire [3:0]  m_rvalid,  output wire [3:0] m_rready,
    input  wire [7:0]  m_rresp,                 // {rresp3, rresp2, rresp1, rresp0}
    input  wire [127:0] m_rdata                 // {rdata3, rdata2, rdata1, rdata0}
);

    localparam SEL_RAM = 3'd0, SEL_ADC = 3'd1, SEL_TMR = 3'd2, SEL_APB = 3'd3, SEL_ERR = 3'd4;
    localparam DECERR = 2'b11;

    // ---------------- address decoder ----------------
    function [2:0] decode(input [31:0] a);
        if      (a[31:4] == 28'h0000000)                     decode = SEL_RAM;
        else if (a[31:4] == 28'h0000001)                     decode = SEL_ADC;
        else if (a[31:4] == 28'h0000003)                     decode = SEL_TMR;
        else if ((a[31:8] == 24'h000000) && (a[7:5] == 3'b111)) decode = SEL_APB;
        else                                                 decode = SEL_ERR;
    endfunction

    // address and write data go to every slave; only VALID is steered
    assign m_awaddr = s_awaddr;
    assign m_wdata  = s_wdata;
    assign m_wstrb  = s_wstrb;
    assign m_araddr = s_araddr;

    // =========================================================== write path
    reg        wr_busy;                // between the AW handshake and the B handshake
    reg  [2:0] wr_sel;
    wire [2:0] aw_dec = decode(s_awaddr);
    wire [2:0] wsel   = wr_busy ? wr_sel : aw_dec;
    reg        err_aw_done, err_w_done, err_bvalid;   // default slave (DECERR)

    genvar x;
    generate for (x = 0; x < 4; x = x + 1) begin : g_wr
        assign m_awvalid[x] = s_awvalid && !wr_busy && (aw_dec == x);
        assign m_wvalid[x]  = s_wvalid  && (wsel == x);
        assign m_bready[x]  = s_bready  && wr_busy && (wr_sel == x);
    end endgenerate

    always @(*) begin
        // AWREADY: from the decoded slave, only while no write is in progress
        if (wr_busy)               s_awready = 1'b0;
        else if (aw_dec == SEL_ERR) s_awready = !err_aw_done;
        else                       s_awready = m_awready[aw_dec[1:0]];
        // WREADY: from the slave of this write
        if (wsel == SEL_ERR)       s_wready = !err_w_done;
        else                       s_wready = m_wready[wsel[1:0]];
        // B: from the slave that took the write
        if (wr_sel == SEL_ERR) begin
            s_bvalid = err_bvalid;
            s_bresp  = DECERR;
        end else begin
            s_bvalid = wr_busy && m_bvalid[wr_sel[1:0]];
            s_bresp  = m_bresp[2*wr_sel[1:0] +: 2];
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr_busy <= 1'b0;  wr_sel <= SEL_RAM;
            err_aw_done <= 1'b0;  err_w_done <= 1'b0;  err_bvalid <= 1'b0;
        end else begin
            if (s_awvalid && s_awready) begin
                wr_busy <= 1'b1;
                wr_sel  <= aw_dec;
            end
            if (s_bvalid && s_bready) wr_busy <= 1'b0;
            // default slave: take AW and W, then answer DECERR on B
            if (s_awvalid && s_awready && (aw_dec == SEL_ERR)) err_aw_done <= 1'b1;
            if (s_wvalid  && s_wready  && (wsel   == SEL_ERR)) err_w_done  <= 1'b1;
            if (err_aw_done && err_w_done && !err_bvalid)      err_bvalid  <= 1'b1;
            if (err_bvalid && s_bready) begin
                err_bvalid <= 1'b0;  err_aw_done <= 1'b0;  err_w_done <= 1'b0;
            end
        end
    end

    // =========================================================== read path
    reg        rd_busy;                // between the AR handshake and the R handshake
    reg  [2:0] rd_sel;
    wire [2:0] ar_dec = decode(s_araddr);
    reg        err_rvalid;

    generate for (x = 0; x < 4; x = x + 1) begin : g_rd
        assign m_arvalid[x] = s_arvalid && !rd_busy && (ar_dec == x);
        assign m_rready[x]  = s_rready  && rd_busy && (rd_sel == x);
    end endgenerate

    always @(*) begin
        if (rd_busy)                s_arready = 1'b0;
        else if (ar_dec == SEL_ERR) s_arready = 1'b1;
        else                        s_arready = m_arready[ar_dec[1:0]];
        if (rd_sel == SEL_ERR) begin
            s_rvalid = err_rvalid;
            s_rresp  = DECERR;
            s_rdata  = 32'h0;
        end else begin
            s_rvalid = rd_busy && m_rvalid[rd_sel[1:0]];
            s_rresp  = m_rresp[2*rd_sel[1:0] +: 2];
            s_rdata  = m_rdata[32*rd_sel[1:0] +: 32];
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_busy <= 1'b0;  rd_sel <= SEL_RAM;  err_rvalid <= 1'b0;
        end else begin
            if (s_arvalid && s_arready) begin
                rd_busy <= 1'b1;
                rd_sel  <= ar_dec;
                if (ar_dec == SEL_ERR) err_rvalid <= 1'b1;
            end
            if (s_rvalid && s_rready) begin
                rd_busy    <= 1'b0;
                err_rvalid <= 1'b0;
            end
        end
    end

endmodule
