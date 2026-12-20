// ============================================================================
// tb_soc.v  -  self-checking testbench for risc8_soc_top (the whole P5 chip)
// ----------------------------------------------------------------------------
// Models the analog half of the ADC (sample & hold, 8-bit DAC, comparator)
// with real numbers, and checks:
//   1. after reset the CPU prints "OK\r\n"                 (UART via APB)
//   2. vin = 0.625 V  ->  the CPU prints "625mV"            (ADC via AXI-Lite)
//      and gpio_out shows the ADC code 160 (0xA0)          (RAM + GPIO)
//   3. pwm_out: 128 clocks high, 384 low = 25 %            (timer via AXI-Lite)
//   4. a rising edge on cap_in sets timer_irq              (timer capture)
//   5. the byte 0x80 sent into uart_rx makes the PWM 50 %  (UART RX -> timer)
//   6. vin = 0.300 V  ->  "296mV", gpio_out = 76 (0x4C)
//   7. no bus error, and (RTL only) the AXI4-Lite and APB protocol rules
// RTL:   iverilog -g2005 -o sim/soc.out tb/tb_soc.v tb/amba_checker.v src/*.v
// Gate:  compile with -DGATE_LEVEL and the netlist (real 868 clocks per bit)
// Experiment switches: remove the // at the start of one line below.
// They change the RTL too, because this file is compiled first.
// ============================================================================
`timescale 1ns/1ps
// `define NO_FORWARDING   // forwarding OFF (the pipeline stalls instead)
// `define APB_WAIT        // 2 wait states on every UART access (APB)
// `define AXI_WAIT        // 2 wait states on every timer / ADC access (AXI)

module tb_soc;

`ifdef GATE_LEVEL
    localparam CPB = 868;       // the netlist was built with the default value
`else
    localparam CPB = 16;        // short bit time for fast RTL simulation
