`timescale 1ns/1ps
// ============================================================================
// amba_checker.v  -  protocol checkers used by the testbenches (not synthesized)
// ----------------------------------------------------------------------------
// axil_checker : watches one AXI4-Lite interface
//   rule 1  a VALID that went high stays high until its READY
//   rule 2  while VALID is high and READY is low, the payload does not change
//   rule 3  a B response only comes after both AW and W were accepted;
//           an R response only comes after AR was accepted
// apb_checker  : watches the APB bus
//   rule 4  PENABLE rises only after one SETUP cycle (PSEL=1, PENABLE=0)
//   rule 5  PADDR, PWRITE, PWDATA stay stable from SETUP to the end of ACCESS
// Every broken rule prints "PROTOCOL ERROR" with the time and adds 1 to errors.
// ============================================================================
module axil_checker (
    input wire        clk,
    input wire        rst_n,
    input wire [31:0] awaddr, input wire awvalid, input wire awready,
    input wire [31:0] wdata,  input wire [3:0] wstrb, input wire wvalid, input wire wready,
    input wire [1:0]  bresp,  input wire bvalid, input wire bready,
    input wire [31:0] araddr, input wire arvalid, input wire arready,
    input wire [31:0] rdata,  input wire [1:0] rresp, input wire rvalid, input wire rready
);
    integer errors = 0, n_aw = 0, n_w = 0, n_b = 0, n_ar = 0, n_r = 0, n_err_resp = 0;
    reg        p_awvalid, p_awready, p_wvalid, p_wready, p_arvalid, p_arready;
    reg        p_bvalid, p_bready, p_rvalid, p_rready;
    reg [31:0] p_awaddr, p_wdata, p_araddr, p_rdata;
    reg [3:0]  p_wstrb;
    reg [1:0]  p_bresp, p_rresp;

    task fail(input [8*40-1:0] msg);
        begin
            $display("[%0t] PROTOCOL ERROR (AXI4-Lite): %0s", $time, msg);
            errors = errors + 1;
        end
    endtask

    always @(posedge clk) begin
        if (rst_n) begin
            // rule 1: VALID must not drop before READY
            if (p_awvalid && !p_awready && !awvalid) fail("AWVALID dropped before AWREADY");
            if (p_wvalid  && !p_wready  && !wvalid)  fail("WVALID dropped before WREADY");
            if (p_arvalid && !p_arready && !arvalid) fail("ARVALID dropped before ARREADY");
            if (p_bvalid  && !p_bready  && !bvalid)  fail("BVALID dropped before BREADY");
            if (p_rvalid  && !p_rready  && !rvalid)  fail("RVALID dropped before RREADY");
            // rule 2: payload stable while waiting
            if (p_awvalid && !p_awready && (awaddr !== p_awaddr))
                fail("AWADDR changed while waiting");
            if (p_wvalid  && !p_wready  && ((wdata !== p_wdata) || (wstrb !== p_wstrb)))
                fail("WDATA/WSTRB changed while waiting");
            if (p_arvalid && !p_arready && (araddr !== p_araddr))
                fail("ARADDR changed while waiting");
            if (p_bvalid  && !p_bready  && (bresp !== p_bresp))
                fail("BRESP changed while waiting");
            if (p_rvalid  && !p_rready  && ((rdata !== p_rdata) || (rresp !== p_rresp)))
                fail("RDATA changed while waiting");
            // handshakes
            if (awvalid && awready) n_aw = n_aw + 1;
            if (wvalid  && wready)  n_w  = n_w  + 1;
            if (arvalid && arready) n_ar = n_ar + 1;
            if (bvalid && bready) begin
                n_b = n_b + 1;
                if (n_b > n_aw || n_b > n_w) fail("B response before AW and W");
                if (bresp != 2'b00) n_err_resp = n_err_resp + 1;
            end
            if (rvalid && rready) begin
                n_r = n_r + 1;
                if (n_r > n_ar) fail("R response before AR");
                if (rresp != 2'b00) n_err_resp = n_err_resp + 1;
            end
        end
        p_awvalid <= awvalid; p_awready <= awready; p_awaddr <= awaddr;
        p_wvalid  <= wvalid;  p_wready  <= wready;  p_wdata  <= wdata;  p_wstrb <= wstrb;
        p_arvalid <= arvalid; p_arready <= arready; p_araddr <= araddr;
        p_bvalid  <= bvalid;  p_bready  <= bready;  p_bresp  <= bresp;
        p_rvalid  <= rvalid;  p_rready  <= rready;  p_rdata  <= rdata;  p_rresp <= rresp;
    end

    task report;
        $display("AXI4-Lite check: %0d writes (AW %0d, W %0d, B %0d), ", n_b, n_aw, n_w, n_b,
                 "%0d reads (AR %0d, R %0d), ", n_r, n_ar, n_r,
                 "%0d error responses, %0d protocol errors", n_err_resp, errors);
    endtask
endmodule


module apb_checker (
    input wire        clk,
    input wire        rst_n,
    input wire        psel,      // OR of all PSELx
    input wire        penable,
    input wire        pwrite,
    input wire [31:0] paddr,
    input wire [31:0] pwdata,
    input wire        pready
);
    integer errors = 0, n_xfer = 0, n_wait = 0;
    reg        p_psel, p_penable, p_pwrite, p_pready;
    reg [31:0] p_paddr, p_pwdata;

    task fail(input [8*40-1:0] msg);
        begin
            $display("[%0t] PROTOCOL ERROR (APB): %0s", $time, msg);
            errors = errors + 1;
        end
    endtask

    always @(posedge clk) begin
        if (rst_n) begin
            // rule 4: ACCESS must follow exactly one SETUP cycle
            if (penable && !psel) fail("PENABLE without PSEL");
            if (penable && !p_penable && !(p_psel && !p_penable)) fail("PENABLE without SETUP");
            // rule 5: stable from SETUP to the end of ACCESS
            if (psel && p_psel && !(p_penable && p_pready) &&
                ((paddr !== p_paddr) || (pwrite !== p_pwrite) || (pwrite && (pwdata !== p_pwdata))))
                fail("PADDR/PWRITE/PWDATA changed");
            if (psel && penable &&  pready) n_xfer = n_xfer + 1;
            if (psel && penable && !pready) n_wait = n_wait + 1;
        end
        p_psel <= psel;  p_penable <= penable;  p_pwrite <= pwrite;  p_pready <= pready;
        p_paddr <= paddr;  p_pwdata <= pwdata;
    end

    task report;
        $display("APB check: %0d transfers, %0d wait-state cycles, %0d protocol errors",
                 n_xfer, n_wait, errors);
    endtask
endmodule
