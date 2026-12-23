`timescale 1ns/1ps
// ============================================================================
// gp_timer.v  -  the P3 16-bit general-purpose timer (PWM + input capture)
// ----------------------------------------------------------------------------
// Same register map as the P3 Mini SoC (Timer0), offsets 0x0 - 0xA:
//   0x0 CTRL    bit0 EN       1 = count
//               bit1 PWM_EN   1 = drive pwm_out
//               bit2 CAP_EDGE 0 = capture on rising edge, 1 = falling edge
//               bit3 CAP_EN   1 = capture enabled
//               bit4 OVF_IE   bit5 CMP_IE   bit6 CAP_IE   (interrupt enables)
//               bit7 CLR      write 1 = clear counter and prescaler (reads 0)
//   0x1 PSC     bits 3:0, the counter ticks at clk / 2^PSC
//   0x2 CNT_LO  0x3 CNT_HI    counter          (read / write)
//   0x4 TOP_LO  0x5 TOP_HI    counts 0 .. TOP, then wraps to 0  (reset 0xFFFF)
//   0x6 CMP_LO  0x7 CMP_HI    compare value
//   0x8 CAP_LO  0x9 CAP_HI    captured counter value (read only)
//   0xA STATUS  bit0 OVF  bit1 CMP  bit2 CAP   (write 1 to clear = W1C)
// 16-bit registers through an 8-bit port:
//   write LO first (it is held in wr_tmp), then HI: the HI write loads all
//   16 bits at once.  Read LO first: reading CNT_LO / CAP_LO also saves the
//   HI byte in rd_tmp, and reading CNT_HI / CAP_HI returns that saved byte,
//   so LO and HI always belong to the same moment.
// pwm_out = 1 while CNT < CMP   ->   duty = CMP / (TOP + 1)
// irq     = OR of (flag AND its enable)
// ============================================================================
module gp_timer (
    input  wire       clk,
    input  wire       rst_n,
    // 8-bit register port
    input  wire       wr,
    input  wire       rd,
    input  wire [3:0] addr,
    input  wire [7:0] wdata,
    output reg  [7:0] rdata,
    // pins
    input  wire       cap_in,
    output reg        pwm_out,
    output wire       irq
);

    localparam A_CTRL = 4'h0, A_PSC = 4'h1, A_CNTL = 4'h2, A_CNTH = 4'h3,
               A_TOPL = 4'h4, A_TOPH = 4'h5, A_CMPL = 4'h6, A_CMPH = 4'h7,
               A_CAPL = 4'h8, A_CAPH = 4'h9, A_STAT = 4'hA;

    reg  [6:0]  ctrl;                 // CTRL bits 6:0 (bit 7 CLR is a pulse)
    reg  [3:0]  psc;
    reg  [15:0] cnt, top, cmp, cap;
    reg  [14:0] pcnt;                 // prescaler counter
    reg  [7:0]  wr_tmp, rd_tmp;
    reg         f_ovf, f_cmp, f_cap;  // STATUS flags

    wire en       = ctrl[0];
    wire pwm_en   = ctrl[1];
    wire cap_edge = ctrl[2];
    wire cap_en   = ctrl[3];

    reg  clr;                         // CTRL bit 7 was written: clear now

    // ---------------- prescaler: one tick every 2^PSC clocks ----------------
    // pmax and tick come from flip-flops, so the counter logic starts each
    // clock from clean register outputs (short paths at 100 MHz).
    reg  [14:0] pmax;                 // 2^PSC - 1
    reg         tick;                 // 1 for one clock every 2^PSC clocks
    wire        pwrap = (pcnt == pmax);

    // ---------------- capture input: synchronise, then find the edge ----------------
    reg [2:0] cap_sync;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) cap_sync <= 3'b000;
        else        cap_sync <= {cap_sync[1:0], cap_in};
    end
    wire rise    = (cap_sync[2:1] == 2'b01);
    wire fall    = (cap_sync[2:1] == 2'b10);
    wire cap_hit = cap_en && (cap_edge ? fall : rise);

    // ---------------- events this cycle ----------------
    wire ev_ovf = tick && (cnt == top);
    wire ev_cmp = tick && (cnt == cmp);

    // ---------------- registers ----------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ctrl <= 7'h00;   psc <= 4'h0;
            cnt  <= 16'h0;   top <= 16'hFFFF;  cmp <= 16'h0;  cap <= 16'h0;
            pcnt <= 15'h0;   wr_tmp <= 8'h0;   rd_tmp <= 8'h0;
            pmax <= 15'h0;   tick <= 1'b0;     clr <= 1'b0;
            f_ovf <= 1'b0;   f_cmp <= 1'b0;    f_cap <= 1'b0;
        end else begin
            // ---- prescaler and counter ----
            clr  <= wr && (addr == A_CTRL) && wdata[7];   // acts one clock later
            pmax <= (15'd1 << psc) - 15'd1;
            tick <= en && !clr && pwrap;
            if (clr) begin
                pcnt <= 15'h0;
                cnt  <= 16'h0;
            end else if (en) begin
                pcnt <= pwrap ? 15'h0 : pcnt + 15'd1;
                if (tick) cnt <= (cnt == top) ? 16'h0 : cnt + 16'd1;
            end

            // ---- capture ----
            if (cap_hit) cap <= cnt;

            // ---- flags: an event sets, writing 1 to STATUS clears (event wins) ----
            if (ev_ovf)       f_ovf <= 1'b1;
            else if (wr && (addr == A_STAT) && wdata[0]) f_ovf <= 1'b0;
            if (ev_cmp)       f_cmp <= 1'b1;
            else if (wr && (addr == A_STAT) && wdata[1]) f_cmp <= 1'b0;
            if (cap_hit)      f_cap <= 1'b1;
            else if (wr && (addr == A_STAT) && wdata[2]) f_cap <= 1'b0;

            // ---- register writes from the CPU ----
            if (wr) begin
                case (addr)
                    A_CTRL: ctrl   <= wdata[6:0];
                    A_PSC:  psc    <= wdata[3:0];
                    A_CNTL, A_TOPL, A_CMPL: wr_tmp <= wdata;      // LO: hold it
                    A_CNTH: cnt    <= {wdata, wr_tmp};            // HI: load 16 bits
                    A_TOPH: top    <= {wdata, wr_tmp};
                    A_CMPH: cmp    <= {wdata, wr_tmp};
                    default: ;                                    // CAP, STATUS: read only / W1C
                endcase
            end

            // ---- read LO -> save HI of the same moment ----
            if (rd && (addr == A_CNTL)) rd_tmp <= cnt[15:8];
            if (rd && (addr == A_CAPL)) rd_tmp <= cap[15:8];
        end
    end

    // ---------------- PWM output (from a flip-flop: no glitches) ----------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) pwm_out <= 1'b0;
        else        pwm_out <= en && pwm_en && (cnt < cmp);
    end

    // ---------------- interrupt ----------------
    assign irq = (f_ovf && ctrl[4]) || (f_cmp && ctrl[5]) || (f_cap && ctrl[6]);

    // ---------------- read data ----------------
    always @(*) begin
        case (addr)
            A_CTRL: rdata = {1'b0, ctrl};
            A_PSC:  rdata = {4'h0, psc};
            A_CNTL: rdata = cnt[7:0];
            A_CNTH: rdata = rd_tmp;
            A_TOPL: rdata = top[7:0];
            A_TOPH: rdata = top[15:8];
            A_CMPL: rdata = cmp[7:0];
            A_CMPH: rdata = cmp[15:8];
            A_CAPL: rdata = cap[7:0];
            A_CAPH: rdata = rd_tmp;
            A_STAT: rdata = {5'h00, f_cap, f_cmp, f_ovf};
            default: rdata = 8'h00;
        endcase
    end

endmodule
