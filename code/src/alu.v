`timescale 1ns/1ps
// ============================================================================
// alu.v  -  8-bit ALU of the RISC8 CPU (used by risc8_pipe.v)
// ----------------------------------------------------------------------------
// Same interface and operations as the P4 ALU (the instruction set is unchanged).
//   op 1 ADD  y = a + b        op 5 XOR  y = a ^ b
//   op 2 SUB  y = a - b        op 6 SHL  y = a << 1
//   op 3 AND  y = a & b        op 7 SHR  y = a >> 1
//   op 4 OR   y = a | b        op 8 LDI  y = b        (b = imm8)
//                              op 9 ADDI y = a + b    (a = rd, b = imm8)
// Any other op (NOP, LD, ST, branches, HALT) gives y = 0.
// ============================================================================
module alu (
    input  wire [3:0] op,
    input  wire [7:0] a,
    input  wire [7:0] b,
    output reg  [7:0] y
);
    always @(*) begin
        case (op)
            4'h1:    y = a + b;
            4'h2:    y = a - b;
            4'h3:    y = a & b;
            4'h4:    y = a | b;
            4'h5:    y = a ^ b;
            4'h6:    y = {a[6:0], 1'b0};
            4'h7:    y = {1'b0, a[7:1]};
            4'h8:    y = b;
            4'h9:    y = a + b;
            default: y = 8'h00;
        endcase
    end
endmodule
