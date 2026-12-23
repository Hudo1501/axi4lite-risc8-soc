`timescale 1ns/1ps
// ============================================================================
// prog_rom.v  -  P5 program ROM for the RISC8 pipeline (256 x 16 bits)
// ----------------------------------------------------------------------------
// Same instruction set as P4. Every LD / ST now becomes an AXI4-Lite
// transfer; the address decides which slave answers:
//   0x00-0x0F RAM   0x10 ADC_DATA  0x11 ADC_MVH  0x12 ADC_MVL  0x13 ADC_STAT
//   0x30 CTRL  0x31 PSC  0x34/35 TOP  0x36/37 CMP  0x3A STATUS  (P3 timer)
//   0xE0 GPIO   0xF0 UART TX   0xF4 UART status   0xF8 UART RX   (via APB)
// What the program does:
//   1. prints "OK\r\n"
//   2. sets the timer: TOP = 255, CMP = 64 (25 % PWM), PSC = 1, capture on
//   3. forever: waits for the timer overflow flag and clears it;
//      a byte received on the UART becomes the new PWM compare value;
//      reads the ADC, stores the code in RAM, shows it on gpio_out and
//      prints the voltage, e.g. "625mV\r\n"
// No NOPs are needed: the pipeline handles the hazards itself.
//
// Instruction bits:
//   [15:12] opcode | [11:9] rd | [8:6] rs1 | [5:3] rs2   (ADD .. SHR, LD, ST)
//   [15:12] opcode | [11:9] rd | [7:0] value or address  (LDI, ADDI, branches)
//   LD rd,[rs1] reads memory at the address in rs1; ST writes rd to [rs1].
// Opcodes:
//   1 ADD  2 SUB  3 AND  4 OR  5 XOR  6 SHL  7 SHR  8 LDI   9 ADDI
//   A LD   B ST   C BEQZ (branch if rd == 0)  D BNEZ (if rd != 0)  E JMP  F HALT
// ============================================================================
module prog_rom (
    input  wire [7:0]  addr,
    output reg  [15:0] data
);

    always @(*) begin
        case (addr)

            // ---- Part 1: addresses and a mask that stay in registers ----
            8'h00: data = 16'h8EF0;   // r7 = 0xF0   (UART TX data)
            8'h01: data = 16'h8CF4;   // r6 = 0xF4   (UART status)
            8'h02: data = 16'h8601;   // r3 = 1      (mask for bit 0)
            // ---- Part 2: boot message "OK\r\n" ----
            8'h03: data = 16'h884F;   // r4 = 0x4F = 'O'
            8'h04: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h05: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h06: data = 16'hD404;   // if r2 != 0 go to 0x04   (UART busy: wait)
            8'h07: data = 16'hB9C0;   // send r4 to UART TX   ('O')
            8'h08: data = 16'h884B;   // r4 = 0x4B = 'K'
            8'h09: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h0A: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h0B: data = 16'hD409;   // if r2 != 0 go to 0x09   (UART busy: wait)
            8'h0C: data = 16'hB9C0;   // send r4 to UART TX   ('K')
            8'h0D: data = 16'h880D;   // r4 = 0x0D = carriage return
            8'h0E: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h0F: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h10: data = 16'hD40E;   // if r2 != 0 go to 0x0E   (UART busy: wait)
            8'h11: data = 16'hB9C0;   // send r4 to UART TX   (carriage return)
            8'h12: data = 16'h880A;   // r4 = 0x0A = new line
            8'h13: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h14: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h15: data = 16'hD413;   // if r2 != 0 go to 0x13   (UART busy: wait)
            8'h16: data = 16'hB9C0;   // send r4 to UART TX   (new line)
            // ---- Part 3: timer set-up (P3 timer at 0x30): PWM 25 %, capture on ----
            8'h17: data = 16'h8234;   // r1 = 0x34   (TOP_LO)
            8'h18: data = 16'h84FF;   // r2 = 0xFF
            8'h19: data = 16'hB440;   // TOP_LO = 0xFF   (held until TOP_HI is written)
            8'h1A: data = 16'h9201;   // r1 = 0x35   (TOP_HI)
            8'h1B: data = 16'hB040;   // TOP_HI = 0    -> TOP = 0x00FF: counts 0 .. 255
            8'h1C: data = 16'h9201;   // r1 = 0x36   (CMP_LO)
            8'h1D: data = 16'h8440;   // r2 = 0x40
            8'h1E: data = 16'hB440;   // CMP_LO = 0x40
            8'h1F: data = 16'h9201;   // r1 = 0x37   (CMP_HI)
            8'h20: data = 16'hB040;   // CMP_HI = 0    -> CMP = 64: duty = 64 / 256 = 25 %
            8'h21: data = 16'h8231;   // r1 = 0x31   (PSC)
            8'h22: data = 16'hB640;   // PSC = 1      -> one tick every 2 clocks
            8'h23: data = 16'h8230;   // r1 = 0x30   (CTRL)
            8'h24: data = 16'h844B;   // r2 = 0x4B = EN | PWM_EN | CAP_EN | CAP_IE
            8'h25: data = 16'hB440;   // CTRL = 0x4B  -> the timer starts
            // ---- Part 4: main loop ----
            // 4a. wait for the timer overflow flag, then clear it (write 1 = W1C)
            8'h26: data = 16'h823A;   // r1 = 0x3A   (timer STATUS)            <- MAIN LOOP
            8'h27: data = 16'hA440;   // r2 = STATUS                           <- wait here
            8'h28: data = 16'h3498;   // r2 = r2 & r3   (keep only OVF)
            8'h29: data = 16'hC427;   // if r2 == 0 go to 0x27   (no overflow yet)
            8'h2A: data = 16'hB640;   // STATUS = 1   -> clears OVF
            // 4b. if a byte came in on the UART, it becomes the new PWM compare value
            8'h2B: data = 16'hA580;   // r2 = UART status
            8'h2C: data = 16'h8802;   // r4 = 2      (mask for rx_valid)
            8'h2D: data = 16'h34A0;   // r2 = r2 & r4
            8'h2E: data = 16'hC435;   // if r2 == 0 go to 0x35   (nothing received)
            8'h2F: data = 16'h82F8;   // r1 = 0xF8   (UART RX data)
            8'h30: data = 16'hA840;   // r4 = received byte   (reading it clears rx_valid)
            8'h31: data = 16'h8236;   // r1 = 0x36   (CMP_LO)
            8'h32: data = 16'hB840;   // CMP_LO = byte
            8'h33: data = 16'h9201;   // r1 = 0x37   (CMP_HI)
            8'h34: data = 16'hB040;   // CMP_HI = 0   -> duty = byte / 256
            // 4c. wait for a new ADC result, keep it in RAM, show it on the GPIO pins
            8'h35: data = 16'h8213;   // r1 = 0x13   (ADC_STAT)
            8'h36: data = 16'hA440;   // r2 = ADC_STAT                         <- wait here
            8'h37: data = 16'h3498;   // r2 = r2 & r3   (keep only bit 0 = new result)
            8'h38: data = 16'hC436;   // if r2 == 0 go to 0x36
            8'h39: data = 16'h8210;   // r1 = 0x10   (ADC_DATA)
            8'h3A: data = 16'hAA40;   // r5 = ADC_DATA   (also freezes the digits)
            8'h3B: data = 16'h8205;   // r1 = 0x05   (a RAM address: byte lane 1 of word 1)
            8'h3C: data = 16'hBA40;   // RAM[5] = r5
            8'h3D: data = 16'hA840;   // r4 = RAM[5]   (read it back)
            8'h3E: data = 16'h82E0;   // r1 = 0xE0   (GPIO)
            8'h3F: data = 16'hB840;   // GPIO = r4   (the LEDs show the ADC code)
            // 4d. print the voltage in millivolts, e.g. "625mV\r\n"
            8'h40: data = 16'h8211;   // r1 = 0x11   (ADC_MVH)
            8'h41: data = 16'hA840;   // r4 = hundreds digit
            8'h42: data = 16'h9830;   // r4 = r4 + 0x30   (digit -> ASCII '0'..'9')
            8'h43: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h44: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h45: data = 16'hD443;   // if r2 != 0 go to 0x43   (UART busy: wait)
            8'h46: data = 16'hB9C0;   // send r4 to UART TX   (hundreds)
            8'h47: data = 16'h8212;   // r1 = 0x12   (ADC_MVL)
            8'h48: data = 16'hAA40;   // r5 = tens (bits 7:4) and ones (bits 3:0)
            8'h49: data = 16'h7940;   // r4 = r5 >> 1
            8'h4A: data = 16'h7900;   // r4 = r4 >> 1
            8'h4B: data = 16'h7900;   // r4 = r4 >> 1
            8'h4C: data = 16'h7900;   // r4 = r4 >> 1   (now the tens digit)
            8'h4D: data = 16'h9830;   // r4 = r4 + 0x30
            8'h4E: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h4F: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h50: data = 16'hD44E;   // if r2 != 0 go to 0x4E   (UART busy: wait)
            8'h51: data = 16'hB9C0;   // send r4 to UART TX   (tens)
            8'h52: data = 16'h840F;   // r2 = 0x0F
            8'h53: data = 16'h3950;   // r4 = r5 & 0x0F   (the ones digit)
            8'h54: data = 16'h9830;   // r4 = r4 + 0x30
            8'h55: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h56: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h57: data = 16'hD455;   // if r2 != 0 go to 0x55   (UART busy: wait)
            8'h58: data = 16'hB9C0;   // send r4 to UART TX   (ones)
            8'h59: data = 16'h886D;   // r4 = 0x6D = 'm'
            8'h5A: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h5B: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h5C: data = 16'hD45A;   // if r2 != 0 go to 0x5A   (UART busy: wait)
            8'h5D: data = 16'hB9C0;   // send r4 to UART TX   ('m')
            8'h5E: data = 16'h8856;   // r4 = 0x56 = 'V'
            8'h5F: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h60: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h61: data = 16'hD45F;   // if r2 != 0 go to 0x5F   (UART busy: wait)
            8'h62: data = 16'hB9C0;   // send r4 to UART TX   ('V')
            8'h63: data = 16'h880D;   // r4 = 0x0D = carriage return
            8'h64: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h65: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h66: data = 16'hD464;   // if r2 != 0 go to 0x64   (UART busy: wait)
            8'h67: data = 16'hB9C0;   // send r4 to UART TX   (carriage return)
            8'h68: data = 16'h880A;   // r4 = 0x0A = new line
            8'h69: data = 16'hA580;   // r2 = UART status            <- wait here
            8'h6A: data = 16'h3498;   // r2 = r2 & r3   (keep only tx_busy)
            8'h6B: data = 16'hD469;   // if r2 != 0 go to 0x69   (UART busy: wait)
            8'h6C: data = 16'hB9C0;   // send r4 to UART TX   (new line)
            8'h6D: data = 16'hE026;   // go to 0x26   (MAIN LOOP)

            default: data = 16'h0000;   // empty address: NOP (do nothing)
        endcase
    end

endmodule
