# AXI4-Lite RISC8 SoC — From RTL to GDSII on SKY130

> A Verilog system-on-chip: a 5-stage pipelined 8-bit RISC CPU reaches its RAM, timer and ADC over an AMBA AXI4-Lite bus, and its UART and GPIO through an AXI4-Lite to APB bridge. It is taken through simulation, protocol checking, synthesis, equivalence checking, gate-level simulation, static timing analysis and place-and-route with open-source tools.

**Project status:** RTL and gate-level simulation pass with 0 protocol errors in RTL, LEC proves 781/781 points, and GDSII layouts were generated at 100 MHz and 200 MHz. At both targets the **typical (TT) and fast (FF) corners pass**, but the **slow corner (SS) has setup violations (WNS −1.722 ns at 100 MHz, −2.818 ns at 200 MHz)**. This is not tapeout-ready, and no silicon or FPGA-board validation is claimed.

**Design language:** Verilog · **PDK:** SKY130 HD · **Tools:** Icarus Verilog, GTKWave, Yosys, OpenSTA, LibreLane / OpenROAD, KLayout · **Previous project:** [RISC8 CPU + UART ASIC](https://github.com/Hudo1501/risc8-uart-asic)

![Final layout at 100 MHz](screenshot/F1_KLayout_GDSII_100MHz.png)

## Contents

1. [Overview](#1-overview)
2. [System architecture](#2-system-architecture)
3. [CPU and instruction set](#3-cpu-and-instruction-set)
4. [AXI4-Lite, APB and memory map](#4-axi4-lite-apb-and-memory-map)
5. [Repository structure](#5-repository-structure)
6. [Getting started](#6-getting-started)
7. [Verification](#7-verification)
8. [Synthesis and performance](#8-synthesis-and-performance)
9. [Physical design and signoff](#9-physical-design-and-signoff)
10. [Limitations and next steps](#10-limitations-and-next-steps)
11. [Credits](#11-credits)

## 1. Overview

After reset, the CPU prints `OK` over the UART and sets up a 25 % PWM. It then loops: it reads the ADC, stores the code in RAM, shows it on GPIO and prints the voltage, for example `625mV`. A byte received on the UART becomes the new PWM compare value.

| Component | Specification |
| --- | --- |
| CPU | 8-bit datapath, 16-bit instructions, 5 stages (IF, ID, EX, MEM, WB) |
| Hazard handling | Forwarding, load-use stall, branch flush, bus freeze; no NOPs needed |
| Program memory | 256 × 16-bit ROM written in Verilog, not on the bus |
| Main bus | AXI4-Lite, 32-bit data, 1 master, 4 slaves and a default slave |
| Peripheral bus | APB, behind an AXI4-Lite to APB bridge |
| Peripherals | 16-byte RAM, 16-bit timer (PWM, capture, IRQ), SAR ADC controller, UART, GPIO |
| Clock target | 100 MHz (`CLKS_PER_BIT = 868`, 115,200 baud); 200 MHz also tried |
| Chip pins | `clk`, `rst_n`, `uart_rx`, `uart_tx`, `gpio_out[7:0]`, `cap_in`, `pwm_out`, `timer_irq`, `adc_dac[7:0]`, `adc_sample`, `adc_cmp`, `bus_err`, `halted` |

The DAC, sample-and-hold and comparator of the ADC are outside the chip.

## 2. System architecture

```mermaid
flowchart LR
    ROM["prog_rom\n256 x 16"] -->|instr| CPU["risc8_pipe\nIF ID EX MEM WB"]
    CPU -->|pc| ROM
    CPU <-->|"LD / ST"| M["axil_master"]
    M <-->|"AXI4-Lite"| IC{"axil_interconnect"}
    IC <--> RAM["axil_ram\n0x00-0x0F"]
    IC <--> ADC["axil_adc\n0x10-0x1F"]
    IC <--> TMR["axil_timer\n0x30-0x3F"]
    IC <--> BR["axil2apb\n0xE0-0xFF"]
    IC -.->|other| DEF["default slave\nDECERR"]
    BR <-->|APB| GPIO["apb_gpio\n0xE0"]
    BR <-->|APB| UART["apb_uart\n0xF0"]
```

![Top-level schematic](screenshot/F3_Schematic_Top.png)

| CPU pipeline | ALU |
| --- | --- |
| ![CPU](screenshot/F4_Schematic_CPU.png) | ![ALU](screenshot/F5_Schematic_ALU.png) |

## 3. CPU and instruction set

| Opcode | Instruction | Operation |
| --- | --- | --- |
| `0` | `NOP` | — |
| `1`–`5` | `ADD SUB AND OR XOR rd, rs1, rs2` | `rd = rs1 op rs2` |
| `6`, `7` | `SHL`, `SHR rd, rs1` | shift by one bit |
| `8` | `LDI rd, imm` | `rd = imm` |
| `9` | `ADDI rd, imm` | `rd = rd + imm` |
| `A` | `LD rd, [rs1]` | `rd = mem[rs1]` (AXI4-Lite read) |
| `B` | `ST rd, [rs1]` | `mem[rs1] = rd` (AXI4-Lite write) |
| `C`, `D` | `BEQZ`, `BNEZ rd, addr` | branch on `rd == 0` / `rd != 0` |
| `E` | `JMP addr` | `pc = addr` |
| `F` | `HALT` | stop until reset |

| Hazard | Handling |
| --- | --- |
| Data | Forwarding from EX/MEM and MEM/WB to EX, and a MEM/WB to ID bypass |
| Load-use | 1-cycle stall |
| Taken branch or jump | Resolved in EX, flushes 2 instructions |
| Bus wait | The whole pipeline freezes until the transfer completes |

## 4. AXI4-Lite, APB and memory map

A transfer happens on the rising clock edge where `VALID` and `READY` are both 1. `VALID` stays high and the payload stays stable until then. The master copies each byte to all 4 lanes, and `WSTRB` enables lane `addr[1:0]`.

| Channel | Direction | Carries |
| --- | --- | --- |
| AW, W | master → slave | write address, write data and strobes |
| B | slave → master | write response |
| AR | master → slave | read address |
| R | slave → master | read data and response |

The bridge runs `IDLE → SETUP → ACCESS → RESP` and waits in `ACCESS` while `PREADY = 0`. Any response other than `OKAY` sets the sticky `bus_err` pin.

| Address | Register | Access |
| --- | --- | --- |
| `0x00`–`0x0F` | Data RAM | read / write |
| `0x10` | ADC code; reading clears the new-result flag | read |
| `0x11`, `0x12` | ADC millivolts in BCD: hundreds, then tens and ones | read |
| `0x13` | ADC status: bit 0 new result | read |
| `0x30`, `0x31` | Timer `CTRL`, `PSC` | read / write |
| `0x32`–`0x37` | Timer `CNT`, `TOP`, `CMP` (low byte, high byte) | read / write |
| `0x38`, `0x39` | Timer `CAP` | read |
| `0x3A` | Timer status: overflow, compare, capture | read / write 1 to clear |
| `0x3B`–`0x3F` | Unused, answers `SLVERR` | — |
| `0xE0` | GPIO output | read / write |
| `0xF0` | UART TX data | write: starts a frame |
| `0xF4` | UART status: bit 0 `tx_busy`, bit 1 `rx_valid` | read |
| `0xF8` | UART RX data | read: clears `rx_valid` |
| Unmapped regions | Default slave, answers `DECERR` | — |

| AXI4-Lite interconnect | AXI4-Lite to APB bridge | APB UART |
| --- | --- | --- |
| ![Interconnect](screenshot/F6_Schematic_AXI_Interconnect.png) | ![Bridge](screenshot/F7_Schematic_AXI_APB_Bridge.png) | ![UART](screenshot/F8_Schematic_APB_UART.png) |

## 5. Repository structure

```text
axi4lite-risc8-soc/
├── .gitignore
├── README.md
├── Presentation.pdf
├── Makefile
├── config.json                 # LibreLane, 100 MHz
├── config_200mhz.json          # LibreLane, 200 MHz option
├── rtl/
│   ├── risc8_soc_top.v
│   ├── risc8_pipe.v, alu.v, regfile.v, prog_rom.v
│   ├── axil_master.v, axil_interconnect.v
│   ├── axil_ram.v, axil2reg8.v
│   ├── axil_timer.v, gp_timer.v
│   ├── axil_adc.v, adc_periph.v, adc_sar.v, adc_to_bcd.v
│   ├── axil2apb.v, apb_gpio.v
│   └── apb_uart.v, uart_tx.v, uart_rx.v
├── tb/
│   ├── tb_soc.v
│   └── amba_checker.v
├── constraints/
│   ├── risc8_soc.sdc
│   └── risc8_soc_200mhz.sdc
├── scripts/
│   ├── run_sim.sh, run_experiments.sh
│   ├── run_synth.sh, run_lec.sh, run_gls.sh
│   ├── run_sta.sh, sta.tcl
│   └── signoff_summary.cpp
└── screenshot/                 # layouts, schematics, waveforms, logs
```

## 6. Getting started

**Simulation** needs only Icarus Verilog (GTKWave optional):

```bash
make sim          # expected: TEST PASSED, ends at 60,850 ns
make exp          # forwarding and wait-state experiments, 5 x TEST PASSED
gtkwave sim/tb_soc.vcd
```

**Synthesis, STA and layout** need LibreLane (Docker) and the SKY130 PDK:

```bash
librelane --dockerized                 # open the tool shell
make synth sta                         # inside the tool shell
exit
make lec gls                           # needs Yosys and the SKY130 liberty file
make flow                              # 100 MHz -> runs/run_100mhz
make flow200                           # 200 MHz -> runs/run_200mhz
make summary                           # PASS/FAIL table for every corner
```

## 7. Verification

| Level | Result |
| --- | --- |
| RTL simulation (self-checking) | `TEST PASSED`: UART, GPIO, PWM and capture as expected |
| AXI4-Lite checker | 56 writes, 608 reads, 0 error responses, 0 protocol errors |
| APB checker | 552 transfers, 0 protocol errors |
| Logic equivalence (RTL vs netlist) | 781/781 proven, 0 unproven |
| Gate-level simulation (functional cell models, no SDF) | PASS |

**AXI4-Lite write to the timer, 5520–5700 ns.** Four byte writes to `0x34`–`0x37`; `WSTRB` steps through `1, 2, 4, 8` and every response is `OKAY`.

![AXI4-Lite write](screenshot/F9_GTKWave_AXI_Write.png)

**AXI4-Lite read from the ADC, 11110–11260 ns.** The second read returns `0xA0A0A0A0`, which is ADC code 160.

![AXI4-Lite read](screenshot/F10_GTKWave_AXI_Read.png)

**UART write through the APB bridge, 240–330 ns.** The CPU sends `O` (0x4F): one SETUP cycle, one ACCESS cycle, then `BVALID` on the AXI4-Lite side.

![APB UART write](screenshot/F11_GTKWave_APB_UART_Write.png)

<details>
<summary>Simulation log</summary>

```text
[7025000] uart_tx line 1: "OK"
[23495000] uart_tx line 2: "625mV"
[24100000] gpio_out = 0xa0  (ADC code 160)
[31410000] pwm_out: 128 clocks high, 384 low  (duty 25 %)
[31505000] timer_irq = 1 after the capture edge
[35705000] uart_tx line 3: "625mV"
[41650000] pwm_out: 256 clocks high, 256 low  (duty 50 %)
[47935000] uart_tx line 4: "625mV"
[60145000] uart_tx line 5: "296mV"
[60850000] gpio_out = 0x4c  (ADC code 76)
AXI4-Lite check: 56 writes (AW 56, W 56, B 56), 608 reads (AR 608, R 608), 0 error responses, 0 protocol errors
APB check: 552 transfers, 0 wait-state cycles, 0 protocol errors
Pipeline: 1956 instructions in 6075 cycles, CPI = 3.10
Lost cycles: 2432 bus wait (freeze), 546 branch flush, 592 hazard stall
TEST PASSED
```

</details>

## 8. Synthesis and performance

Mapped cell area: **36,002 µm²** (Yosys, before layout).

The baseline runs 1,956 instructions in 6,075 cycles. Each experiment changes one design switch and still passes with 0 protocol errors:

| Experiment | CPI | Bus freeze | Branch flush | Hazard stall |
| --- | ---: | ---: | ---: | ---: |
| Baseline | 3.10 | 2,432 | 546 | 592 |
| `NO_FORWARDING` | 4.03 | 1,869 | 400 | 1,909 |
| `APB_WAIT` | 3.60 | 2,980 | 456 | 501 |
| `AXI_WAIT` | 3.20 | 2,559 | 527 | 573 |
| `APB_WAIT` + `AXI_WAIT` | 3.73 | 3,102 | 437 | 483 |

## 9. Physical design and signoff

| GDSII at 100 MHz (KLayout) | GDSII at 200 MHz (KLayout) |
| --- | --- |
| ![100 MHz](screenshot/F1_KLayout_GDSII_100MHz.png) | ![200 MHz](screenshot/F2_KLayout_GDSII_200MHz.png) |

Die area 103,745 µm² · core area 93,049.2 µm² in both runs.

| Metric | 100 MHz | 200 MHz |
| --- | ---: | ---: |
| Setup WNS (ns) | **−1.722** | **−2.818** |
| Setup TNS (ns) | **−20.724** | **−446.953** |
| Setup violations | 80 | 2,047 |
| Hold worst slack (ns) | +0.105 | +0.105 |
| Cell count | 5,403 | 5,611 |
| Cell area (µm²) | 53,805.4 | 57,607.8 |
| Utilization | 57.8 % | 61.9 % |
| Timing repair buffers | 834 | 1,043 |
| Slew / cap / fanout violations | 64 / 7 / 28 | 63 / 7 / 27 |
| DRC / LVS / antenna errors | 0 / 0 / 0 | 0 / 0 / 0 |

Setup worst slack at the slowest RC corner (max):

| Corner | 100 MHz | 200 MHz |
| --- | ---: | ---: |
| FF (−40 °C, 1.95 V) | +5.157 | +1.440 |
| TT (25 °C, 1.80 V) | +3.757 | +0.808 |
| SS (100 °C, 1.60 V) | **−1.722** | **−2.818** |

<details>
<summary>Full comparison from the terminal</summary>

![Signoff comparison](screenshot/F12_Terminal_Signoff_100_vs_200MHz.png)

</details>

## 10. Limitations and next steps

- **SS setup timing is not closed** at 100 MHz or 200 MHz. The next step is to shorten the critical paths and repeat the flow.
- Slew, capacitance and fanout violations remain in both runs.
- The first layout run failed with routing overflow, and the reported runs used a core utilization target of 45 %. The config files here still set `FP_CORE_UTIL` to 60, so lower it to 45 to repeat those runs.
- Gate-level simulation is functional only. Timing is checked by STA.
- The master handles one transfer at a time, so the pipeline freezes on every load and store.

## 11. Credits

The RTL, testbench, scripts and constraints follow the course lab manual *P5 Capstone Lab Manual* (GUVI | HCL). The implementation runs, measurements and screenshots reported here are from this project. The course material remains the property of its authors, so no open-source license is attached to this repository.
