# AXI4-Lite RISC8 SoC: RTL to GDSII on Sky130

> A small but complete system-on-chip: a **5-stage pipelined RISC8 CPU** talks to its memory and peripherals over an **AMBA AXI4-Lite** bus, with slow peripherals behind an **AXI4-Lite → APB bridge**. The design is simulated, protocol-checked, synthesized, timing-analyzed and taken to a signed-off layout in **SkyWater Sky130** with LibreLane / OpenROAD.

| | |
|---|---|
| **CPU** | RISC8, 8-bit, 5-stage pipeline IF · ID · EX · MEM · WB with forwarding, load-use stall, branch flush and bus freeze |
| **Main bus** | AMBA AXI4-Lite, 1 master → interconnect → 4 slaves + a default slave (DECERR) |
| **Peripheral bus** | AMBA APB (AXI4-Lite → APB bridge) for the UART and GPIO |
| **Peripherals** | 16-byte RAM, P3 timer (PWM, capture, interrupt), SAR ADC controller, 115200-baud UART, 8-bit GPIO |
| **Technology** | Sky130 HD (`sky130_fd_sc_hd`), 100 MHz target clock (200 MHz tried as well) |
| **Tools** | Icarus Verilog 12, GTKWave, Yosys, OpenSTA, LibreLane / OpenROAD, KLayout, g++ 13 |
| **Simulation result** | `TEST PASSED`, 0 AXI and APB protocol errors, CPI = 3.10, the program needs no NOPs |
| **Layout result** | 0 DRC, 0 LVS, 0 antenna, hold clean at every corner; setup passes only at the tt and ff corners (see [section 7](#7-physical-design-results-100-mhz-vs-200-mhz)) |

---

## Contents

1. [System architecture](#1-system-architecture)
2. [Memory map](#2-memory-map)
3. [The 5-stage RISC8 CPU](#3-the-5-stage-risc8-cpu)
4. [How the AXI4-Lite bus and the APB bridge work](#4-how-the-axi4-lite-bus-and-the-apb-bridge-work)
5. [Real simulation waveforms (GTKWave)](#5-real-simulation-waveforms-gtkwave)
6. [Verification and experiments](#6-verification-and-experiments)
7. [Physical design results: 100 MHz vs 200 MHz](#7-physical-design-results-100-mhz-vs-200-mhz)
8. [Repository layout](#8-repository-layout)
9. [How to reproduce](#9-how-to-reproduce)
10. [Lessons learned and future work](#10-lessons-learned-and-future-work)

---

## 1. System architecture

```mermaid
flowchart LR
    ROM["prog_rom<br/>256 x 16 bit"] -->|instr| CPU["risc8_pipe<br/>IF ID EX MEM WB"]
    CPU -->|"LD / ST<br/>req, we, addr, wdata"| M["axil_master"]
    M <-->|"AXI4-Lite<br/>AW W B AR R"| IC["axil_interconnect<br/>address decoder"]
    IC <--> RAM["axil_ram<br/>0x00-0x0F"]
    IC <--> ADC["axil_adc<br/>0x10-0x1F<br/>SAR ADC + BCD"]
    IC <--> TMR["axil_timer<br/>0x30-0x3F<br/>PWM, capture, IRQ"]
    IC <--> BR["axil2apb<br/>0xE0-0xFF"]
    IC -.->|"any other address"| DEF["default slave<br/>DECERR"]
    BR <-->|APB| GPIO["apb_gpio<br/>0xE0"]
    BR <-->|APB| UART["apb_uart<br/>0xF0"]
    TMR --> P1(("pwm_out<br/>timer_irq"))
    ADC --> P2(("adc_dac<br/>adc_sample"))
    UART --> P3(("uart_tx"))
    GPIO --> P4(("gpio_out[7:0]"))
```

Key ideas:

- **Instructions** come from a local ROM (not over the bus), so the CPU can fetch one instruction every cycle.
- **Data** accesses (`LD` / `ST`) go through `axil_master`, which turns the CPU's 8-bit request into a 32-bit AXI4-Lite transaction. The byte is copied to all 4 lanes and `WSTRB` enables only lane `addr[1:0]`.
- The **interconnect** decodes the address, routes the transaction to the right slave and remembers which slave is answering until the response (B or R) arrives. An address that belongs to no slave is answered by the **default slave** with `DECERR`.
- The **timer and ADC** (from project P3) share one adapter, `axil2reg8`, that turns AXI4-Lite into a simple 8-bit register interface.
- The **UART and GPIO** are slow peripherals, so they sit behind the `axil2apb` bridge and only need a 2-phase APB interface.
- The `bus_err` pin goes to 1 (and stays 1) after any response that is not `OKAY`.

## 2. Memory map

The CPU uses 8-bit addresses, zero-extended to 32 bits on the bus.

| Address | Slave | Register | R/W | Meaning |
|---|---|---|---|---|
| `0x00-0x0F` | RAM | 16 bytes | R/W | Data memory |
| `0x10` | ADC | `ADC_DATA` | R | Code 0-255; reading clears `ADC_STAT[0]` and freezes MVH/MVL |
| `0x11` | ADC | `ADC_MVH` | R | Hundreds digit of mV |
| `0x12` | ADC | `ADC_MVL` | R | `[7:4]` tens, `[3:0]` ones of mV |
| `0x13` | ADC | `ADC_STAT` | R | `[0]` new result |
| `0x30` | Timer | `CTRL` | R/W | `[0]` EN `[1]` PWM_EN `[2]` CAP_EDGE `[3]` CAP_EN `[4]` OVF_IE `[5]` CMP_IE `[6]` CAP_IE `[7]` CLR |
| `0x31` | Timer | `PSC` | R/W | tick = clk / 2^PSC |
| `0x32/0x33` | Timer | `CNT` | R/W | Write LO then HI; read LO then HI |
| `0x34/0x35` | Timer | `TOP` | R/W | Top value, reset 0xFFFF |
| `0x36/0x37` | Timer | `CMP` | R/W | `pwm_out = CNT < CMP` |
| `0x38/0x39` | Timer | `CAP` | R | CNT at the capture edge |
| `0x3A` | Timer | `STATUS` | R/W1C | `[0]` OVF `[1]` CMP `[2]` CAP |
| `0x3B-0x3F` | Timer | - | - | Answers `SLVERR` |
| `0xE0` | GPIO (APB) | `GPIO` | R/W | `gpio_out[7:0]` |
| `0xF0` | UART (APB) | `TXDATA` | W | Byte to send |
| `0xF4` | UART (APB) | `STATUS` | R | `[0]` tx_busy `[1]` rx_valid |
| `0xF8` | UART (APB) | `RXDATA` | R | Received byte; reading clears rx_valid |
| other | default slave | - | - | Answers `DECERR`, `bus_err = 1` |

## 3. The 5-stage RISC8 CPU

The 16-bit instruction set is unchanged from project P4, so old programs run as they are. The only difference is that every `LD` / `ST` is now an AXI4-Lite transaction.

| Opcode | Instruction | Format | Does |
|---|---|---|---|
| 1-5 | ADD SUB AND OR XOR | `op rd rs1 rs2` | rd = rs1 (op) rs2 |
| 6, 7 | SHL, SHR | `op rd rs1` | rd = rs1 shifted by 1 |
| 8 | LDI | `op rd imm8` | rd = imm8 |
| 9 | ADDI | `op rd imm8` | rd = rd + imm8 |
| A | LD | `op rd rs1` | rd = mem[rs1] (AXI4-Lite read) |
| B | ST | `op rd rs1` | mem[rs1] = rd (AXI4-Lite write) |
| C, D | BEQZ, BNEZ | `op rd addr8` | Branch if rd == 0 / != 0 |
| E | JMP | `op addr8` | pc = addr8 |
| F | HALT | `op` | Stop |

All hazards are handled in hardware, so the program **needs no NOPs**:

| Hazard | How it is handled |
|---|---|
| Data hazard | Forwarding EX/MEM → EX and MEM/WB → EX, plus a write-through bypass MEM/WB → ID |
| Load-use | 1-cycle stall (a bubble into EX) |
| Branch / JMP | Decided in EX; if taken, IF/ID and ID/EX are flushed (2-cycle penalty) |
| Bus wait | While a LD/ST in MEM waits for the bus, the whole pipeline freezes |

The forwarding select is computed in ID and stored in the ID/EX register, so EX only has to pick a value. The "is the branch register zero?" test is also computed in parallel from each possible source. Both tricks shorten the CPU's critical path.

## 4. How the AXI4-Lite bus and the APB bridge work

**AXI4-Lite** has 5 independent channels, each with a `VALID` / `READY` handshake. A transfer happens on the rising clock edge where both `VALID` and `READY` are 1.

| Channel | Direction | Main signals |
|---|---|---|
| AW (write address) | master → slave | `AWADDR`, `AWPROT`, `AWVALID` / `AWREADY` |
| W (write data) | master → slave | `WDATA`, `WSTRB`, `WVALID` / `WREADY` |
| B (write response) | slave → master | `BRESP`, `BVALID` / `BREADY` |
| AR (read address) | master → slave | `ARADDR`, `ARPROT`, `ARVALID` / `ARREADY` |
| R (read data) | slave → master | `RDATA`, `RRESP`, `RVALID` / `RREADY` |

Every module in this project follows two rules: `VALID` comes from a flip-flop and **stays high until `READY`**, and while it waits **the payload does not change**. Responses: `00` OKAY, `10` SLVERR, `11` DECERR.

**APB** is simpler: one transfer at a time, in two phases.

```
SETUP  : PSEL = 1, PENABLE = 0   (address, direction and data are set up)
ACCESS : PSEL = 1, PENABLE = 1   (the slave answers; it may hold PREADY = 0 to add wait states)
```

The `axil2apb` bridge walks through `IDLE → SETUP → ACCESS (→ ACCESS while PREADY = 0) → RESP`. For a write it takes AW + W together and answers on B; for a read it takes AR and answers on R with `PRDATA`. `PSLVERR` becomes `SLVERR`.

## 5. Real simulation waveforms (GTKWave)

These screenshots come from `sim/tb_soc.vcd` produced by the testbench. Clock is 100 MHz (10 ns period). The full simulation log is in [`waveform/sim_log.txt`](waveform/sim_log.txt).

### 5.1 AXI4-Lite write to the timer (5520-5700 ns)

![AXI4-Lite write](waveform/01_axi_write_timer_5520-5700ns.png)

- 4 back-to-back byte writes: `AWADDR` = `0x34`, `0x35`, `0x36`, `0x37` (the timer's TOP/CMP registers).
- `WSTRB` goes `1 → 2 → 4 → 8`: each write enables exactly one byte lane, matching `addr[1:0]`.
- `AWVALID` and `WVALID` rise together, and the slave answers with `AWREADY` / `WREADY` in the same cycle.
- Next cycle: `BVALID = 1`, `BREADY = 1`, `BRESP = 00` (OKAY). Each write takes about 2 cycles.

### 5.2 AXI4-Lite read from the ADC (11110-11260 ns)

![AXI4-Lite read](waveform/02_axi_read_adc_11110-11260ns.png)

- R channel: data is taken when `RVALID` and `RREADY` are both 1.
- Read 1 returns `RDATA = 0x01010101`, read 2 returns `RDATA = 0xA0A0A0A0` (the byte is repeated on all 4 lanes; the master picks lane `addr[1:0]`). `0xA0` = 160 is exactly the ADC code the testbench reports (`gpio_out = 0xa0`).
- `RRESP = 00` (OKAY) throughout. At the end the CPU starts a new write (`AWADDR = 0x05`, storing the result in RAM).

### 5.3 AXI → APB bridge writes a character to the UART (240-330 ns)

![AXI to APB UART write](waveform/03_axi2apb_uart_write_240-330ns.png)

- ~255 ns: AW handshake with `AWADDR = 0xF0`.
- ~265 ns: the bridge enters the APB **SETUP** phase: `PSEL_UART = 1`, `PADDR = 0xF0`, `PWRITE = 1`, `PWDATA = 0x4F4F4F4F` (the character `'O'`).
- ~275 ns: **ACCESS** phase, `PENABLE = 1` for one cycle.
- ~285 ns: APB done, the bridge raises `BVALID = 1` on the AXI side.
- About 3 cycles from AW to B: the price of crossing the bridge, in exchange for a very simple interface on slow peripherals.
- In normal mode the UART's `PREADY` is tied to 1 (see `code/src/apb_uart.v`); only with `APB_WAIT` defined is it held low for 2 cycles.

## 6. Verification and experiments

The testbench `tb/tb_soc.v` runs the whole chip with an analog ADC model, a UART receiver and the protocol checker `tb/amba_checker.v`. The checker watches every transfer against 5 rules: `VALID` holds until `READY`, the payload is stable while waiting, B only after AW + W, R only after AR, and APB has exactly one SETUP cycle with signals stable until the end of ACCESS.

The program in `prog_rom.v` prints `OK`, sets up the timer (TOP = 255, CMP = 64 → 25 % PWM), then loops: waits for the timer overflow flag, takes a byte received on the UART as the new compare value, reads the ADC, stores the code in RAM, shows it on GPIO and prints the voltage, e.g. `625mV`.

```
[7025000] uart_tx line 1: "OK"
[23495000] uart_tx line 2: "625mV"
[24100000] gpio_out = 0xa0  (ADC code 160)
[31410000] pwm_out: 128 clocks high, 384 low  (duty 25 %)
[31505000] timer_irq = 1 after the capture edge
[41650000] pwm_out: 256 clocks high, 256 low  (duty 50 %)
[60145000] uart_tx line 5: "296mV"
AXI4-Lite check: 56 writes (AW 56, W 56, B 56), 608 reads (AR 608, R 608), 0 error responses, 0 protocol errors
APB check: 552 transfers, 0 wait-state cycles, 0 protocol errors
Pipeline: 1956 instructions in 6075 cycles, CPI = 3.10
Lost cycles: 2432 bus wait (freeze), 546 branch flush, 592 hazard stall
TEST PASSED
```

**ON / OFF experiments** (`make exp`); every variant gives `TEST PASSED` with 0 protocol errors:

| Variant | CPI | Freeze | Flush | Stall | Note |
|---|---|---|---|---|---|
| Normal | 3.10 | 2432 | 546 | 592 | |
| `NO_FORWARDING` | 4.03 | 1869 | 400 | 1909 | Stall cycles rise from 592 to 1909 |
| `APB_WAIT` | 3.60 | 2980 | 456 | 501 | Every UART access is 2 cycles longer |
| `AXI_WAIT` | 3.20 | 2559 | 527 | 573 | Every timer/ADC access is 2 cycles longer |
| `APB_WAIT + AXI_WAIT` | 3.73 | 3102 | 437 | 483 | Both |

CPI goes up in every experiment, yet the run time hardly changes (about 61 µs): the program is limited by the UART (**I/O-bound**). To make it faster you would speed up the UART, not the CPU. The experiments also show that the handshake keeps the design correct for any slave speed.

After synthesis the project also runs **LEC** (the netlist is equivalent to the RTL) and **GLS** (the gate-level netlist passes the same testbench); see `scripts/run_lec.sh` and `scripts/run_gls.sh`.

## 7. Physical design results: 100 MHz vs 200 MHz

| Layout at 100 MHz | Layout at 200 MHz |
|---|---|
| ![Layout 100 MHz](layout/layout_100MHz.png) | ![Layout 200 MHz](layout/layout_200MHz.png) |

Numbers from LibreLane's `metrics.json` (time in ns, area in µm²). Original table: [`layout/signoff_100_vs_200MHz.png`](layout/signoff_100_vs_200MHz.png).

| Metric | 100 MHz | 200 MHz |
|---|---|---|
| Setup WNS | -1.72 | -2.82 |
| Setup TNS | -20.72 | -446.95 |
| Setup violations | 80 | 2047 |
| Hold WS / hold violations | 0.105 / 0 | 0.105 / 0 |
| Cell count | 5403 | 5611 |
| Cell area | 53 805 | 57 608 |
| Core / die area | 93 049 / 103 745 | 93 049 / 103 745 |
| Utilization | 57.8 % | 61.9 % |
| Clock buffers / timing repair buffers | 127 / 834 | 127 / 1043 |
| Wirelength | 132 319 | 137 764 |
| Routing / Magic / KLayout DRC, LVS, Antenna | 0 / 0 / 0, 0, 0 | 0 / 0 / 0, 0, 0 |

**Setup worst slack per corner** (ns):

| Corner | 100 MHz | 200 MHz |
|---|---|---|
| ff, -40 °C, 1.95 V (max RC) | +5.16 | +1.44 |
| tt, 25 °C, 1.80 V (max RC) | +3.76 | +0.81 |
| ss, 100 °C, 1.60 V (max RC) | **-1.72** | **-2.82** |
| ss, 100 °C, 1.60 V (nom RC) | -1.37 | -2.67 |
| ss, 100 °C, 1.60 V (min RC) | -1.02 | -2.63 |

What the numbers say:

- The layout is physically clean (0 DRC, 0 LVS, 0 antenna) and **hold passes at every corner** for both clock targets.
- At **100 MHz**, setup passes at the tt and ff corners but **is still negative at the slow ss corner (WNS -1.72 ns, 80 failing paths)**. The chip works at 100 MHz under typical and fast conditions; at the worst-case corner the safe clock is lower, about 1 / (10 + 1.72) ns ≈ **85 MHz**.
- At **200 MHz** the violations grow sharply (TNS about 21× larger, about 25× more failing paths); the tool adds 209 extra timing-repair buffers but cannot close timing. This is the purpose of the "with error" experiment: to show what a timing-closure failure looks like.

## 8. Repository layout

```
.
├── README.md
├── code/                         # the complete runnable project (run commands from here)
│   ├── Makefile                  # make sim | exp | synth | sta | lec | gls | flow | flow200 | summary
│   ├── config.json               # LibreLane, 100 MHz
│   ├── config_200mhz.json        # LibreLane, 200 MHz
│   ├── constraints/
│   │   ├── risc8_soc.sdc         # 10 ns clock, uncertainty, I/O delays, load
│   │   └── risc8_soc_200mhz.sdc  # 5 ns clock
│   ├── src/                      # Verilog-2005 RTL
│   │   ├── risc8_soc_top.v       # chip top level
│   │   ├── risc8_pipe.v          # 5-stage pipelined CPU
│   │   ├── alu.v, regfile.v      # ALU and register file (P4 interface)
│   │   ├── prog_rom.v            # the program the CPU runs
│   │   ├── axil_master.v         # CPU LD/ST -> AXI4-Lite
│   │   ├── axil_interconnect.v   # 1 master -> 4 slaves + DECERR default slave
│   │   ├── axil_ram.v            # 16-byte RAM slave
│   │   ├── axil2reg8.v           # AXI4-Lite -> 8-bit register adapter
│   │   ├── axil_timer.v, gp_timer.v                         # P3 timer
│   │   ├── axil_adc.v, adc_periph.v, adc_sar.v, adc_to_bcd.v  # ADC
│   │   ├── axil2apb.v            # AXI4-Lite -> APB bridge + APB decoder
│   │   ├── apb_uart.v, uart_tx.v, uart_rx.v                 # UART on APB
│   │   └── apb_gpio.v            # GPIO on APB
│   ├── tb/
│   │   ├── tb_soc.v              # whole-chip testbench
│   │   └── amba_checker.v        # AXI4-Lite and APB protocol checkers
│   └── scripts/
│       ├── run_sim.sh, run_experiments.sh   # RTL simulation and experiments
│       ├── run_synth.sh                     # Yosys synthesis
│       ├── sta.tcl, run_sta.sh              # OpenSTA timing
│       ├── run_lec.sh, run_gls.sh           # equivalence check, gate-level simulation
│       └── signoff_summary.cpp              # per-corner PASS/FAIL table from metrics.json
├── waveform/                     # real GTKWave screenshots + simulation log
├── layout/                       # KLayout screenshots at 100/200 MHz + signoff table
└── docs/
    └── P5_RISC8_SoC_Presentation.pptx   # project presentation slides
```

## 9. How to reproduce

Tested on Ubuntu 24.04 (WSL2). Run every command inside `code/`.

```bash
# Simulation tools
sudo apt install iverilog gtkwave g++ make

cd code

# 1. RTL simulation of the whole chip  -> last line: TEST PASSED
make sim
gtkwave sim/tb_soc.vcd          # view the waveforms

# 2. Forwarding / wait-state experiments table
make exp
```

The back end uses LibreLane (Docker) and the Sky130 PDK:

```bash
# In the LibreLane tool shell (librelane --dockerized)
make synth        # Yosys
make sta          # OpenSTA before layout

# In Ubuntu
make lec          # logic equivalence check
make gls          # gate-level simulation
make flow         # layout at 100 MHz -> runs/run_100mhz
make flow200      # layout at 200 MHz -> runs/run_200mhz
make summary      # per-corner signoff PASS/FAIL table
```

To pick an experiment, uncomment the matching `` `define`` line in `tb/tb_soc.v` (`NO_FORWARDING`, `APB_WAIT`, `AXI_WAIT`).

## 10. Lessons learned and future work

**Lessons learned**

- The `VALID` / `READY` handshake lets slaves of any speed connect without changing the master: all 5 wait-state variants are correct.
- The interconnect must remember which slave it is serving so the response returns to the right place, and it needs a default slave so a bad address cannot hang the bus.
- Putting slow peripherals behind an APB bridge keeps their interface simple, at the cost of about one extra cycle per access.
- Signoff has to cover **every corner**: a design that passes at tt can still fail at ss.

**Future work**

- Close timing at the ss corner at 100 MHz: pipeline the branch-decision path, try a lower `FP_CORE_UTIL`, push timing repair harder.
- Let the master issue overlapping (outstanding) transactions to cut bus-freeze time.
- Move to full AXI4 (bursts) for the RAM, add a DMA or a second master with an arbiter.
- Add UART and ADC interrupts to the CPU.

---

*Author: [@Hudo1501](https://github.com/Hudo1501). P5 capstone project, GUVI | HCL VLSI course.*
