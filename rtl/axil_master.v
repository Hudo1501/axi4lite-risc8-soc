`timescale 1ns/1ps
// ============================================================================
// axil_master.v  -  turns the CPU's LD / ST into AXI4-Lite transactions
// ----------------------------------------------------------------------------
// One transaction at a time. The CPU holds dreq until ddone.
//   ST : AW + W  (address and data)  ->  B  (write response)
//   LD : AR      (address)           ->  R  (read data + response)
// The bus is 32 bits wide. The CPU moves bytes, so:
//   * write: the byte is copied to all 4 lanes, WSTRB enables only the lane
//            addr[1:0]  (e.g. addr 0x02 -> WSTRB = 4'b0100)
//   * read : the slave returns the whole word, the master picks lane addr[1:0]
// Every VALID comes from a flip-flop and stays high until its READY: the two
// basic AXI rules.
// ============================================================================
module axil_master (
    input  wire        clk,
    input  wire        rst_n,
    // CPU side
    input  wire        req,
    input  wire        we,
    input  wire [7:0]  addr,
    input  wire [7:0]  wdata,
    output wire        done,
    output wire [7:0]  rdata,
    // AXI4-Lite master: write address channel
    output reg  [31:0] m_awaddr,
    output wire [2:0]  m_awprot,
    output reg         m_awvalid,
    input  wire        m_awready,
    // write data channel
    output reg  [31:0] m_wdata,
    output reg  [3:0]  m_wstrb,
    output reg         m_wvalid,
    input  wire        m_wready,
    // write response channel
    input  wire [1:0]  m_bresp,
    input  wire        m_bvalid,
    output wire        m_bready,
    // read address channel
    output reg  [31:0] m_araddr,
    output wire [2:0]  m_arprot,
    output reg         m_arvalid,
    input  wire        m_arready,
    // read data channel
    input  wire [31:0] m_rdata,
    input  wire [1:0]  m_rresp,
    input  wire        m_rvalid,
    output wire        m_rready,
    // last response (OKAY = 00, SLVERR = 10, DECERR = 11), for debug
    output reg  [1:0]  last_resp
);

    localparam S_IDLE = 3'd0, S_WRITE = 3'd1, S_BRESP = 3'd2, S_READ = 3'd3, S_RRESP = 3'd4;
    reg [2:0] state;
    reg [1:0] lane;

    assign m_awprot = 3'b000;              // normal, secure, data access
    assign m_arprot = 3'b000;
    assign m_bready = (state == S_BRESP);
    assign m_rready = (state == S_RRESP);

    assign done  = ((state == S_BRESP) && m_bvalid) || ((state == S_RRESP) && m_rvalid);
    assign rdata = m_rdata[{lane, 3'b000} +: 8];

    // AW and W finish independently; the write is accepted when both are done
    wire aw_ok = !m_awvalid || m_awready;
    wire w_ok  = !m_wvalid  || m_wready;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= S_IDLE;
            lane      <= 2'd0;
            m_awaddr  <= 32'h0;  m_awvalid <= 1'b0;
            m_wdata   <= 32'h0;  m_wstrb   <= 4'h0;  m_wvalid <= 1'b0;
            m_araddr  <= 32'h0;  m_arvalid <= 1'b0;
            last_resp <= 2'b00;
        end else begin
            case (state)
                S_IDLE: if (req) begin
                    lane <= addr[1:0];
                    if (we) begin
                        m_awaddr  <= {24'h0, addr};
                        m_awvalid <= 1'b1;
                        m_wdata   <= {4{wdata}};
                        m_wstrb   <= 4'b0001 << addr[1:0];
                        m_wvalid  <= 1'b1;
                        state     <= S_WRITE;
                    end else begin
                        m_araddr  <= {24'h0, addr};
                        m_arvalid <= 1'b1;
                        state     <= S_READ;
                    end
                end
                S_WRITE: begin
                    if (m_awready) m_awvalid <= 1'b0;
                    if (m_wready)  m_wvalid  <= 1'b0;
                    if (aw_ok && w_ok) state <= S_BRESP;
                end
                S_BRESP: if (m_bvalid) begin
                    last_resp <= m_bresp;
                    state     <= S_IDLE;
                end
                S_READ: if (m_arready) begin
                    m_arvalid <= 1'b0;
                    state     <= S_RRESP;
                end
                S_RRESP: if (m_rvalid) begin
                    last_resp <= m_rresp;
                    state     <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
