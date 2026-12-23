`timescale 1ns/1ps
// ============================================================================
// regfile.v  -  8 x 8-bit register file, r0 always reads 0
// ----------------------------------------------------------------------------
// Same interface and behaviour as the P4 version. Two combinational read ports (ID stage), one write port
// written at the rising clock edge (WB stage).
// ============================================================================
module regfile (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       we,
    input  wire [2:0] waddr,
    input  wire [7:0] wdata,
    input  wire [2:0] raddr_a,
    output wire [7:0] rdata_a,
    input  wire [2:0] raddr_b,
    output wire [7:0] rdata_b
);
    reg [7:0] r [1:7];
    integer i;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 1; i < 8; i = i + 1) r[i] <= 8'h00;
        end else if (we && (waddr != 3'd0)) begin
            r[waddr] <= wdata;
        end
    end

    assign rdata_a = (raddr_a == 3'd0) ? 8'h00 : r[raddr_a];
    assign rdata_b = (raddr_b == 3'd0) ? 8'h00 : r[raddr_b];
endmodule
