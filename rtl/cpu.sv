module ChrisPU (
    input  logic clk,
    input  logic rst,

    // AXI4-Lite ctrl en flag
    input  logic en,

    // Instruction cache refills: AXI3 read master to the DDR
    output logic [5:0]                    m_axi_i_arid,
    output logic [ADDR_LEN-1:0]           m_axi_i_araddr,
    output logic [3:0]                    m_axi_i_arlen,
    output logic [2:0]                    m_axi_i_arsize,
    output logic [1:0]                    m_axi_i_arburst,
    output logic [1:0]                    m_axi_i_arlock,
    output logic [3:0]                    m_axi_i_arcache,
    output logic [2:0]                    m_axi_i_arprot,
    output logic [3:0]                    m_axi_i_arqos,
    output logic                          m_axi_i_arvalid,
    input  logic                          m_axi_i_arready,
    input  logic [FETCH_PORT_WIDTH-1:0]   m_axi_i_rdata,
    input  logic [1:0]                    m_axi_i_rresp,
    input  logic                          m_axi_i_rlast,
    input  logic                          m_axi_i_rvalid,
    output logic                          m_axi_i_rready,

    // Data loads and stores: AXI3 master to the DDR, no cache yet
    output logic [5:0]                    m_axi_d_arid,
    output logic [ADDR_LEN-1:0]           m_axi_d_araddr,
    output logic [3:0]                    m_axi_d_arlen,
    output logic [2:0]                    m_axi_d_arsize,
    output logic [1:0]                    m_axi_d_arburst,
    output logic [1:0]                    m_axi_d_arlock,
    output logic [3:0]                    m_axi_d_arcache,
    output logic [2:0]                    m_axi_d_arprot,
    output logic [3:0]                    m_axi_d_arqos,
    output logic                          m_axi_d_arvalid,
    input  logic                          m_axi_d_arready,
    input  logic [5:0]                    m_axi_d_rid,
    input  logic [63:0]                   m_axi_d_rdata,
    input  logic [1:0]                    m_axi_d_rresp,
    input  logic                          m_axi_d_rlast,
    input  logic                          m_axi_d_rvalid,
    output logic                          m_axi_d_rready,
    output logic [5:0]                    m_axi_d_awid,
    output logic [ADDR_LEN-1:0]           m_axi_d_awaddr,
    output logic [3:0]                    m_axi_d_awlen,
    output logic [2:0]                    m_axi_d_awsize,
    output logic [1:0]                    m_axi_d_awburst,
    output logic [1:0]                    m_axi_d_awlock,
    output logic [3:0]                    m_axi_d_awcache,
    output logic [2:0]                    m_axi_d_awprot,
    output logic [3:0]                    m_axi_d_awqos,
    output logic                          m_axi_d_awvalid,
    input  logic                          m_axi_d_awready,
    output logic [5:0]                    m_axi_d_wid,
    output logic [63:0]                   m_axi_d_wdata,
    output logic [7:0]                    m_axi_d_wstrb,
    output logic                          m_axi_d_wlast,
    output logic                          m_axi_d_wvalid,
    input  logic                          m_axi_d_wready,
    input  logic [5:0]                    m_axi_d_bid,
    input  logic [1:0]                    m_axi_d_bresp,
    input  logic                          m_axi_d_bvalid,
    output logic                          m_axi_d_bready,

    // A memory access came back with an error response (stays set)
    output logic                          ic_error,
    output logic                          dc_error,
    output logic [31:0]                   dbg,          // {dmem_axi[3:0], lsu[23:0], dc_error, ic_error, illegal, done}

    // AXI-4 Lite ctrl done flag
    output logic done_flag,
    output logic illegal_flag   // done because of illegal instruction
    
`ifdef RVFI
    ,
    // RISC-V Formal Interface, one channel per commit lane (flat, riscv-formal layout)
    output logic [ISSUE_WIDTH-1:0]                  rvfi_valid,
    output logic [ISSUE_WIDTH*64-1:0]               rvfi_order,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_insn,
    output logic [ISSUE_WIDTH-1:0]                  rvfi_trap,
    output logic [ISSUE_WIDTH-1:0]                  rvfi_halt,
    output logic [ISSUE_WIDTH-1:0]                  rvfi_intr,
    output logic [ISSUE_WIDTH*2-1:0]                rvfi_mode,
    output logic [ISSUE_WIDTH*2-1:0]                rvfi_ixl,
    output logic [ISSUE_WIDTH*5-1:0]                rvfi_rs1_addr,
    output logic [ISSUE_WIDTH*5-1:0]                rvfi_rs2_addr,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_rs1_rdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_rs2_rdata,
    output logic [ISSUE_WIDTH*5-1:0]                rvfi_rd_addr,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_rd_wdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_pc_rdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_pc_wdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_mem_addr,
    output logic [ISSUE_WIDTH*4-1:0]                rvfi_mem_rmask,
    output logic [ISSUE_WIDTH*4-1:0]                rvfi_mem_wmask,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_mem_rdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_mem_wdata
`endif
);

    // Problem if we put it above module dcl
    import constants::*;

    // rollback from ROB,
    // flush also covers a mispredict and empties the frontend
    logic rollback;
    logic flush;

    // CDB
    logic [NUM_WB_PORTS-1:0]                   cdb_valid;
    logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] cdb_prd;
    logic [NUM_WB_PORTS-1:0][DATA_LEN-1:0]     cdb_data;

    // ALU EXE bypass (the CDB carries the same results one cycle later)
    logic [INT_ISSUE_PORTS-1:0]                   byp_valid;
    logic [INT_ISSUE_PORTS-1:0][PRF_ADDR_LEN-1:0] byp_prd;
    logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]     byp_data;

    // Wakeups, one per writeback port
    // To issue queue and busy table
    wakeup_t [NUM_WB_PORTS-1:0] wakeup;

    // Branch update, from the branch unit to the whole core
    brupdate_t brupdate;

    assign flush = rollback || brupdate.mispredict;

    logic div_busy; // divider is occupied

    // PHYSICAL REGISTER FILE (PRF)
    logic [PRF_READ_PORTS-1:0][PRF_ADDR_LEN-1:0]  prf_rd_addr;
    logic [PRF_READ_PORTS-1:0][DATA_LEN-1:0]      prf_rd_data;

    logic [INT_ISSUE_PORTS-1:0][PRF_ADDR_LEN-1:0] prf_rs1_addr, prf_rs2_addr;
    logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]     prf_rs1_data, prf_rs2_data;

    // Ports 2*INT_ISSUE_PORTS and +1 (indices 4,5 today): the LSU's AGU
    // base-register read and STQ store-data read (M6).
    localparam PRF_AGU_RD   = 2 * INT_ISSUE_PORTS;
    localparam PRF_SDATA_RD = 2 * INT_ISSUE_PORTS + 1;

    logic [PRF_ADDR_LEN-1:0] agu_prf_rs1_addr;
    logic [DATA_LEN-1:0]     agu_prf_rs1_data;
    logic [PRF_ADDR_LEN-1:0] dgen_prf_rs2_addr;
    logic [DATA_LEN-1:0]     dgen_prf_rs2_data;

    // Int issue port p reads on PRF ports 2p (rs1) and 2p+1 (rs2)
    always_comb begin
        for (int p = 0; p < INT_ISSUE_PORTS; p++) begin
            prf_rd_addr[2*p]   = prf_rs1_addr[p];
            prf_rd_addr[2*p+1] = prf_rs2_addr[p];
            prf_rs1_data[p]    = prf_rd_data[2*p];
            prf_rs2_data[p]    = prf_rd_data[2*p+1];
        end
        prf_rd_addr[PRF_AGU_RD]   = agu_prf_rs1_addr;
        prf_rd_addr[PRF_SDATA_RD] = dgen_prf_rs2_addr;
    end

    assign agu_prf_rs1_data = prf_rd_data[PRF_AGU_RD];
    assign dgen_prf_rs2_data = prf_rd_data[PRF_SDATA_RD];

    prf prf_inst (
        .clk      (clk),
        .rd_addr  (prf_rd_addr),
        .rd_data  (prf_rd_data),
        .byp_valid(byp_valid),
        .byp_prd  (byp_prd),
        .byp_data (byp_data),
        .wen      (cdb_valid),
        .wr_addr  (cdb_prd),
        .wr_data  (cdb_data)
    );

    // REORDER BUFFER (ROB)
    logic [ROB_ADDR_W-1:0] rob_tail_idx;
    logic [ROB_ADDR_W-1:0] rob_head_idx;
    logic [ISSUE_CNT_W-1:0] rob_ready_count;
    logic                  rob_empty;
    logic                  rob_head_halt;
    logic                  rob_head_illegal;

    logic [ISSUE_WIDTH-1:0] dis_rob_en;
    uop_t [ISSUE_WIDTH-1:0] dis_rob_uop;

    logic [ISSUE_WIDTH-1:0]               com_valid;
    rob_uop_t [ISSUE_WIDTH-1:0]           com_uop;
    logic [ISSUE_WIDTH-1:0]               com_exc;
    logic [ISSUE_WIDTH-1:0][DATA_LEN-1:0] com_result;     // Result value at commit

    logic [NUM_WB_PORTS-1:0]                  rob_wb_valid;
    logic [NUM_WB_PORTS-1:0][ROB_ADDR_W-1:0]  rob_wb_idx;
    logic [NUM_WB_PORTS-1:0]                  rob_wb_exc;
    logic [NUM_WB_PORTS-1:0][DATA_LEN-1:0]    rob_wb_data;

    // WB port WB_LSU (memory pipeline) — driven from lsu_inst below
    logic                    lsu_wb_valid;
    logic [PRF_ADDR_LEN-1:0] lsu_wb_prd;
    logic [ROB_ADDR_W-1:0]   lsu_wb_rob_idx;
    logic [DATA_LEN-1:0]     lsu_wb_data;
    logic                    lsu_wb_err;

    logic                    lsu_stq_clr_bsy_valid;
    logic [ROB_ADDR_W-1:0]   lsu_stq_clr_bsy_idx;

    assign cdb_valid[WB_LSU]    = lsu_wb_valid;
    assign cdb_prd[WB_LSU]      = lsu_wb_prd;
    assign cdb_data[WB_LSU]     = lsu_wb_data;
    assign rob_wb_valid[WB_LSU] = lsu_wb_valid;
    assign rob_wb_idx[WB_LSU]   = lsu_wb_rob_idx;
    assign rob_wb_exc[WB_LSU]   = lsu_wb_err;
    assign rob_wb_data[WB_LSU]  = lsu_wb_data;


    rob rob_inst (
        .clk                  (clk),
        .rst                  (rst),

        .enq_valid            (dis_rob_en),
        .enq_uop              (dis_rob_uop),
        .enq_starts_bsy       (2'b11),
        .enq_starts_unsafe    (2'b00),
        .enq_exc              (2'b00),

        .rob_tail_idx         (rob_tail_idx),
        .rob_head_idx         (rob_head_idx),
        .ready_count          (rob_ready_count),
        .empty                (rob_empty),
        .head_halt            (rob_head_halt),
        .head_illegal         (rob_head_illegal),

        .wb_valid             (rob_wb_valid),
        .wb_idx               (rob_wb_idx),
        .wb_exc               (rob_wb_exc),
        .wb_data              (rob_wb_data),

        .stq_clr_bsy_valid    (lsu_stq_clr_bsy_valid),
        .stq_clr_bsy_idx      (lsu_stq_clr_bsy_idx),
        .lsu_clr_unsafe_valid (1'b0),
        .lsu_clr_unsafe_idx   ('0),

        .brupdate             (brupdate),

        .com_valid            (com_valid),
        .com_uop              (com_uop),
        .com_exc              (com_exc),
        .rollback             (rollback),
        .com_result           (com_result)
    );

    // FRONTEND: fetch, skid buffer and predecode (the prediction check)
    logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] fetch_inst;
    logic [ADDR_LEN-1:0]                   fetch_pc;
    fetch_pred_t                           fetch_pred;
    logic [ISSUE_WIDTH-1:0]                inst_valid;
    logic [ISSUE_WIDTH-1:0]                inst_pred_taken;
    logic [ISSUE_WIDTH-1:0][RAS_PTR_W-1:0] inst_ras_ptr;
    logic [ADDR_LEN-1:0]                   ret_target;
    logic [ISSUE_WIDTH-1:0]                fetch_is_ret;
    logic                                  q_ready;

    // I-cache line refills
    logic                        ic_req_valid, ic_req_ready;
    logic [ADDR_LEN-1:0]         ic_req_addr;
    logic                        ic_resp_valid, ic_resp_last;
    logic [FETCH_PORT_WIDTH-1:0] ic_resp_data;

    fetch_stage fetch_inst_stage (
        .clk             (clk),
        .rst             (rst),
        .en              (en),

        .brupdate        (brupdate),
        .rollback        (rollback),

        .q_ready         (q_ready),
        .fetch_inst      (fetch_inst),
        .fetch_pc        (fetch_pc),
        .fetch_pred      (fetch_pred),
        .inst_valid      (inst_valid),
        .inst_pred_taken (inst_pred_taken),
        .inst_ras_ptr    (inst_ras_ptr),
        .fetch_is_ret    (fetch_is_ret),
        .ret_target      (ret_target),

        .ic_req_valid    (ic_req_valid),
        .ic_req_ready    (ic_req_ready),
        .ic_req_addr     (ic_req_addr),
        .ic_resp_valid   (ic_resp_valid),
        .ic_resp_data    (ic_resp_data),
        .ic_resp_last    (ic_resp_last)
    );

    axi_rd_master axi_rd_master_inst (
        .clk           (clk),
        .rst           (rst),
        .req_valid     (ic_req_valid),
        .req_ready     (ic_req_ready),
        .req_addr      (ic_req_addr),
        .resp_valid    (ic_resp_valid),
        .resp_data     (ic_resp_data),
        .resp_last     (ic_resp_last),
        .error         (ic_error),
        .m_axi_arid    (m_axi_i_arid),
        .m_axi_araddr  (m_axi_i_araddr),
        .m_axi_arlen   (m_axi_i_arlen),
        .m_axi_arsize  (m_axi_i_arsize),
        .m_axi_arburst (m_axi_i_arburst),
        .m_axi_arlock  (m_axi_i_arlock),
        .m_axi_arcache (m_axi_i_arcache),
        .m_axi_arprot  (m_axi_i_arprot),
        .m_axi_arqos   (m_axi_i_arqos),
        .m_axi_arvalid (m_axi_i_arvalid),
        .m_axi_arready (m_axi_i_arready),
        .m_axi_rdata   (m_axi_i_rdata),
        .m_axi_rresp   (m_axi_i_rresp),
        .m_axi_rlast   (m_axi_i_rlast),
        .m_axi_rvalid  (m_axi_i_rvalid),
        .m_axi_rready  (m_axi_i_rready)
    );

    // DECODE STAGE
    logic [ISSUE_CNT_W-1:0] dec_valid_count;
    uop_t [ISSUE_WIDTH-1:0] dec_uop;

    decode_stage decode_inst (
        .fetch_inst      (fetch_inst),
        .fetch_pc        (fetch_pc),
        .fetch_pred      (fetch_pred),
        .inst_valid      (inst_valid),
        .inst_pred_taken (inst_pred_taken),
        .inst_ras_ptr    (inst_ras_ptr),
        .fetch_is_ret    (fetch_is_ret),
        .ret_target      (ret_target),
        .dec_valid_count (dec_valid_count),
        .dec_uop         (dec_uop)
    );

    // DECODE-RENAME QUEUE
    logic [ISSUE_WIDTH-1:0] q_valid;
    uop_t [ISSUE_WIDTH-1:0] q_uop;
    logic [ISSUE_CNT_W-1:0] ren_ready_count;

    dec_rename_q dec_rename_q_inst (
        .clk             (clk),
        .rst             (rst),
        .flush           (flush),
        .dec_valid_count (dec_valid_count),
        .dec_uop         (dec_uop),
        .q_ready         (q_ready),
        .q_valid         (q_valid),
        .q_uop           (q_uop),
        .ren_ready_count (ren_ready_count)
    );

    // RENAME STAGE
    logic [ISSUE_WIDTH-1:0] ren_valid;
    uop_t [ISSUE_WIDTH-1:0] ren_uop;

    logic dis_ready;

    logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] com_lrd;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_prd;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_stale_prd;

    always_comb begin
        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            com_lrd[i]       = com_uop[i].lrd;
            com_prd[i]       = com_uop[i].prd;
            com_stale_prd[i] = com_uop[i].stale_prd;
        end
    end

    rename_unit rename_inst (
        .clk                 (clk),
        .rst                 (rst),

        .q_valid             (q_valid),
        .q_uop               (q_uop),
        .ren_ready_count     (ren_ready_count),

        .dis_ready           (dis_ready),
        .dis_fire            (dis_rob_en),

        .ren_valid           (ren_valid),
        .ren_uop             (ren_uop),

        .wakeup              (wakeup),

        .rollback            (rollback),
        .brupdate            (brupdate),

        .com_en              (com_valid),
        .com_lrd             (com_lrd),
        .com_prd             (com_prd),
        .com_stale_prd       (com_stale_prd)
    );

    // DISPATCH STAGE
    logic [INT_ISSUE_PORTS-1:0] int_bank_free;
    logic [INT_ISSUE_PORTS-1:0] dis_int_en;
    uop_t [INT_ISSUE_PORTS-1:0] dis_int_uop;
    logic [INT_ISSUE_PORTS-1:0] iss_int_valid;
    uop_t [INT_ISSUE_PORTS-1:0] iss_int_uop;

    // ALU results wake their dependents from issue
    // so they can issue back to back. 
    // WB_MUL comes from the EXU
    for (genvar p = 0; p < INT_ISSUE_PORTS; p++) begin : g_wakeup
        assign wakeup[p].valid = iss_int_valid[p] && iss_int_uop[p].uses_prf && iss_int_uop[p].fast_wakeup;
        assign wakeup[p].prd   = iss_int_uop[p].prd;
    end

    logic [ISSUE_CNT_W-1:0] ldstaq_ready_count;
    logic [ISSUE_WIDTH-1:0] dis_memq_en;
    uop_t [ISSUE_WIDTH-1:0] dis_memq_uop;

    logic [LDQ_ADDR_W-1:0]            lsu_ldq_tail_idx;
    logic [STQ_PTR_W-1:0]             lsu_stq_tail_idx;
    logic [ISSUE_CNT_W-1:0]           lsu_ldq_ready_count;
    logic [ISSUE_CNT_W-1:0]           lsu_stq_ready_count;
    logic [ISSUE_CNT_W-1:0]           stdq_ready_count;


    dispatch_unit dispatch_inst (
        .ren_valid          (ren_valid),
        .ren_uop            (ren_uop),

        .dis_ready          (dis_ready),

        .rob_tail_idx       (rob_tail_idx),
        .ldq_tail_idx       (lsu_ldq_tail_idx),
        .stq_tail_idx       (lsu_stq_tail_idx),

        .rob_ready_count    (rob_ready_count),
        .rob_empty          (rob_empty),
        .int_bank_free      (int_bank_free),
        .ldstaq_ready_count (ldstaq_ready_count),
        .ldq_ready_count    (lsu_ldq_ready_count),
        .stq_ready_count    (lsu_stq_ready_count),
        .stdq_ready_count   (stdq_ready_count),

        .dis_rob_en         (dis_rob_en),
        .dis_rob_uop        (dis_rob_uop),

        .dis_int_en         (dis_int_en),
        .dis_int_uop        (dis_int_uop),

        .dis_memq_en        (dis_memq_en),
        .dis_memq_uop       (dis_memq_uop)
    );

    logic iss_agen_valid;
    uop_t iss_agen_uop;
    logic     iss_dgen_valid;
    uop_t iss_dgen_uop;

    issue_unit issue_inst (
        .clk                (clk),
        .rst                (rst),
        .rollback           (rollback),

        .dis_int_en         (dis_int_en),
        .dis_int_uop        (dis_int_uop),
        .dis_memq_en        (dis_memq_en),
        .dis_memq_uop       (dis_memq_uop),

        .int_bank_free      (int_bank_free),
        .ldstaq_ready_count (ldstaq_ready_count),
        .stdq_ready_count   (stdq_ready_count),

        .wakeup             (wakeup),

        .brupdate           (brupdate),

        .div_busy           (div_busy),

        .iss_int_valid      (iss_int_valid),
        .iss_int_uop        (iss_int_uop),

        .iss_agen_valid     (iss_agen_valid),
        .iss_agen_uop       (iss_agen_uop),

        .iss_dgen_valid     (iss_dgen_valid),
        .iss_dgen_uop       (iss_dgen_uop)
    );

`ifdef RVFI
    logic [INT_ISSUE_PORTS-1:0]                 rvfi_rrd_live;
    logic [INT_ISSUE_PORTS-1:0][ROB_ADDR_W-1:0] rvfi_rrd_rob_idx;
`endif

    // Cycle counter for rdcycle / rdtime, counts from the first enabled cycle
    logic [63:0] cycle_cnt;
    always_ff @(posedge clk) begin
        if (rst)     cycle_cnt <= '0;
        else if (en) cycle_cnt <= cycle_cnt + 64'd1;
    end

    // INT EXU (ALUs, branch unit on BR_PORT
    // multiplier and divider on MUL_PORT)
    int_exu_top int_exu_top_inst (
        .clk                     (clk),
        .rst                     (rst),
        .rollback                (rollback),
        .cycle_cnt               (cycle_cnt),
        .iss_valid               (iss_int_valid),
        .iss_uop                 (iss_int_uop),

        .brupdate                (brupdate),

        .prf_rs1_addr            (prf_rs1_addr),
        .prf_rs2_addr            (prf_rs2_addr),
        .prf_rs1_data            (prf_rs1_data),
        .prf_rs2_data            (prf_rs2_data),

        // Writeback ports 0..INT_WB_PORTS-1
        .byp_valid               (byp_valid),
        .byp_prd                 (byp_prd),
        .byp_data                (byp_data),
        .cdb_valid               (cdb_valid[INT_WB_PORTS-1:0]),
        .cdb_prd                 (cdb_prd[INT_WB_PORTS-1:0]),
        .cdb_data                (cdb_data[INT_WB_PORTS-1:0]),
        .mul_wakeup              (wakeup[WB_MUL]),
        .rob_wb_valid            (rob_wb_valid[INT_WB_PORTS-1:0]),
        .rob_wb_idx              (rob_wb_idx[INT_WB_PORTS-1:0]),
        .rob_wb_exc              (rob_wb_exc[INT_WB_PORTS-1:0]),
        .rob_wb_data             (rob_wb_data[INT_WB_PORTS-1:0]),

        .br_resolve              (brupdate),

        .div_busy                (div_busy)
`ifdef RVFI
        ,
        .rvfi_rrd_live           (rvfi_rrd_live),
        .rvfi_rrd_rob_idx        (rvfi_rrd_rob_idx)
`endif
    );

    // MEM EXU (AGU — address generation for loads/stores)
    logic                  agen_valid;
    logic [ROB_ADDR_W-1:0] agen_rob_idx;
    logic [ADDR_LEN-1:0]   agen_addr;
    logic                  agen_uses_ldq;
    logic                  agen_uses_stq;
    logic [LDQ_ADDR_W-1:0] agen_ldq_idx;
    logic [STQ_ADDR_W-1:0] agen_stq_idx;
    logic                  dgen_valid;
    logic [STQ_ADDR_W-1:0] dgen_stq_idx;
    logic [DATA_LEN-1:0]   dgen_data;

    mem_exu mem_exu_inst (
        .clk           (clk),
        .rst           (rst),
        .rollback      (rollback),

        .iss_valid     (iss_agen_valid),
        .iss_uop       (iss_agen_uop),
        .iss_dgen_valid (iss_dgen_valid),
        .iss_dgen_uop   (iss_dgen_uop),

        .brupdate      (brupdate),

        .prf_rs1_addr  (agu_prf_rs1_addr),
        .prf_rs1_data  (agu_prf_rs1_data),
        .prf_rs2_addr  (dgen_prf_rs2_addr),
        .prf_rs2_data  (dgen_prf_rs2_data),

        .agen_valid    (agen_valid),
        .agen_rob_idx  (agen_rob_idx),
        .agen_addr     (agen_addr),
        .agen_uses_ldq (agen_uses_ldq),
        .agen_uses_stq (agen_uses_stq),
        .agen_ldq_idx  (agen_ldq_idx),
        .agen_stq_idx  (agen_stq_idx),

        .dgen_valid    (dgen_valid),
        .dgen_stq_idx  (dgen_stq_idx),
        .dgen_data     (dgen_data)
    );

    // D-cache interface
    logic                  ld_req_valid;
    logic [ADDR_LEN-1:0]   ld_req_addr;
    logic [1:0]            ld_req_size;
    logic                  ld_req_signed;
    logic [5:0]            ld_req_id;
    logic                  ld_s1_kill;
    logic                  ld_req_ready;
    logic                  ld_s1_valid;
    logic [5:0]            ld_s1_idx;
    logic                  ld_s1_hit;
    logic                  ld_s1_miss;
    logic                  ld_s1_nack;
    logic                  ld_resp_valid;
    logic [5:0]            ld_resp_id;
    logic [DATA_LEN-1:0]   ld_resp_data;
    logic                  ld_resp_err;

    logic                  st_req_valid;
    logic [ADDR_LEN-1:0]   st_req_addr;
    logic [1:0]            st_req_size;
    logic [DATA_LEN-1:0]   st_req_wdata;
    logic [STQ_ADDR_W-1:0] st_req_id;
    logic                  st_req_ready;
    logic                  st_s1_valid;
    logic [STQ_ADDR_W-1:0] st_s1_id;
    logic                  st_s1_ack;
    logic                  st_s1_nack;
    logic                  st_s1_pending;
    logic                  st_done_valid;
    logic [STQ_ADDR_W-1:0] st_done_id;

`ifdef HOSTILE_CACHE
    // verification only: retry hints from the hostile cache model
    logic dc_refill_done_w, dc_mshr_free_w;
`endif

    // LSU (LDQ + STQ + forwarding comparator + D-cache interface)
    logic [23:0] lsu_dbg;
    logic [3:0]  dmem_dbg;

    lsu lsu_inst (
        .dbg              (lsu_dbg),
        .clk              (clk),
        .rst              (rst),
        .rollback         (rollback),

        .dis_valid        (dis_rob_en),
        .dis_uop          (dis_rob_uop),

        .ldq_tail_idx     (lsu_ldq_tail_idx),
        .stq_tail_idx     (lsu_stq_tail_idx),
        .ldq_ready_count  (lsu_ldq_ready_count),
        .stq_ready_count  (lsu_stq_ready_count),

        .agen_valid       (agen_valid),
        .agen_uses_ldq    (agen_uses_ldq),
        .agen_uses_stq    (agen_uses_stq),
        .agen_ldq_idx     (agen_ldq_idx),
        .agen_stq_idx     (agen_stq_idx),
        .agen_addr        (agen_addr),

        .dgen_valid       (dgen_valid),
        .dgen_stq_idx     (dgen_stq_idx),
        .dgen_data        (dgen_data),

        .com_valid        (com_valid),
        .com_uop          (com_uop),

        .wb_valid         (lsu_wb_valid),
        .wb_prd           (lsu_wb_prd),
        .wb_rob_idx       (lsu_wb_rob_idx),
        .wb_data          (lsu_wb_data),
        .wb_err           (lsu_wb_err),

        .wakeup           (wakeup[WB_LSU]),

        .stq_clr_bsy_valid (lsu_stq_clr_bsy_valid),
        .stq_clr_bsy_idx   (lsu_stq_clr_bsy_idx),

        .brupdate         (brupdate),

        // D-cache interface
        .ld_req_valid      (ld_req_valid),
        .ld_req_ready      (ld_req_ready),
        .ld_req_addr       (ld_req_addr),
        .ld_req_size       (ld_req_size),
        .ld_req_signed     (ld_req_signed),
        .ld_req_id         (ld_req_id),
        .ld_s1_kill        (ld_s1_kill),

        .ld_s1_valid       (ld_s1_valid),
        .ld_s1_idx         (ld_s1_idx),
        .ld_s1_miss        (ld_s1_miss),
        .ld_s1_nack        (ld_s1_nack),

        .ld_resp_valid     (ld_resp_valid),
        .ld_resp_id        (ld_resp_id),
        .ld_resp_data      (ld_resp_data),
        .ld_resp_err       (ld_resp_err),

        .st_req_valid      (st_req_valid),
        .st_req_ready      (st_req_ready),
        .st_req_addr       (st_req_addr),
        .st_req_size       (st_req_size),
        .st_req_wdata      (st_req_wdata),
        .st_req_id         (st_req_id),

        .st_s1_valid       (st_s1_valid),
        .st_s1_id          (st_s1_id),
        .st_s1_ack         (st_s1_ack),
        .st_s1_nack        (st_s1_nack),
        .st_s1_pending     (st_s1_pending),

        .st_done_valid     (st_done_valid),
        .st_done_id        (st_done_id),

`ifdef HOSTILE_CACHE
        .dc_refill_done_valid (dc_refill_done_w),
        .dc_mshr_free         (dc_mshr_free_w)
`else
        .dc_refill_done_valid (1'b0),
        .dc_mshr_free         (1'b0)
`endif
    );

`ifdef HOSTILE_CACHE
    // verification only: the hostile D-cache model has its own memory, the AXI port stays idle
    dcache_stub dcache_inst (
        .clk           (clk),

        .ld_req_valid  (ld_req_valid),
        .ld_req_ready  (ld_req_ready),
        .ld_req_addr   (ld_req_addr),
        .ld_req_size   (ld_req_size),
        .ld_req_signed (ld_req_signed),
        .ld_req_id     (ld_req_id),
        .ld_s1_kill    (ld_s1_kill),

        .ld_s1_valid   (ld_s1_valid),
        .ld_s1_id      (ld_s1_idx),
        .ld_s1_hit     (ld_s1_hit),
        .ld_s1_miss    (ld_s1_miss),
        .ld_s1_nack    (ld_s1_nack),
        .ld_resp_valid (ld_resp_valid),
        .ld_resp_id    (ld_resp_id),
        .ld_resp_data  (ld_resp_data),
        .ld_resp_err   (ld_resp_err),

        .st_req_valid  (st_req_valid),
        .st_req_ready  (st_req_ready),
        .st_req_addr   (st_req_addr),
        .st_req_size   (st_req_size),
        .st_req_wdata  (st_req_wdata),
        .st_req_id     (st_req_id),

        .st_s1_valid   (st_s1_valid),
        .st_s1_id      (st_s1_id),
        .st_s1_ack     (st_s1_ack),
        .st_s1_nack    (st_s1_nack),
        .st_s1_pending (st_s1_pending),

        .dc_refill_done_valid (dc_refill_done_w),
        .dc_mshr_free         (dc_mshr_free_w)
    );

    assign st_done_valid = 1'b0;
    assign st_done_id    = '0;
    assign dc_error      = 1'b0;
    assign {m_axi_d_arid, m_axi_d_araddr, m_axi_d_arlen, m_axi_d_arsize, m_axi_d_arburst, m_axi_d_arlock,
            m_axi_d_arcache, m_axi_d_arprot, m_axi_d_arqos, m_axi_d_arvalid, m_axi_d_rready} = '0;
    assign {m_axi_d_awid, m_axi_d_awaddr, m_axi_d_awlen, m_axi_d_awsize, m_axi_d_awburst, m_axi_d_awlock,
            m_axi_d_awcache, m_axi_d_awprot, m_axi_d_awqos, m_axi_d_awvalid, m_axi_d_wid, m_axi_d_wdata,
            m_axi_d_wstrb, m_axi_d_wlast, m_axi_d_wvalid, m_axi_d_bready} = '0;
`else
    dmem_axi dmem_axi_inst (
        .dbg           (dmem_dbg),
        .clk           (clk),
        .rst           (rst),

        .ld_req_valid  (ld_req_valid),
        .ld_req_ready  (ld_req_ready),
        .ld_req_addr   (ld_req_addr),
        .ld_req_size   (ld_req_size),
        .ld_req_signed (ld_req_signed),
        .ld_req_id     (ld_req_id),
        .ld_s1_kill    (ld_s1_kill),

        .ld_s1_valid   (ld_s1_valid),
        .ld_s1_id      (ld_s1_idx),
        .ld_s1_hit     (ld_s1_hit),
        .ld_s1_miss    (ld_s1_miss),
        .ld_s1_nack    (ld_s1_nack),
        .ld_resp_valid (ld_resp_valid),
        .ld_resp_id    (ld_resp_id),
        .ld_resp_data  (ld_resp_data),
        .ld_resp_err   (ld_resp_err),

        .st_req_valid  (st_req_valid),
        .st_req_ready  (st_req_ready),
        .st_req_addr   (st_req_addr),
        .st_req_size   (st_req_size),
        .st_req_wdata  (st_req_wdata),
        .st_req_id     (st_req_id),

        .st_s1_valid   (st_s1_valid),
        .st_s1_id      (st_s1_id),
        .st_s1_ack     (st_s1_ack),
        .st_s1_nack    (st_s1_nack),
        .st_s1_pending (st_s1_pending),
        .st_done_valid (st_done_valid),
        .st_done_id    (st_done_id),

        .error         (dc_error),

        .m_axi_arid    (m_axi_d_arid),
        .m_axi_araddr  (m_axi_d_araddr),
        .m_axi_arlen   (m_axi_d_arlen),
        .m_axi_arsize  (m_axi_d_arsize),
        .m_axi_arburst (m_axi_d_arburst),
        .m_axi_arlock  (m_axi_d_arlock),
        .m_axi_arcache (m_axi_d_arcache),
        .m_axi_arprot  (m_axi_d_arprot),
        .m_axi_arqos   (m_axi_d_arqos),
        .m_axi_arvalid (m_axi_d_arvalid),
        .m_axi_arready (m_axi_d_arready),
        .m_axi_rid     (m_axi_d_rid),
        .m_axi_rdata   (m_axi_d_rdata),
        .m_axi_rresp   (m_axi_d_rresp),
        .m_axi_rlast   (m_axi_d_rlast),
        .m_axi_rvalid  (m_axi_d_rvalid),
        .m_axi_rready  (m_axi_d_rready),

        .m_axi_awid    (m_axi_d_awid),
        .m_axi_awaddr  (m_axi_d_awaddr),
        .m_axi_awlen   (m_axi_d_awlen),
        .m_axi_awsize  (m_axi_d_awsize),
        .m_axi_awburst (m_axi_d_awburst),
        .m_axi_awlock  (m_axi_d_awlock),
        .m_axi_awcache (m_axi_d_awcache),
        .m_axi_awprot  (m_axi_d_awprot),
        .m_axi_awqos   (m_axi_d_awqos),
        .m_axi_awvalid (m_axi_d_awvalid),
        .m_axi_awready (m_axi_d_awready),
        .m_axi_wid     (m_axi_d_wid),
        .m_axi_wdata   (m_axi_d_wdata),
        .m_axi_wstrb   (m_axi_d_wstrb),
        .m_axi_wlast   (m_axi_d_wlast),
        .m_axi_wvalid  (m_axi_d_wvalid),
        .m_axi_wready  (m_axi_d_wready),
        .m_axi_bid     (m_axi_d_bid),
        .m_axi_bresp   (m_axi_d_bresp),
        .m_axi_bvalid  (m_axi_d_bvalid),
        .m_axi_bready  (m_axi_d_bready)
    );
`endif

    // Done once halt reaches the ROB head: everything older has committed,
    // and a halt on a wrong path is flushed before it can get there
    logic done_reg, illegal_reg;
    always_ff @(posedge clk) begin
        if (rst) begin
            done_reg    <= 1'b0;
            illegal_reg <= 1'b0;
        end else if (rob_head_halt) begin
            done_reg    <= 1'b1;
            illegal_reg <= rob_head_illegal;
        end
    end

    assign done_flag    = done_reg;
    assign illegal_flag = illegal_reg;
    assign dbg          = {dmem_dbg, lsu_dbg, dc_error, ic_error, illegal_flag, done_flag};

`ifdef RVFI
    // Verification tap: reads the pipeline, changes nothing in it
    rvfi_tap rvfi_tap_inst (
        .clk            (clk),
        .rst            (rst),
        .rollback       (rollback),
        .brupdate       (brupdate),

        .dis_en         (dis_rob_en),
        .dis_uop        (dis_rob_uop),
        .rob_tail_idx   (rob_tail_idx),

        .rrd_live       (rvfi_rrd_live),
        .rrd_rob_idx    (rvfi_rrd_rob_idx),
        .rrd_rs1_data   (prf_rs1_data),
        .rrd_rs2_data   (prf_rs2_data),

        .agen_valid     (agen_valid),
        .agen_rob_idx   (agen_rob_idx),
        .agen_addr      (agen_addr),
        .dgen_valid     (dgen_valid),
        .dgen_stq_idx   (dgen_stq_idx),
        .dgen_data      (dgen_data),

        .rob_head_idx   (rob_head_idx),
        .com_valid      (com_valid),
        .com_uop        (com_uop),
        .com_result     (com_result),

        .rvfi_valid     (rvfi_valid),
        .rvfi_order     (rvfi_order),
        .rvfi_insn      (rvfi_insn),
        .rvfi_trap      (rvfi_trap),
        .rvfi_halt      (rvfi_halt),
        .rvfi_intr      (rvfi_intr),
        .rvfi_mode      (rvfi_mode),
        .rvfi_ixl       (rvfi_ixl),
        .rvfi_rs1_addr  (rvfi_rs1_addr),
        .rvfi_rs2_addr  (rvfi_rs2_addr),
        .rvfi_rs1_rdata (rvfi_rs1_rdata),
        .rvfi_rs2_rdata (rvfi_rs2_rdata),
        .rvfi_rd_addr   (rvfi_rd_addr),
        .rvfi_rd_wdata  (rvfi_rd_wdata),
        .rvfi_pc_rdata  (rvfi_pc_rdata),
        .rvfi_pc_wdata  (rvfi_pc_wdata),
        .rvfi_mem_addr  (rvfi_mem_addr),
        .rvfi_mem_rmask (rvfi_mem_rmask),
        .rvfi_mem_wmask (rvfi_mem_wmask),
        .rvfi_mem_rdata (rvfi_mem_rdata),
        .rvfi_mem_wdata (rvfi_mem_wdata)
    );
`endif
endmodule