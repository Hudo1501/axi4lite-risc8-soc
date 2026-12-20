`timescale 1ns/1ps
// ============================================================================
// risc8_pipe.v  -  RISC8 CPU, five-stage pipeline: IF ID EX MEM WB
// ----------------------------------------------------------------------------
// Same 16-bit instruction set as the P4 core (risc8_core.v), so the same kind
// of program runs on it. One instruction can finish every clock cycle.
//
//   IF  : PC -> program ROM                         (register: IF/ID)
//   ID  : decode, read the register file            (register: ID/EX)
//   EX  : forward operands, ALU, branch decision    (register: EX/MEM)
//   MEM : LD / ST over the AXI4-Lite bus            (register: MEM/WB)
//   WB  : write the register file
//
// Hazards handled in hardware (the program needs no NOPs):
//   * data hazard   : forwarding EX/MEM -> EX and MEM/WB -> EX, plus a
//                     write-through bypass MEM/WB -> ID
//   * load-use      : 1-cycle stall (bubble into EX)
//   * branch / JMP  : decided in EX; if taken, IF/ID and ID/EX are flushed
//                     (2-cycle penalty)
//   * bus wait      : while a LD/ST in MEM waits for the bus, the whole
//                     pipeline freezes
// Experiment switch: `define NO_FORWARDING turns forwarding off;
// the hazard unit then stalls until the value is in the register file.
// ============================================================================
module risc8_pipe (
    input  wire        clk,
    input  wire        rst_n,
    // instruction ROM
    output wire [7:0]  pc_out,
    input  wire [15:0] instr_in,
    // data port (to axil_master)
    output wire        dreq,       // MEM stage holds a LD or ST
    output wire        dwe,        // 1 = ST, 0 = LD
    output wire [7:0]  daddr,
    output wire [7:0]  dwdata,
    input  wire        ddone,      // bus transfer finished this cycle
    input  wire [7:0]  drdata,     // load data, valid when ddone = 1
    // status
    output wire        retire,     // one instruction left WB this cycle
    output wire        halted
);

    localparam OP_NOP  = 4'h0, OP_ADD  = 4'h1, OP_XOR  = 4'h5, OP_SHL  = 4'h6,
               OP_SHR  = 4'h7, OP_LDI  = 4'h8, OP_ADDI = 4'h9, OP_LD   = 4'hA,
               OP_ST   = 4'hB, OP_BEQZ = 4'hC, OP_BNEZ = 4'hD, OP_JMP  = 4'hE,
               OP_HALT = 4'hF;

    // =========================================================== IF stage
    reg  [7:0]  pc;
    reg         halt_seen;            // HALT reached EX: stop fetching
    reg  [15:0] fd_instr;             // IF/ID register
    reg         fd_valid;

    // =========================================================== ID stage
    wire [3:0] id_op  = fd_instr[15:12];
    wire [2:0] id_rd  = fd_instr[11:9];
    wire [2:0] id_rs1 = fd_instr[8:6];
    wire [2:0] id_rs2 = fd_instr[5:3];
    wire [7:0] id_imm = fd_instr[7:0];

    wire id_rtype = (id_op >= OP_ADD) && (id_op <= OP_SHR);
    // operand A register: rs1, or rd for ADDI     (ALU input A, LD/ST address)
    wire [2:0] id_srca = (id_op == OP_ADDI) ? id_rd : id_rs1;
    wire       id_usea = id_rtype || (id_op == OP_ADDI) || (id_op == OP_LD) || (id_op == OP_ST);
    // operand B register: rs2 for ADD..XOR, rd for ST/BEQZ/BNEZ
    wire [2:0] id_srcb = id_rtype ? id_rs2 : id_rd;
    wire       id_useb = ((id_op >= OP_ADD) && (id_op <= OP_XOR)) || (id_op == OP_ST) ||
                         (id_op == OP_BEQZ) || (id_op == OP_BNEZ);
    wire       id_bimm = (id_op == OP_LDI) || (id_op == OP_ADDI);   // B = imm
    wire       id_we   = (id_op >= OP_ADD) && (id_op <= OP_LD) && (id_rd != 3'd0);

    wire [7:0] rf_a, rf_b;

    // =========================================================== ID/EX
    reg        de_valid;
    reg  [3:0] de_op;
    reg  [2:0] de_rd;
    reg        de_we;
    reg  [1:0] de_fwd_a, de_fwd_b;    // forwarding select, decided in ID
    reg  [7:0] de_a, de_b, de_imm;

    // =========================================================== EX/MEM
    reg        em_valid;
    reg  [3:0] em_op;
    reg  [2:0] em_rd;
    reg        em_we;
    reg  [7:0] em_res, em_addr, em_sdata;

    // =========================================================== MEM/WB
    reg        mw_valid;
    reg  [2:0] mw_rd;
    reg        mw_we;
    reg  [7:0] mw_res;

    // ---------------- register file (written in WB, read in ID) ----------------
    regfile u_regfile (
        .clk     (clk),
        .rst_n   (rst_n),
        .we      (mw_valid && mw_we),
        .waddr   (mw_rd),
        .wdata   (mw_res),
        .raddr_a (id_srca),
        .rdata_a (rf_a),
        .raddr_b (id_srcb),
        .rdata_b (rf_b)
    );

    // write-through bypass: a value written in WB this cycle is read in ID now
    wire [7:0] id_a = (mw_valid && mw_we && (mw_rd == id_srca)) ? mw_res : rf_a;
    wire [7:0] id_b = id_bimm ? id_imm :
                      (mw_valid && mw_we && (mw_rd == id_srcb)) ? mw_res : rf_b;

    // forwarding select, decided here in ID and stored in ID/EX, so the EX
    // stage only has to pick a value (a short path). When this instruction
    // moves to EX, the one now in EX moves to MEM and the one now in MEM to WB:
    //   2 = take the result from EX/MEM   (producer is in EX now; never a LD,
    //                                      the load-use stall covers that)
    //   1 = take the result from MEM/WB   (producer is in MEM now)
    //   0 = no forwarding, use the value read in ID
`ifdef NO_FORWARDING
    wire [1:0] id_fwd_a = 2'd0;
    wire [1:0] id_fwd_b = 2'd0;
`else
    wire [1:0] id_fwd_a = (id_usea && de_valid && de_we && (de_rd == id_srca)) ? 2'd2 :
                          (id_usea && em_valid && em_we && (em_rd == id_srca)) ? 2'd1 : 2'd0;
    wire [1:0] id_fwd_b = (id_useb && de_valid && de_we && (de_rd == id_srcb)) ? 2'd2 :
                          (id_useb && em_valid && em_we && (em_rd == id_srcb)) ? 2'd1 : 2'd0;
`endif

    // =========================================================== EX stage
    wire [7:0] ex_a = (de_fwd_a == 2'd2) ? em_res : (de_fwd_a == 2'd1) ? mw_res : de_a;
    wire [7:0] ex_b = (de_fwd_b == 2'd2) ? em_res : (de_fwd_b == 2'd1) ? mw_res : de_b;

    wire [7:0] alu_y;
    alu u_alu (
        .op (de_op),
        .a  (ex_a),
        .b  (ex_b),
        .y  (alu_y)
    );

    // Is the branch register zero? Each possible source is tested on its own,
    // straight from a pipeline register, and the forwarding select only picks
    // one of three ready-made answers. This keeps the branch decision short
    // (it is the slowest path of the CPU).
    wire ex_b_zero = (de_fwd_b == 2'd2) ? (em_res == 8'h00) :
                     (de_fwd_b == 2'd1) ? (mw_res == 8'h00) : (de_b == 8'h00);
    wire ex_take   = de_valid && ((de_op == OP_JMP) ||
                                  ((de_op == OP_BEQZ) &&  ex_b_zero) ||
                                  ((de_op == OP_BNEZ) && !ex_b_zero));
    wire ex_halt   = de_valid && (de_op == OP_HALT);

    // =========================================================== MEM stage
    wire em_mem = em_valid && ((em_op == OP_LD) || (em_op == OP_ST));
    assign dreq   = em_mem;
    assign dwe    = (em_op == OP_ST);
    assign daddr  = em_addr;
    assign dwdata = em_sdata;
    wire [7:0] mem_res = (em_op == OP_LD) ? drdata : em_res;

    // =========================================================== hazard unit
    wire freeze = em_mem && !ddone;        // bus busy: hold every stage

    wire ld_use = de_valid && (de_op == OP_LD) && de_we &&
                  ((id_usea && (id_srca == de_rd)) || (id_useb && (id_srcb == de_rd)));
`ifdef NO_FORWARDING
    // no forwarding: wait until the producer has reached WB (then the bypass
    // into ID delivers the value)
    wire raw_ex  = de_valid && de_we &&
                   ((id_usea && (id_srca == de_rd)) || (id_useb && (id_srcb == de_rd)));
    wire raw_mem = em_valid && em_we &&
                   ((id_usea && (id_srca == em_rd)) || (id_useb && (id_srcb == em_rd)));
    wire stall_id = fd_valid && (raw_ex || raw_mem);
`else
    wire stall_id = fd_valid && ld_use;
`endif

    // =========================================================== pipeline registers
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc        <= 8'h00;
            halt_seen <= 1'b0;
            fd_instr  <= 16'h0000;  fd_valid <= 1'b0;
            de_valid  <= 1'b0;  de_op <= OP_NOP;  de_rd <= 3'd0;  de_we <= 1'b0;
            de_fwd_a  <= 2'd0;  de_fwd_b <= 2'd0;  de_a <= 8'h00;  de_b <= 8'h00;  de_imm <= 8'h00;
            em_valid  <= 1'b0;  em_op <= OP_NOP;  em_rd <= 3'd0;  em_we <= 1'b0;
            em_res    <= 8'h00; em_addr <= 8'h00; em_sdata <= 8'h00;
            mw_valid  <= 1'b0;  mw_rd <= 3'd0;   mw_we <= 1'b0;  mw_res <= 8'h00;
        end else if (!freeze) begin
            // ---- MEM -> WB ----
            mw_valid <= em_valid;
            mw_rd    <= em_rd;
            mw_we    <= em_we;
            mw_res   <= mem_res;
            // ---- EX -> MEM ----
            em_valid <= de_valid;
            em_op    <= de_op;
            em_rd    <= de_rd;
            em_we    <= de_we;
            em_res   <= alu_y;
            em_addr  <= ex_a;                  // LD/ST address = rs1
            em_sdata <= ex_b;                  // ST data       = rd
            // ---- ID -> EX ----
            // The data fields simply follow ID. Only the control bits
            // (valid, op, we) are cleared to make a bubble, so the late
            // branch decision ex_take reaches just a few flip-flops.
            de_rd    <= id_rd;
            de_fwd_a <= id_fwd_a;
            de_fwd_b <= id_fwd_b;
            de_a     <= id_a;
            de_b     <= id_b;
            de_imm   <= id_imm;
            if (ex_take || ex_halt || stall_id) begin
                de_valid <= 1'b0;              // bubble (flush or stall)
                de_op    <= OP_NOP;
                de_we    <= 1'b0;
            end else begin
                de_valid <= fd_valid;
                de_op    <= fd_valid ? id_op : OP_NOP;
                de_we    <= fd_valid && id_we;
            end
            // ---- IF -> ID, and the PC ----
            if (!stall_id)
                fd_instr <= instr_in;          // (ignored when fd_valid = 0)
            if (ex_halt) begin
                halt_seen <= 1'b1;
                fd_valid  <= 1'b0;
            end else if (ex_take) begin
                pc       <= de_imm;            // branch target
                fd_valid <= 1'b0;              // flush the wrong-path fetch
            end else if (!stall_id && !halt_seen) begin
                fd_valid <= 1'b1;
                pc       <= pc + 8'd1;
            end else if (halt_seen) begin
                fd_valid <= 1'b0;
            end
        end
    end

    assign pc_out = pc;
    assign retire = mw_valid && !freeze;
    assign halted = halt_seen;

endmodule
