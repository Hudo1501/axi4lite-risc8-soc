`timescale 1ns/1ps
// ============================================================================
// uart_tx.v  -  UART transmitter, 8N1 (1 start bit, 8 data bits LSB first, 1 stop)
// ----------------------------------------------------------------------------
// Same interface and behaviour as the P4 version. A one-cycle pulse on start latches data and sends it;
// busy stays high until the stop bit is done. Line idles high.
// ============================================================================
module uart_tx #(
    parameter CLKS_PER_BIT = 868            // 100 MHz / 115200 baud
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       start,
    input  wire [7:0] data,
    output reg        tx,
    output wire       busy
);
    localparam S_IDLE = 2'd0, S_START = 2'd1, S_DATA = 2'd2, S_STOP = 2'd3;
    reg [1:0]  state;
    reg [15:0] cnt;
    reg [2:0]  bit_idx;
    reg [7:0]  shreg;

    assign busy = (state != S_IDLE);
    wire bit_end = (cnt == CLKS_PER_BIT - 1);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE; cnt <= 16'd0; bit_idx <= 3'd0; shreg <= 8'h00; tx <= 1'b1;
        end else begin
            case (state)
                S_IDLE: begin
                    tx  <= 1'b1;
                    cnt <= 16'd0;
                    if (start) begin
                        shreg <= data;
                        state <= S_START;
                        tx    <= 1'b0;
                    end
                end
                S_START: begin
                    tx <= 1'b0;
                    if (bit_end) begin
                        cnt <= 16'd0; bit_idx <= 3'd0; state <= S_DATA; tx <= shreg[0];
                    end else cnt <= cnt + 16'd1;
                end
                S_DATA: begin
                    tx <= shreg[bit_idx];
                    if (bit_end) begin
                        cnt <= 16'd0;
                        if (bit_idx == 3'd7) begin state <= S_STOP; tx <= 1'b1; end
                        else begin bit_idx <= bit_idx + 3'd1; tx <= shreg[bit_idx + 3'd1]; end
                    end else cnt <= cnt + 16'd1;
                end
                S_STOP: begin
                    tx <= 1'b1;
                    if (bit_end) begin cnt <= 16'd0; state <= S_IDLE; end
                    else cnt <= cnt + 16'd1;
                end
            endcase
        end
    end
endmodule