`endif
    localparam CLK_PERIOD = 10.0;                // 100 MHz
    localparam BIT_TIME   = CPB * CLK_PERIOD;    // ns per UART bit

    reg        clk     = 1'b0;
    reg        rst_n   = 1'b0;
    reg        uart_rx = 1'b1;                   // idle line is high
    reg        cap_in  = 1'b0;
    wire       uart_tx, pwm_out, timer_irq, adc_sample, adc_cmp, bus_err, halted;
    wire [7:0] gpio_out, adc_dac;

    always #(CLK_PERIOD / 2.0) clk = ~clk;

    // ---------------- device under test ----------------
`ifdef GATE_LEVEL
    risc8_soc_top dut (
`else
    risc8_soc_top #(.CLKS_PER_BIT(CPB)) dut (
`endif
        .clk (clk), .rst_n (rst_n),
        .uart_rx (uart_rx), .uart_tx (uart_tx),
        .gpio_out (gpio_out),
        .cap_in (cap_in), .pwm_out (pwm_out), .timer_irq (timer_irq),
        .adc_dac (adc_dac), .adc_sample (adc_sample), .adc_cmp (adc_cmp),
        .bus_err (bus_err), .halted (halted)
    );

    // ---------------- analog model of the ADC front end ----------------
    real vin   = 0.625;          // input voltage (volts), changed by the test
    real vhold = 0.0;            // voltage on the hold capacitor
    real vdac;                   // DAC output: code / 256 x 1.0 V
    always @(posedge clk) if (adc_sample === 1'b1) vhold <= vin;   // sample & hold
    always @(*) vdac = adc_dac / 256.0;
    assign adc_cmp = (vhold >= vdac);                               // comparator

`ifndef GATE_LEVEL
    // ---------------- protocol checkers on the real bus signals ----------------
    axil_checker chk_axi (
        .clk (clk), .rst_n (rst_n),
        .awaddr (dut.awaddr), .awvalid (dut.awvalid), .awready (dut.awready),
        .wdata (dut.wdata), .wstrb (dut.wstrb), .wvalid (dut.wvalid), .wready (dut.wready),
        .bresp (dut.bresp), .bvalid (dut.bvalid), .bready (dut.bready),
        .araddr (dut.araddr), .arvalid (dut.arvalid), .arready (dut.arready),
        .rdata (dut.rdata), .rresp (dut.rresp), .rvalid (dut.rvalid), .rready (dut.rready)
    );
    apb_checker chk_apb (
        .clk (clk), .rst_n (rst_n),
        .psel (dut.psel_uart | dut.psel_gpio), .penable (dut.penable), .pwrite (dut.pwrite),
        .paddr (dut.paddr), .pwdata (dut.pwdata),
        .pready (dut.psel_uart ? dut.pready_uart : dut.pready_gpio)
    );

    // ---------------- pipeline statistics ----------------
    integer n_cycles = 0, n_retired = 0, n_stall = 0, n_freeze = 0, n_flush = 0;
    always @(posedge clk) if (rst_n) begin
        n_cycles = n_cycles + 1;
        if (dut.u_cpu.retire)          n_retired = n_retired + 1;
        if (dut.u_cpu.freeze)          n_freeze  = n_freeze  + 1;
        else if (dut.u_cpu.ex_take)    n_flush   = n_flush   + 1;
        else if (dut.u_cpu.stall_id)   n_stall   = n_stall   + 1;
    end
`endif

    // ---------------- UART monitor: decodes uart_tx into lines ----------------
    integer   n_bytes = 0, n_lines = 0;
    reg [7:0] b;
    reg [8*8-1:0] line_buf = 0, last_line = 0;    // up to 8 characters
    integer   i;

    initial begin : monitor
        forever begin
            @(negedge uart_tx);                   // start bit begins
            #(BIT_TIME * 1.5);                    // middle of bit 0
            for (i = 0; i < 8; i = i + 1) begin
                b[i] = uart_tx;
                #(BIT_TIME);
            end
            if (uart_tx !== 1'b1) $display("[%0t] ERROR: bad stop bit", $time);
            n_bytes = n_bytes + 1;
            if (b == 8'h0A) begin                  // end of a line
                last_line = line_buf;
                line_buf  = 0;
                n_lines   = n_lines + 1;
                $display("[%0t] uart_tx line %0d: \"%0s\"", $time, n_lines, last_line);
            end else if (b != 8'h0D) begin
                line_buf = {line_buf[8*7-1:0], b};
            end
        end
    end

    // ---------------- helpers ----------------
    integer errors = 0;

    task send_byte(input [7:0] data);              // into uart_rx
        integer k;
        begin
            uart_rx = 1'b0;  #(BIT_TIME);          // start bit
            for (k = 0; k < 8; k = k + 1) begin
                uart_rx = data[k];  #(BIT_TIME);
            end
            uart_rx = 1'b1;  #(BIT_TIME);          // stop bit
        end
    endtask

    task wait_lines(input integer n);              // until n lines were printed
        integer guard;
        begin
            guard = 0;
            while (n_lines < n && guard < 400) begin
                #(BIT_TIME * 10);
                guard = guard + 1;
            end
            if (n_lines < n) begin
                $display("ERROR: line %0d never arrived", n);
                errors = errors + 1;
            end
        end
    endtask

    task check_line(input [8*8-1:0] expect);
        if (last_line !== expect) begin
            $display("ERROR: line = \"%0s\", expected \"%0s\"", last_line, expect);
            errors = errors + 1;
        end
    endtask

    task check_gpio(input [7:0] expect);
        if (gpio_out !== expect) begin
            $display("ERROR: gpio_out = 0x%02h, expected 0x%02h", gpio_out, expect);
            errors = errors + 1;
        end else
            $display("[%0t] gpio_out = 0x%02h  (ADC code %0d)", $time, gpio_out, gpio_out);
    endtask

    task check_pwm(input integer hi_exp, input integer lo_exp);   // in clocks
        integer hi, lo;
        begin
            hi = 0;  lo = 0;
            @(posedge pwm_out);
            @(negedge clk);                         // look in the middle of each clock
            while (pwm_out === 1'b1) begin hi = hi + 1; @(negedge clk); end
            while (pwm_out === 1'b0) begin lo = lo + 1; @(negedge clk); end
            $display("[%0t] pwm_out: %0d clocks high, %0d low  (duty %0d %%)",
                     $time, hi, lo, hi * 100 / (hi + lo));
            if (hi !== hi_exp || lo !== lo_exp) begin
                $display("ERROR: expected %0d high, %0d low", hi_exp, lo_exp);
                errors = errors + 1;
            end
        end
    endtask

    // ---------------- test sequence ----------------
    integer start_line;
    initial begin
`ifndef GATE_LEVEL
`ifndef NO_VCD
        $dumpfile("tb_soc.vcd");                   // waveform for GTKWave (RTL only)
        $dumpvars(0, tb_soc);
`endif
`endif
        #(CLK_PERIOD * 10);
        rst_n = 1'b1;

        // 1. boot message
        wait_lines(1);
        check_line("OK");

        // 2. first ADC line at vin = 0.625 V
        wait_lines(2);
        check_line("625mV");
        check_gpio(8'hA0);

        // 3. PWM 25 %: CMP = 64, TOP = 255, one tick every 2 clocks
        check_pwm(128, 384);

        // 4. input capture: a rising edge on cap_in -> CAP flag -> timer_irq
        cap_in = 1'b1;
        repeat (10) @(posedge clk);
        cap_in = 1'b0;
        if (timer_irq !== 1'b1) begin
            $display("ERROR: timer_irq did not rise after the capture edge");
            errors = errors + 1;
        end else
            $display("[%0t] timer_irq = 1 after the capture edge", $time);

        // 5. send 0x80 -> the program makes it the new compare value (50 %)
        send_byte(8'h80);
        wait_lines(n_lines + 1);
        check_pwm(256, 256);

        // 6. new input voltage; the line printed after the next one has it
        vin = 0.300;
        start_line = n_lines;
        wait_lines(start_line + 2);
        check_line("296mV");
        check_gpio(8'h4C);

        // 7. bus and protocol
        if (bus_err !== 1'b0) begin
            $display("ERROR: bus_err = 1 (a slave answered SLVERR or DECERR)");
            errors = errors + 1;
        end
        finish_test;
    end

    // ---------------- final report (also used by the timeout) ----------------
    task finish_test;
        begin
            if (halted) begin
                $display("ERROR: CPU halted unexpectedly");
                errors = errors + 1;
            end
`ifndef GATE_LEVEL
            chk_axi.report;
            chk_apb.report;
            errors = errors + chk_axi.errors + chk_apb.errors;
            $display("Pipeline: %0d instructions in %0d cycles, CPI = %0d.%02d", n_retired, n_cycles,
                     n_cycles / n_retired, (n_cycles * 100 / n_retired) % 100);
            $display("Lost cycles: %0d bus wait (freeze), %0d branch flush, %0d hazard stall",
                     n_freeze, n_flush, n_stall);
`endif
            if (errors == 0) $display("TEST PASSED");
            else             $display("TEST FAILED (%0d errors)", errors);
            $finish;
        end
    endtask

    // ---------------- safety timeout ----------------
    initial begin
        #(BIT_TIME * 10 * 3000);
        $display("ERROR: timeout");
        errors = errors + 1;
        finish_test;
    end

endmodule
