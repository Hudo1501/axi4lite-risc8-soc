`timescale 1ns/1ps
// ============================================================================
// adc_periph.v  -  the P3 ADC register block (on top of the SAR controller)
// ----------------------------------------------------------------------------
// Same register map as the P3 Mini SoC, offsets 0x0 - 0x3:
//   0x0 ADC_DATA  latest result, 0 - 255 for 0 - 1.0 V
//                 reading it: clears ADC_STAT bit 0 and freezes the digits
//   0x1 ADC_MVH   hundreds digit of the millivolts       (0 - 9)
//   0x2 ADC_MVL   tens digit in bits 7:4, ones digit in bits 3:0
//   0x3 ADC_STAT  bit 0 = a new result since ADC_DATA was last read
// The SAR converts all the time. Each result first goes through adc_to_bcd
// (11 clocks); then the code and its digits are updated together and
// ADC_STAT bit 0 is set. Because the digits are frozen when the CPU reads
// ADC_DATA, MVH and MVL always belong to the value the CPU just read, even
// if a new conversion finishes in between.
// All registers are read only (writes are ignored).
// ============================================================================
module adc_periph (
    input  wire       clk,
    input  wire       rst_n,
    // 8-bit register port
    input  wire       wr,              // not used: all registers are read only
    input  wire       rd,
    input  wire [3:0] addr,
    input  wire [7:0] wdata,           // not used
    output reg  [7:0] rdata,
    // from the SAR controller
    input  wire       conv_done,
    input  wire [7:0] conv_result
);

    localparam A_DATA = 4'h0, A_MVH = 4'h1, A_MVL = 4'h2, A_STAT = 4'h3;

    reg [7:0] code_q;                  // result being converted to digits
    reg [7:0] data;                    // latest result ...
    reg [3:0] dig_h, dig_t, dig_o;     // ... and its digits
    reg       new_flag;
    reg [3:0] mvh_q, mvt_q, mvo_q;     // digits frozen when the CPU reads ADC_DATA

    wire       bcd_done;
    wire [3:0] d_h, d_t, d_o;
    adc_to_bcd u_bcd (
        .clk (clk), .rst_n (rst_n),
        .start    (conv_done),
        .code     (conv_result),
        .done     (bcd_done),
        .hundreds (d_h),
        .tens     (d_t),
        .ones     (d_o)
    );

    wire rd_data = rd && (addr == A_DATA);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            code_q   <= 8'h00;  data  <= 8'h00;
            dig_h    <= 4'h0;   dig_t <= 4'h0;  dig_o <= 4'h0;
            new_flag <= 1'b0;
            mvh_q    <= 4'h0;   mvt_q <= 4'h0;  mvo_q <= 4'h0;
        end else begin
            if (conv_done) code_q <= conv_result;
            // the result and its digits become visible together
            if (bcd_done) begin
                data  <= code_q;
                dig_h <= d_h;  dig_t <= d_t;  dig_o <= d_o;
            end
            // a new result sets the flag; reading ADC_DATA clears it (new result wins)
            if (bcd_done)     new_flag <= 1'b1;
            else if (rd_data) new_flag <= 1'b0;
            // freeze the digits of the value being read
            if (rd_data) begin
                mvh_q <= dig_h;  mvt_q <= dig_t;  mvo_q <= dig_o;
            end
        end
    end

    always @(*) begin
        case (addr)
            A_DATA:  rdata = data;
            A_MVH:   rdata = {4'h0, mvh_q};
            A_MVL:   rdata = {mvt_q, mvo_q};
            A_STAT:  rdata = {7'h00, new_flag};
            default: rdata = 8'h00;
        endcase
    end

endmodule
