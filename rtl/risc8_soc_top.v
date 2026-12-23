`timescale 1ns/1ps
// ============================================================================
// risc8_soc_top.v  -  P5 chip: 5-stage RISC8 + AXI4-Lite bus + peripherals
// ----------------------------------------------------------------------------
//                 +-----------+     +---------------+
//   prog_rom ---> | risc8_pipe| --> | axil_master   |  (LD / ST -> AXI4-Lite)
//   (local)       +-----------+     +-------+-------+
//                                           |  AXI4-Lite
//                               +-----------+-----------+
//                               |   axil_interconnect   |  (address decoder)
//                               +--+-----+-----+-----+--+
//                     0x00-0x0F    |     |     |     |  0xE0-0xFF
//                        axil_ram -+     |     |     +- axil2apb --APB--+- apb_gpio (0xE0)
//                     0x10-0x1F          |     |                       +- apb_uart (0xF0)
//                        axil_adc -------+     +------- axil_timer
//                        (SAR + P3 regs)        0x30-0x3F (P3 timer)
//   any other address -> default slave inside the interconnect -> DECERR
//
// The instruction fetch stays on the local ROM; only LD / ST use the bus.
// bus_err goes to 1 (and stays 1) after any response that is not OKAY.
// ============================================================================
module risc8_soc_top #(
    parameter CLKS_PER_BIT = 868               // 100 MHz / 115200 baud
) (
    input  wire       clk,
    input  wire       rst_n,
    // UART
    input  wire       uart_rx,
    output wire       uart_tx,
    // GPIO
    output wire [7:0] gpio_out,
    // timer
    input  wire       cap_in,
    output wire       pwm_out,
    output wire       timer_irq,
    // ADC: digital side of the SAR ADC (DAC, sample & hold, comparator are outside)
    output wire [7:0] adc_dac,
    output wire       adc_sample,
    input  wire       adc_cmp,
    // status
    output reg        bus_err,
    output wire       halted
);

    // ---------------- CPU + program ROM ----------------
    wire [7:0]  pc, daddr, dwdata, drdata;
    wire [15:0] instr;
    wire        dreq, dwe, ddone, retire;

    risc8_pipe u_cpu (
        .clk (clk), .rst_n (rst_n),
        .pc_out (pc), .instr_in (instr),
        .dreq (dreq), .dwe (dwe), .daddr (daddr), .dwdata (dwdata),
        .ddone (ddone), .drdata (drdata),
        .retire (retire), .halted (halted)
    );

    prog_rom u_rom (
        .addr (pc),
        .data (instr)
    );

    // ---------------- AXI4-Lite master (the CPU's data port) ----------------
    wire [31:0] awaddr, wdata, araddr, rdata;
    wire [2:0]  awprot, arprot;
    wire [3:0]  wstrb;
    wire [1:0]  bresp, rresp, last_resp;
    wire        awvalid, awready, wvalid, wready, bvalid, bready;
    wire        arvalid, arready, rvalid, rready;

    axil_master u_axim (
        .clk (clk), .rst_n (rst_n),
        .req (dreq), .we (dwe), .addr (daddr), .wdata (dwdata), .done (ddone), .rdata (drdata),
        .m_awaddr (awaddr), .m_awprot (awprot), .m_awvalid (awvalid), .m_awready (awready),
        .m_wdata  (wdata),  .m_wstrb  (wstrb),  .m_wvalid  (wvalid),  .m_wready  (wready),
        .m_bresp  (bresp),  .m_bvalid (bvalid), .m_bready  (bready),
        .m_araddr (araddr), .m_arprot (arprot), .m_arvalid (arvalid), .m_arready (arready),
        .m_rdata  (rdata),  .m_rresp  (rresp),  .m_rvalid  (rvalid),  .m_rready  (rready),
        .last_resp (last_resp)
    );

    // sticky error flag: any response that is not OKAY
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            bus_err <= 1'b0;
        else if ((bvalid && bready && (bresp != 2'b00)) || (rvalid && rready && (rresp != 2'b00)))
            bus_err <= 1'b1;
    end

    // ---------------- interconnect ----------------
    // shared slave-side signals
    wire [31:0] x_awaddr, x_wdata, x_araddr;
    wire [3:0]  x_wstrb;
    // per-slave signals, bit / field x: 0 RAM, 1 ADC, 2 timer, 3 APB bridge
    wire [3:0]   x_awvalid, x_awready, x_wvalid, x_wready, x_bvalid, x_bready;
    wire [3:0]   x_arvalid, x_arready, x_rvalid, x_rready;
    wire [1:0]   bresp0, bresp1, bresp2, bresp3, rresp0, rresp1, rresp2, rresp3;
    wire [31:0]  rdata0, rdata1, rdata2, rdata3;

    axil_interconnect u_xbar (
        .clk (clk), .rst_n (rst_n),
        .s_awaddr (awaddr), .s_awprot (awprot), .s_awvalid (awvalid), .s_awready (awready),
        .s_wdata  (wdata),  .s_wstrb  (wstrb),  .s_wvalid  (wvalid),  .s_wready  (wready),
        .s_bresp  (bresp),  .s_bvalid (bvalid), .s_bready  (bready),
        .s_araddr (araddr), .s_arprot (arprot), .s_arvalid (arvalid), .s_arready (arready),
        .s_rdata  (rdata),  .s_rresp  (rresp),  .s_rvalid  (rvalid),  .s_rready  (rready),
        .m_awaddr (x_awaddr), .m_wdata (x_wdata), .m_wstrb (x_wstrb), .m_araddr (x_araddr),
        .m_awvalid (x_awvalid), .m_awready (x_awready),
        .m_wvalid  (x_wvalid),  .m_wready  (x_wready),
        .m_bvalid  (x_bvalid),  .m_bready  (x_bready),
        .m_bresp   ({bresp3, bresp2, bresp1, bresp0}),
        .m_arvalid (x_arvalid), .m_arready (x_arready),
        .m_rvalid  (x_rvalid),  .m_rready  (x_rready),
        .m_rresp   ({rresp3, rresp2, rresp1, rresp0}),
        .m_rdata   ({rdata3, rdata2, rdata1, rdata0})
    );

    // ---------------- slave 0: data RAM, 0x00 - 0x0F ----------------
    axil_ram u_ram (
        .clk (clk), .rst_n (rst_n),
        .s_awaddr (x_awaddr), .s_awvalid (x_awvalid[0]), .s_awready (x_awready[0]),
        .s_wdata  (x_wdata),  .s_wstrb (x_wstrb), .s_wvalid (x_wvalid[0]), .s_wready (x_wready[0]),
        .s_bresp  (bresp0),   .s_bvalid (x_bvalid[0]), .s_bready (x_bready[0]),
        .s_araddr (x_araddr), .s_arvalid (x_arvalid[0]), .s_arready (x_arready[0]),
        .s_rdata  (rdata0),   .s_rresp (rresp0), .s_rvalid (x_rvalid[0]), .s_rready (x_rready[0])
    );

    // ---------------- slave 1: ADC, 0x10 - 0x1F ----------------
    axil_adc u_adc (
        .clk (clk), .rst_n (rst_n),
        .s_awaddr (x_awaddr), .s_awvalid (x_awvalid[1]), .s_awready (x_awready[1]),
        .s_wdata  (x_wdata),  .s_wstrb (x_wstrb), .s_wvalid (x_wvalid[1]), .s_wready (x_wready[1]),
        .s_bresp  (bresp1),   .s_bvalid (x_bvalid[1]), .s_bready (x_bready[1]),
        .s_araddr (x_araddr), .s_arvalid (x_arvalid[1]), .s_arready (x_arready[1]),
        .s_rdata  (rdata1),   .s_rresp (rresp1), .s_rvalid (x_rvalid[1]), .s_rready (x_rready[1]),
        .adc_dac (adc_dac), .adc_sample (adc_sample), .adc_cmp (adc_cmp)
    );

    // ---------------- slave 2: timer, 0x30 - 0x3F ----------------
    axil_timer u_timer (
        .clk (clk), .rst_n (rst_n),
        .s_awaddr (x_awaddr), .s_awvalid (x_awvalid[2]), .s_awready (x_awready[2]),
        .s_wdata  (x_wdata),  .s_wstrb (x_wstrb), .s_wvalid (x_wvalid[2]), .s_wready (x_wready[2]),
        .s_bresp  (bresp2),   .s_bvalid (x_bvalid[2]), .s_bready (x_bready[2]),
        .s_araddr (x_araddr), .s_arvalid (x_arvalid[2]), .s_arready (x_arready[2]),
        .s_rdata  (rdata2),   .s_rresp (rresp2), .s_rvalid (x_rvalid[2]), .s_rready (x_rready[2]),
        .cap_in (cap_in), .pwm_out (pwm_out), .irq (timer_irq)
    );

    // ---------------- slave 3: AXI4-Lite to APB bridge, 0xE0 - 0xFF ----------------
    wire [31:0] paddr, pwdata, prdata_uart, prdata_gpio;
    wire [3:0]  pstrb;
    wire        pwrite, penable, psel_uart, psel_gpio;
    wire        pready_uart, pslverr_uart, pready_gpio, pslverr_gpio;

    axil2apb u_bridge (
        .clk (clk), .rst_n (rst_n),
        .s_awaddr (x_awaddr), .s_awvalid (x_awvalid[3]), .s_awready (x_awready[3]),
        .s_wdata  (x_wdata),  .s_wstrb (x_wstrb), .s_wvalid (x_wvalid[3]), .s_wready (x_wready[3]),
        .s_bresp  (bresp3),   .s_bvalid (x_bvalid[3]), .s_bready (x_bready[3]),
        .s_araddr (x_araddr), .s_arvalid (x_arvalid[3]), .s_arready (x_arready[3]),
        .s_rdata  (rdata3),   .s_rresp (rresp3), .s_rvalid (x_rvalid[3]), .s_rready (x_rready[3]),
        .paddr (paddr), .pwrite (pwrite), .pwdata (pwdata), .pstrb (pstrb), .penable (penable),
        .psel_uart (psel_uart), .psel_gpio (psel_gpio),
        .prdata_uart (prdata_uart), .pready_uart (pready_uart), .pslverr_uart (pslverr_uart),
        .prdata_gpio (prdata_gpio), .pready_gpio (pready_gpio), .pslverr_gpio (pslverr_gpio)
    );

    apb_uart #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_uart (
        .clk (clk), .rst_n (rst_n),
        .psel (psel_uart), .penable (penable), .pwrite (pwrite), .paddr (paddr), .pwdata (pwdata),
        .prdata (prdata_uart), .pready (pready_uart), .pslverr (pslverr_uart),
        .rx (uart_rx), .tx (uart_tx)
    );

    apb_gpio u_gpio (
        .clk (clk), .rst_n (rst_n),
        .psel (psel_gpio), .penable (penable), .pwrite (pwrite), .paddr (paddr), .pwdata (pwdata),
        .pstrb (pstrb), .prdata (prdata_gpio), .pready (pready_gpio), .pslverr (pslverr_gpio),
        .gpio_out (gpio_out)
    );

endmodule
