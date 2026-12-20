# P5 RISC8 AXI4-Lite SoC: từ RTL đến GDSII (Sky130)

> Một hệ thống trên chip (SoC) nhỏ hoàn chỉnh: CPU **RISC8 pipeline 5 tầng** giao tiếp với bộ nhớ và ngoại vi qua bus **AMBA AXI4-Lite**, ngoại vi tốc độ thấp nằm sau **cầu AXI4-Lite → APB**. Thiết kế được mô phỏng, kiểm tra giao thức, tổng hợp, phân tích timing và đưa lên layout trên công nghệ **SkyWater Sky130** bằng LibreLane / OpenROAD.

| | |
|---|---|
| **CPU** | RISC8, 8 bit, pipeline 5 tầng IF · ID · EX · MEM · WB, có forwarding, stall load-use, flush nhánh, freeze khi bus bận |
| **Bus chính** | AMBA AXI4-Lite, 1 master → interconnect → 4 slave + default slave (DECERR) |
| **Bus ngoại vi** | AMBA APB (cầu AXI4-Lite → APB), UART và GPIO |
| **Ngoại vi** | RAM 16 byte, Timer P3 (PWM, capture, ngắt), bộ điều khiển SAR ADC, UART 115200 baud, GPIO 8 bit |
| **Công nghệ** | Sky130 HD (`sky130_fd_sc_hd`), clock mục tiêu 100 MHz (thử thêm 200 MHz) |
| **Công cụ** | Icarus Verilog 12, GTKWave, Yosys, OpenSTA, LibreLane / OpenROAD, KLayout, g++ 13 |
| **Kết quả mô phỏng** | `TEST PASSED`, 0 lỗi giao thức AXI và APB, CPI = 3.10, chương trình không cần NOP |
| **Kết quả layout** | 0 DRC, 0 LVS, 0 antenna, hold sạch ở mọi corner; setup chỉ đạt ở corner tt và ff (xem [phần 7](#7-kết-quả-physical-design-100-mhz-vs-200-mhz)) |

---

## Mục lục

1. [Kiến trúc tổng thể](#1-kiến-trúc-tổng-thể)
2. [Bản đồ địa chỉ](#2-bản-đồ-địa-chỉ-memory-map)
3. [CPU RISC8 pipeline 5 tầng](#3-cpu-risc8-pipeline-5-tầng)
4. [Bus AXI4-Lite và cầu APB hoạt động thế nào](#4-bus-axi4-lite-và-cầu-apb-hoạt-động-thế-nào)
5. [Waveform mô phỏng thật (GTKWave)](#5-waveform-mô-phỏng-thật-gtkwave)
6. [Kiểm chứng và các thí nghiệm](#6-kiểm-chứng-và-các-thí-nghiệm)
7. [Kết quả physical design: 100 MHz vs 200 MHz](#7-kết-quả-physical-design-100-mhz-vs-200-mhz)
8. [Cấu trúc thư mục](#8-cấu-trúc-thư-mục)
9. [Cách chạy lại dự án](#9-cách-chạy-lại-dự-án)
10. [Bài học rút ra và hướng phát triển](#10-bài-học-rút-ra-và-hướng-phát-triển)

---

## 1. Kiến trúc tổng thể

```mermaid
flowchart LR
    ROM["prog_rom<br/>256 x 16 bit"] -->|instr| CPU["risc8_pipe<br/>IF ID EX MEM WB"]
    CPU -->|"LD / ST<br/>req, we, addr, wdata"| M["axil_master"]
    M <-->|"AXI4-Lite<br/>AW W B AR R"| IC["axil_interconnect<br/>address decoder"]
    IC <--> RAM["axil_ram<br/>0x00-0x0F"]
    IC <--> ADC["axil_adc<br/>0x10-0x1F<br/>SAR ADC + BCD"]
    IC <--> TMR["axil_timer<br/>0x30-0x3F<br/>PWM, capture, IRQ"]
    IC <--> BR["axil2apb<br/>0xE0-0xFF"]
    IC -.->|"địa chỉ khác"| DEF["default slave<br/>DECERR"]
    BR <-->|APB| GPIO["apb_gpio<br/>0xE0"]
    BR <-->|APB| UART["apb_uart<br/>0xF0"]
    TMR --> P1(("pwm_out<br/>timer_irq"))
    ADC --> P2(("adc_dac<br/>adc_sample"))
    UART --> P3(("uart_tx"))
    GPIO --> P4(("gpio_out[7:0]"))
```

Ý tưởng chính:

- **Lệnh** được lấy từ ROM nội bộ (không đi qua bus), nên CPU fetch mỗi chu kỳ một lệnh.
- **Dữ liệu** (lệnh `LD` / `ST`) đi qua `axil_master`, biến yêu cầu 8 bit của CPU thành giao dịch AXI4-Lite 32 bit. Byte được chép ra cả 4 lane, `WSTRB` chỉ bật đúng lane `addr[1:0]`.
- **Interconnect** giải mã địa chỉ, chuyển giao dịch đến đúng slave và nhớ slave nào đang trả lời cho tới khi có phản hồi (B hoặc R). Địa chỉ không thuộc slave nào được **default slave** trả `DECERR`.
- **Timer và ADC** (từ dự án P3) dùng chung một adapter `axil2reg8` để biến AXI4-Lite thành giao diện thanh ghi 8 bit đơn giản.
- **UART và GPIO** là ngoại vi chậm, nằm sau cầu `axil2apb` để giao diện của chúng chỉ cần APB 2 pha.
- Chân `bus_err` lên 1 (và giữ 1) nếu có bất kỳ phản hồi nào khác `OKAY`.

## 2. Bản đồ địa chỉ (memory map)

CPU dùng địa chỉ 8 bit, được mở rộng thành 32 bit trên bus.

| Địa chỉ | Slave | Thanh ghi | R/W | Ý nghĩa |
|---|---|---|---|---|
| `0x00-0x0F` | RAM | 16 byte | R/W | Bộ nhớ dữ liệu |
| `0x10` | ADC | `ADC_DATA` | R | Mã 0-255; đọc xong xoá `ADC_STAT[0]` và chốt MVH/MVL |
| `0x11` | ADC | `ADC_MVH` | R | Hàng trăm mV |
| `0x12` | ADC | `ADC_MVL` | R | `[7:4]` hàng chục, `[3:0]` hàng đơn vị mV |
| `0x13` | ADC | `ADC_STAT` | R | `[0]` có kết quả mới |
| `0x30` | Timer | `CTRL` | R/W | `[0]` EN `[1]` PWM_EN `[2]` CAP_EDGE `[3]` CAP_EN `[4]` OVF_IE `[5]` CMP_IE `[6]` CAP_IE `[7]` CLR |
| `0x31` | Timer | `PSC` | R/W | tick = clk / 2^PSC |
| `0x32/0x33` | Timer | `CNT` | R/W | Ghi LO rồi HI; đọc LO rồi HI |
| `0x34/0x35` | Timer | `TOP` | R/W | Giá trị đỉnh, reset = 0xFFFF |
| `0x36/0x37` | Timer | `CMP` | R/W | `pwm_out = CNT < CMP` |
| `0x38/0x39` | Timer | `CAP` | R | Giá trị CNT tại cạnh capture |
| `0x3A` | Timer | `STATUS` | R/W1C | `[0]` OVF `[1]` CMP `[2]` CAP |
| `0x3B-0x3F` | Timer | - | - | Trả `SLVERR` |
| `0xE0` | GPIO (APB) | `GPIO` | R/W | `gpio_out[7:0]` |
| `0xF0` | UART (APB) | `TXDATA` | W | Byte cần gửi |
| `0xF4` | UART (APB) | `STATUS` | R | `[0]` tx_busy `[1]` rx_valid |
| `0xF8` | UART (APB) | `RXDATA` | R | Byte nhận được; đọc xong xoá rx_valid |
| khác | default slave | - | - | Trả `DECERR`, `bus_err = 1` |

## 3. CPU RISC8 pipeline 5 tầng

Tập lệnh 16 bit giữ nguyên từ dự án P4, nên chương trình cũ chạy được ngay. Chỉ khác là mọi `LD` / `ST` giờ trở thành giao dịch AXI4-Lite.

| Opcode | Lệnh | Định dạng | Chức năng |
|---|---|---|---|
| 1-5 | ADD SUB AND OR XOR | `op rd rs1 rs2` | rd = rs1 (op) rs2 |
| 6, 7 | SHL, SHR | `op rd rs1` | rd = rs1 dịch 1 bit |
| 8 | LDI | `op rd imm8` | rd = imm8 |
| 9 | ADDI | `op rd imm8` | rd = rd + imm8 |
| A | LD | `op rd rs1` | rd = mem[rs1] (đọc AXI4-Lite) |
| B | ST | `op rd rs1` | mem[rs1] = rd (ghi AXI4-Lite) |
| C, D | BEQZ, BNEZ | `op rd addr8` | Nhảy nếu rd == 0 / != 0 |
| E | JMP | `op addr8` | pc = addr8 |
| F | HALT | `op` | Dừng |

Các hazard được phần cứng tự xử lý, chương trình **không cần chèn NOP**:

| Hazard | Cách xử lý |
|---|---|
| Data hazard | Forwarding EX/MEM → EX và MEM/WB → EX, thêm bypass ghi-xuyên MEM/WB → ID |
| Load-use | Stall 1 chu kỳ (chèn bubble vào EX) |
| Branch / JMP | Quyết định ở EX; nếu nhảy thì flush IF/ID và ID/EX (mất 2 chu kỳ) |
| Bus chờ | Khi LD/ST ở MEM đang chờ bus, toàn bộ pipeline đóng băng (freeze) |

Quyết định forwarding được tính sẵn ở tầng ID và lưu vào thanh ghi ID/EX, nên tầng EX chỉ còn chọn giá trị. Kiểm tra "thanh ghi nhánh bằng 0" cũng được tính song song từ từng nguồn. Hai việc này rút ngắn đường dài nhất của CPU.

## 4. Bus AXI4-Lite và cầu APB hoạt động thế nào

**AXI4-Lite** có 5 kênh độc lập, mỗi kênh dùng cặp bắt tay `VALID` / `READY`. Một lần truyền chỉ xảy ra ở cạnh lên clock khi cả `VALID` và `READY` cùng bằng 1.

| Kênh | Hướng | Tín hiệu chính |
|---|---|---|
| AW (write address) | master → slave | `AWADDR`, `AWPROT`, `AWVALID` / `AWREADY` |
| W (write data) | master → slave | `WDATA`, `WSTRB`, `WVALID` / `WREADY` |
| B (write response) | slave → master | `BRESP`, `BVALID` / `BREADY` |
| AR (read address) | master → slave | `ARADDR`, `ARPROT`, `ARVALID` / `ARREADY` |
| R (read data) | slave → master | `RDATA`, `RRESP`, `RVALID` / `RREADY` |

Hai quy tắc mà mọi module trong dự án tuân thủ: `VALID` xuất phát từ flip-flop và **giữ nguyên tới khi có `READY`**; trong lúc chờ, **payload không được đổi**. `RESP`: `00` OKAY, `10` SLVERR, `11` DECERR.

**APB** đơn giản hơn: mỗi lần chỉ một giao dịch, gồm 2 pha.

```
SETUP  : PSEL = 1, PENABLE = 0   (đặt địa chỉ, hướng, dữ liệu)
ACCESS : PSEL = 1, PENABLE = 1   (slave trả lời; có thể giữ PREADY = 0 để thêm wait state)
```

Cầu `axil2apb` đi theo chuỗi trạng thái `IDLE → SETUP → ACCESS (→ ACCESS khi PREADY = 0) → RESP`. Ghi thì nhận AW + W rồi trả B; đọc thì nhận AR rồi trả R kèm `PRDATA`. `PSLVERR` được đổi thành `SLVERR`.

## 5. Waveform mô phỏng thật (GTKWave)

Các ảnh dưới đây chụp từ `sim/tb_soc.vcd` khi chạy testbench. Clock 100 MHz (chu kỳ 10 ns). Nhật ký mô phỏng đầy đủ nằm ở [`waveform/sim_log.txt`](waveform/sim_log.txt).

### 5.1 Ghi AXI4-Lite vào Timer (5520-5700 ns)

![AXI4-Lite write](waveform/01_axi_write_timer_5520-5700ns.png)

- 4 lần ghi byte liên tiếp: `AWADDR` = `0x34`, `0x35`, `0x36`, `0x37` (thanh ghi TOP/CMP của timer).
- `WSTRB` lần lượt `1 → 2 → 4 → 8`: mỗi lần chỉ bật đúng một byte lane theo `addr[1:0]`.
- `AWVALID` và `WVALID` lên cùng lúc, slave trả `AWREADY` / `WREADY` ngay trong chu kỳ đó.
- Chu kỳ kế tiếp: `BVALID = 1`, `BREADY = 1`, `BRESP = 00` (OKAY). Mỗi lần ghi mất khoảng 2 chu kỳ.

### 5.2 Đọc AXI4-Lite từ ADC (11110-11260 ns)

![AXI4-Lite read](waveform/02_axi_read_adc_11110-11260ns.png)

- Kênh R: khi `RVALID` và `RREADY` cùng bằng 1 thì dữ liệu được nhận.
- Lần đọc 1 `RDATA = 0x01010101`, lần đọc 2 `RDATA = 0xA0A0A0A0` (byte được lặp ra cả 4 lane; master chọn lane theo `addr[1:0]`). `0xA0` = 160 chính là mã ADC mà testbench in ra (`gpio_out = 0xa0`).
- `RRESP = 00` (OKAY) suốt đoạn. Cuối đoạn CPU bắt đầu một lần ghi mới (`AWADDR = 0x05`, lưu kết quả vào RAM).

### 5.3 Cầu AXI → APB ghi ký tự ra UART (240-330 ns)

![AXI to APB UART write](waveform/03_axi2apb_uart_write_240-330ns.png)

- ~255 ns: bắt tay AW với `AWADDR = 0xF0`.
- ~265 ns: cầu vào pha **SETUP**: `PSEL_UART = 1`, `PADDR = 0xF0`, `PWRITE = 1`, `PWDATA = 0x4F4F4F4F` (ký tự `'O'`).
- ~275 ns: pha **ACCESS**: `PENABLE = 1` trong một chu kỳ.
- ~285 ns: APB xong, cầu trả `BVALID = 1` về phía AXI.
- Từ AW tới B khoảng 3 chu kỳ: đó là cái giá của việc đi qua cầu sang APB, đổi lại ngoại vi chậm có giao diện rất đơn giản.
- Ở chế độ thường, `PREADY` của UART được nối cứng bằng 1 (xem `src/apb_uart.v`); chỉ khi bật `APB_WAIT` thì nó mới bị giữ thấp 2 chu kỳ.

## 6. Kiểm chứng và các thí nghiệm

Testbench `tb/tb_soc.v` chạy toàn bộ chip với một mô hình ADC analog, một bên nhận UART và module kiểm tra giao thức `tb/amba_checker.v`. Checker theo dõi mọi giao dịch với 5 quy tắc: `VALID` giữ tới `READY`, payload ổn định khi chờ, B chỉ sau AW + W, R chỉ sau AR, APB phải có đúng 1 chu kỳ SETUP và tín hiệu ổn định tới hết ACCESS.

Chương trình trong `prog_rom.v` in `OK`, cấu hình timer (TOP = 255, CMP = 64 → PWM 25 %), rồi lặp: chờ cờ tràn timer, nhận byte UART làm giá trị CMP mới, đọc ADC, lưu vào RAM, xuất ra GPIO và in điện áp, ví dụ `625mV`.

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

**Thí nghiệm bật / tắt** (`make exp`), mọi biến thể đều `TEST PASSED` với 0 lỗi giao thức:

| Biến thể | CPI | Freeze | Flush | Stall | Nhận xét |
|---|---|---|---|---|---|
| Bình thường | 3.10 | 2432 | 546 | 592 | |
| `NO_FORWARDING` | 4.03 | 1869 | 400 | 1909 | Stall tăng từ 592 lên 1909 chu kỳ |
| `APB_WAIT` | 3.60 | 2980 | 456 | 501 | Mỗi truy cập UART dài thêm 2 chu kỳ |
| `AXI_WAIT` | 3.20 | 2559 | 527 | 573 | Mỗi truy cập timer/ADC dài thêm 2 chu kỳ |
| `APB_WAIT + AXI_WAIT` | 3.73 | 3102 | 437 | 483 | Cả hai |

CPI tăng ở mọi thí nghiệm nhưng thời gian chạy gần như không đổi (khoảng 61 µs): chương trình bị giới hạn bởi tốc độ UART (**I/O-bound**). Muốn nhanh hơn thì phải tăng tốc UART chứ không phải CPU. Thí nghiệm cũng cho thấy cơ chế bắt tay giúp thiết kế đúng với mọi tốc độ slave.

Sau tổng hợp, dự án còn chạy **LEC** (netlist tương đương RTL) và **GLS** (netlist cổng chạy lại cùng testbench), xem `scripts/run_lec.sh`, `scripts/run_gls.sh`.

## 7. Kết quả physical design: 100 MHz vs 200 MHz

| Layout 100 MHz | Layout 200 MHz |
|---|---|
| ![Layout 100 MHz](layout/layout_100MHz.png) | ![Layout 200 MHz](layout/layout_200MHz.png) |

Số liệu từ `metrics.json` của LibreLane (thời gian ns, diện tích µm²), bảng gốc: [`layout/signoff_100_vs_200MHz.png`](layout/signoff_100_vs_200MHz.png).

| Chỉ số | 100 MHz | 200 MHz |
|---|---|---|
| Setup WNS | -1.72 | -2.82 |
| Setup TNS | -20.72 | -446.95 |
| Setup violations | 80 | 2047 |
| Hold WS / vi phạm hold | 0.105 / 0 | 0.105 / 0 |
| Cell count | 5403 | 5611 |
| Cell area | 53 805 | 57 608 |
| Core / die area | 93 049 / 103 745 | 93 049 / 103 745 |
| Utilization | 57.8 % | 61.9 % |
| Clock buffers / timing repair buffers | 127 / 834 | 127 / 1043 |
| Wirelength | 132 319 | 137 764 |
| Routing / Magic / KLayout DRC, LVS, Antenna | 0 / 0 / 0, 0, 0 | 0 / 0 / 0, 0, 0 |

**Setup worst slack theo corner** (ns):

| Corner | 100 MHz | 200 MHz |
|---|---|---|
| ff, -40 °C, 1.95 V (max RC) | +5.16 | +1.44 |
| tt, 25 °C, 1.80 V (max RC) | +3.76 | +0.81 |
| ss, 100 °C, 1.60 V (max RC) | **-1.72** | **-2.82** |
| ss, 100 °C, 1.60 V (nom RC) | -1.37 | -2.67 |
| ss, 100 °C, 1.60 V (min RC) | -1.02 | -2.63 |

Nhận xét trung thực:

- Layout sạch về vật lý (0 DRC, 0 LVS, 0 antenna) và **hold đạt ở mọi corner** cho cả hai tần số.
- Ở **100 MHz**, setup đạt ở corner tt và ff nhưng **vẫn âm ở corner chậm ss (WNS -1.72 ns, 80 đường vi phạm)**. Tức là chip chạy đúng ở 100 MHz trong điều kiện điển hình và nhanh, còn ở điều kiện xấu nhất thì tần số an toàn thấp hơn, khoảng 1 / (10 + 1.72) ns ≈ **85 MHz**.
- Ở **200 MHz**, vi phạm tăng mạnh (TNS gấp khoảng 21 lần, số vi phạm gấp khoảng 25 lần); công cụ chèn thêm 209 buffer sửa timing nhưng không cứu được. Đây đúng là mục đích của thí nghiệm "có lỗi": cho thấy timing closure thất bại trông như thế nào.

## 8. Cấu trúc thư mục

```
.
├── README.md
├── code/                         # toàn bộ dự án chạy được (chạy lệnh từ thư mục này)
│   ├── Makefile                  # make sim | exp | synth | sta | lec | gls | flow | flow200 | summary
│   ├── config.json               # LibreLane, 100 MHz
│   ├── config_200mhz.json        # LibreLane, 200 MHz
│   ├── constraints/
│   │   ├── risc8_soc.sdc         # clock 10 ns, uncertainty, I/O delay, load
│   │   └── risc8_soc_200mhz.sdc  # clock 5 ns
│   ├── src/                      # RTL Verilog-2005
│   │   ├── risc8_soc_top.v       # top level của chip
│   │   ├── risc8_pipe.v          # CPU pipeline 5 tầng
│   │   ├── alu.v, regfile.v      # ALU và register file (tái sử dụng từ P4)
│   │   ├── prog_rom.v            # chương trình chạy trên CPU
│   │   ├── axil_master.v         # CPU LD/ST -> AXI4-Lite
│   │   ├── axil_interconnect.v   # 1 master -> 4 slave + default slave DECERR
│   │   ├── axil_ram.v            # slave RAM 16 byte
│   │   ├── axil2reg8.v           # adapter AXI4-Lite -> thanh ghi 8 bit
│   │   ├── axil_timer.v, gp_timer.v                       # timer P3
│   │   ├── axil_adc.v, adc_periph.v, adc_sar.v, adc_to_bcd.v  # ADC
│   │   ├── axil2apb.v            # cầu AXI4-Lite -> APB + giải mã APB
│   │   ├── apb_uart.v, uart_tx.v, uart_rx.v               # UART trên APB
│   │   └── apb_gpio.v            # GPIO trên APB
│   ├── tb/
│   │   ├── tb_soc.v              # testbench toàn chip
│   │   └── amba_checker.v        # checker giao thức AXI4-Lite và APB
│   └── scripts/
│       ├── run_sim.sh, run_experiments.sh   # mô phỏng RTL và các thí nghiệm
│       ├── run_synth.sh                     # tổng hợp Yosys
│       ├── sta.tcl, run_sta.sh              # STA với OpenSTA
│       ├── run_lec.sh, run_gls.sh           # kiểm tra tương đương, mô phỏng cổng
│       └── signoff_summary.cpp              # bảng PASS/FAIL theo corner từ metrics.json
├── waveform/                     # ảnh GTKWave thật + nhật ký mô phỏng
├── layout/                       # ảnh KLayout 100/200 MHz + bảng signoff
└── docs/
    └── P5_RISC8_SoC_Presentation.pptx   # slide thuyết trình dự án
```

## 9. Cách chạy lại dự án

Đã thử trên Ubuntu 24.04 (WSL2). Mọi lệnh chạy trong thư mục `code/`.

```bash
# Công cụ mô phỏng
sudo apt install iverilog gtkwave g++ make

cd code

# 1. Mô phỏng RTL toàn chip  -> dòng cuối: TEST PASSED
make sim
gtkwave sim/tb_soc.vcd          # xem waveform

# 2. Bảng các thí nghiệm forwarding / wait state
make exp
```

Phần backend dùng LibreLane (Docker) và PDK Sky130:

```bash
# Trong tool shell của LibreLane (librelane --dockerized)
make synth        # Yosys
make sta          # OpenSTA trước layout

# Ngoài Ubuntu
make lec          # logic equivalence check
make gls          # gate-level simulation
make flow         # layout 100 MHz -> runs/run_100mhz
make flow200      # layout 200 MHz -> runs/run_200mhz
make summary      # bảng signoff PASS/FAIL theo từng corner
```

Có thể chọn thí nghiệm bằng cách bỏ comment dòng `` `define`` tương ứng trong `tb/tb_soc.v` (`NO_FORWARDING`, `APB_WAIT`, `AXI_WAIT`).

## 10. Bài học rút ra và hướng phát triển

**Bài học**

- Cặp bắt tay `VALID` / `READY` cho phép nối các slave có tốc độ khác nhau mà không phải sửa master: cả 5 biến thể wait state đều đúng.
- Interconnect phải nhớ slave đang phục vụ để phản hồi quay về đúng nơi, và cần default slave để địa chỉ sai không làm treo bus.
- Đặt ngoại vi chậm sau cầu APB giúp giao diện đơn giản, đổi lại mỗi truy cập tốn thêm khoảng 1 chu kỳ.
- Signoff phải xét **mọi corner**: một thiết kế đạt ở tt vẫn có thể trượt ở ss.

**Hướng phát triển**

- Đóng timing ở corner ss tại 100 MHz: pipeline hoá đường quyết định nhánh, thử `FP_CORE_UTIL` thấp hơn, tăng mức sửa timing.
- Cho phép master phát nhiều giao dịch chồng nhau (outstanding transactions) để giảm thời gian freeze do bus.
- Nâng cấp lên AXI4 đầy đủ (burst) cho RAM, thêm DMA hoặc master thứ hai và bộ phân xử (arbiter).
- Thêm ngắt từ UART và ADC vào CPU.

---

*Tác giả: [@Hudo1501](https://github.com/Hudo1501). Dự án capstone P5, khoá VLSI GUVI | HCL.*
