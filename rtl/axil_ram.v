`timescale 1ns/1ps
// ============================================================================
// axil_ram.v  -  16-byte data RAM as an AXI4-Lite slave (4 words x 32 bits)
// ----------------------------------------------------------------------------
// Write: the slave waits until AW and W are both valid, takes them in the
//        same cycle (AWREADY = WREADY = 1), writes the bytes enabled by
//        WSTRB, then answers on B with OKAY.
// Read : takes AR, answers on R one cycle later with the word and OKAY.
// Built from flip-flops on purpose (no SRAM macro): the layout flow stays
// simple, exactly as in P4.
// ============================================================================
module axil_ram (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [31:0] s_awaddr,  input wire s_awvalid, output wire s_awready,
    input  wire [31:0] s_wdata,   input wire [3:0] s_wstrb, input wire s_wvalid, output wire s_wready,
    output wire [1:0]  s_bresp,   output reg  s_bvalid,  input wire s_bready,
    input  wire [31:0] s_araddr,  input wire s_arvalid, output wire s_arready,
    output reg  [31:0] s_rdata,   output wire [1:0] s_rresp, output reg s_rvalid, input wire s_rready
);

    reg [31:0] mem [0:3];
    integer k;

    // ---------------- write ----------------
    assign s_awready = s_awvalid && s_wvalid && !s_bvalid;
    assign s_wready  = s_awready;
    assign s_bresp   = 2'b00;                       // OKAY

    wire [1:0] waddr = s_awaddr[3:2];               // word address

    always @(posedge clk) begin
        if (s_awready)
            for (k = 0; k < 4; k = k + 1)
                if (s_wstrb[k]) mem[waddr][8*k +: 8] <= s_wdata[8*k +: 8];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)                     s_bvalid <= 1'b0;
        else if (s_awready)             s_bvalid <= 1'b1;
        else if (s_bvalid && s_bready)  s_bvalid <= 1'b0;
    end

    // ---------------- read ----------------
    assign s_arready = !s_rvalid;
    assign s_rresp   = 2'b00;                       // OKAY

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            s_rvalid <= 1'b0;
            s_rdata  <= 32'h0;
        end else if (s_arvalid && s_arready) begin
            s_rvalid <= 1'b1;
            s_rdata  <= mem[s_araddr[3:2]];
        end else if (s_rvalid && s_rready) begin
            s_rvalid <= 1'b0;
        end
    end

endmodule
