`timescale 1ns/1ps
// ============================================================================
// uart_rx.v  -  UART receiver, 8N1, samples each bit in its middle
// ----------------------------------------------------------------------------
// Same interface and behaviour as the P4 version. rx goes through a 2-flip-flop synchronizer; done pulses
// for one cycle when a byte with a valid stop bit has arrived in data.
// ============================================================================
module uart_rx #(
    parameter CLKS_PER_BIT = 868            // 100 MHz / 115200 baud
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       rx,
    output reg  [7:0] data,
    output reg        done
);
    localparam S_IDLE = 2'd0, S_START = 2'd1, S_DATA = 2'd2, S_STOP = 2'd3;
    reg [1:0]  state;
    reg [15:0] cnt;
    reg [2:0]  bit_idx;
    reg        rx_s1, rx_s;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin rx_s1 <= 1'b1; rx_s <= 1'b1; end
        else begin rx_s1 <= rx; rx_s <= rx_s1; end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE; cnt <= 16'd0; bit_idx <= 3'd0; data <= 8'h00; done <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                S_IDLE: begin
                    cnt <= 16'd0;
                    if (!rx_s) state <= S_START;
                end
                S_START: begin                           // wait half a bit, check start
                    if (cnt == (CLKS_PER_BIT/2) - 1) begin
                        cnt <= 16'd0;
                        if (!rx_s) begin bit_idx <= 3'd0; state <= S_DATA; end
                        else state <= S_IDLE;            // glitch, not a start bit
                    end else cnt <= cnt + 16'd1;
                end
                S_DATA: begin
                    if (cnt == CLKS_PER_BIT - 1) begin
                        cnt <= 16'd0;
                        data[bit_idx] <= rx_s;
                        if (bit_idx == 3'd7) state <= S_STOP;
                        else bit_idx <= bit_idx + 3'd1;
                    end else cnt <= cnt + 16'd1;
                end
                S_STOP: begin
                    if (cnt == CLKS_PER_BIT - 1) begin
                        cnt   <= 16'd0;
                        done  <= rx_s;                   // valid stop bit
                        state <= S_IDLE;
                    end else cnt <= cnt + 16'd1;
                end
            endcase
        end
    end
endmodule
