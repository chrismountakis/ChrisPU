import constants::*;

// Data port without a cache: every load and store goes to the DDR over AXI3. It has the interface of the
// D-cache stand-in, so the LSU does not change. Loads are reported as misses in S1 and answered when the data comes
// back (up to LDQ_SIZE reads in flight, matched by id). A store is reported as pending in S1 and done when the write
// response comes back, one store at a time
module dmem_axi (
    input  logic clk,
    input  logic rst,

    // Load request
    input  logic                  ld_req_valid,
    output logic                  ld_req_ready,
    input  logic [ADDR_LEN-1:0]   ld_req_addr,
    input  logic [1:0]            ld_req_size,
    input  logic                  ld_req_signed,
    input  logic [5:0]            ld_req_id,
    input  logic                  ld_s1_kill,

    // Load S1 outcome and response
    output logic                  ld_s1_valid,
    output logic [5:0]            ld_s1_id,
    output logic                  ld_s1_hit,
    output logic                  ld_s1_miss,
    output logic                  ld_s1_nack,
    output logic                  ld_resp_valid,
    output logic [5:0]            ld_resp_id,
    output logic [DATA_LEN-1:0]   ld_resp_data,
    output logic                  ld_resp_err,

    // Store request
    input  logic                  st_req_valid,
    output logic                  st_req_ready,
    input  logic [ADDR_LEN-1:0]   st_req_addr,
    input  logic [1:0]            st_req_size,
    input  logic [DATA_LEN-1:0]   st_req_wdata,
    input  logic [STQ_ADDR_W-1:0] st_req_id,

    // Store S1 outcome and completion
    output logic                  st_s1_valid,
    output logic [STQ_ADDR_W-1:0] st_s1_id,
    output logic                  st_s1_ack,
    output logic                  st_s1_nack,
    output logic                  st_s1_pending,
    output logic                  st_done_valid,
    output logic [STQ_ADDR_W-1:0] st_done_id,

    output logic                  error,            // an access came back with an error response, stays set

    // AXI3 read address and data channels
    output logic [3:0]            dbg,          // {read address pending, w pending, aw pending, store busy}
    output logic [5:0]            m_axi_arid,
    output logic [ADDR_LEN-1:0]   m_axi_araddr,
    output logic [3:0]            m_axi_arlen,
    output logic [2:0]            m_axi_arsize,
    output logic [1:0]            m_axi_arburst,
    output logic [1:0]            m_axi_arlock,
    output logic [3:0]            m_axi_arcache,
    output logic [2:0]            m_axi_arprot,
    output logic [3:0]            m_axi_arqos,
    output logic                  m_axi_arvalid,
    input  logic                  m_axi_arready,
    input  logic [5:0]            m_axi_rid,
    input  logic [63:0]           m_axi_rdata,
    input  logic [1:0]            m_axi_rresp,
    input  logic                  m_axi_rlast,
    input  logic                  m_axi_rvalid,
    output logic                  m_axi_rready,

    // AXI3 write address, data and response channels
    output logic [5:0]            m_axi_awid,
    output logic [ADDR_LEN-1:0]   m_axi_awaddr,
    output logic [3:0]            m_axi_awlen,
    output logic [2:0]            m_axi_awsize,
    output logic [1:0]            m_axi_awburst,
    output logic [1:0]            m_axi_awlock,
    output logic [3:0]            m_axi_awcache,
    output logic [2:0]            m_axi_awprot,
    output logic [3:0]            m_axi_awqos,
    output logic                  m_axi_awvalid,
    input  logic                  m_axi_awready,
    output logic [5:0]            m_axi_wid,
    output logic [63:0]           m_axi_wdata,
    output logic [7:0]            m_axi_wstrb,
    output logic                  m_axi_wlast,
    output logic                  m_axi_wvalid,
    input  logic                  m_axi_wready,
    input  logic [5:0]            m_axi_bid,
    input  logic [1:0]            m_axi_bresp,
    input  logic                  m_axi_bvalid,
    output logic                  m_axi_bready
);

    localparam IDS = LDQ_SIZE;      // reads in flight: one per load queue entry

    // What the AXI side does not hand back: how to cut the data out of the beat
    typedef struct packed {
        logic [2:0] lane;       // byte address inside the 64-bit beat
        logic [1:0] size;
        logic       is_signed;
    } ld_meta_t;

    // Byte lanes of an access inside the 64-bit beat
    function automatic logic [7:0] strobes(input logic [2:0] lane, input logic [1:0] size);
        logic [7:0] bytes;
        case (size)
            2'd0:    bytes = 8'b0000_0001;
            2'd1:    bytes = 8'b0000_0011;
            default: bytes = 8'b0000_1111;
        endcase
        return bytes << lane;
    endfunction

    // LOADS: the request waits one cycle in S1, where the LSU can still kill it, then its read address is offered
    typedef struct packed {
        logic [ADDR_LEN-1:0] addr;
        logic [1:0]          size;
        logic                is_signed;
        logic [5:0]          id;
    } ld_req_t;

    ld_req_t s_req, a_req;
    logic    s_valid, a_valid;

    assign ld_req_ready = !s_valid && !a_valid;

    always_ff @(posedge clk) begin
        if (rst) begin
            s_valid <= 1'b0;
            a_valid <= 1'b0;
        end else begin
            s_valid <= ld_req_valid && ld_req_ready;
            if (s_valid && !ld_s1_kill)         a_valid <= 1'b1;
            else if (m_axi_arready)             a_valid <= 1'b0;
        end

        if (ld_req_valid && ld_req_ready)
            s_req <= '{addr: ld_req_addr, size: ld_req_size, is_signed: ld_req_signed, id: ld_req_id};
        if (s_valid && !ld_s1_kill)
            a_req <= s_req;
    end

    ld_meta_t meta [IDS];

    always_ff @(posedge clk) begin
        if (s_valid && !ld_s1_kill)
            meta[s_req.id[LDQ_ADDR_W-1:0]] <= '{lane: s_req.addr[2:0], size: s_req.size, is_signed: s_req.is_signed};
    end

    assign ld_s1_valid = s_valid && !ld_s1_kill;
    assign ld_s1_id    = s_req.id;
    assign ld_s1_hit   = 1'b0;
    assign ld_s1_miss  = ld_s1_valid;
    assign ld_s1_nack  = 1'b0;

    assign m_axi_arvalid = a_valid;
    assign m_axi_arid    = a_req.id;
    assign m_axi_araddr  = a_req.addr;
    assign m_axi_arlen   = '0;
    assign m_axi_arsize  = 3'(a_req.size);
    assign m_axi_arburst = 2'b01;
    assign m_axi_arlock  = '0;
    assign m_axi_arcache = 4'b0011;
    assign m_axi_arprot  = '0;
    assign m_axi_arqos   = '0;

    // The beat is registered, then cut and extended
    logic [5:0]  r_id;
    logic [63:0] r_data;
    logic        r_err, r_valid;

    assign m_axi_rready = 1'b1;

    always_ff @(posedge clk) begin
        r_valid <= !rst && m_axi_rvalid;
        r_id    <= m_axi_rid;
        r_data  <= m_axi_rdata;
        r_err   <= m_axi_rresp[1];
    end

    ld_meta_t            r_meta;
    logic [63:0]         r_shifted;

    always_comb begin
        r_meta    = meta[r_id[LDQ_ADDR_W-1:0]];
        r_shifted = r_data >> (8 * r_meta.lane);
        case (r_meta.size)
            2'd0:    ld_resp_data = r_meta.is_signed ? {{(DATA_LEN-8){r_shifted[7]}},   r_shifted[7:0]}
                                                     : {{(DATA_LEN-8){1'b0}},           r_shifted[7:0]};
            2'd1:    ld_resp_data = r_meta.is_signed ? {{(DATA_LEN-16){r_shifted[15]}}, r_shifted[15:0]}
                                                     : {{(DATA_LEN-16){1'b0}},          r_shifted[15:0]};
            default: ld_resp_data = r_shifted[DATA_LEN-1:0];
        endcase
    end

    assign ld_resp_valid = r_valid;
    assign ld_resp_id    = r_id;
    assign ld_resp_err   = r_err;

    // STORES: one at a time. It is pending in S1, the write response completes it
    logic                  st_busy, st_s1_q, aw_pend, w_pend;
    logic [ADDR_LEN-1:0]   st_addr;
    logic [1:0]            st_size;
    logic [DATA_LEN-1:0]   st_data;
    logic [STQ_ADDR_W-1:0] st_id;
    logic                  done_q;

    assign st_req_ready = !st_busy;

    always_ff @(posedge clk) begin
        if (rst) begin
            st_busy <= 1'b0;
            st_s1_q <= 1'b0;
            aw_pend <= 1'b0;
            w_pend  <= 1'b0;
            done_q  <= 1'b0;
        end else begin
            st_s1_q <= st_req_valid && st_req_ready;
            done_q  <= m_axi_bvalid && m_axi_bready;

            if (st_req_valid && st_req_ready) begin
                st_busy <= 1'b1;
                aw_pend <= 1'b1;
                w_pend  <= 1'b1;
            end else begin
                if (m_axi_awvalid && m_axi_awready) aw_pend <= 1'b0;
                if (m_axi_wvalid  && m_axi_wready)  w_pend  <= 1'b0;
                if (m_axi_bvalid  && m_axi_bready)  st_busy <= 1'b0;
            end
        end

        if (st_req_valid && st_req_ready) begin
            st_addr <= st_req_addr;
            st_size <= st_req_size;
            st_data <= st_req_wdata;
            st_id   <= st_req_id;
        end
    end

    assign dbg = {a_valid, w_pend, aw_pend, st_busy};

    assign st_s1_valid   = st_s1_q;
    assign st_s1_id      = st_id;
    assign st_s1_ack     = 1'b0;
    assign st_s1_nack    = 1'b0;
    assign st_s1_pending = st_s1_q;
    assign st_done_valid = done_q;
    assign st_done_id    = st_id;

    assign m_axi_awvalid = aw_pend;
    assign m_axi_awid    = 6'(st_id);
    assign m_axi_awaddr  = st_addr;
    assign m_axi_awlen   = '0;
    assign m_axi_awsize  = 3'(st_size);
    assign m_axi_awburst = 2'b01;
    assign m_axi_awlock  = '0;
    assign m_axi_awcache = 4'b0011;
    assign m_axi_awprot  = '0;
    assign m_axi_awqos   = '0;

    assign m_axi_wvalid = w_pend;
    assign m_axi_wid    = 6'(st_id);
    assign m_axi_wdata  = 64'(st_data) << (8 * st_addr[2:0]);
    assign m_axi_wstrb  = strobes(st_addr[2:0], st_size);
    assign m_axi_wlast  = 1'b1;
    assign m_axi_bready = 1'b1;

    always_ff @(posedge clk) begin
        if (rst)                                                error <= 1'b0;
        else if ((m_axi_rvalid && m_axi_rresp[1]) || (m_axi_bvalid && m_axi_bresp[1])) error <= 1'b1;
    end
endmodule
