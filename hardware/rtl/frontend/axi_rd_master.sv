import constants::*;

// AXI3 read master for the instruction cache. A line is one INCR burst of fetch words.
// The cache has a single request in flight and takes every beat when it comes, so the request
// is passed straight through and rready is always high
module axi_rd_master #(
    parameter int LINE_BYTES = ICACHE_LINE_BYTES
) (
    input  logic clk,
    input  logic rst,

    // From the cache
    input  logic                        req_valid,
    output logic                        req_ready,
    input  logic [ADDR_LEN-1:0]         req_addr,       // line aligned
    output logic                        resp_valid,
    output logic [FETCH_PORT_WIDTH-1:0] resp_data,
    output logic                        resp_last,
    output logic                        error,          // a beat came back with an error response, stays set

    // AXI3 read address channel
    output logic [5:0]                  m_axi_arid,
    output logic [ADDR_LEN-1:0]         m_axi_araddr,
    output logic [3:0]                  m_axi_arlen,
    output logic [2:0]                  m_axi_arsize,
    output logic [1:0]                  m_axi_arburst,
    output logic [1:0]                  m_axi_arlock,
    output logic [3:0]                  m_axi_arcache,
    output logic [2:0]                  m_axi_arprot,
    output logic [3:0]                  m_axi_arqos,
    output logic                        m_axi_arvalid,
    input  logic                        m_axi_arready,

    // AXI3 read data channel
    input  logic [FETCH_PORT_WIDTH-1:0] m_axi_rdata,
    input  logic [1:0]                  m_axi_rresp,
    input  logic                        m_axi_rlast,
    input  logic                        m_axi_rvalid,
    output logic                        m_axi_rready
);

    localparam BEATS = LINE_BYTES / FETCH_BYTES;

    if (FETCH_PORT_WIDTH != 64) begin : g_width_check
        $error("axi_rd_master: the Zynq HP port is used at 64 bits");
    end
    if (BEATS > 16) begin : g_burst_check
        $error("axi_rd_master: AXI3 bursts are at most 16 beats");
    end

    // Request
    assign m_axi_arid    = '0;
    assign m_axi_araddr  = req_addr;
    assign m_axi_arlen   = 4'(BEATS - 1);
    assign m_axi_arsize  = 3'($clog2(FETCH_BYTES));
    assign m_axi_arburst = 2'b01;       // INCR
    assign m_axi_arlock  = '0;
    assign m_axi_arcache = 4'b0011;     // normal, bufferable
    assign m_axi_arprot  = '0;
    assign m_axi_arqos   = '0;
    assign m_axi_arvalid = req_valid;
    assign req_ready     = m_axi_arready;

    // Data
    assign m_axi_rready = 1'b1;
    assign resp_valid   = m_axi_rvalid;
    assign resp_data    = m_axi_rdata;
    assign resp_last    = m_axi_rlast;

    always_ff @(posedge clk) begin
        if (rst)                                  error <= 1'b0;
        else if (m_axi_rvalid && m_axi_rresp[1])  error <= 1'b1;    // SLVERR or DECERR
    end
endmodule
