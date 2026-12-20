`timescale 1ns/1ps
// ============================================================================
// adc_sar.v  -  digital half of an 8-bit SAR ADC (successive approximation)
// ----------------------------------------------------------------------------
// In P3 the Basys 3 board had a ready-made ADC (the Xilinx XADC). A Sky130
// chip has no XADC, so P5 builds the ADC the classic way:
//
//   vin --> [sample & hold] --+--> [comparator] --> adc_cmp  (into the chip)
//                             |         ^
//                             |   [8-bit DAC] <---- adc_dac[7:0] (from the chip)
//   adc_sample (from the chip) controls the sample & hold
//
// The analog parts (sample & hold, DAC, comparator) are outside this digital
// block; in simulation the testbench models them with real numbers.
//
// One conversion, binary search from the MSB:
//   SAMPLE : adc_sample = 1 for SAMPLE_CYCLES clocks (the hold capacitor
//            follows vin), then 0 (vin is frozen)
//   8 TRIALS, bit 7 down to bit 0:
//            set the bit in the DAC code, wait SETTLE_CYCLES for the DAC and
//            comparator, keep the bit if adc_cmp = 1 (vin >= DAC voltage)
//   DONE   : result <= code, done = 1 for one clock, start again
// One conversion = SAMPLE_CYCLES + 8 x SETTLE_CYCLES + 1 clocks.
// adc_cmp comes from outside the chip, so it passes a 2-flip-flop
// synchroniser first (SETTLE_CYCLES must be at least 3).
// ============================================================================
module adc_sar #(
    parameter SAMPLE_CYCLES = 4,
    parameter SETTLE_CYCLES = 4
) (
    input  wire       clk,
    input  wire       rst_n,
    output reg  [7:0] dac,          // DAC code to the analog part
    output reg        sample,       // 1 = sample & hold is tracking vin
    input  wire       cmp,          // comparator: 1 = vin >= DAC voltage
    output reg        done,         // 1-clock pulse: a new result
    output reg  [7:0] result
);

    localparam S_SAMPLE = 2'd0, S_TRIAL = 2'd1, S_DONE = 2'd2;

    reg [1:0] state;
    reg [2:0] bit_n;                // bit being tried: 7 .. 0
    reg [3:0] count;                // clocks spent in this phase

    // ---------------- synchroniser for the comparator output ----------------
    reg [1:0] cmp_sync;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) cmp_sync <= 2'b00;
        else        cmp_sync <= {cmp_sync[0], cmp};
    end
    wire cmp_s = cmp_sync[1];

    wire [7:0] one_hot = 8'h01 << bit_n;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state  <= S_SAMPLE;
            bit_n  <= 3'd7;
            count  <= 4'd0;
            dac    <= 8'h00;
            sample <= 1'b1;
            done   <= 1'b0;
            result <= 8'h00;
        end else begin
            done <= 1'b0;
            case (state)
                S_SAMPLE: begin
                    if (count == SAMPLE_CYCLES - 1) begin
                        sample <= 1'b0;             // hold vin
                        bit_n  <= 3'd7;
                        dac    <= 8'h80;            // first trial: the MSB
                        count  <= 4'd0;
                        state  <= S_TRIAL;
                    end else begin
                        count  <= count + 4'd1;
                    end
                end
                S_TRIAL: begin
                    if (count == SETTLE_CYCLES - 1) begin
                        count <= 4'd0;
                        // keep the bit if vin >= DAC, else clear it
                        if (bit_n == 3'd0) begin
                            result <= cmp_s ? dac : (dac & ~one_hot);
                            state  <= S_DONE;
                        end else begin
                            dac   <= (cmp_s ? dac : (dac & ~one_hot)) | (one_hot >> 1);
                            bit_n <= bit_n - 3'd1;
                        end
                    end else begin
                        count <= count + 4'd1;
                    end
                end
                default: begin                      // S_DONE
                    done   <= 1'b1;
                    sample <= 1'b1;                 // track vin again
                    dac    <= 8'h00;
                    state  <= S_SAMPLE;
                end
            endcase
        end
    end

endmodule
